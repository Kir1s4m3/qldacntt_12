-- Run after schema.sql. Browser roles can read only their own memberships and site directory.
begin;
grant select on public.branch_memberships, public.branches, public.booths to authenticated;
drop policy if exists own_memberships on public.branch_memberships;
create policy own_memberships on public.branch_memberships for select to authenticated
using (user_id = (select auth.uid()));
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
commit;
