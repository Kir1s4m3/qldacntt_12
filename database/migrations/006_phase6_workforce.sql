begin;

create table public.staff_profiles (
    user_id uuid primary key references auth.users,
    employee_code text not null unique check(length(trim(employee_code)) between 1 and 50),
    full_name text not null check(length(trim(full_name)) between 1 and 200)
);
create table public.assignment_history (
    id bigint generated always as identity primary key,
    branch_id uuid not null references public.branches,
    user_id uuid not null references auth.users,
    role text not null,
    active boolean not null,
    recorded_at timestamptz not null default clock_timestamp()
);
alter table public.staff_profiles enable row level security;
alter table public.assignment_history enable row level security;
revoke all on public.staff_profiles,public.assignment_history from public,anon,authenticated;
insert into public.assignment_history(branch_id,user_id,role,active)
select branch_id,user_id,role,not locked from public.branch_memberships;
create function public.record_assignment_change() returns trigger language plpgsql security definer set search_path='' as $$
begin
    if tg_op='UPDATE' and new is not distinct from old then return null; end if;
    if tg_op='DELETE' then
        insert into public.assignment_history(branch_id,user_id,role,active) values(old.branch_id,old.user_id,old.role,false);
    else
        insert into public.assignment_history(branch_id,user_id,role,active) values(new.branch_id,new.user_id,new.role,not new.locked);
    end if;
    return null;
end $$;
create trigger membership_history after insert or delete or update of role,locked on public.branch_memberships
for each row execute function public.record_assignment_change();
revoke all on function public.record_assignment_change() from public,anon,authenticated;

create function public.save_staff_profile(site uuid,employee uuid,code text,full_name text)
returns void language plpgsql security definer set search_path='' as $$
begin
    perform public._require_branch_role(site,array['owner']);
    if not exists(select from public.branch_memberships where branch_id=site and user_id=employee) then
        raise exception 'Access denied' using errcode='42501'; end if;
    insert into public.staff_profiles values(employee,trim(code),trim(full_name))
    on conflict(user_id) do update set employee_code=excluded.employee_code,full_name=excluded.full_name;
end $$;
revoke all on function public.save_staff_profile(uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.save_staff_profile(uuid,uuid,text,text) to authenticated;

create table public.salary_policies (
    id uuid primary key default gen_random_uuid(),
    branch_id uuid not null,
    user_id uuid not null,
    effective_from date not null,
    base_vnd integer not null check(base_vnd>=0),
    hourly_vnd integer not null check(hourly_vnd>=0),
    criterion text not null check(length(trim(criterion)) between 1 and 300),
    kpi_vnd integer not null check(kpi_vnd>=0),
    unique(branch_id,user_id,effective_from),
    foreign key(user_id,branch_id) references public.branch_memberships(user_id,branch_id)
);
alter table public.salary_policies enable row level security;
revoke all on public.salary_policies from public,anon,authenticated;
alter table public.payroll_entries add column policy_id uuid references public.salary_policies,
    add column status text not null default 'draft' check(status in ('draft','submitted','returned','approved')),
    add column review_note text, add column approved_at timestamptz;
update public.payroll_entries set status='approved' where approved_by is not null;

create function public.schedule_shift(site uuid, employee uuid, starts timestamptz, ends timestamptz)
returns void language plpgsql security definer set search_path='' as $$
begin
    perform public._require_branch_role(site,array['owner','manager']);
    perform pg_advisory_xact_lock(hashtextextended(employee::text,6));
    if not exists(select from public.branch_memberships m where m.branch_id=site and m.user_id=employee and not m.locked)
       or exists(select from public.employee_accounts where user_id=employee and locked) then raise exception 'Inactive employee'; end if;
    if exists(select from public.staff_shifts where user_id=employee and starts_at<ends and ends_at>starts)
       then raise exception 'Shift overlap'; end if;
    insert into public.staff_shifts(branch_id,user_id,starts_at,ends_at) values(site,employee,starts,ends);
end $$;

create function public.clock_shift(site uuid, shift uuid, leaving boolean)
returns void language plpgsql security definer set search_path='' as $$
declare s public.staff_shifts;
begin
    perform public._require_branch_role(site,array['owner','manager','staff','technician','media']);
    select * into strict s from public.staff_shifts where id=shift and branch_id=site and user_id=auth.uid() for update;
    if leaving then
        update public.attendance set clock_out=clock_timestamp() where shift_id=shift and clock_out is null;
        if not found then raise exception 'No open attendance'; end if;
    else
        if now()<s.starts_at or now()>=s.ends_at then raise exception 'Outside shift'; end if;
        perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text,6));
        if exists(select from public.attendance a join public.staff_shifts t on t.id=a.shift_id where t.user_id=auth.uid() and a.clock_out is null)
            then raise exception 'Open attendance'; end if;
        insert into public.attendance values(shift,clock_timestamp(),null);
    end if;
end $$;

create function public.assign_salary_policy(site uuid, employee uuid, effective date, base integer, hourly integer, criterion text, bonus integer)
returns void language plpgsql security definer set search_path='' as $$
begin
    perform public._require_branch_role(site,array['owner','manager']);
    insert into public.salary_policies(branch_id,user_id,effective_from,base_vnd,hourly_vnd,criterion,kpi_vnd)
    values(site,employee,effective,base,hourly,criterion,bonus);
end $$;

