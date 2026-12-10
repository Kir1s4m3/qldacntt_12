-- Run after schema.sql. Browser roles can read only their own memberships and site directory.
begin;
grant select on public.branch_memberships, public.branches, public.booths to authenticated;
grant select on public.employee_accounts to authenticated;
drop policy if exists own_status on public.employee_accounts;
create policy own_status on public.employee_accounts for select to authenticated using (user_id=(select auth.uid()));
drop policy if exists own_memberships on public.branch_memberships;
create policy own_memberships on public.branch_memberships for select to authenticated
using (user_id = (select auth.uid()) and not locked and not exists (
    select 1 from public.employee_accounts where user_id=(select auth.uid()) and locked
));
drop policy if exists assigned_branches on public.branches;
create policy assigned_branches on public.branches for select to authenticated
using (exists (select 1 from public.branch_memberships m where m.branch_id = branches.id and m.user_id = (select auth.uid())));
drop policy if exists assigned_booths on public.booths;
create policy assigned_booths on public.booths for select to authenticated
using (exists (select 1 from public.branch_memberships m where m.branch_id = booths.branch_id and m.user_id = (select auth.uid())));

-- Dedicated bucket on a new project. Fail closed if the name already identifies a public bucket.
insert into storage.buckets (id, name, public) values ('customer-photos', 'customer-photos', false)
on conflict (id) do nothing;
do $$ begin
    if not exists (select 1 from storage.buckets where id = 'customer-photos' and not public) then
        raise exception 'customer-photos must be private';
    end if;
end $$;
-- Restrictive policy also protects this bucket from broader permissive object policies.
drop policy if exists photorain_private_photos on storage.objects;
create policy photorain_private_photos on storage.objects as restrictive for all to anon, authenticated
using (bucket_id <> 'customer-photos') with check (bucket_id <> 'customer-photos');
grant select on public.staff_shifts, public.media_assets, public.booth_incidents to authenticated;
drop policy if exists roster_visibility on public.staff_shifts;
create policy roster_visibility on public.staff_shifts for select to authenticated using (
    exists (select 1 from public.branch_memberships m where m.branch_id=staff_shifts.branch_id
        and (m.role in ('owner','manager') or m.user_id=staff_shifts.user_id))
);
drop policy if exists media_visibility on public.media_assets;
create policy media_visibility on public.media_assets for select to authenticated using (
    exists (select 1 from public.branch_memberships m where m.branch_id=media_assets.branch_id
        and m.role in ('owner','manager','media'))
);
drop policy if exists incident_visibility on public.booth_incidents;
create policy incident_visibility on public.booth_incidents for select to authenticated using (
    exists (select 1 from public.booths b join public.branch_memberships m on m.branch_id=b.branch_id
        where b.id=booth_incidents.booth_id and m.role in ('owner','manager','technician'))
);
-- Owners manage non-owner assignments only inside a branch they currently own.
create or replace function public.manage_branch_account(site uuid, employee_email text, assigned_role text, disable boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare target uuid;
begin
    if not exists (select 1 from public.branch_memberships where branch_id=site and user_id=auth.uid()
                   and role='owner' and not locked for share)
       or exists (select 1 from public.employee_accounts where user_id=auth.uid() and locked) then
        raise exception 'Access denied' using errcode='42501';
    end if;
    if assigned_role not in ('manager','staff','technician','media') or assigned_role is null then
        raise exception 'Invalid role';
    end if;
    select id into strict target from auth.users where lower(email)=lower(trim(employee_email));
    insert into public.branch_memberships(user_id,branch_id,role,locked)
    values(target,site,assigned_role,disable)
    on conflict(user_id,branch_id) do update set role=excluded.role, locked=excluded.locked,
        photo_support=branch_memberships.photo_support and excluded.role in ('manager','staff')
    where branch_memberships.role <> 'owner';
    if not found then raise exception 'Protected owner'; end if;
end $$;
revoke all on function public.manage_branch_account(uuid,text,text,boolean) from public, anon, authenticated;
grant execute on function public.manage_branch_account(uuid,text,text,boolean) to authenticated;
create or replace function public.branch_accounts(site uuid)
returns table(email text, role text, locked boolean)
language sql stable security definer set search_path = '' as $$
    select u.email::text, m.role, m.locked or coalesce(a.locked,false)
    from public.branch_memberships m join auth.users u on u.id=m.user_id
    left join public.employee_accounts a on a.user_id=m.user_id
    where m.branch_id=site and exists (
        select 1 from public.branch_memberships owner
        left join public.employee_accounts status on status.user_id=owner.user_id
        where owner.user_id=auth.uid() and owner.branch_id=site and owner.role='owner'
        and not owner.locked and not coalesce(status.locked,false)
    ) order by u.email
$$;
revoke all on function public.branch_accounts(uuid) from public, anon, authenticated;
grant execute on function public.branch_accounts(uuid) to authenticated;
create or replace function public.set_employee_lock(employee_email text, disable boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare target uuid;
begin
    select id into target from auth.users where lower(email)=lower(trim(employee_email));
    if not exists (select 1 from public.branch_memberships where user_id=target)
        or exists (select 1 from public.employee_accounts where user_id=auth.uid() and locked)
        or exists (
            select 1 from public.branch_memberships m where m.user_id=target and
            (m.role='owner' or not exists (
                select 1 from public.branch_memberships o where o.user_id=auth.uid()
                and o.branch_id=m.branch_id and o.role='owner' and not o.locked
            ))
        ) then raise exception 'Access denied' using errcode='42501'; end if;
    insert into public.employee_accounts(user_id,locked) values(target,disable)
    on conflict(user_id) do update set locked=excluded.locked;
end $$;
revoke all on function public.set_employee_lock(text,boolean) from public, anon, authenticated;
grant execute on function public.set_employee_lock(text,boolean) to authenticated;
commit;
