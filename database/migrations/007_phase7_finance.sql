begin;
alter table public.shift_closures add column declared_vnd bigint check(declared_vnd>=0),
    add column transaction_count integer, add column note text;
create table public.closure_payments (
    closure_id uuid not null references public.shift_closures,
    attempt_id uuid primary key references public.payment_attempts,
    amount_vnd integer not null check(amount_vnd>=0)
);
alter table public.closure_payments enable row level security;
revoke all on public.closure_payments from public,anon,authenticated;

create function public.finance_report(site uuid, starts timestamptz, ends timestamptz)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
begin
    perform public._require_branch_role(site,array['owner','manager','staff']);
    if starts is null or ends is null or ends<=starts then raise exception 'Invalid interval'; end if;
    with paid as (select a.id,a.merchant_reference,a.amount_vnd,a.paid_at,b.code as booth
        from public.payment_attempts a join public.service_orders o on o.id=a.order_id join public.booths b on b.id=o.booth_id
        where o.branch_id=site and a.status='paid' and a.paid_at>=starts and a.paid_at<ends)
    select jsonb_build_object('total',coalesce(sum(amount_vnd),0),'count',count(*),
        'booths',(select jsonb_agg(to_jsonb(x) order by booth) from (select booth,count(*) as count,sum(amount_vnd) as total from paid group by booth)x),
        'transactions',(select jsonb_agg(to_jsonb(x) order by paid_at desc) from (select * from paid order by paid_at desc,id limit 100)x),
        'closures',(select jsonb_agg(to_jsonb(c) || jsonb_build_object('unrecorded_vnd',(
            select coalesce(sum(a.amount_vnd),0) from public.payment_attempts a join public.service_orders o on o.id=a.order_id
            where o.branch_id=site and a.status='paid' and a.paid_at>=c.starts_at and a.paid_at<c.ends_at
            and not exists(select from public.closure_payments cp where cp.attempt_id=a.id)
        )) order by starts_at desc) from public.shift_closures c
            where branch_id=site and starts_at<ends and ends_at>starts),
        'anomalies',(select count(*) from public.payment_anomalies where branch_id=site and not resolved and recorded_at>=starts and recorded_at<ends))
    into result from paid;
    return result;
end $$;

create function public.close_revenue(site uuid, starts timestamptz, ends timestamptz, declared bigint, reason text)
returns void language plpgsql security definer set search_path='' as $$
declare role_name text; closure uuid; total bigint; quantity integer;
begin
    role_name:=public._require_branch_role(site,array['owner','manager','staff']);
    if starts is null or ends is null or ends<=starts or ends>now() or declared is null or declared<0 then raise exception 'Invalid closing interval or amount'; end if;
    if role_name='staff' and not exists(select from public.staff_shifts where branch_id=site and user_id=auth.uid()
        and starts_at=starts and ends_at=ends) then raise exception 'Access denied' using errcode='42501'; end if;
    perform pg_advisory_xact_lock(hashtextextended(site::text,7));
    if exists(select from public.shift_closures where branch_id=site and starts_at<ends and ends_at>starts)
        then raise exception 'Closing overlap'; end if;
    insert into public.shift_closures(branch_id,starts_at,ends_at,paid_total_vnd,closed_by,declared_vnd,note)
        values(site,starts,ends,0,auth.uid(),declared,nullif(trim(reason),'')) returning id into closure;
    insert into public.closure_payments select closure,a.id,a.amount_vnd from public.payment_attempts a join public.service_orders o on o.id=a.order_id
        where o.branch_id=site and a.status='paid' and a.paid_at>=starts and a.paid_at<ends;
    select coalesce(sum(amount_vnd),0),count(*) into total,quantity from public.closure_payments where closure_id=closure;
    if declared<>total and nullif(trim(reason),'') is null then raise exception 'Discrepancy reason required'; end if;
    update public.shift_closures set paid_total_vnd=total,transaction_count=quantity where id=closure;
end $$;
revoke all on function public.finance_report(uuid,timestamptz,timestamptz),public.close_revenue(uuid,timestamptz,timestamptz,bigint,text) from public,anon,authenticated;
grant execute on function public.finance_report(uuid,timestamptz,timestamptz),public.close_revenue(uuid,timestamptz,timestamptz,bigint,text) to authenticated;
commit;