create function public.prepare_payroll(site uuid, employee uuid, first_day date, last_day date, kpi_met boolean)
returns void language plpgsql security definer set search_path='' as $$
declare p public.salary_policies; zone text; worked numeric; unfinished integer;
begin
    perform public._require_branch_role(site,array['owner','manager']);
    select timezone into strict zone from public.branches where id=site;
    if last_day >= (now() at time zone zone)::date then raise exception 'Period still open'; end if;
    perform pg_advisory_xact_lock(hashtextextended(employee::text,6));
    if exists(select from public.payroll_entries where branch_id=site and user_id=employee and period_start<=last_day
        and period_end>=first_day and (period_start<>first_day or period_end<>last_day or status not in ('draft','returned')))
        then raise exception 'Payroll overlap or frozen'; end if;
    select * into strict p from public.salary_policies where branch_id=site and user_id=employee and effective_from<=first_day order by effective_from desc limit 1;
    if exists(select from public.salary_policies where branch_id=site and user_id=employee and effective_from between first_day+1 and last_day)
        then raise exception 'Split period at policy change'; end if;
    select coalesce(sum(extract(epoch from (a.clock_out-a.clock_in))/3600),0),count(*) filter(where a.clock_out is null)
        into worked,unfinished from public.attendance a join public.staff_shifts s on s.id=a.shift_id
        where s.user_id=employee and s.branch_id=site and (s.starts_at at time zone zone)::date between first_day and last_day;
    if unfinished>0 then raise exception 'Open attendance'; end if;
    insert into public.payroll_entries(branch_id,user_id,period_start,period_end,base_vnd,hours,hourly_vnd,bonus_vnd,policy_id,status)
    values(site,employee,first_day,last_day,p.base_vnd,worked,p.hourly_vnd,case when kpi_met then p.kpi_vnd else 0 end,p.id,'submitted')
    on conflict(branch_id,user_id,period_start,period_end) do update set base_vnd=excluded.base_vnd,hours=excluded.hours,
        hourly_vnd=excluded.hourly_vnd,bonus_vnd=excluded.bonus_vnd,policy_id=excluded.policy_id,status='submitted';
end $$;

create function public.review_payroll(site uuid, entry uuid, approve boolean, note text)
returns void language plpgsql security definer set search_path='' as $$
begin
    perform public._require_branch_role(site,array['owner']);
    if not approve and nullif(trim(note),'') is null then raise exception 'Return reason required'; end if;
    update public.payroll_entries set status=case when approve then 'approved' else 'returned' end,
        approved_by=case when approve then auth.uid() end,approved_at=case when approve then now() end,review_note=note
        where branch_id=site and id=entry and status='submitted';
    if not found then raise exception 'Payroll already reviewed'; end if;
end $$;

create function public.workforce_summary(site uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare supervisor boolean;
begin
    supervisor:=public._require_branch_role(site,array['owner','manager','staff','technician','media']) in ('manager','owner');
    return jsonb_build_object('employees',(select jsonb_agg(jsonb_build_object('id',u.id,'email',u.email,'name',p.full_name,'code',p.employee_code) order by u.email)
        from public.branch_memberships m join auth.users u on u.id=m.user_id left join public.staff_profiles p on p.user_id=u.id
        where m.branch_id=site and not m.locked and (supervisor or u.id=auth.uid())),
        'assignments',(select jsonb_agg(to_jsonb(x) order by recorded_at desc) from
        (select u.email,h.role,h.active,h.recorded_at from public.assignment_history h join auth.users u on u.id=h.user_id
        where h.branch_id=site and (supervisor or h.user_id=auth.uid()) order by h.recorded_at desc limit 100)x),
        'shifts',(select jsonb_agg(to_jsonb(x) order by starts_at desc) from (select s.*,u.email,a.clock_in,a.clock_out,s.user_id=auth.uid() as mine
        from public.staff_shifts s join auth.users u on u.id=s.user_id left join public.attendance a on a.shift_id=s.id
        where s.branch_id=site and (supervisor or s.user_id=auth.uid()) order by (s.starts_at<=now() and (s.ends_at>now() or (a.clock_in is not null and a.clock_out is null))) desc,
        abs(extract(epoch from s.starts_at-now())) limit 100) x),
        'policies',(select jsonb_agg(to_jsonb(p) order by effective_from desc) from public.salary_policies p where branch_id=site and (supervisor or user_id=auth.uid())),
        'payroll',(select jsonb_agg(to_jsonb(p) order by period_start desc) from public.payroll_entries p where branch_id=site and
        (supervisor or (user_id=auth.uid() and status='approved'))));
end $$;

revoke all on function public.schedule_shift(uuid,uuid,timestamptz,timestamptz),public.clock_shift(uuid,uuid,boolean),
public.assign_salary_policy(uuid,uuid,date,integer,integer,text,integer),public.prepare_payroll(uuid,uuid,date,date,boolean),
public.review_payroll(uuid,uuid,boolean,text),public.workforce_summary(uuid) from public,anon,authenticated;
grant execute on function public.schedule_shift(uuid,uuid,timestamptz,timestamptz),public.clock_shift(uuid,uuid,boolean),
public.assign_salary_policy(uuid,uuid,date,integer,integer,text,integer),public.prepare_payroll(uuid,uuid,date,date,boolean),
public.review_payroll(uuid,uuid,boolean,text),public.workforce_summary(uuid) to authenticated;
commit;
