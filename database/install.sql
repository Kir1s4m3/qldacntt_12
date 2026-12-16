-- PhotoRain | Chỉ chạy một lần trên dự án Supabase mới.
-- Tệp do scripts/build-install.php tạo. Sửa trong tệp nguồn rồi tạo lại.
begin;
do $install$
begin
    if to_regclass('public.branches') is not null then
        raise exception 'PhotoRain đã được cài. Chỉ chạy các migration còn thiếu.';
    end if;
end
$install$;

-- ===== schema.sql =====
-- Initial migration for a new Supabase PostgreSQL database. Run as migration owner.
create table public.branches (
    id uuid primary key default gen_random_uuid(),
    code text not null unique,
    name text not null,
    timezone text not null default 'Asia/Ho_Chi_Minh'
);
create table public.booths (
    id uuid primary key default gen_random_uuid(),
    branch_id uuid not null references public.branches,
    code text not null,
    unique (branch_id, code),
    unique (id, branch_id)
);
create table public.employee_accounts (
    user_id uuid primary key references auth.users,
    locked boolean not null default false
);
create table public.branch_memberships (
    user_id uuid not null references auth.users,
    branch_id uuid not null references public.branches,
    role text not null check (role in ('owner','manager','staff','technician','media')),
    photo_support boolean not null default false,
    locked boolean not null default false,
    check (not photo_support or role in ('owner','manager','staff')),
    primary key (user_id, branch_id)
);
create table public.packages (
    id uuid primary key default gen_random_uuid(),
    code text not null unique,
    name text not null,
    price_vnd integer not null check (price_vnd >= 0),
    capture_count smallint not null check (capture_count between 1 and 32),
    deliver_shots boolean not null
);
create table public.service_orders (
    id uuid primary key default gen_random_uuid(),
    code text not null unique,
    branch_id uuid not null,
    booth_id uuid not null,
    package_id uuid not null references public.packages,
    amount_vnd integer not null check (amount_vnd >= 0),
    print_copies smallint not null check (print_copies >= 0),
    created_at timestamptz not null default now(),
    foreign key (booth_id, branch_id) references public.booths (id, branch_id),
    unique (id, branch_id, booth_id)
);
create table public.payment_attempts (
    id uuid primary key default gen_random_uuid(),
    order_id uuid not null references public.service_orders,
    merchant_reference text not null unique,
    provider_reference text unique,
    amount_vnd integer not null check (amount_vnd >= 0),
    status text not null check (status in ('pending','paid','failed')),
    paid_at timestamptz,
    check ((status = 'paid') = (paid_at is not null))
);
create index payment_attempts_order_idx on public.payment_attempts (order_id);
create table public.photo_sessions (
    id uuid primary key default gen_random_uuid(),
    code text not null unique,
    order_id uuid not null unique,
    booth_id uuid not null,
    branch_id uuid not null,
    issued_at timestamptz not null default now(),
    capture_started_at timestamptz,
    foreign key (order_id, branch_id, booth_id) references public.service_orders (id, branch_id, booth_id),
    unique (id, branch_id)
);
create index photo_sessions_booth_time_idx on public.photo_sessions (branch_id, booth_id, capture_started_at);
create index photo_sessions_branch_time_idx on public.photo_sessions (branch_id, capture_started_at);
create table public.photo_collections (
    id uuid primary key default gen_random_uuid(),
    session_id uuid not null unique,
    branch_id uuid not null,
    foreign key (session_id, branch_id) references public.photo_sessions (id, branch_id),
    unique (id, branch_id),
    first_completed_at timestamptz,
    expires_at timestamptz,
    recovery_issue text check (recovery_issue in ('awaiting_kiosk','local_copy_lost')),
    check ((first_completed_at is null) = (expires_at is null)),
    check (expires_at = first_completed_at + interval '168 hours'),
    unique (id, expires_at)
);
create table public.media_files (
    id uuid primary key default gen_random_uuid(),
    collection_id uuid not null references public.photo_collections,
    position smallint not null check (position >= 0),
    -- Position zero is the final composite. Positive positions are deliverable shots.
    slot text generated always as (case when position = 0 then 'final' else 'shot_' || position::text end) stored,
    state text not null default 'pending' check (state in ('pending','stored','missing')),
    bucket text not null default 'customer-photos' check (bucket = 'customer-photos'),
    object_path text generated always as (collection_id::text || '/' || position::text) stored,
    mime_type text check (mime_type in ('image/jpeg','image/png','image/webp')),
    byte_size bigint check (byte_size > 0),
    sha256 text check (sha256 ~ '^[0-9a-f]{64}$'),
    verified_at timestamptz,
    check (state <> 'stored' or (mime_type is not null and byte_size is not null and sha256 is not null and verified_at is not null)),
    unique (collection_id, position),
    unique (bucket, object_path)
);
create table public.download_links (
    id uuid primary key default gen_random_uuid(),
    collection_id uuid not null,
    token_hash text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),
    issued_at timestamptz not null default now(),
    expires_at timestamptz not null,
    revoked_at timestamptz,
    check (expires_at > issued_at),
    check (revoked_at is null or revoked_at >= issued_at),
    foreign key (collection_id, expires_at) references public.photo_collections (id, expires_at)
);
create unique index download_links_current_idx on public.download_links (collection_id) where revoked_at is null;
create table public.print_jobs (
    id uuid primary key default gen_random_uuid(),
    session_id uuid not null references public.photo_sessions,
    kind text not null check (kind in ('initial','reprint')),
    status text not null default 'queued' check (status in ('queued','printed','failed')),
    created_at timestamptz not null default now()
);
create unique index print_jobs_initial_idx on public.print_jobs (session_id) where kind = 'initial';
create table public.audit_logs (
    id uuid primary key default gen_random_uuid(),
    actor_id uuid not null references auth.users,
    branch_id uuid not null references public.branches,
    collection_id uuid not null,
    foreign key (collection_id, branch_id) references public.photo_collections (id, branch_id),
    event text not null check (event = 'gallery_link_reissued'),
    reason text not null check (reason in ('unreadable_qr','lost_link','other')),
    verification_method text not null check (verification_method in ('payment_proof','manager_verified')),
    recorded_at timestamptz not null default now()
);
create index audit_collection_time_idx on public.audit_logs (collection_id, recorded_at);

-- The operational media library contains reusable assets, separate from customer files.
create table public.media_assets (
    id uuid primary key default gen_random_uuid(),
    branch_id uuid not null references public.branches,
    name text not null,
    asset_kind text not null check (asset_kind in ('frame','background','decoration')),
    bucket text not null check (bucket <> 'customer-photos'),
    object_path text not null,
    unique (bucket, object_path)
);

create table public.inventory_items (
    id uuid primary key default gen_random_uuid(),
    sku text not null unique,
    name text not null,
    unit text not null
);
-- Stock per branch is the sum of its signed movements, including opening balance.
create table public.stock_movements (
    id uuid primary key default gen_random_uuid(),
    branch_id uuid not null references public.branches,
    item_id uuid not null references public.inventory_items,
    delta integer not null check (delta <> 0),
    reason text not null check (reason in ('opening','receipt','usage','adjustment')),
    recorded_by uuid not null references auth.users,
    recorded_at timestamptz not null default now()
);
create index stock_branch_item_idx on public.stock_movements (branch_id, item_id);
create table public.staff_shifts (
    id uuid primary key default gen_random_uuid(),
    branch_id uuid not null,
    user_id uuid not null,
    starts_at timestamptz not null,
    ends_at timestamptz not null check (ends_at > starts_at),
    foreign key (user_id, branch_id) references public.branch_memberships (user_id, branch_id)
);
create index staff_shifts_person_time_idx on public.staff_shifts (user_id, starts_at);
create table public.attendance (
    shift_id uuid primary key references public.staff_shifts,
    clock_in timestamptz not null,
    clock_out timestamptz check (clock_out >= clock_in)
);
create table public.payroll_entries (
    id uuid primary key default gen_random_uuid(),
    branch_id uuid not null,
    user_id uuid not null,
    period_start date not null,
    period_end date not null check (period_end >= period_start),
    base_vnd integer not null check (base_vnd >= 0),
    hours numeric(7,2) not null check (hours >= 0),
    hourly_vnd integer not null check (hourly_vnd >= 0),
    bonus_vnd integer not null default 0 check (bonus_vnd >= 0),
    approved_by uuid references auth.users,
    foreign key (user_id, branch_id) references public.branch_memberships (user_id, branch_id),
    unique (branch_id, user_id, period_start, period_end)
);
create table public.shift_closures (
    id uuid primary key default gen_random_uuid(),
    branch_id uuid not null references public.branches,
    starts_at timestamptz not null,
    ends_at timestamptz not null check (ends_at > starts_at),
    paid_total_vnd bigint not null check (paid_total_vnd >= 0),
    closed_by uuid not null references auth.users,
    unique (branch_id, starts_at, ends_at)
);
create table public.booth_incidents (
    id uuid primary key default gen_random_uuid(),
    booth_id uuid not null references public.booths,
    opened_by uuid not null references auth.users,
    summary text not null,
    opened_at timestamptz not null default now(),
    resolved_at timestamptz check (resolved_at >= opened_at)
);

-- Capture the entitlement once, independently of copy count or later catalogue edits.
create function public.allocate_collection() returns trigger language plpgsql set search_path = '' as $$
declare
    collection uuid;
    shots smallint;
begin
    select case when p.deliver_shots then p.capture_count else 0 end into strict shots
    from public.service_orders o join public.packages p on p.id = o.package_id where o.id = new.order_id;
    insert into public.photo_collections (session_id, branch_id) values (new.id, new.branch_id) returning id into collection;
    insert into public.media_files (collection_id, position)
    select collection, n from generate_series(0, shots::integer) n;
    return new;
end;
$$;
create trigger photo_sessions_allocate after insert on public.photo_sessions
for each row execute function public.allocate_collection();

create function public.record_completion() returns trigger language plpgsql set search_path = '' as $$
declare
    completed timestamptz;
begin
    perform 1 from public.photo_collections where id = new.collection_id for update;
    if not exists (select 1 from public.media_files where collection_id = new.collection_id and state <> 'stored') then
        completed := clock_timestamp();
        update public.photo_collections
        set first_completed_at = coalesce(first_completed_at, completed),
            expires_at = coalesce(expires_at, completed + interval '168 hours'),
            recovery_issue = null
        where id = new.collection_id;
    end if;
    return new;
end;
$$;
create trigger media_files_completion after update of state on public.media_files
for each row when (old.state is distinct from new.state) execute function public.record_completion();

create view public.collection_progress with (security_invoker = true) as
select c.id, c.session_id, c.first_completed_at, c.expires_at, c.recovery_issue,
       count(*) as required_files, count(*) filter (where m.state = 'stored') as stored_files,
       array_agg(m.slot order by m.position) filter (where m.state <> 'stored') as missing_slots,
       case when bool_and(m.state = 'stored') then 'complete'
            when c.recovery_issue is not null or c.first_completed_at is not null or bool_or(m.state = 'missing') then 'needs_attention'
            else 'syncing' end as status
from public.photo_collections c join public.media_files m on m.collection_id = c.id group by c.id;

-- Supabase projects may grant Data API permissions by default. Close the migration gap.
do $$
declare t text;
begin
    foreach t in array array['branches','booths','employee_accounts','branch_memberships','packages','service_orders','payment_attempts',
        'photo_sessions','photo_collections','media_files','download_links','print_jobs','audit_logs',
        'media_assets','inventory_items','stock_movements','staff_shifts','attendance','payroll_entries','shift_closures','booth_incidents'] loop
        execute format('alter table public.%I enable row level security', t);
        execute format('revoke all on public.%I from public, anon, authenticated', t);
    end loop;
end;
$$;
revoke all on public.collection_progress from public, anon, authenticated;
revoke all on function public.allocate_collection(), public.record_completion() from public, anon, authenticated;

-- ===== rls.sql =====
-- Run after schema.sql. Browser roles can read only their own memberships and site directory.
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

-- ===== seed.sql =====
-- Synthetic development catalogue only. No customer data, accounts, tokens or credentials.
-- Assign the first owner to an actual auth.users id manually (see README).
insert into public.branches (code, name) values ('DEMO','Cơ sở thử nghiệm') on conflict (code) do nothing;
insert into public.booths (branch_id, code) select id, 'K02' from public.branches where code = 'DEMO'
on conflict (branch_id, code) do nothing;
insert into public.packages (code, name, price_vnd, capture_count, deliver_shots) values
    ('DEMO_STANDARD','Bốn ảnh lẻ và một ảnh ghép', 60000, 4, true),
    ('DEMO_FINAL','Một ảnh ghép', 60000, 4, false)
on conflict (code) do nothing;

-- ===== migrations/001_phase3_services_payments.sql =====
-- Phase 3 incremental migration: service catalogue, kiosk identity, VNPay Sandbox attempts,
-- atomic session issuance, payment anomaly tracking, and RBAC/RLS rules.
-- Non-destructive: safe to run on an already-initialized Supabase PhotoRain database.
-- 1. Extend booths with display metadata and operational availability.
alter table public.booths
    add column if not exists display_name text,
    add column if not exists operational_status text not null default 'ready';

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.booths'::regclass
          and conname = 'booths_operational_status_check'
    ) then
        alter table public.booths
            add constraint booths_operational_status_check
            check (operational_status in ('ready', 'maintenance', 'disabled'));
    end if;
end $$;

update public.booths
set display_name = 'Máy chụp ' || code
where display_name is null;

-- 2. Kiosk device pairing tokens (store SHA-256 hash only; at most one active token per booth).
create table if not exists public.kiosk_tokens (
    id uuid primary key default gen_random_uuid(),
    booth_id uuid not null references public.booths,
    token_hash text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),
    label text not null default '',
    issued_by uuid references auth.users,
    issued_at timestamptz not null default now(),
    revoked_at timestamptz check (revoked_at is null or revoked_at >= issued_at),
    last_seen_at timestamptz
);

create unique index if not exists kiosk_tokens_active_booth_idx
    on public.kiosk_tokens (booth_id)
    where revoked_at is null;

-- 3. Camera filters catalogue.
create table if not exists public.camera_filters (
    id uuid primary key default gen_random_uuid(),
    code text not null unique,
    badge_code text not null,
    name text not null,
    description text not null,
    css_filter text not null default 'none',
    display_order smallint not null default 1,
    is_active boolean not null default true
);

insert into public.camera_filters (code, badge_code, name, description, css_filter, display_order, is_active) values
    ('classic', '01', 'Classic', 'Tự nhiên, rõ nét', 'none', 1, true),
    ('mono', '02', 'Monochrome', 'Đen trắng, đầy cảm xúc', 'grayscale(1)', 2, true),
    ('film', '03', 'Warm film', 'Ấm áp như một thước phim', 'sepia(.35) saturate(.8)', 3, true)
on conflict (code) do nothing;

-- 4. Extend packages and introduce time-effective package_prices.
alter table public.packages
    add column if not exists frame_code text,
    add column if not exists description text not null default '',
    add column if not exists included_copies smallint not null default 2,
    add column if not exists max_copies smallint not null default 8,
    add column if not exists extra_copy_price_vnd integer not null default 20000,
    add column if not exists is_active boolean not null default true,
    add column if not exists display_order smallint not null default 10;

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.packages'::regclass
          and conname = 'packages_copies_check'
    ) then
        alter table public.packages
            add constraint packages_copies_check
            check (included_copies >= 0 and max_copies >= included_copies and extra_copy_price_vnd >= 0);
    end if;
end $$;

create unique index if not exists packages_frame_code_idx
    on public.packages (frame_code)
    where frame_code is not null;

-- Deactivate synthetic Phase 1/2 seed rows without deleting historical references.
update public.packages
set is_active = false
where code in ('DEMO_STANDARD', 'DEMO_FINAL');

insert into public.packages (
    code, name, frame_code, description, price_vnd, capture_count, deliver_shots,
    included_copies, max_copies, extra_copy_price_vnd, is_active, display_order
) values
    ('STRIP_4', 'Dải ảnh', 'strip', '4 khoảnh khắc · 5 × 15 cm', 70000, 4, true, 2, 8, 20000, true, 1),
    ('GRID_4', 'Khung lớn', 'grid', '4 khoảnh khắc · 10 × 15 cm', 100000, 4, true, 2, 8, 20000, true, 2)
on conflict (code) do update set
    name = excluded.name,
    frame_code = excluded.frame_code,
    description = excluded.description,
    price_vnd = excluded.price_vnd,
    capture_count = excluded.capture_count,
    deliver_shots = excluded.deliver_shots,
    included_copies = excluded.included_copies,
    max_copies = excluded.max_copies,
    extra_copy_price_vnd = excluded.extra_copy_price_vnd,
    is_active = excluded.is_active,
    display_order = excluded.display_order;

create table if not exists public.package_prices (
    id uuid primary key default gen_random_uuid(),
    package_id uuid not null references public.packages,
    base_price_vnd integer not null check (base_price_vnd >= 0),
    extra_copy_price_vnd integer not null check (extra_copy_price_vnd >= 0),
    effective_from timestamptz not null default now(),
    effective_to timestamptz check (effective_to is null or effective_to > effective_from),
    is_active boolean not null default true,
    created_at timestamptz not null default now()
);

create unique index if not exists package_prices_current_idx
    on public.package_prices (package_id)
    where is_active and effective_to is null;

insert into public.package_prices (package_id, base_price_vnd, extra_copy_price_vnd, is_active)
select p.id, p.price_vnd, p.extra_copy_price_vnd, true
from public.packages p
where p.code in ('STRIP_4', 'GRID_4')
  and not exists (
      select 1 from public.package_prices pp
      where pp.package_id = p.id and pp.is_active and pp.effective_to is null
  );

-- 5. Extend service_orders with status, selection/price snapshots, and reconciliation flags.
alter table public.service_orders
    add column if not exists status text not null default 'pending_payment',
    add column if not exists camera_filter_id uuid references public.camera_filters,
    add column if not exists price_id uuid references public.package_prices,
    add column if not exists package_code_snapshot text,
    add column if not exists package_name_snapshot text,
    add column if not exists frame_code_snapshot text,
    add column if not exists filter_code_snapshot text,
    add column if not exists filter_name_snapshot text,
    add column if not exists base_price_vnd integer,
    add column if not exists included_copies_snapshot smallint,
    add column if not exists extra_copy_price_vnd integer,
    add column if not exists capture_count_snapshot smallint,
    add column if not exists deliver_shots_snapshot boolean,
    add column if not exists paid_at timestamptz,
    add column if not exists expires_at timestamptz,
    add column if not exists reconciliation_required boolean not null default false,
    add column if not exists reconciliation_note text;

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.service_orders'::regclass
          and conname = 'service_orders_status_check'
    ) then
        alter table public.service_orders
            add constraint service_orders_status_check
            check (status in ('pending_payment', 'paid', 'expired', 'cancelled'));
    end if;
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.service_orders'::regclass
          and conname = 'service_orders_snapshot_prices_check'
    ) then
        alter table public.service_orders
            add constraint service_orders_snapshot_prices_check
            check (
                (base_price_vnd is null or base_price_vnd >= 0)
                and (extra_copy_price_vnd is null or extra_copy_price_vnd >= 0)
            );
    end if;
end $$;

create index if not exists service_orders_branch_time_idx
    on public.service_orders (branch_id, created_at desc);

create index if not exists service_orders_booth_status_idx
    on public.service_orders (booth_id, status);

-- 6. Extend payment_attempts to track VNPay Sandbox lifecycle and expiry.
do $$
declare
    cname text;
begin
    select c.conname into cname
    from pg_constraint c
    where c.conrelid = 'public.payment_attempts'::regclass
      and c.contype = 'c'
      and pg_get_constraintdef(c.oid) like '%pending%'
      and pg_get_constraintdef(c.oid) like '%failed%'
      and pg_get_constraintdef(c.oid) not like '%paid_at%'
      and pg_get_constraintdef(c.oid) not like '%expired%';
    if cname is not null then
        execute format('alter table public.payment_attempts drop constraint %I', cname);
    end if;
end $$;

alter table public.payment_attempts
    drop constraint if exists payment_attempts_status_check;

alter table public.payment_attempts
    add constraint payment_attempts_status_check
    check (status in ('pending', 'paid', 'failed', 'expired'));

alter table public.payment_attempts
    add column if not exists provider text not null default 'vnpay',
    add column if not exists created_at timestamptz not null default now(),
    add column if not exists expires_at timestamptz,
    add column if not exists updated_at timestamptz not null default now(),
    add column if not exists processed_at timestamptz,
    add column if not exists provider_tmn_code text,
    add column if not exists provider_response_code text,
    add column if not exists provider_transaction_status text,
    add column if not exists provider_bank_code text,
    add column if not exists provider_pay_date text,
    add column if not exists failure_reason text;

-- 7. Payment anomalies table for reconciliation and security auditability.
create table if not exists public.payment_anomalies (
    id uuid primary key default gen_random_uuid(),
    branch_id uuid references public.branches,
    order_id uuid references public.service_orders,
    attempt_id uuid references public.payment_attempts,
    merchant_reference text,
    provider_reference text,
    anomaly_type text not null check (anomaly_type in (
        'invalid_signature',
        'tmn_mismatch',
        'unknown_reference',
        'amount_mismatch',
        'duplicate_paid_attempt',
        'late_paid_after_expiry',
        'failed_after_paid',
        'booth_unavailable_on_paid'
    )),
    expected_amount_vnd integer,
    received_amount_vnd integer,
    provider_response_code text,
    detail text,
    resolved boolean not null default false,
    recorded_at timestamptz not null default now()
);

create index if not exists payment_anomalies_branch_time_idx
    on public.payment_anomalies (branch_id, recorded_at desc);

-- 8. Extend photo_sessions with operational session state.
alter table public.photo_sessions
    add column if not exists status text not null default 'granted',
    add column if not exists completed_at timestamptz;

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.photo_sessions'::regclass
          and conname = 'photo_sessions_status_check'
    ) then
        alter table public.photo_sessions
            add constraint photo_sessions_status_check
            check (status in ('granted', 'capturing', 'completed', 'cancelled'));
    end if;
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.photo_sessions'::regclass
          and conname = 'photo_sessions_completed_check'
    ) then
        alter table public.photo_sessions
            add constraint photo_sessions_completed_check
            check (completed_at is null or completed_at >= issued_at);
    end if;
end $$;

create index if not exists photo_sessions_active_booth_idx
    on public.photo_sessions (booth_id)
    where status in ('granted', 'capturing');

-- 9. RLS & table grants for Phase 3 objects.
do $$
declare
    t text;
begin
    foreach t in array array['kiosk_tokens', 'camera_filters', 'package_prices', 'payment_anomalies'] loop
        execute format('alter table public.%I enable row level security', t);
        execute format('revoke all on public.%I from public, anon, authenticated', t);
    end loop;
end $$;

-- Employee read grants with branch & role RLS.
grant select on public.camera_filters, public.packages, public.package_prices to authenticated;
grant select on public.service_orders, public.payment_attempts, public.photo_sessions, public.payment_anomalies to authenticated;

drop policy if exists catalogue_filters_read on public.camera_filters;
create policy catalogue_filters_read on public.camera_filters for select to authenticated
using (
    exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.user_id = (select auth.uid())
          and not m.locked
          and not coalesce(a.locked, false)
    )
);

drop policy if exists catalogue_packages_read on public.packages;
create policy catalogue_packages_read on public.packages for select to authenticated
using (
    exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.user_id = (select auth.uid())
          and not m.locked
          and not coalesce(a.locked, false)
    )
);

drop policy if exists catalogue_prices_read on public.package_prices;
create policy catalogue_prices_read on public.package_prices for select to authenticated
using (
    exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.user_id = (select auth.uid())
          and not m.locked
          and not coalesce(a.locked, false)
    )
);

drop policy if exists branch_orders_read on public.service_orders;
create policy branch_orders_read on public.service_orders for select to authenticated
using (
    exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.user_id = (select auth.uid())
          and m.branch_id = service_orders.branch_id
          and m.role in ('owner', 'manager', 'staff')
          and not m.locked
          and not coalesce(a.locked, false)
    )
);

drop policy if exists branch_attempts_read on public.payment_attempts;
create policy branch_attempts_read on public.payment_attempts for select to authenticated
using (
    exists (
        select 1 from public.service_orders o
        join public.branch_memberships m on m.branch_id = o.branch_id
        left join public.employee_accounts a on a.user_id = m.user_id
        where o.id = payment_attempts.order_id
          and m.user_id = (select auth.uid())
          and m.role in ('owner', 'manager', 'staff')
          and not m.locked
          and not coalesce(a.locked, false)
    )
);

drop policy if exists branch_sessions_read on public.photo_sessions;
create policy branch_sessions_read on public.photo_sessions for select to authenticated
using (
    exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.user_id = (select auth.uid())
          and m.branch_id = photo_sessions.branch_id
          and m.role in ('owner', 'manager', 'staff')
          and not m.locked
          and not coalesce(a.locked, false)
    )
);

drop policy if exists branch_anomalies_read on public.payment_anomalies;
create policy branch_anomalies_read on public.payment_anomalies for select to authenticated
using (
    exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.user_id = (select auth.uid())
          and m.branch_id = payment_anomalies.branch_id
          and m.role in ('owner', 'manager', 'staff')
          and not m.locked
          and not coalesce(a.locked, false)
    )
);

-- 10. Authenticated Admin / Manager / Staff RPCs (strictly RBAC-checked).
create or replace function public.branch_kiosks(site uuid)
returns table (
    booth_id uuid,
    booth_code text,
    display_name text,
    operational_status text,
    has_active_token boolean,
    token_label text,
    token_issued_at timestamptz,
    last_seen_at timestamptz,
    active_session_code text,
    active_session_status text
)
language sql stable security definer set search_path = '' as $$
    select
        b.id,
        b.code,
        coalesce(b.display_name, 'Máy chụp ' || b.code),
        b.operational_status,
        (t.id is not null),
        coalesce(t.label, ''),
        t.issued_at,
        t.last_seen_at,
        s.code,
        s.status
    from public.booths b
    left join public.kiosk_tokens t on t.booth_id = b.id and t.revoked_at is null
    left join lateral (
        select ps.code, ps.status
        from public.photo_sessions ps
        where ps.booth_id = b.id and ps.status in ('granted', 'capturing')
        order by ps.issued_at desc
        limit 1
    ) s on true
    where b.branch_id = site
      and exists (
          select 1 from public.branch_memberships m
          left join public.employee_accounts a on a.user_id = m.user_id
          where m.user_id = auth.uid()
            and m.branch_id = site
            and m.role in ('owner', 'manager', 'staff')
            and not m.locked
            and not coalesce(a.locked, false)
      )
    order by b.code, b.id;
$$;
revoke all on function public.branch_kiosks(uuid) from public, anon, authenticated;
grant execute on function public.branch_kiosks(uuid) to authenticated;

create or replace function public.set_booth_operational_status(site uuid, target_booth uuid, next_status text)
returns void
language plpgsql security definer set search_path = '' as $$
begin
    if not exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.branch_id = site
          and m.user_id = auth.uid()
          and m.role in ('owner', 'manager')
          and not m.locked
          and not coalesce(a.locked, false)
    ) then
        raise exception 'Access denied' using errcode = '42501';
    end if;
    if next_status not in ('ready', 'maintenance', 'disabled') or next_status is null then
        raise exception 'Invalid booth status';
    end if;
    update public.booths
    set operational_status = next_status
    where id = target_booth and branch_id = site;
    if not found then
        raise exception 'Booth not found';
    end if;
end $$;
revoke all on function public.set_booth_operational_status(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.set_booth_operational_status(uuid, uuid, text) to authenticated;

create or replace function public.issue_kiosk_token(
    site uuid,
    target_booth uuid,
    new_token_hash text,
    token_label text default ''
)
returns void
language plpgsql security definer set search_path = '' as $$
begin
    if not exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.branch_id = site
          and m.user_id = auth.uid()
          and m.role in ('owner', 'manager')
          and not m.locked
          and not coalesce(a.locked, false)
    ) then
        raise exception 'Access denied' using errcode = '42501';
    end if;
    if new_token_hash is null or new_token_hash !~ '^[0-9a-f]{64}$' then
        raise exception 'Invalid token hash';
    end if;
    if not exists (select 1 from public.booths where id = target_booth and branch_id = site) then
        raise exception 'Booth not found';
    end if;
    update public.kiosk_tokens
    set revoked_at = now()
    where booth_id = target_booth and revoked_at is null;

    insert into public.kiosk_tokens (booth_id, token_hash, label, issued_by)
    values (target_booth, new_token_hash, left(trim(coalesce(token_label, '')), 80), auth.uid());
end $$;
revoke all on function public.issue_kiosk_token(uuid, uuid, text, text) from public, anon, authenticated;
grant execute on function public.issue_kiosk_token(uuid, uuid, text, text) to authenticated;

create or replace function public.revoke_kiosk_token(site uuid, target_booth uuid)
returns void
language plpgsql security definer set search_path = '' as $$
begin
    if not exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.branch_id = site
          and m.user_id = auth.uid()
          and m.role in ('owner', 'manager')
          and not m.locked
          and not coalesce(a.locked, false)
    ) then
        raise exception 'Access denied' using errcode = '42501';
    end if;
    if not exists (select 1 from public.booths where id = target_booth and branch_id = site) then
        raise exception 'Booth not found';
    end if;
    update public.kiosk_tokens
    set revoked_at = now()
    where booth_id = target_booth and revoked_at is null;
end $$;
revoke all on function public.revoke_kiosk_token(uuid, uuid) from public, anon, authenticated;
grant execute on function public.revoke_kiosk_token(uuid, uuid) to authenticated;

create or replace function public.release_booth_session(site uuid, target_booth uuid)
returns void
language plpgsql security definer set search_path = '' as $$
begin
    if not exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.branch_id = site
          and m.user_id = auth.uid()
          and m.role in ('owner', 'manager')
          and not m.locked
          and not coalesce(a.locked, false)
    ) then
        raise exception 'Access denied' using errcode = '42501';
    end if;
    if not exists (select 1 from public.booths where id = target_booth and branch_id = site) then
        raise exception 'Booth not found';
    end if;
    update public.photo_sessions
    set status = 'cancelled'
    where booth_id = target_booth
      and branch_id = site
      and status in ('granted', 'capturing');
end $$;
revoke all on function public.release_booth_session(uuid, uuid) from public, anon, authenticated;
grant execute on function public.release_booth_session(uuid, uuid) to authenticated;

create or replace function public.upsert_package_price(
    site uuid,
    p_package_code text,
    p_base_price_vnd integer,
    p_extra_copy_price_vnd integer,
    p_is_active boolean default true
)
returns void
language plpgsql security definer set search_path = '' as $$
declare
    v_pkg public.packages%rowtype;
    v_now timestamptz := clock_timestamp();
begin
    if not exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.branch_id = site
          and m.user_id = auth.uid()
          and m.role = 'owner'
          and not m.locked
          and not coalesce(a.locked, false)
    ) then
        raise exception 'Access denied' using errcode = '42501';
    end if;
    if p_base_price_vnd is null or p_base_price_vnd < 0 or p_extra_copy_price_vnd is null or p_extra_copy_price_vnd < 0 then
        raise exception 'Invalid price';
    end if;
    select * into v_pkg from public.packages where code = trim(coalesce(p_package_code, ''));
    if not found then
        raise exception 'Package not found';
    end if;

    update public.package_prices
    set is_active = false,
        effective_to = v_now
    where package_id = v_pkg.id
      and is_active
      and effective_to is null;

    insert into public.package_prices (package_id, base_price_vnd, extra_copy_price_vnd, effective_from, is_active)
    values (v_pkg.id, p_base_price_vnd, p_extra_copy_price_vnd, v_now, true);

    update public.packages
    set price_vnd = p_base_price_vnd,
        extra_copy_price_vnd = p_extra_copy_price_vnd,
        is_active = coalesce(p_is_active, true)
    where id = v_pkg.id;
end $$;
revoke all on function public.upsert_package_price(uuid, text, integer, integer, boolean) from public, anon, authenticated;
grant execute on function public.upsert_package_price(uuid, text, integer, integer, boolean) to authenticated;

-- 11. Server-only Kiosk & VNPay RPCs (executed strictly via SUPABASE_SECRET_KEY / service_role).
create or replace function public.kiosk_resolve_context(p_token_hash text)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_token public.kiosk_tokens%rowtype;
    v_booth public.booths%rowtype;
    v_branch public.branches%rowtype;
    v_session public.photo_sessions%rowtype;
begin
    if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then
        return jsonb_build_object('ok', false, 'error', 'invalid_kiosk_token');
    end if;

    select * into v_token
    from public.kiosk_tokens
    where token_hash = p_token_hash and revoked_at is null;

    if not found then
        return jsonb_build_object('ok', false, 'error', 'kiosk_unpaired');
    end if;

    select * into v_booth from public.booths where id = v_token.booth_id;
    select * into v_branch from public.branches where id = v_booth.branch_id;

    update public.kiosk_tokens set last_seen_at = now() where id = v_token.id;

    select * into v_session
    from public.photo_sessions
    where booth_id = v_booth.id and status in ('granted', 'capturing')
    order by issued_at desc
    limit 1;

    return jsonb_build_object(
        'ok', true,
        'booth_id', v_booth.id,
        'booth_code', v_booth.code,
        'booth_name', coalesce(v_booth.display_name, 'Máy chụp ' || v_booth.code),
        'operational_status', v_booth.operational_status,
        'branch_id', v_branch.id,
        'branch_code', v_branch.code,
        'branch_name', v_branch.name,
        'has_active_session', (v_session.id is not null),
        'active_session_code', v_session.code
    );
end $$;

create or replace function public.kiosk_get_catalog(p_token_hash text)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_filters jsonb;
    v_packages jsonb;
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select coalesce(jsonb_agg(
        jsonb_build_object(
            'id', f.code,
            'code', f.badge_code,
            'name', f.name,
            'description', f.description,
            'filter', f.css_filter
        ) order by f.display_order, f.code
    ), '[]'::jsonb)
    into v_filters
    from public.camera_filters f
    where f.is_active;

    select coalesce(jsonb_agg(
        jsonb_build_object(
            'id', coalesce(p.frame_code, p.code),
            'package_code', p.code,
            'frame_code', coalesce(p.frame_code, p.code),
            'name', p.name,
            'description', p.description,
            'price', pp.base_price_vnd,
            'included_copies', p.included_copies,
            'max_copies', p.max_copies,
            'extra_copy_price', pp.extra_copy_price_vnd,
            'capture_count', p.capture_count,
            'deliver_shots', p.deliver_shots
        ) order by p.display_order, p.code
    ), '[]'::jsonb)
    into v_packages
    from public.packages p
    join public.package_prices pp on pp.package_id = p.id
    where p.is_active
      and pp.is_active
      and pp.effective_from <= now()
      and (pp.effective_to is null or pp.effective_to > now());

    return jsonb_build_object(
        'ok', true,
        'booth', v_ctx,
        'filters', v_filters,
        'packages', v_packages
    );
end $$;

create or replace function public.kiosk_create_order(
    p_token_hash text,
    p_filter_code text,
    p_package_code text,
    p_print_copies smallint,
    p_order_code text,
    p_merchant_ref text,
    p_expire_minutes integer default 15
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_booth public.booths%rowtype;
    v_filter public.camera_filters%rowtype;
    v_pkg public.packages%rowtype;
    v_price public.package_prices%rowtype;
    v_amount integer;
    v_now timestamptz := clock_timestamp();
    v_expires timestamptz;
    v_order_id uuid;
    v_expire_mins integer := greatest(1, least(coalesce(p_expire_minutes, 15), 60));
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select * into v_booth
    from public.booths
    where id = (v_ctx ->> 'booth_id')::uuid
    for update;

    if v_booth.operational_status <> 'ready' then
        return jsonb_build_object('ok', false, 'error', 'booth_unavailable', 'operational_status', v_booth.operational_status);
    end if;

    if exists (
        select 1 from public.photo_sessions
        where booth_id = v_booth.id and status in ('granted', 'capturing')
    ) then
        return jsonb_build_object('ok', false, 'error', 'booth_busy');
    end if;

    select * into v_filter
    from public.camera_filters
    where code = trim(coalesce(p_filter_code, '')) and is_active;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'invalid_filter');
    end if;

    select * into v_pkg
    from public.packages
    where (code = trim(coalesce(p_package_code, '')) or frame_code = trim(coalesce(p_package_code, '')))
      and is_active;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'invalid_package');
    end if;

    select * into v_price
    from public.package_prices
    where package_id = v_pkg.id
      and is_active
      and effective_from <= v_now
      and (effective_to is null or effective_to > v_now)
    order by effective_from desc
    limit 1;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'price_not_configured');
    end if;

    if p_print_copies is null or p_print_copies < v_pkg.included_copies or p_print_copies > v_pkg.max_copies then
        return jsonb_build_object(
            'ok', false,
            'error', 'invalid_print_copies',
            'min', v_pkg.included_copies,
            'max', v_pkg.max_copies
        );
    end if;

    if p_order_code is null or trim(p_order_code) = '' or p_merchant_ref is null or trim(p_merchant_ref) = '' then
        return jsonb_build_object('ok', false, 'error', 'invalid_reference');
    end if;

    v_amount := v_price.base_price_vnd + greatest(p_print_copies - v_pkg.included_copies, 0) * v_price.extra_copy_price_vnd;
    v_expires := v_now + make_interval(mins => v_expire_mins);

    insert into public.service_orders (
        code, branch_id, booth_id, package_id, amount_vnd, print_copies, created_at,
        status, camera_filter_id, price_id,
        package_code_snapshot, package_name_snapshot, frame_code_snapshot,
        filter_code_snapshot, filter_name_snapshot,
        base_price_vnd, included_copies_snapshot, extra_copy_price_vnd,
        capture_count_snapshot, deliver_shots_snapshot, expires_at
    ) values (
        trim(p_order_code), v_booth.branch_id, v_booth.id, v_pkg.id, v_amount, p_print_copies, v_now,
        'pending_payment', v_filter.id, v_price.id,
        v_pkg.code, v_pkg.name, coalesce(v_pkg.frame_code, v_pkg.code),
        v_filter.code, v_filter.name,
        v_price.base_price_vnd, v_pkg.included_copies, v_price.extra_copy_price_vnd,
        v_pkg.capture_count, v_pkg.deliver_shots, v_expires
    )
    returning id into v_order_id;

    insert into public.payment_attempts (
        order_id, merchant_reference, amount_vnd, status, provider, created_at, expires_at, updated_at
    ) values (
        v_order_id, trim(p_merchant_ref), v_amount, 'pending', 'vnpay', v_now, v_expires, v_now
    );

    return jsonb_build_object(
        'ok', true,
        'order_id', v_order_id,
        'order_code', trim(p_order_code),
        'merchant_reference', trim(p_merchant_ref),
        'amount_vnd', v_amount,
        'print_copies', p_print_copies,
        'expires_at', v_expires,
        'package_code', v_pkg.code,
        'package_name', v_pkg.name,
        'frame_code', coalesce(v_pkg.frame_code, v_pkg.code),
        'filter_code', v_filter.code,
        'filter_name', v_filter.name,
        'booth_code', v_booth.code,
        'booth_name', coalesce(v_booth.display_name, 'Máy chụp ' || v_booth.code),
        'branch_name', v_ctx ->> 'branch_name'
    );
end $$;

create or replace function public.kiosk_retry_payment(
    p_token_hash text,
    p_order_code text,
    p_merchant_ref text,
    p_expire_minutes integer default 15
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_booth public.booths%rowtype;
    v_order public.service_orders%rowtype;
    v_pending public.payment_attempts%rowtype;
    v_session public.photo_sessions%rowtype;
    v_collection_id uuid;
    v_required integer;
    v_now timestamptz := clock_timestamp();
    v_expires timestamptz;
    v_expire_mins integer := greatest(1, least(coalesce(p_expire_minutes, 15), 60));
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select * into v_booth
    from public.booths
    where id = (v_ctx ->> 'booth_id')::uuid
    for update;

    select * into v_order
    from public.service_orders
    where code = trim(coalesce(p_order_code, ''))
      and booth_id = v_booth.id
    for update;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'order_not_found');
    end if;

    update public.payment_attempts
    set status = 'expired',
        updated_at = v_now
    where order_id = v_order.id
      and status = 'pending'
      and expires_at is not null
      and expires_at <= v_now;

    if v_order.status = 'paid' then
        select * into v_session from public.photo_sessions where order_id = v_order.id;
        select id into v_collection_id from public.photo_collections where session_id = v_session.id;
        select count(*) into v_required from public.media_files where collection_id = v_collection_id;
        return jsonb_build_object(
            'ok', true,
            'already_paid', true,
            'order_code', v_order.code,
            'amount_vnd', v_order.amount_vnd,
            'session_code', v_session.code,
            'session_status', v_session.status,
            'collection_id', v_collection_id,
            'required_files', v_required
        );
    end if;

    if v_order.status = 'cancelled' then
        return jsonb_build_object('ok', false, 'error', 'order_cancelled');
    end if;

    if v_booth.operational_status <> 'ready' then
        return jsonb_build_object('ok', false, 'error', 'booth_unavailable');
    end if;

    if exists (
        select 1 from public.photo_sessions
        where booth_id = v_booth.id
          and order_id <> v_order.id
          and status in ('granted', 'capturing')
    ) then
        return jsonb_build_object('ok', false, 'error', 'booth_busy');
    end if;

    select * into v_pending
    from public.payment_attempts
    where order_id = v_order.id and status = 'pending'
    order by created_at desc
    limit 1;

    if found then
        return jsonb_build_object(
            'ok', false,
            'error', 'active_attempt_pending',
            'order_code', v_order.code,
            'merchant_reference', v_pending.merchant_reference,
            'amount_vnd', v_pending.amount_vnd,
            'expires_at', v_pending.expires_at
        );
    end if;

    if p_merchant_ref is null or trim(p_merchant_ref) = '' then
        return jsonb_build_object('ok', false, 'error', 'invalid_reference');
    end if;

    v_expires := v_now + make_interval(mins => v_expire_mins);

    update public.service_orders
    set status = 'pending_payment',
        expires_at = v_expires
    where id = v_order.id;

    insert into public.payment_attempts (
        order_id, merchant_reference, amount_vnd, status, provider, created_at, expires_at, updated_at
    ) values (
        v_order.id, trim(p_merchant_ref), v_order.amount_vnd, 'pending', 'vnpay', v_now, v_expires, v_now
    );

    return jsonb_build_object(
        'ok', true,
        'already_paid', false,
        'order_code', v_order.code,
        'merchant_reference', trim(p_merchant_ref),
        'amount_vnd', v_order.amount_vnd,
        'expires_at', v_expires,
        'package_name', coalesce(v_order.package_name_snapshot, '')
    );
end $$;

create or replace function public.kiosk_get_order_status(p_token_hash text, p_order_code text)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_order public.service_orders%rowtype;
    v_attempt public.payment_attempts%rowtype;
    v_session public.photo_sessions%rowtype;
    v_collection_id uuid;
    v_required integer;
    v_now timestamptz := clock_timestamp();
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select * into v_order
    from public.service_orders
    where code = trim(coalesce(p_order_code, ''))
      and booth_id = (v_ctx ->> 'booth_id')::uuid;

    if not found then
        return jsonb_build_object('ok', false, 'error', 'order_not_found');
    end if;

    update public.payment_attempts
    set status = 'expired',
        updated_at = v_now
    where order_id = v_order.id
      and status = 'pending'
      and expires_at is not null
      and expires_at <= v_now;

    if v_order.status = 'pending_payment'
       and not exists (select 1 from public.payment_attempts where order_id = v_order.id and status = 'pending')
       and v_order.expires_at is not null
       and v_order.expires_at <= v_now then
        update public.service_orders
        set status = 'expired'
        where id = v_order.id and status = 'pending_payment';
        v_order.status := 'expired';
    end if;

    select * into v_attempt
    from public.payment_attempts
    where order_id = v_order.id
    order by created_at desc
    limit 1;

    select * into v_session
    from public.photo_sessions
    where order_id = v_order.id;

    if found then
        select id into v_collection_id from public.photo_collections where session_id = v_session.id;
        select count(*) into v_required from public.media_files where collection_id = v_collection_id;
    end if;

    return jsonb_build_object(
        'ok', true,
        'order_code', v_order.code,
        'order_status', v_order.status,
        'amount_vnd', v_order.amount_vnd,
        'print_copies', v_order.print_copies,
        'reconciliation_required', v_order.reconciliation_required,
        'attempt', case when v_attempt.id is null then null else jsonb_build_object(
            'merchant_reference', v_attempt.merchant_reference,
            'status', v_attempt.status,
            'expires_at', v_attempt.expires_at,
            'provider_response_code', v_attempt.provider_response_code
        ) end,
        'session', case when v_session.id is null then null else jsonb_build_object(
            'code', v_session.code,
            'status', v_session.status,
            'collection_id', v_collection_id,
            'required_files', v_required
        ) end
    );
end $$;

create or replace function public.kiosk_update_session_state(
    p_token_hash text,
    p_session_code text,
    p_action text
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_session public.photo_sessions%rowtype;
    v_order_status text;
    v_now timestamptz := clock_timestamp();
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select ps.* into v_session
    from public.photo_sessions ps
    where ps.code = trim(coalesce(p_session_code, ''))
      and ps.booth_id = (v_ctx ->> 'booth_id')::uuid
    for update of ps;

    if not found then
        return jsonb_build_object('ok', false, 'error', 'session_not_found');
    end if;

    select o.status into v_order_status
    from public.service_orders o
    where o.id = v_session.order_id;

    if v_order_status <> 'paid' then
        return jsonb_build_object('ok', false, 'error', 'order_not_paid');
    end if;

    if p_action = 'start' then
        if v_session.status not in ('granted', 'capturing') then
            return jsonb_build_object('ok', false, 'error', 'invalid_session_state', 'status', v_session.status);
        end if;
        update public.photo_sessions
        set status = 'capturing',
            capture_started_at = coalesce(capture_started_at, v_now)
        where id = v_session.id;
        return jsonb_build_object('ok', true, 'session_code', v_session.code, 'status', 'capturing');
    elsif p_action = 'complete' then
        if v_session.status not in ('granted', 'capturing', 'completed') then
            return jsonb_build_object('ok', false, 'error', 'invalid_session_state', 'status', v_session.status);
        end if;
        update public.photo_sessions
        set status = 'completed',
            capture_started_at = coalesce(capture_started_at, v_now),
            completed_at = coalesce(completed_at, v_now)
        where id = v_session.id;
        return jsonb_build_object('ok', true, 'session_code', v_session.code, 'status', 'completed');
    end if;

    return jsonb_build_object('ok', false, 'error', 'invalid_action');
end $$;

create or replace function public.process_vnpay_ipn(
    p_merchant_ref text,
    p_provider_ref text,
    p_amount_vnd integer,
    p_tmn_code text,
    p_response_code text,
    p_txn_status text,
    p_bank_code text,
    p_pay_date text
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_attempt public.payment_attempts%rowtype;
    v_order public.service_orders%rowtype;
    v_booth_status text;
    v_existing_session public.photo_sessions%rowtype;
    v_provider_ref text;
    v_is_paid boolean;
    v_now timestamptz := clock_timestamp();
    v_session_code text;
begin
    v_provider_ref := nullif(nullif(trim(coalesce(p_provider_ref, '')), ''), '0');
    v_is_paid := (coalesce(p_response_code, '') = '00' and coalesce(p_txn_status, '') = '00');

    select * into v_attempt
    from public.payment_attempts
    where merchant_reference = trim(coalesce(p_merchant_ref, ''))
    for update;

    if not found then
        insert into public.payment_anomalies (
            merchant_reference, provider_reference, anomaly_type, received_amount_vnd,
            provider_response_code, detail, recorded_at
        ) values (
            left(trim(coalesce(p_merchant_ref, '')), 120), v_provider_ref, 'unknown_reference', p_amount_vnd,
            p_response_code, 'IPN không khớp mã tham chiếu đơn hàng', v_now
        );
        return jsonb_build_object('rsp_code', '01', 'message', 'Order not found');
    end if;

    select * into v_order
    from public.service_orders
    where id = v_attempt.order_id
    for update;

    if p_amount_vnd is null or p_amount_vnd <> v_attempt.amount_vnd then
        insert into public.payment_anomalies (
            branch_id, order_id, attempt_id, merchant_reference, provider_reference,
            anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
        ) values (
            v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
            'amount_mismatch', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
            'Số tiền VNPay gửi về không khớp với đơn hàng', v_now
        );
        return jsonb_build_object('rsp_code', '04', 'message', 'Invalid amount');
    end if;

    -- Lazily expire pending attempt whose QR window has elapsed.
    if v_attempt.status = 'pending' and v_attempt.expires_at is not null and v_attempt.expires_at <= v_now then
        update public.payment_attempts
        set status = 'expired',
            updated_at = v_now
        where id = v_attempt.id;
        v_attempt.status := 'expired';

        if v_order.status = 'pending_payment' then
            update public.service_orders
            set status = 'expired'
            where id = v_order.id and status = 'pending_payment';
            v_order.status := 'expired';
        end if;
    end if;

    if v_attempt.status = 'paid' then
        if not v_is_paid then
            insert into public.payment_anomalies (
                branch_id, order_id, attempt_id, merchant_reference, provider_reference,
                anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
            ) values (
                v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
                'failed_after_paid', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
                'Nhận callback thất bại sau khi giao dịch đã thanh toán thành công', v_now
            );
        end if;
        return jsonb_build_object('rsp_code', '02', 'message', 'Order already confirmed');
    end if;

    if v_attempt.status = 'failed' then
        if v_is_paid then
            insert into public.payment_anomalies (
                branch_id, order_id, attempt_id, merchant_reference, provider_reference,
                anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
            ) values (
                v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
                'duplicate_paid_attempt', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
                'Nhận callback thành công trên lần thử đã đánh dấu thất bại', v_now
            );
            update public.service_orders
            set reconciliation_required = true,
                reconciliation_note = coalesce(reconciliation_note || '; ', '') || 'Callback thành công trên giao dịch đã thất bại'
            where id = v_order.id;
        end if;
        return jsonb_build_object('rsp_code', '02', 'message', 'Order already confirmed');
    end if;

    if v_attempt.status = 'expired' then
        if v_is_paid then
            insert into public.payment_anomalies (
                branch_id, order_id, attempt_id, merchant_reference, provider_reference,
                anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
            ) values (
                v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
                'late_paid_after_expiry', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
                'Thanh toán thành công đến sau khi mã QR đã hết hạn', v_now
            );
            update public.service_orders
            set reconciliation_required = true,
                reconciliation_note = coalesce(reconciliation_note || '; ', '') || 'Thanh toán thành công đến sau khi QR hết hạn'
            where id = v_order.id;
            return jsonb_build_object('rsp_code', '00', 'message', 'Confirm Success', 'late_paid_after_expiry', true);
        end if;
        return jsonb_build_object('rsp_code', '02', 'message', 'Order already confirmed');
    end if;

    -- Status is 'pending'.
    if v_is_paid then
        update public.payment_attempts
        set status = 'paid',
            paid_at = v_now,
            provider_reference = coalesce(v_provider_ref, provider_reference),
            provider_tmn_code = p_tmn_code,
            provider_response_code = p_response_code,
            provider_transaction_status = p_txn_status,
            provider_bank_code = p_bank_code,
            provider_pay_date = p_pay_date,
            processed_at = v_now,
            updated_at = v_now
        where id = v_attempt.id;

        select * into v_existing_session
        from public.photo_sessions
        where order_id = v_order.id;

        if v_order.status = 'paid' or found then
            insert into public.payment_anomalies (
                branch_id, order_id, attempt_id, merchant_reference, provider_reference,
                anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
            ) values (
                v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
                'duplicate_paid_attempt', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
                'Phát hiện nhiều lần thử thanh toán thành công trên cùng một đơn hàng', v_now
            );
            update public.service_orders
            set reconciliation_required = true,
                reconciliation_note = coalesce(reconciliation_note || '; ', '') || 'Nhiều lần thử thanh toán thành công trên cùng một đơn'
            where id = v_order.id;

            return jsonb_build_object(
                'rsp_code', '00',
                'message', 'Confirm Success',
                'duplicate_paid', true,
                'session_code', v_existing_session.code
            );
        end if;

        update public.service_orders
        set status = 'paid',
            paid_at = v_now
        where id = v_order.id;

        v_session_code := 'SS-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));

        insert into public.photo_sessions (code, order_id, booth_id, branch_id, issued_at, status)
        values (v_session_code, v_order.id, v_order.booth_id, v_order.branch_id, v_now, 'granted');

        select operational_status into v_booth_status from public.booths where id = v_order.booth_id;
        if v_booth_status <> 'ready' then
            insert into public.payment_anomalies (
                branch_id, order_id, attempt_id, merchant_reference, provider_reference,
                anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
            ) values (
                v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
                'booth_unavailable_on_paid', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
                'Thanh toán thành công nhưng máy chụp đang ở trạng thái ' || v_booth_status, v_now
            );
        end if;

        return jsonb_build_object(
            'rsp_code', '00',
            'message', 'Confirm Success',
            'session_code', v_session_code
        );
    end if;

    -- Payment failed or cancelled on VNPay.
    update public.payment_attempts
    set status = 'failed',
        provider_reference = coalesce(v_provider_ref, provider_reference),
        provider_tmn_code = p_tmn_code,
        provider_response_code = p_response_code,
        provider_transaction_status = p_txn_status,
        provider_bank_code = p_bank_code,
        provider_pay_date = p_pay_date,
        failure_reason = coalesce(nullif(p_response_code, ''), 'failed'),
        processed_at = v_now,
        updated_at = v_now
    where id = v_attempt.id;

    return jsonb_build_object('rsp_code', '00', 'message', 'Confirm Success');
end $$;

create or replace function public.record_payment_anomaly(
    p_merchant_ref text,
    p_provider_ref text,
    p_anomaly_type text,
    p_expected_amount_vnd integer,
    p_received_amount_vnd integer,
    p_provider_response_code text,
    p_detail text
)
returns void
language plpgsql security definer set search_path = '' as $$
declare
    v_attempt public.payment_attempts%rowtype;
    v_order public.service_orders%rowtype;
begin
    if p_anomaly_type not in ('invalid_signature', 'tmn_mismatch', 'unknown_reference', 'amount_mismatch') then
        raise exception 'Invalid anomaly type';
    end if;
    select * into v_attempt from public.payment_attempts where merchant_reference = trim(coalesce(p_merchant_ref, ''));
    if found then
        select * into v_order from public.service_orders where id = v_attempt.order_id;
    end if;
    insert into public.payment_anomalies (
        branch_id, order_id, attempt_id, merchant_reference, provider_reference,
        anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail
    ) values (
        v_order.branch_id, v_order.id, v_attempt.id,
        left(trim(coalesce(p_merchant_ref, '')), 120),
        nullif(nullif(trim(coalesce(p_provider_ref, '')), ''), '0'),
        p_anomaly_type, p_expected_amount_vnd, p_received_amount_vnd, p_provider_response_code,
        left(coalesce(p_detail, ''), 400)
    );
end $$;

create or replace function public.get_payment_return_view(p_merchant_ref text)
returns jsonb
language sql stable security definer set search_path = '' as $$
    select coalesce(
        (
            select jsonb_build_object(
                'found', true,
                'order_code', o.code,
                'order_status', o.status,
                'attempt_status', pa.status,
                'amount_vnd', pa.amount_vnd,
                'booth_name', coalesce(b.display_name, 'Máy chụp ' || b.code),
                'branch_name', br.name,
                'session_issued', exists (select 1 from public.photo_sessions ps where ps.order_id = o.id)
            )
            from public.payment_attempts pa
            join public.service_orders o on o.id = pa.order_id
            join public.booths b on b.id = o.booth_id
            join public.branches br on br.id = o.branch_id
            where pa.merchant_reference = trim(coalesce(p_merchant_ref, ''))
            limit 1
        ),
        jsonb_build_object('found', false)
    );
$$;

-- Restrict service-role RPCs strictly to service_role (never public, anon, or authenticated).
do $$
declare
    sig text;
begin
    foreach sig in array array[
        'public.kiosk_resolve_context(text)',
        'public.kiosk_get_catalog(text)',
        'public.kiosk_create_order(text,text,text,smallint,text,text,integer)',
        'public.kiosk_retry_payment(text,text,text,integer)',
        'public.kiosk_get_order_status(text,text)',
        'public.kiosk_update_session_state(text,text,text)',
        'public.process_vnpay_ipn(text,text,integer,text,text,text,text,text)',
        'public.record_payment_anomaly(text,text,text,integer,integer,text,text)',
        'public.get_payment_return_view(text)'
    ] loop
        execute format('revoke all on function %s from public, anon, authenticated', sig);
        if exists (select 1 from pg_roles where rolname = 'service_role') then
            execute format('grant execute on function %s to service_role', sig);
        end if;
    end loop;
end $$;


-- ===== migrations/002_phase4_photo_storage.sql =====
-- Phase 4 incremental migration: photo capture lifecycle, IndexedDB sync recovery,
-- private Supabase Storage verification, Gallery tokens, customer support lookup, QR reissue & cleanup.
-- Non-destructive: safe to run on an already-initialized Supabase database after 001_phase3_services_payments.sql.
-- 1. Extend photo_sessions.status with 'syncing' and protect booth while syncing.
alter table public.photo_sessions
    drop constraint if exists photo_sessions_status_check;

alter table public.photo_sessions
    add constraint photo_sessions_status_check
    check (status in ('granted', 'capturing', 'syncing', 'completed', 'cancelled'));

drop index if exists public.photo_sessions_active_booth_idx;
create index photo_sessions_active_booth_idx
    on public.photo_sessions (booth_id)
    where status in ('granted', 'capturing', 'syncing');

-- 2. Ensure allocate_collection() uses the order's frozen snapshot first.
create or replace function public.allocate_collection() returns trigger language plpgsql set search_path = '' as $$
declare
    collection uuid;
    shots smallint;
begin
    select case
        when coalesce(o.deliver_shots_snapshot, p.deliver_shots)
            then coalesce(o.capture_count_snapshot, p.capture_count)
        else 0
    end into strict shots
    from public.service_orders o
    join public.packages p on p.id = o.package_id
    where o.id = new.order_id;

    insert into public.photo_collections (session_id, branch_id)
    values (new.id, new.branch_id)
    returning id into collection;

    insert into public.media_files (collection_id, position)
    select collection, n from generate_series(0, shots::integer) n;

    return new;
end;
$$;

-- 3. Extend photo_collections, print_jobs, and audit_logs with minimal Phase 4 fields.
alter table public.photo_collections
    add column if not exists frame_color text not null default '#ffffff',
    add column if not exists caption text not null default '',
    add column if not exists expired_cleaned_at timestamptz;

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.photo_collections'::regclass
          and conname = 'photo_collections_decoration_check'
    ) then
        alter table public.photo_collections
            add constraint photo_collections_decoration_check
            check (frame_color ~ '^#[0-9a-fA-F]{6}$' and char_length(caption) <= 48);
    end if;
end $$;

create index if not exists photo_collections_expires_cleanup_idx
    on public.photo_collections (expires_at)
    where expires_at is not null and expired_cleaned_at is null;

alter table public.print_jobs
    add column if not exists requested_copies smallint not null default 2,
    add column if not exists note text not null default '';

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.print_jobs'::regclass
          and conname = 'print_jobs_copies_check'
    ) then
        alter table public.print_jobs
            add constraint print_jobs_copies_check
            check (requested_copies >= 0);
    end if;
end $$;

alter table public.audit_logs
    add column if not exists verification_note text not null default '';

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.audit_logs'::regclass
          and conname = 'audit_logs_note_check'
    ) then
        alter table public.audit_logs
            add constraint audit_logs_note_check
            check (char_length(verification_note) <= 200);
    end if;
end $$;

create index if not exists download_links_collection_idx
    on public.download_links (collection_id, issued_at desc);

-- 4. Update Phase 3 session-blocking RPCs so 'syncing' also keeps the booth protected.
create or replace function public.kiosk_resolve_context(p_token_hash text)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_token public.kiosk_tokens%rowtype;
    v_booth public.booths%rowtype;
    v_branch public.branches%rowtype;
    v_session public.photo_sessions%rowtype;
begin
    if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then
        return jsonb_build_object('ok', false, 'error', 'invalid_kiosk_token');
    end if;

    select * into v_token
    from public.kiosk_tokens
    where token_hash = p_token_hash and revoked_at is null;

    if not found then
        return jsonb_build_object('ok', false, 'error', 'kiosk_unpaired');
    end if;

    select * into v_booth from public.booths where id = v_token.booth_id;
    select * into v_branch from public.branches where id = v_booth.branch_id;

    update public.kiosk_tokens set last_seen_at = now() where id = v_token.id;

    select * into v_session
    from public.photo_sessions
    where booth_id = v_booth.id and status in ('granted', 'capturing', 'syncing')
    order by issued_at desc
    limit 1;

    return jsonb_build_object(
        'ok', true,
        'booth_id', v_booth.id,
        'booth_code', v_booth.code,
        'booth_name', coalesce(v_booth.display_name, 'Máy chụp ' || v_booth.code),
        'operational_status', v_booth.operational_status,
        'branch_id', v_branch.id,
        'branch_code', v_branch.code,
        'branch_name', v_branch.name,
        'has_active_session', (v_session.id is not null),
        'active_session_code', v_session.code,
        'active_session_status', v_session.status
    );
end $$;

create or replace function public.kiosk_create_order(
    p_token_hash text,
    p_filter_code text,
    p_package_code text,
    p_print_copies smallint,
    p_order_code text,
    p_merchant_ref text,
    p_expire_minutes integer default 15
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_booth public.booths%rowtype;
    v_filter public.camera_filters%rowtype;
    v_pkg public.packages%rowtype;
    v_price public.package_prices%rowtype;
    v_amount integer;
    v_now timestamptz := clock_timestamp();
    v_expires timestamptz;
    v_order_id uuid;
    v_expire_mins integer := greatest(1, least(coalesce(p_expire_minutes, 15), 60));
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select * into v_booth
    from public.booths
    where id = (v_ctx ->> 'booth_id')::uuid
    for update;

    if v_booth.operational_status <> 'ready' then
        return jsonb_build_object('ok', false, 'error', 'booth_unavailable', 'operational_status', v_booth.operational_status);
    end if;

    if exists (
        select 1 from public.photo_sessions
        where booth_id = v_booth.id and status in ('granted', 'capturing', 'syncing')
    ) then
        return jsonb_build_object('ok', false, 'error', 'booth_busy');
    end if;

    select * into v_filter
    from public.camera_filters
    where code = trim(coalesce(p_filter_code, '')) and is_active;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'invalid_filter');
    end if;

    select * into v_pkg
    from public.packages
    where (code = trim(coalesce(p_package_code, '')) or frame_code = trim(coalesce(p_package_code, '')))
      and is_active;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'invalid_package');
    end if;

    select * into v_price
    from public.package_prices
    where package_id = v_pkg.id
      and is_active
      and effective_from <= v_now
      and (effective_to is null or effective_to > v_now)
    order by effective_from desc
    limit 1;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'price_not_configured');
    end if;

    if p_print_copies is null or p_print_copies < v_pkg.included_copies or p_print_copies > v_pkg.max_copies then
        return jsonb_build_object(
            'ok', false,
            'error', 'invalid_print_copies',
            'min', v_pkg.included_copies,
            'max', v_pkg.max_copies
        );
    end if;

    if p_order_code is null or trim(p_order_code) = '' or p_merchant_ref is null or trim(p_merchant_ref) = '' then
        return jsonb_build_object('ok', false, 'error', 'invalid_reference');
    end if;

    v_amount := v_price.base_price_vnd + greatest(p_print_copies - v_pkg.included_copies, 0) * v_price.extra_copy_price_vnd;
    v_expires := v_now + make_interval(mins => v_expire_mins);

    insert into public.service_orders (
        code, branch_id, booth_id, package_id, amount_vnd, print_copies, created_at,
        status, camera_filter_id, price_id,
        package_code_snapshot, package_name_snapshot, frame_code_snapshot,
        filter_code_snapshot, filter_name_snapshot,
        base_price_vnd, included_copies_snapshot, extra_copy_price_vnd,
        capture_count_snapshot, deliver_shots_snapshot, expires_at
    ) values (
        trim(p_order_code), v_booth.branch_id, v_booth.id, v_pkg.id, v_amount, p_print_copies, v_now,
        'pending_payment', v_filter.id, v_price.id,
        v_pkg.code, v_pkg.name, coalesce(v_pkg.frame_code, v_pkg.code),
        v_filter.code, v_filter.name,
        v_price.base_price_vnd, v_pkg.included_copies, v_price.extra_copy_price_vnd,
        v_pkg.capture_count, v_pkg.deliver_shots, v_expires
    )
    returning id into v_order_id;

    insert into public.payment_attempts (
        order_id, merchant_reference, amount_vnd, status, provider, created_at, expires_at, updated_at
    ) values (
        v_order_id, trim(p_merchant_ref), v_amount, 'pending', 'vnpay', v_now, v_expires, v_now
    );

    return jsonb_build_object(
        'ok', true,
        'order_id', v_order_id,
        'order_code', trim(p_order_code),
        'merchant_reference', trim(p_merchant_ref),
        'amount_vnd', v_amount,
        'print_copies', p_print_copies,
        'expires_at', v_expires,
        'package_code', v_pkg.code,
        'package_name', v_pkg.name,
        'frame_code', coalesce(v_pkg.frame_code, v_pkg.code),
        'filter_code', v_filter.code,
        'filter_name', v_filter.name,
        'booth_code', v_booth.code,
        'booth_name', coalesce(v_booth.display_name, 'Máy chụp ' || v_booth.code),
        'branch_name', v_ctx ->> 'branch_name'
    );
end $$;

create or replace function public.kiosk_retry_payment(
    p_token_hash text,
    p_order_code text,
    p_merchant_ref text,
    p_expire_minutes integer default 15
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_booth public.booths%rowtype;
    v_order public.service_orders%rowtype;
    v_pending public.payment_attempts%rowtype;
    v_session public.photo_sessions%rowtype;
    v_collection_id uuid;
    v_required integer;
    v_now timestamptz := clock_timestamp();
    v_expires timestamptz;
    v_expire_mins integer := greatest(1, least(coalesce(p_expire_minutes, 15), 60));
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select * into v_booth
    from public.booths
    where id = (v_ctx ->> 'booth_id')::uuid
    for update;

    select * into v_order
    from public.service_orders
    where code = trim(coalesce(p_order_code, ''))
      and booth_id = v_booth.id
    for update;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'order_not_found');
    end if;

    update public.payment_attempts
    set status = 'expired',
        updated_at = v_now
    where order_id = v_order.id
      and status = 'pending'
      and expires_at is not null
      and expires_at <= v_now;

    if v_order.status = 'paid' then
        select * into v_session from public.photo_sessions where order_id = v_order.id;
        select id into v_collection_id from public.photo_collections where session_id = v_session.id;
        select count(*) into v_required from public.media_files where collection_id = v_collection_id;
        return jsonb_build_object(
            'ok', true,
            'already_paid', true,
            'order_code', v_order.code,
            'amount_vnd', v_order.amount_vnd,
            'session_code', v_session.code,
            'session_status', v_session.status,
            'collection_id', v_collection_id,
            'required_files', v_required
        );
    end if;

    if v_order.status = 'cancelled' then
        return jsonb_build_object('ok', false, 'error', 'order_cancelled');
    end if;

    if v_booth.operational_status <> 'ready' then
        return jsonb_build_object('ok', false, 'error', 'booth_unavailable');
    end if;

    if exists (
        select 1 from public.photo_sessions
        where booth_id = v_booth.id
          and order_id <> v_order.id
          and status in ('granted', 'capturing', 'syncing')
    ) then
        return jsonb_build_object('ok', false, 'error', 'booth_busy');
    end if;

    select * into v_pending
    from public.payment_attempts
    where order_id = v_order.id and status = 'pending'
    order by created_at desc
    limit 1;

    if found then
        return jsonb_build_object(
            'ok', false,
            'error', 'active_attempt_pending',
            'order_code', v_order.code,
            'merchant_reference', v_pending.merchant_reference,
            'amount_vnd', v_pending.amount_vnd,
            'expires_at', v_pending.expires_at
        );
    end if;

    if p_merchant_ref is null or trim(p_merchant_ref) = '' then
        return jsonb_build_object('ok', false, 'error', 'invalid_reference');
    end if;

    v_expires := v_now + make_interval(mins => v_expire_mins);

    update public.service_orders
    set status = 'pending_payment',
        expires_at = v_expires
    where id = v_order.id;

    insert into public.payment_attempts (
        order_id, merchant_reference, amount_vnd, status, provider, created_at, expires_at, updated_at
    ) values (
        v_order.id, trim(p_merchant_ref), v_order.amount_vnd, 'pending', 'vnpay', v_now, v_expires, v_now
    );

    return jsonb_build_object(
        'ok', true,
        'already_paid', false,
        'order_code', v_order.code,
        'merchant_reference', trim(p_merchant_ref),
        'amount_vnd', v_order.amount_vnd,
        'expires_at', v_expires,
        'package_name', coalesce(v_order.package_name_snapshot, '')
    );
end $$;

create or replace function public.branch_kiosks(site uuid)
returns table (
    booth_id uuid,
    booth_code text,
    display_name text,
    operational_status text,
    has_active_token boolean,
    token_label text,
    token_issued_at timestamptz,
    last_seen_at timestamptz,
    active_session_code text,
    active_session_status text
)
language sql stable security definer set search_path = '' as $$
    select
        b.id,
        b.code,
        coalesce(b.display_name, 'Máy chụp ' || b.code),
        b.operational_status,
        (t.id is not null),
        coalesce(t.label, ''),
        t.issued_at,
        t.last_seen_at,
        s.code,
        s.status
    from public.booths b
    left join public.kiosk_tokens t on t.booth_id = b.id and t.revoked_at is null
    left join lateral (
        select ps.code, ps.status
        from public.photo_sessions ps
        where ps.booth_id = b.id and ps.status in ('granted', 'capturing', 'syncing')
        order by ps.issued_at desc
        limit 1
    ) s on true
    where b.branch_id = site
      and exists (
          select 1 from public.branch_memberships m
          left join public.employee_accounts a on a.user_id = m.user_id
          where m.user_id = auth.uid()
            and m.branch_id = site
            and m.role in ('owner', 'manager', 'staff')
            and not m.locked
            and not coalesce(a.locked, false)
      )
    order by b.code, b.id;
$$;

create or replace function public.release_booth_session(site uuid, target_booth uuid)
returns void
language plpgsql security definer set search_path = '' as $$
begin
    if not exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.branch_id = site
          and m.user_id = auth.uid()
          and m.role in ('owner', 'manager')
          and not m.locked
          and not coalesce(a.locked, false)
    ) then
        raise exception 'Access denied' using errcode = '42501';
    end if;
    if not exists (select 1 from public.booths where id = target_booth and branch_id = site) then
        raise exception 'Booth not found';
    end if;

    -- Preserve recovery visibility if an unfinished syncing collection is released by staff.
    update public.photo_collections pc
    set recovery_issue = coalesce(pc.recovery_issue, 'awaiting_kiosk')
    from public.photo_sessions ps
    where pc.session_id = ps.id
      and ps.booth_id = target_booth
      and ps.branch_id = site
      and ps.status = 'syncing'
      and pc.first_completed_at is null;

    update public.photo_sessions
    set status = case when status = 'syncing' then 'completed' else 'cancelled' end,
        completed_at = case when status = 'syncing' then coalesce(completed_at, clock_timestamp()) else completed_at end
    where booth_id = target_booth
      and branch_id = site
      and status in ('granted', 'capturing', 'syncing');
end $$;

create or replace function public.kiosk_update_session_state(
    p_token_hash text,
    p_session_code text,
    p_action text
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_session public.photo_sessions%rowtype;
    v_order_status text;
    v_collection_id uuid;
    v_incomplete boolean;
    v_now timestamptz := clock_timestamp();
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select ps.* into v_session
    from public.photo_sessions ps
    where ps.code = trim(coalesce(p_session_code, ''))
      and ps.booth_id = (v_ctx ->> 'booth_id')::uuid
    for update of ps;

    if not found then
        return jsonb_build_object('ok', false, 'error', 'session_not_found');
    end if;

    select o.status into v_order_status
    from public.service_orders o
    where o.id = v_session.order_id;

    if v_order_status <> 'paid' then
        return jsonb_build_object('ok', false, 'error', 'order_not_paid');
    end if;

    if p_action = 'start' then
        if v_session.status not in ('granted', 'capturing') then
            return jsonb_build_object('ok', false, 'error', 'invalid_session_state', 'status', v_session.status);
        end if;
        update public.photo_sessions
        set status = 'capturing',
            capture_started_at = coalesce(capture_started_at, v_now)
        where id = v_session.id;
        return jsonb_build_object('ok', true, 'session_code', v_session.code, 'status', 'capturing');
    elsif p_action = 'syncing' then
        if v_session.status not in ('granted', 'capturing', 'syncing') then
            return jsonb_build_object('ok', false, 'error', 'invalid_session_state', 'status', v_session.status);
        end if;
        update public.photo_sessions
        set status = 'syncing',
            capture_started_at = coalesce(capture_started_at, v_now)
        where id = v_session.id;
        return jsonb_build_object('ok', true, 'session_code', v_session.code, 'status', 'syncing');
    elsif p_action = 'complete' then
        if v_session.status not in ('granted', 'capturing', 'syncing', 'completed') then
            return jsonb_build_object('ok', false, 'error', 'invalid_session_state', 'status', v_session.status);
        end if;
        select id into v_collection_id from public.photo_collections where session_id = v_session.id;
        select exists (
            select 1 from public.media_files
            where collection_id = v_collection_id and state <> 'stored'
        ) into v_incomplete;
        if v_incomplete then
            return jsonb_build_object('ok', false, 'error', 'collection_incomplete');
        end if;
        update public.photo_sessions
        set status = 'completed',
            capture_started_at = coalesce(capture_started_at, v_now),
            completed_at = coalesce(completed_at, v_now)
        where id = v_session.id;
        return jsonb_build_object('ok', true, 'session_code', v_session.code, 'status', 'completed');
    end if;

    return jsonb_build_object('ok', false, 'error', 'invalid_action');
end $$;

-- 5. Phase 4 Kiosk, Storage, Gallery & Cleanup RPCs (service_role only).
create or replace function public.kiosk_get_session_progress(
    p_token_hash text,
    p_session_code text
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_session public.photo_sessions%rowtype;
    v_order public.service_orders%rowtype;
    v_pkg public.packages%rowtype;
    v_flt public.camera_filters%rowtype;
    v_col public.photo_collections%rowtype;
    v_prog public.collection_progress%rowtype;
    v_files jsonb;
    v_print jsonb;
    v_has_link boolean;
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select * into v_session
    from public.photo_sessions
    where code = trim(coalesce(p_session_code, ''))
      and booth_id = (v_ctx ->> 'booth_id')::uuid;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'session_not_found');
    end if;

    select * into v_order from public.service_orders where id = v_session.order_id;
    select * into v_pkg from public.packages where id = v_order.package_id;
    select * into v_flt from public.camera_filters where id = v_order.camera_filter_id;
    select * into v_col from public.photo_collections where session_id = v_session.id;
    select * into v_prog from public.collection_progress where id = v_col.id;

    select coalesce(jsonb_agg(
        jsonb_build_object(
            'position', m.position,
            'slot', m.slot,
            'state', m.state,
            'bucket', m.bucket,
            'object_path', m.object_path,
            'mime_type', m.mime_type,
            'byte_size', m.byte_size,
            'verified_at', m.verified_at
        ) order by m.position
    ), '[]'::jsonb)
    into v_files
    from public.media_files m
    where m.collection_id = v_col.id;

    select jsonb_build_object(
        'id', pj.id,
        'kind', pj.kind,
        'status', pj.status,
        'requested_copies', pj.requested_copies,
        'note', pj.note,
        'created_at', pj.created_at
    )
    into v_print
    from public.print_jobs pj
    where pj.session_id = v_session.id and pj.kind = 'initial'
    limit 1;

    select exists (
        select 1 from public.download_links dl
        where dl.collection_id = v_col.id and dl.revoked_at is null
    ) into v_has_link;

    return jsonb_build_object(
        'ok', true,
        'session_code', v_session.code,
        'session_status', v_session.status,
        'issued_at', v_session.issued_at,
        'capture_started_at', v_session.capture_started_at,
        'completed_at', v_session.completed_at,
        'order', jsonb_build_object(
            'code', v_order.code,
            'status', v_order.status,
            'amount_vnd', v_order.amount_vnd,
            'print_copies', v_order.print_copies,
            'package_code', coalesce(v_order.package_code_snapshot, v_pkg.code),
            'package_name', coalesce(v_order.package_name_snapshot, v_pkg.name),
            'frame_code', coalesce(v_order.frame_code_snapshot, v_pkg.frame_code, 'strip'),
            'filter_code', coalesce(v_order.filter_code_snapshot, v_flt.code, 'classic'),
            'filter_name', coalesce(v_order.filter_name_snapshot, v_flt.name, 'Classic'),
            'css_filter', coalesce(v_flt.css_filter, 'none'),
            'capture_count', coalesce(v_order.capture_count_snapshot, v_pkg.capture_count, 4),
            'deliver_shots', coalesce(v_order.deliver_shots_snapshot, v_pkg.deliver_shots, true)
        ),
        'collection_id', v_col.id,
        'frame_color', v_col.frame_color,
        'caption', v_col.caption,
        'first_completed_at', v_col.first_completed_at,
        'expires_at', v_col.expires_at,
        'recovery_issue', v_col.recovery_issue,
        'required_files', v_prog.required_files,
        'stored_files', v_prog.stored_files,
        'missing_slots', coalesce(v_prog.missing_slots, array[]::text[]),
        'progress_status', v_prog.status,
        'has_active_link', v_has_link,
        'files', v_files,
        'print_job', v_print
    );
end $$;

create or replace function public.kiosk_get_active_session(p_token_hash text)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_session_code text;
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    v_session_code := v_ctx ->> 'active_session_code';
    if v_session_code is null or v_session_code = '' then
        return jsonb_build_object('ok', true, 'has_active_session', false, 'booth', v_ctx);
    end if;

    return jsonb_build_object(
        'ok', true,
        'has_active_session', true,
        'booth', v_ctx,
        'progress', public.kiosk_get_session_progress(p_token_hash, v_session_code)
    );
end $$;

create or replace function public.kiosk_prepare_upload_slot(
    p_token_hash text,
    p_session_code text,
    p_slot text
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_session public.photo_sessions%rowtype;
    v_order_status text;
    v_col_id uuid;
    v_file public.media_files%rowtype;
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select * into v_session
    from public.photo_sessions
    where code = trim(coalesce(p_session_code, ''))
      and booth_id = (v_ctx ->> 'booth_id')::uuid;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'session_not_found');
    end if;

    if v_session.status = 'cancelled' then
        return jsonb_build_object('ok', false, 'error', 'session_cancelled');
    end if;

    select status into v_order_status from public.service_orders where id = v_session.order_id;
    if v_order_status <> 'paid' then
        return jsonb_build_object('ok', false, 'error', 'order_not_paid');
    end if;

    select id into v_col_id from public.photo_collections where session_id = v_session.id;

    select * into v_file
    from public.media_files
    where collection_id = v_col_id
      and slot = trim(coalesce(p_slot, ''));
    if not found then
        return jsonb_build_object('ok', false, 'error', 'slot_not_entitled');
    end if;

    return jsonb_build_object(
        'ok', true,
        'collection_id', v_col_id,
        'position', v_file.position,
        'slot', v_file.slot,
        'bucket', v_file.bucket,
        'object_path', v_file.object_path,
        'current_state', v_file.state,
        'current_sha256', v_file.sha256
    );
end $$;

create or replace function public.kiosk_confirm_media_upload(
    p_token_hash text,
    p_session_code text,
    p_slot text,
    p_mime_type text,
    p_byte_size bigint,
    p_sha256 text
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_session public.photo_sessions%rowtype;
    v_order_status text;
    v_col_id uuid;
    v_prog public.collection_progress%rowtype;
    v_now timestamptz := clock_timestamp();
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    if p_mime_type not in ('image/jpeg', 'image/png', 'image/webp') or p_byte_size is null or p_byte_size <= 0 then
        return jsonb_build_object('ok', false, 'error', 'invalid_media_metadata');
    end if;
    if p_sha256 is null or p_sha256 !~ '^[0-9a-f]{64}$' then
        return jsonb_build_object('ok', false, 'error', 'invalid_sha256');
    end if;

    select * into v_session
    from public.photo_sessions
    where code = trim(coalesce(p_session_code, ''))
      and booth_id = (v_ctx ->> 'booth_id')::uuid
    for update;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'session_not_found');
    end if;

    if v_session.status = 'cancelled' then
        return jsonb_build_object('ok', false, 'error', 'session_cancelled');
    end if;

    select status into v_order_status from public.service_orders where id = v_session.order_id;
    if v_order_status <> 'paid' then
        return jsonb_build_object('ok', false, 'error', 'order_not_paid');
    end if;

    select id into v_col_id from public.photo_collections where session_id = v_session.id;

    update public.media_files
    set state = 'stored',
        mime_type = p_mime_type,
        byte_size = p_byte_size,
        sha256 = p_sha256,
        verified_at = v_now
    where collection_id = v_col_id
      and slot = trim(coalesce(p_slot, ''));
    if not found then
        return jsonb_build_object('ok', false, 'error', 'slot_not_entitled');
    end if;

    select * into v_prog from public.collection_progress where id = v_col_id;

    return jsonb_build_object(
        'ok', true,
        'collection_id', v_col_id,
        'slot', trim(p_slot),
        'required_files', v_prog.required_files,
        'stored_files', v_prog.stored_files,
        'missing_slots', coalesce(v_prog.missing_slots, array[]::text[]),
        'progress_status', v_prog.status,
        'first_completed_at', v_prog.first_completed_at,
        'expires_at', v_prog.expires_at
    );
end $$;

create or replace function public.kiosk_finalize_session(
    p_token_hash text,
    p_session_code text,
    p_frame_color text,
    p_caption text,
    p_download_token_hash text,
    p_queue_print boolean default true
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_session public.photo_sessions%rowtype;
    v_order public.service_orders%rowtype;
    v_col public.photo_collections%rowtype;
    v_prog public.collection_progress%rowtype;
    v_print public.print_jobs%rowtype;
    v_now timestamptz := clock_timestamp();
    v_color text;
    v_caption text;
    v_link_issued boolean := false;
    v_link_exists boolean := false;
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select * into v_session
    from public.photo_sessions
    where code = trim(coalesce(p_session_code, ''))
      and booth_id = (v_ctx ->> 'booth_id')::uuid
    for update;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'session_not_found');
    end if;

    if v_session.status = 'cancelled' then
        return jsonb_build_object('ok', false, 'error', 'session_cancelled');
    end if;

    select * into v_order from public.service_orders where id = v_session.order_id;
    if v_order.status <> 'paid' then
        return jsonb_build_object('ok', false, 'error', 'order_not_paid');
    end if;

    select * into v_col
    from public.photo_collections
    where session_id = v_session.id
    for update;

    v_color := case when coalesce(p_frame_color, '') ~ '^#[0-9a-fA-F]{6}$' then p_frame_color else v_col.frame_color end;
    v_caption := left(coalesce(p_caption, v_col.caption, ''), 48);

    update public.photo_collections
    set frame_color = v_color,
        caption = v_caption
    where id = v_col.id;

    if coalesce(p_queue_print, true) and v_order.print_copies > 0 then
        insert into public.print_jobs (session_id, kind, status, requested_copies, note, created_at)
        values (
            v_session.id,
            'initial',
            'queued',
            v_order.print_copies,
            'Đã ghi nhận yêu cầu in (' || v_order.print_copies || ' bản) · chờ máy in vật lý',
            v_now
        )
        on conflict (session_id) where kind = 'initial' do nothing;
    end if;

    select * into v_print from public.print_jobs where session_id = v_session.id and kind = 'initial';
    select * into v_prog from public.collection_progress where id = v_col.id;

    if v_prog.status = 'complete' and v_prog.expires_at is not null then
        select exists (
            select 1 from public.download_links
            where collection_id = v_col.id and revoked_at is null
        ) into v_link_exists;

        if not v_link_exists
           and p_download_token_hash is not null
           and p_download_token_hash ~ '^[0-9a-f]{64}$'
           and v_prog.expires_at > v_now then
            insert into public.download_links (collection_id, token_hash, issued_at, expires_at)
            values (v_col.id, p_download_token_hash, v_now, v_prog.expires_at);
            v_link_issued := true;
        end if;

        update public.photo_sessions
        set status = 'completed',
            capture_started_at = coalesce(capture_started_at, v_now),
            completed_at = coalesce(completed_at, v_now)
        where id = v_session.id;

        return jsonb_build_object(
            'ok', true,
            'complete', true,
            'link_issued', v_link_issued,
            'link_already_exists', v_link_exists,
            'session_status', 'completed',
            'collection_id', v_col.id,
            'required_files', v_prog.required_files,
            'stored_files', v_prog.stored_files,
            'missing_slots', array[]::text[],
            'expires_at', v_prog.expires_at,
            'print_job', case when v_print.id is null then null else jsonb_build_object(
                'status', v_print.status,
                'requested_copies', v_print.requested_copies,
                'note', v_print.note
            ) end
        );
    end if;

    update public.photo_sessions
    set status = case when status in ('granted', 'capturing') then 'syncing' else status end,
        capture_started_at = coalesce(capture_started_at, v_now)
    where id = v_session.id;

    return jsonb_build_object(
        'ok', true,
        'complete', false,
        'link_issued', false,
        'link_already_exists', false,
        'session_status', case when v_session.status in ('granted', 'capturing') then 'syncing' else v_session.status end,
        'collection_id', v_col.id,
        'required_files', v_prog.required_files,
        'stored_files', v_prog.stored_files,
        'missing_slots', coalesce(v_prog.missing_slots, array[]::text[]),
        'expires_at', v_prog.expires_at,
        'print_job', case when v_print.id is null then null else jsonb_build_object(
            'status', v_print.status,
            'requested_copies', v_print.requested_copies,
            'note', v_print.note
        ) end
    );
end $$;

create or replace function public.kiosk_handoff_recovery(
    p_token_hash text,
    p_session_code text,
    p_issue text default 'awaiting_kiosk'
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_session public.photo_sessions%rowtype;
    v_col public.photo_collections%rowtype;
    v_now timestamptz := clock_timestamp();
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    if p_issue not in ('awaiting_kiosk', 'local_copy_lost') then
        return jsonb_build_object('ok', false, 'error', 'invalid_issue');
    end if;

    select * into v_session
    from public.photo_sessions
    where code = trim(coalesce(p_session_code, ''))
      and booth_id = (v_ctx ->> 'booth_id')::uuid
    for update;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'session_not_found');
    end if;

    select * into v_col from public.photo_collections where session_id = v_session.id for update;

    if v_col.first_completed_at is null or exists (
        select 1 from public.media_files where collection_id = v_col.id and state <> 'stored'
    ) then
        update public.photo_collections
        set recovery_issue = p_issue
        where id = v_col.id;
    end if;

    update public.photo_sessions
    set status = 'completed',
        capture_started_at = coalesce(capture_started_at, v_now),
        completed_at = coalesce(completed_at, v_now)
    where id = v_session.id and status <> 'cancelled';

    return jsonb_build_object(
        'ok', true,
        'session_code', v_session.code,
        'collection_id', v_col.id,
        'recovery_issue', p_issue
    );
end $$;

create or replace function public.kiosk_mark_media_missing(
    p_collection_id uuid,
    p_slot text
)
returns void
language plpgsql security definer set search_path = '' as $$
begin
    update public.media_files
    set state = 'missing'
    where collection_id = p_collection_id
      and slot = trim(coalesce(p_slot, ''))
      and state = 'stored';
end $$;

create or replace function public.gallery_resolve_token(p_token_hash text)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_link public.download_links%rowtype;
    v_col public.photo_collections%rowtype;
    v_sess public.photo_sessions%rowtype;
    v_ord public.service_orders%rowtype;
    v_pkg public.packages%rowtype;
    v_flt public.camera_filters%rowtype;
    v_booth public.booths%rowtype;
    v_branch public.branches%rowtype;
    v_prog public.collection_progress%rowtype;
    v_files jsonb;
    v_now timestamptz := clock_timestamp();
begin
    if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then
        return jsonb_build_object('state', 'invalid');
    end if;

    select * into v_link
    from public.download_links
    where token_hash = p_token_hash;
    if not found then
        return jsonb_build_object('state', 'invalid');
    end if;

    select * into v_col from public.photo_collections where id = v_link.collection_id;
    select * into v_sess from public.photo_sessions where id = v_col.session_id;
    select * into v_ord from public.service_orders where id = v_sess.order_id;
    select * into v_pkg from public.packages where id = v_ord.package_id;
    select * into v_flt from public.camera_filters where id = v_ord.camera_filter_id;
    select * into v_booth from public.booths where id = v_sess.booth_id;
    select * into v_branch from public.branches where id = v_sess.branch_id;
    select * into v_prog from public.collection_progress where id = v_col.id;

    if v_link.revoked_at is not null then
        return jsonb_build_object(
            'state', 'revoked',
            'order_code', v_ord.code,
            'session_code', v_sess.code,
            'branch_name', v_branch.name
        );
    end if;

    if v_link.expires_at <= v_now or v_col.expired_cleaned_at is not null then
        return jsonb_build_object(
            'state', 'expired',
            'order_code', v_ord.code,
            'session_code', v_sess.code,
            'branch_name', v_branch.name,
            'expires_at', v_link.expires_at
        );
    end if;

    if v_prog.status <> 'complete' then
        return jsonb_build_object(
            'state', 'incomplete',
            'collection_id', v_col.id,
            'order_code', v_ord.code,
            'session_code', v_sess.code,
            'branch_name', v_branch.name,
            'booth_name', coalesce(v_booth.display_name, 'Máy chụp ' || v_booth.code),
            'stored_files', v_prog.stored_files,
            'required_files', v_prog.required_files,
            'missing_slots', coalesce(v_prog.missing_slots, array[]::text[]),
            'recovery_issue', v_col.recovery_issue
        );
    end if;

    select coalesce(jsonb_agg(
        jsonb_build_object(
            'position', m.position,
            'slot', m.slot,
            'bucket', m.bucket,
            'object_path', m.object_path,
            'mime_type', m.mime_type,
            'byte_size', m.byte_size
        ) order by m.position
    ), '[]'::jsonb)
    into v_files
    from public.media_files m
    where m.collection_id = v_col.id
      and m.state = 'stored';

    return jsonb_build_object(
        'state', 'ready',
        'collection_id', v_col.id,
        'order_code', v_ord.code,
        'session_code', v_sess.code,
        'branch_name', v_branch.name,
        'booth_name', coalesce(v_booth.display_name, 'Máy chụp ' || v_booth.code),
        'camera_name', coalesce(v_ord.filter_name_snapshot, v_flt.name, 'Classic'),
        'frame_name', coalesce(v_ord.package_name_snapshot, v_pkg.name, ''),
        'frame_color', v_col.frame_color,
        'caption', v_col.caption,
        'capture_started_at', v_sess.capture_started_at,
        'issued_at', v_sess.issued_at,
        'expires_at', v_link.expires_at,
        'required_files', v_prog.required_files,
        'files', v_files
    );
end $$;

create or replace function public.cleanup_list_expired_collections(p_limit integer default 50)
returns jsonb
language sql stable security definer set search_path = '' as $$
    select coalesce(jsonb_agg(row_obj), '[]'::jsonb)
    from (
        select jsonb_build_object(
            'collection_id', pc.id,
            'session_code', ps.code,
            'expires_at', pc.expires_at,
            'object_paths', coalesce(
                (select jsonb_agg(m.object_path order by m.position)
                 from public.media_files m
                 where m.collection_id = pc.id and m.state in ('stored', 'missing')),
                '[]'::jsonb
            )
        ) as row_obj
        from public.photo_collections pc
        join public.photo_sessions ps on ps.id = pc.session_id
        where pc.expires_at is not null
          and pc.expires_at <= clock_timestamp()
          and pc.expired_cleaned_at is null
        order by pc.expires_at asc
        limit greatest(1, least(coalesce(p_limit, 50), 200))
    ) sub;
$$;

create or replace function public.cleanup_mark_collection_cleaned(p_collection_id uuid)
returns void
language plpgsql security definer set search_path = '' as $$
begin
    update public.photo_collections
    set expired_cleaned_at = coalesce(expired_cleaned_at, clock_timestamp())
    where id = p_collection_id
      and expires_at is not null
      and expires_at <= clock_timestamp();
end $$;

-- 6. Authenticated Staff/Admin photo-support RBAC RPCs.
create or replace function public.branch_accounts_with_support(site uuid)
returns table(email text, role text, locked boolean, photo_support boolean)
language sql stable security definer set search_path = '' as $$
    select u.email::text, m.role, m.locked or coalesce(a.locked, false), m.photo_support
    from public.branch_memberships m
    join auth.users u on u.id = m.user_id
    left join public.employee_accounts a on a.user_id = m.user_id
    where m.branch_id = site
      and exists (
          select 1 from public.branch_memberships owner
          left join public.employee_accounts status on status.user_id = owner.user_id
          where owner.user_id = auth.uid()
            and owner.branch_id = site
            and owner.role = 'owner'
            and not owner.locked
            and not coalesce(status.locked, false)
      )
    order by u.email;
$$;
revoke all on function public.branch_accounts_with_support(uuid) from public, anon, authenticated;
grant execute on function public.branch_accounts_with_support(uuid) to authenticated;

create or replace function public.set_photo_support(site uuid, employee_email text, enabled boolean)
returns void
language plpgsql security definer set search_path = '' as $$
declare
    target uuid;
begin
    if not exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.branch_id = site
          and m.user_id = auth.uid()
          and m.role = 'owner'
          and not m.locked
          and not coalesce(a.locked, false)
    ) then
        raise exception 'Access denied' using errcode = '42501';
    end if;

    select id into strict target from auth.users where lower(email) = lower(trim(employee_email));

    update public.branch_memberships
    set photo_support = coalesce(enabled, false)
    where user_id = target
      and branch_id = site
      and role in ('manager', 'staff');
    if not found then
        raise exception 'Invalid target role for photo support';
    end if;
end $$;
revoke all on function public.set_photo_support(uuid, text, boolean) from public, anon, authenticated;
grant execute on function public.set_photo_support(uuid, text, boolean) to authenticated;

create or replace function public.search_customer_collections(
    site uuid,
    p_query text default null,
    p_booth_id uuid default null,
    p_date_from timestamptz default null,
    p_date_to timestamptz default null,
    p_limit integer default 30,
    p_offset integer default 0
)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_q text := nullif(trim(coalesce(p_query, '')), '');
    v_limit integer := greatest(1, least(coalesce(p_limit, 30), 100));
    v_offset integer := greatest(0, coalesce(p_offset, 0));
    v_items jsonb;
    v_total integer;
begin
    if not exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.branch_id = site
          and m.user_id = auth.uid()
          and not m.locked
          and not coalesce(a.locked, false)
          and (m.role in ('owner', 'manager') or (m.role = 'staff' and m.photo_support))
    ) then
        raise exception 'Access denied' using errcode = '42501';
    end if;

    with matched as (
        select
            pc.id as collection_id,
            o.code as order_code,
            ps.code as session_code,
            b.id as booth_id,
            b.code as booth_code,
            coalesce(b.display_name, 'Máy chụp ' || b.code) as booth_name,
            ps.status as session_status,
            ps.capture_started_at,
            ps.issued_at,
            cp.stored_files,
            cp.required_files,
            coalesce(cp.missing_slots, array[]::text[]) as missing_slots,
            cp.status as progress_status,
            pc.recovery_issue,
            pc.first_completed_at,
            pc.expires_at,
            pc.expired_cleaned_at,
            exists (
                select 1 from public.download_links dl
                where dl.collection_id = pc.id and dl.revoked_at is null
            ) as has_active_link,
            coalesce(
                (select jsonb_agg(pa.merchant_reference order by pa.created_at desc)
                 from public.payment_attempts pa
                 where pa.order_id = o.id),
                '[]'::jsonb
            ) as merchant_references
        from public.photo_collections pc
        join public.photo_sessions ps on ps.id = pc.session_id
        join public.service_orders o on o.id = ps.order_id
        join public.booths b on b.id = ps.booth_id
        join public.collection_progress cp on cp.id = pc.id
        where pc.branch_id = site
          and (p_booth_id is null or b.id = p_booth_id)
          and (p_date_from is null or coalesce(ps.capture_started_at, ps.issued_at) >= p_date_from)
          and (p_date_to is null or coalesce(ps.capture_started_at, ps.issued_at) <= p_date_to)
          and (
              v_q is null
              or o.code ilike '%' || v_q || '%'
              or ps.code ilike '%' || v_q || '%'
              or exists (
                  select 1 from public.payment_attempts pa
                  where pa.order_id = o.id
                    and (pa.merchant_reference ilike '%' || v_q || '%'
                         or coalesce(pa.provider_reference, '') ilike '%' || v_q || '%')
              )
          )
    )
    select count(*)::integer into v_total from matched;

    select coalesce(jsonb_agg(row_obj), '[]'::jsonb)
    into v_items
    from (
        select jsonb_build_object(
            'collection_id', m.collection_id,
            'order_code', m.order_code,
            'session_code', m.session_code,
            'booth_id', m.booth_id,
            'booth_code', m.booth_code,
            'booth_name', m.booth_name,
            'session_status', m.session_status,
            'capture_started_at', m.capture_started_at,
            'issued_at', m.issued_at,
            'stored_files', m.stored_files,
            'required_files', m.required_files,
            'missing_slots', m.missing_slots,
            'progress_status', m.progress_status,
            'recovery_issue', m.recovery_issue,
            'first_completed_at', m.first_completed_at,
            'expires_at', m.expires_at,
            'expired_cleaned_at', m.expired_cleaned_at,
            'has_active_link', m.has_active_link,
            'merchant_references', m.merchant_references
        ) as row_obj
        from (
            select
                pc.id as collection_id,
                o.code as order_code,
                ps.code as session_code,
                b.id as booth_id,
                b.code as booth_code,
                coalesce(b.display_name, 'Máy chụp ' || b.code) as booth_name,
                ps.status as session_status,
                ps.capture_started_at,
                ps.issued_at,
                cp.stored_files,
                cp.required_files,
                coalesce(cp.missing_slots, array[]::text[]) as missing_slots,
                cp.status as progress_status,
                pc.recovery_issue,
                pc.first_completed_at,
                pc.expires_at,
                pc.expired_cleaned_at,
                exists (
                    select 1 from public.download_links dl
                    where dl.collection_id = pc.id and dl.revoked_at is null
                ) as has_active_link,
                coalesce(
                    (select jsonb_agg(pa.merchant_reference order by pa.created_at desc)
                     from public.payment_attempts pa
                     where pa.order_id = o.id),
                    '[]'::jsonb
                ) as merchant_references
            from public.photo_collections pc
            join public.photo_sessions ps on ps.id = pc.session_id
            join public.service_orders o on o.id = ps.order_id
            join public.booths b on b.id = ps.booth_id
            join public.collection_progress cp on cp.id = pc.id
            where pc.branch_id = site
              and (p_booth_id is null or b.id = p_booth_id)
              and (p_date_from is null or coalesce(ps.capture_started_at, ps.issued_at) >= p_date_from)
              and (p_date_to is null or coalesce(ps.capture_started_at, ps.issued_at) <= p_date_to)
              and (
                  v_q is null
                  or o.code ilike '%' || v_q || '%'
                  or ps.code ilike '%' || v_q || '%'
                  or exists (
                      select 1 from public.payment_attempts pa
                      where pa.order_id = o.id
                        and (pa.merchant_reference ilike '%' || v_q || '%'
                             or coalesce(pa.provider_reference, '') ilike '%' || v_q || '%')
                  )
              )
            order by coalesce(ps.capture_started_at, ps.issued_at) desc
            limit v_limit offset v_offset
        ) m
    ) sub;

    return jsonb_build_object(
        'items', v_items,
        'total', v_total,
        'limit', v_limit,
        'offset', v_offset
    );
end $$;
revoke all on function public.search_customer_collections(uuid, text, uuid, timestamptz, timestamptz, integer, integer) from public, anon, authenticated;
grant execute on function public.search_customer_collections(uuid, text, uuid, timestamptz, timestamptz, integer, integer) to authenticated;

create or replace function public.get_customer_collection_detail(
    site uuid,
    p_collection_id uuid
)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_col public.photo_collections%rowtype;
    v_sess public.photo_sessions%rowtype;
    v_ord public.service_orders%rowtype;
    v_booth public.booths%rowtype;
    v_prog public.collection_progress%rowtype;
    v_attempts jsonb;
    v_files jsonb;
    v_print jsonb;
    v_link jsonb;
    v_audits jsonb;
begin
    if not exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.branch_id = site
          and m.user_id = auth.uid()
          and not m.locked
          and not coalesce(a.locked, false)
          and (m.role in ('owner', 'manager') or (m.role = 'staff' and m.photo_support))
    ) then
        raise exception 'Access denied' using errcode = '42501';
    end if;

    select * into v_col
    from public.photo_collections
    where id = p_collection_id and branch_id = site;
    if not found then
        return jsonb_build_object('found', false);
    end if;

    select * into v_sess from public.photo_sessions where id = v_col.session_id;
    select * into v_ord from public.service_orders where id = v_sess.order_id;
    select * into v_booth from public.booths where id = v_sess.booth_id;
    select * into v_prog from public.collection_progress where id = v_col.id;

    select coalesce(jsonb_agg(
        jsonb_build_object(
            'merchant_reference', pa.merchant_reference,
            'provider_reference', pa.provider_reference,
            'amount_vnd', pa.amount_vnd,
            'status', pa.status,
            'paid_at', pa.paid_at,
            'provider_bank_code', pa.provider_bank_code
        ) order by pa.created_at desc
    ), '[]'::jsonb)
    into v_attempts
    from public.payment_attempts pa
    where pa.order_id = v_ord.id;

    select coalesce(jsonb_agg(
        jsonb_build_object(
            'position', m.position,
            'slot', m.slot,
            'state', m.state,
            'object_path', m.object_path,
            'mime_type', m.mime_type,
            'byte_size', m.byte_size,
            'verified_at', m.verified_at
        ) order by m.position
    ), '[]'::jsonb)
    into v_files
    from public.media_files m
    where m.collection_id = v_col.id;

    select jsonb_build_object(
        'status', pj.status,
        'requested_copies', pj.requested_copies,
        'note', pj.note,
        'created_at', pj.created_at
    )
    into v_print
    from public.print_jobs pj
    where pj.session_id = v_sess.id and pj.kind = 'initial'
    limit 1;

    select jsonb_build_object(
        'id', dl.id,
        'issued_at', dl.issued_at,
        'expires_at', dl.expires_at,
        'revoked_at', dl.revoked_at
    )
    into v_link
    from public.download_links dl
    where dl.collection_id = v_col.id
    order by dl.issued_at desc
    limit 1;

    select coalesce(jsonb_agg(
        jsonb_build_object(
            'actor_email', u.email,
            'event', al.event,
            'reason', al.reason,
            'verification_method', al.verification_method,
            'verification_note', al.verification_note,
            'recorded_at', al.recorded_at
        ) order by al.recorded_at desc
    ), '[]'::jsonb)
    into v_audits
    from public.audit_logs al
    join auth.users u on u.id = al.actor_id
    where al.collection_id = v_col.id;

    return jsonb_build_object(
        'found', true,
        'collection_id', v_col.id,
        'order_code', v_ord.code,
        'amount_vnd', v_ord.amount_vnd,
        'print_copies', v_ord.print_copies,
        'package_name', coalesce(v_ord.package_name_snapshot, ''),
        'filter_name', coalesce(v_ord.filter_name_snapshot, ''),
        'session_code', v_sess.code,
        'session_status', v_sess.status,
        'issued_at', v_sess.issued_at,
        'capture_started_at', v_sess.capture_started_at,
        'completed_at', v_sess.completed_at,
        'booth_code', v_booth.code,
        'booth_name', coalesce(v_booth.display_name, 'Máy chụp ' || v_booth.code),
        'first_completed_at', v_col.first_completed_at,
        'expires_at', v_col.expires_at,
        'expired_cleaned_at', v_col.expired_cleaned_at,
        'recovery_issue', v_col.recovery_issue,
        'stored_files', v_prog.stored_files,
        'required_files', v_prog.required_files,
        'missing_slots', coalesce(v_prog.missing_slots, array[]::text[]),
        'progress_status', v_prog.status,
        'payment_attempts', v_attempts,
        'files', v_files,
        'print_job', v_print,
        'latest_link', v_link,
        'audit_logs', v_audits
    );
end $$;
revoke all on function public.get_customer_collection_detail(uuid, uuid) from public, anon, authenticated;
grant execute on function public.get_customer_collection_detail(uuid, uuid) to authenticated;

create or replace function public.reissue_gallery_link(
    site uuid,
    p_collection_id uuid,
    p_new_token_hash text,
    p_reason text,
    p_verification_method text,
    p_note text default ''
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_col public.photo_collections%rowtype;
    v_now timestamptz;
    v_max_issued timestamptz;
begin
    if not exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.branch_id = site
          and m.user_id = auth.uid()
          and not m.locked
          and not coalesce(a.locked, false)
          and (m.role in ('owner', 'manager') or (m.role = 'staff' and m.photo_support))
    ) then
        raise exception 'Access denied' using errcode = '42501';
    end if;

    if p_new_token_hash is null or p_new_token_hash !~ '^[0-9a-f]{64}$' then
        raise exception 'Invalid token hash';
    end if;
    if p_reason not in ('unreadable_qr', 'lost_link', 'other') then
        raise exception 'Invalid reissue reason';
    end if;
    if p_verification_method not in ('payment_proof', 'manager_verified') then
        raise exception 'Invalid verification method';
    end if;

    select * into v_col
    from public.photo_collections
    where id = p_collection_id and branch_id = site
    for update;
    if not found then
        raise exception 'Collection not found';
    end if;

    if v_col.first_completed_at is null or v_col.expires_at is null then
        raise exception 'Collection is incomplete';
    end if;
    if v_col.expired_cleaned_at is not null or v_col.expires_at <= clock_timestamp() then
        raise exception 'Collection has expired';
    end if;
    if exists (
        select 1 from public.media_files
        where collection_id = v_col.id and state <> 'stored'
    ) then
        raise exception 'Collection has missing files';
    end if;

    select max(issued_at) into v_max_issued from public.download_links where collection_id = v_col.id;
    v_now := greatest(clock_timestamp(), coalesce(v_max_issued, clock_timestamp()));
    if v_col.expires_at <= v_now then
        raise exception 'Collection has expired';
    end if;

    update public.download_links
    set revoked_at = v_now
    where collection_id = v_col.id and revoked_at is null;

    insert into public.download_links (collection_id, token_hash, issued_at, expires_at)
    values (v_col.id, p_new_token_hash, v_now, v_col.expires_at);

    insert into public.audit_logs (
        actor_id, branch_id, collection_id, event, reason, verification_method, verification_note, recorded_at
    ) values (
        auth.uid(), site, v_col.id, 'gallery_link_reissued', p_reason, p_verification_method,
        left(trim(coalesce(p_note, '')), 200), v_now
    );

    return jsonb_build_object(
        'ok', true,
        'collection_id', v_col.id,
        'issued_at', v_now,
        'expires_at', v_col.expires_at
    );
end $$;
revoke all on function public.reissue_gallery_link(uuid, uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function public.reissue_gallery_link(uuid, uuid, text, text, text, text) to authenticated;

create or replace function public.mark_collection_recovery_issue(
    site uuid,
    p_collection_id uuid,
    p_issue text
)
returns void
language plpgsql security definer set search_path = '' as $$
begin
    if not exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.branch_id = site
          and m.user_id = auth.uid()
          and not m.locked
          and not coalesce(a.locked, false)
          and (m.role in ('owner', 'manager') or (m.role = 'staff' and m.photo_support))
    ) then
        raise exception 'Access denied' using errcode = '42501';
    end if;
    if p_issue not in ('awaiting_kiosk', 'local_copy_lost') then
        raise exception 'Invalid recovery issue';
    end if;

    update public.photo_collections
    set recovery_issue = p_issue
    where id = p_collection_id and branch_id = site;
    if not found then
        raise exception 'Collection not found';
    end if;
end $$;
revoke all on function public.mark_collection_recovery_issue(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.mark_collection_recovery_issue(uuid, uuid, text) to authenticated;

-- Lock down all Phase 4 service_role RPCs strictly to service_role.
do $$
declare
    sig text;
begin
    foreach sig in array array[
        'public.kiosk_get_active_session(text)',
        'public.kiosk_get_session_progress(text,text)',
        'public.kiosk_prepare_upload_slot(text,text,text)',
        'public.kiosk_confirm_media_upload(text,text,text,text,bigint,text)',
        'public.kiosk_finalize_session(text,text,text,text,text,boolean)',
        'public.kiosk_handoff_recovery(text,text,text)',
        'public.kiosk_mark_media_missing(uuid,text)',
        'public.gallery_resolve_token(text)',
        'public.cleanup_list_expired_collections(integer)',
        'public.cleanup_mark_collection_cleaned(uuid)'
    ] loop
        execute format('revoke all on function %s from public, anon, authenticated', sig);
        if exists (select 1 from pg_roles where rolname = 'service_role') then
            execute format('grant execute on function %s to service_role', sig);
        end if;
    end loop;
end $$;


-- ===== migrations/003_phase4_hardening.sql =====
-- Phase 4 hardening migration: expiry/cleanup guards & serialization, media overwrite protection,
-- recovery checksum enforcement, lost-finalize QR recovery, and Storage SHA-256 verification fields.
-- Non-destructive & idempotent: safe to run on an initialized Supabase database after 002_phase4_photo_storage.sql.
-- Drop old function signatures before recreating with additional optional parameters
-- so PostgREST / PostgreSQL never sees ambiguous overloaded functions.
drop function if exists public.kiosk_prepare_upload_slot(text, text, text);
drop function if exists public.kiosk_finalize_session(text, text, text, text, text, boolean);

create or replace function public.kiosk_get_session_progress(
    p_token_hash text,
    p_session_code text
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_session public.photo_sessions%rowtype;
    v_order public.service_orders%rowtype;
    v_pkg public.packages%rowtype;
    v_flt public.camera_filters%rowtype;
    v_col public.photo_collections%rowtype;
    v_prog public.collection_progress%rowtype;
    v_files jsonb;
    v_print jsonb;
    v_has_link boolean;
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select * into v_session
    from public.photo_sessions
    where code = trim(coalesce(p_session_code, ''))
      and booth_id = (v_ctx ->> 'booth_id')::uuid;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'session_not_found');
    end if;

    select * into v_order from public.service_orders where id = v_session.order_id;
    select * into v_pkg from public.packages where id = v_order.package_id;
    select * into v_flt from public.camera_filters where id = v_order.camera_filter_id;
    select * into v_col from public.photo_collections where session_id = v_session.id;
    select * into v_prog from public.collection_progress where id = v_col.id;

    select coalesce(jsonb_agg(
        jsonb_build_object(
            'position', m.position,
            'slot', m.slot,
            'state', m.state,
            'bucket', m.bucket,
            'object_path', m.object_path,
            'mime_type', m.mime_type,
            'byte_size', m.byte_size,
            'verified_at', m.verified_at
        ) order by m.position
    ), '[]'::jsonb)
    into v_files
    from public.media_files m
    where m.collection_id = v_col.id;

    select jsonb_build_object(
        'id', pj.id,
        'kind', pj.kind,
        'status', pj.status,
        'requested_copies', pj.requested_copies,
        'note', pj.note,
        'created_at', pj.created_at
    )
    into v_print
    from public.print_jobs pj
    where pj.session_id = v_session.id and pj.kind = 'initial'
    limit 1;

    select exists (
        select 1 from public.download_links dl
        where dl.collection_id = v_col.id and dl.revoked_at is null
    ) into v_has_link;

    return jsonb_build_object(
        'ok', true,
        'session_code', v_session.code,
        'session_status', v_session.status,
        'issued_at', v_session.issued_at,
        'capture_started_at', v_session.capture_started_at,
        'completed_at', v_session.completed_at,
        'order', jsonb_build_object(
            'code', v_order.code,
            'status', v_order.status,
            'amount_vnd', v_order.amount_vnd,
            'print_copies', v_order.print_copies,
            'package_code', coalesce(v_order.package_code_snapshot, v_pkg.code),
            'package_name', coalesce(v_order.package_name_snapshot, v_pkg.name),
            'frame_code', coalesce(v_order.frame_code_snapshot, v_pkg.frame_code, 'strip'),
            'filter_code', coalesce(v_order.filter_code_snapshot, v_flt.code, 'classic'),
            'filter_name', coalesce(v_order.filter_name_snapshot, v_flt.name, 'Classic'),
            'css_filter', coalesce(v_flt.css_filter, 'none'),
            'capture_count', coalesce(v_order.capture_count_snapshot, v_pkg.capture_count, 4),
            'deliver_shots', coalesce(v_order.deliver_shots_snapshot, v_pkg.deliver_shots, true)
        ),
        'collection_id', v_col.id,
        'frame_color', v_col.frame_color,
        'caption', v_col.caption,
        'first_completed_at', v_col.first_completed_at,
        'expires_at', v_col.expires_at,
        'expired_cleaned_at', v_col.expired_cleaned_at,
        'recovery_issue', v_col.recovery_issue,
        'required_files', v_prog.required_files,
        'stored_files', v_prog.stored_files,
        'missing_slots', coalesce(v_prog.missing_slots, array[]::text[]),
        'progress_status', v_prog.status,
        'has_active_link', v_has_link,
        'files', v_files,
        'print_job', v_print
    );
end $$;

create or replace function public.kiosk_prepare_upload_slot(
    p_token_hash text,
    p_session_code text,
    p_slot text,
    p_sha256 text default null
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_session public.photo_sessions%rowtype;
    v_order_status text;
    v_col public.photo_collections%rowtype;
    v_file public.media_files%rowtype;
    v_now timestamptz := clock_timestamp();
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select * into v_session
    from public.photo_sessions
    where code = trim(coalesce(p_session_code, ''))
      and booth_id = (v_ctx ->> 'booth_id')::uuid;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'session_not_found');
    end if;

    if v_session.status = 'cancelled' then
        return jsonb_build_object('ok', false, 'error', 'session_cancelled');
    end if;

    select status into v_order_status from public.service_orders where id = v_session.order_id;
    if v_order_status <> 'paid' then
        return jsonb_build_object('ok', false, 'error', 'order_not_paid');
    end if;

    select * into v_col from public.photo_collections where session_id = v_session.id;
    if v_col.expired_cleaned_at is not null or (v_col.expires_at is not null and v_col.expires_at <= v_now) then
        return jsonb_build_object('ok', false, 'error', 'collection_expired');
    end if;

    select * into v_file
    from public.media_files
    where collection_id = v_col.id
      and slot = trim(coalesce(p_slot, ''));
    if not found then
        return jsonb_build_object('ok', false, 'error', 'slot_not_entitled');
    end if;

    if v_file.state = 'stored' and p_sha256 is not null and v_file.sha256 is not null and v_file.sha256 <> p_sha256 then
        return jsonb_build_object('ok', false, 'error', 'slot_already_stored');
    end if;
    if v_file.state = 'missing' and p_sha256 is not null and v_file.sha256 is not null and v_file.sha256 <> p_sha256 then
        return jsonb_build_object('ok', false, 'error', 'slot_checksum_mismatch');
    end if;

    return jsonb_build_object(
        'ok', true,
        'collection_id', v_col.id,
        'position', v_file.position,
        'slot', v_file.slot,
        'bucket', v_file.bucket,
        'object_path', v_file.object_path,
        'current_state', v_file.state,
        'current_sha256', v_file.sha256,
        'current_mime_type', v_file.mime_type,
        'current_byte_size', v_file.byte_size,
        'expires_at', v_col.expires_at
    );
end $$;

create or replace function public.kiosk_confirm_media_upload(
    p_token_hash text,
    p_session_code text,
    p_slot text,
    p_mime_type text,
    p_byte_size bigint,
    p_sha256 text
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_session public.photo_sessions%rowtype;
    v_order_status text;
    v_col public.photo_collections%rowtype;
    v_file public.media_files%rowtype;
    v_prog public.collection_progress%rowtype;
    v_now timestamptz := clock_timestamp();
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    if p_mime_type not in ('image/jpeg', 'image/png', 'image/webp') or p_byte_size is null or p_byte_size <= 0 then
        return jsonb_build_object('ok', false, 'error', 'invalid_media_metadata');
    end if;
    if p_sha256 is null or p_sha256 !~ '^[0-9a-f]{64}$' then
        return jsonb_build_object('ok', false, 'error', 'invalid_sha256');
    end if;

    select * into v_session
    from public.photo_sessions
    where code = trim(coalesce(p_session_code, ''))
      and booth_id = (v_ctx ->> 'booth_id')::uuid
    for update;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'session_not_found');
    end if;

    if v_session.status = 'cancelled' then
        return jsonb_build_object('ok', false, 'error', 'session_cancelled');
    end if;

    select status into v_order_status from public.service_orders where id = v_session.order_id;
    if v_order_status <> 'paid' then
        return jsonb_build_object('ok', false, 'error', 'order_not_paid');
    end if;

    -- Lock collection row to serialize against cleanup_mark_collection_cleaned().
    select * into v_col
    from public.photo_collections
    where session_id = v_session.id
    for update;

    if v_col.expired_cleaned_at is not null or (v_col.expires_at is not null and v_col.expires_at <= v_now) then
        return jsonb_build_object('ok', false, 'error', 'collection_expired');
    end if;

    select * into v_file
    from public.media_files
    where collection_id = v_col.id
      and slot = trim(coalesce(p_slot, ''))
    for update;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'slot_not_entitled');
    end if;

    if v_file.state = 'stored' and v_file.sha256 is not null and v_file.sha256 <> p_sha256 then
        return jsonb_build_object('ok', false, 'error', 'slot_already_stored');
    end if;
    if v_file.state = 'missing' and v_file.sha256 is not null and v_file.sha256 <> p_sha256 then
        return jsonb_build_object('ok', false, 'error', 'slot_checksum_mismatch');
    end if;

    if v_file.state <> 'stored' then
        update public.media_files
        set state = 'stored',
            mime_type = p_mime_type,
            byte_size = p_byte_size,
            sha256 = p_sha256,
            verified_at = v_now
        where id = v_file.id;
    end if;

    select * into v_prog from public.collection_progress where id = v_col.id;

    return jsonb_build_object(
        'ok', true,
        'collection_id', v_col.id,
        'slot', trim(p_slot),
        'required_files', v_prog.required_files,
        'stored_files', v_prog.stored_files,
        'missing_slots', coalesce(v_prog.missing_slots, array[]::text[]),
        'progress_status', v_prog.status,
        'first_completed_at', v_prog.first_completed_at,
        'expires_at', v_prog.expires_at
    );
end $$;

create or replace function public.kiosk_finalize_session(
    p_token_hash text,
    p_session_code text,
    p_frame_color text,
    p_caption text,
    p_download_token_hash text,
    p_queue_print boolean default true,
    p_recover_lost_qr boolean default false
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_session public.photo_sessions%rowtype;
    v_order public.service_orders%rowtype;
    v_col public.photo_collections%rowtype;
    v_prog public.collection_progress%rowtype;
    v_print public.print_jobs%rowtype;
    v_now timestamptz := clock_timestamp();
    v_issue_ts timestamptz;
    v_color text;
    v_caption text;
    v_link_issued boolean := false;
    v_link_exists boolean := false;
    v_link_recovered boolean := false;
    v_link_count integer := 0;
    v_max_issued timestamptz;
    v_has_staff_reissue boolean := false;
    v_is_latest_booth_session boolean := false;
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select * into v_session
    from public.photo_sessions
    where code = trim(coalesce(p_session_code, ''))
      and booth_id = (v_ctx ->> 'booth_id')::uuid
    for update;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'session_not_found');
    end if;

    if v_session.status = 'cancelled' then
        return jsonb_build_object('ok', false, 'error', 'session_cancelled');
    end if;

    select * into v_order from public.service_orders where id = v_session.order_id;
    if v_order.status <> 'paid' then
        return jsonb_build_object('ok', false, 'error', 'order_not_paid');
    end if;

    select * into v_col
    from public.photo_collections
    where session_id = v_session.id
    for update;

    if v_col.expired_cleaned_at is not null or (v_col.expires_at is not null and v_col.expires_at <= v_now) then
        return jsonb_build_object('ok', false, 'error', 'collection_expired');
    end if;

    v_color := case when coalesce(p_frame_color, '') ~ '^#[0-9a-fA-F]{6}$' then p_frame_color else v_col.frame_color end;
    v_caption := left(coalesce(p_caption, v_col.caption, ''), 48);

    update public.photo_collections
    set frame_color = v_color,
        caption = v_caption
    where id = v_col.id;

    if coalesce(p_queue_print, true) and v_order.print_copies > 0 then
        insert into public.print_jobs (session_id, kind, status, requested_copies, note, created_at)
        values (
            v_session.id,
            'initial',
            'queued',
            v_order.print_copies,
            'Đã ghi nhận yêu cầu in (' || v_order.print_copies || ' bản) · chờ máy in vật lý',
            v_now
        )
        on conflict (session_id) where kind = 'initial' do nothing;
    end if;

    select * into v_print from public.print_jobs where session_id = v_session.id and kind = 'initial';
    select * into v_prog from public.collection_progress where id = v_col.id;

    if v_prog.status = 'complete' and v_prog.expires_at is not null then
        select count(*)::integer,
               max(issued_at),
               coalesce(bool_or(revoked_at is null), false)
        into v_link_count, v_max_issued, v_link_exists
        from public.download_links
        where collection_id = v_col.id;

        v_issue_ts := greatest(v_now, coalesce(v_max_issued, v_now));

        if not v_link_exists
           and p_download_token_hash is not null
           and p_download_token_hash ~ '^[0-9a-f]{64}$'
           and v_prog.expires_at > v_issue_ts then
            insert into public.download_links (collection_id, token_hash, issued_at, expires_at)
            values (v_col.id, p_download_token_hash, v_issue_ts, v_prog.expires_at);
            v_link_issued := true;
        elsif v_link_exists
           and coalesce(p_recover_lost_qr, false)
           and p_download_token_hash is not null
           and p_download_token_hash ~ '^[0-9a-f]{64}$'
           and v_prog.expires_at > v_issue_ts then
            select exists (
                select 1 from public.audit_logs
                where collection_id = v_col.id and event = 'gallery_link_reissued'
            ) into v_has_staff_reissue;

            select not exists (
                select 1 from public.photo_sessions ps2
                where ps2.booth_id = v_session.booth_id
                  and ps2.issued_at > v_session.issued_at
            ) into v_is_latest_booth_session;

            if not v_has_staff_reissue
               and v_link_count <= 2
               and v_max_issued >= v_now - interval '10 minutes'
               and v_is_latest_booth_session then
                update public.download_links
                set revoked_at = v_issue_ts
                where collection_id = v_col.id and revoked_at is null;

                insert into public.download_links (collection_id, token_hash, issued_at, expires_at)
                values (v_col.id, p_download_token_hash, v_issue_ts, v_col.expires_at);
                v_link_issued := true;
                v_link_recovered := true;
            end if;
        end if;

        update public.photo_sessions
        set status = 'completed',
            capture_started_at = coalesce(capture_started_at, v_now),
            completed_at = coalesce(completed_at, v_now)
        where id = v_session.id;

        return jsonb_build_object(
            'ok', true,
            'complete', true,
            'order_code', v_order.code,
            'session_code', v_session.code,
            'link_issued', v_link_issued,
            'link_already_exists', v_link_exists,
            'link_recovered', v_link_recovered,
            'session_status', 'completed',
            'collection_id', v_col.id,
            'required_files', v_prog.required_files,
            'stored_files', v_prog.stored_files,
            'missing_slots', array[]::text[],
            'expires_at', v_prog.expires_at,
            'print_job', case when v_print.id is null then null else jsonb_build_object(
                'status', v_print.status,
                'requested_copies', v_print.requested_copies,
                'note', v_print.note
            ) end
        );
    end if;

    update public.photo_sessions
    set status = case when status in ('granted', 'capturing') then 'syncing' else status end,
        capture_started_at = coalesce(capture_started_at, v_now)
    where id = v_session.id;

    return jsonb_build_object(
        'ok', true,
        'complete', false,
        'order_code', v_order.code,
        'session_code', v_session.code,
        'link_issued', false,
        'link_already_exists', false,
        'link_recovered', false,
        'session_status', case when v_session.status in ('granted', 'capturing') then 'syncing' else v_session.status end,
        'collection_id', v_col.id,
        'required_files', v_prog.required_files,
        'stored_files', v_prog.stored_files,
        'missing_slots', coalesce(v_prog.missing_slots, array[]::text[]),
        'expires_at', v_prog.expires_at,
        'print_job', case when v_print.id is null then null else jsonb_build_object(
            'status', v_print.status,
            'requested_copies', v_print.requested_copies,
            'note', v_print.note
        ) end
    );
end $$;

create or replace function public.kiosk_handoff_recovery(
    p_token_hash text,
    p_session_code text,
    p_issue text default 'awaiting_kiosk'
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_session public.photo_sessions%rowtype;
    v_col public.photo_collections%rowtype;
    v_now timestamptz := clock_timestamp();
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    if p_issue not in ('awaiting_kiosk', 'local_copy_lost') then
        return jsonb_build_object('ok', false, 'error', 'invalid_issue');
    end if;

    select * into v_session
    from public.photo_sessions
    where code = trim(coalesce(p_session_code, ''))
      and booth_id = (v_ctx ->> 'booth_id')::uuid
    for update;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'session_not_found');
    end if;

    select * into v_col from public.photo_collections where session_id = v_session.id for update;
    if v_col.expired_cleaned_at is not null or (v_col.expires_at is not null and v_col.expires_at <= v_now) then
        return jsonb_build_object('ok', false, 'error', 'collection_expired');
    end if;

    if v_col.first_completed_at is null or exists (
        select 1 from public.media_files where collection_id = v_col.id and state <> 'stored'
    ) then
        update public.photo_collections
        set recovery_issue = p_issue
        where id = v_col.id;
    end if;

    update public.photo_sessions
    set status = 'completed',
        capture_started_at = coalesce(capture_started_at, v_now),
        completed_at = coalesce(completed_at, v_now)
    where id = v_session.id and status <> 'cancelled';

    return jsonb_build_object(
        'ok', true,
        'session_code', v_session.code,
        'collection_id', v_col.id,
        'recovery_issue', p_issue
    );
end $$;

create or replace function public.kiosk_mark_media_missing(
    p_collection_id uuid,
    p_slot text
)
returns void
language plpgsql security definer set search_path = '' as $$
begin
    update public.media_files m
    set state = 'missing'
    from public.photo_collections pc
    where m.collection_id = pc.id
      and pc.id = p_collection_id
      and pc.expired_cleaned_at is null
      and (pc.expires_at is null or pc.expires_at > clock_timestamp())
      and m.slot = trim(coalesce(p_slot, ''))
      and m.state = 'stored';
end $$;

create or replace function public.gallery_resolve_token(p_token_hash text)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_link public.download_links%rowtype;
    v_col public.photo_collections%rowtype;
    v_sess public.photo_sessions%rowtype;
    v_ord public.service_orders%rowtype;
    v_pkg public.packages%rowtype;
    v_flt public.camera_filters%rowtype;
    v_booth public.booths%rowtype;
    v_branch public.branches%rowtype;
    v_prog public.collection_progress%rowtype;
    v_files jsonb;
    v_now timestamptz := clock_timestamp();
begin
    if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then
        return jsonb_build_object('state', 'invalid');
    end if;

    select * into v_link
    from public.download_links
    where token_hash = p_token_hash;
    if not found then
        return jsonb_build_object('state', 'invalid');
    end if;

    select * into v_col from public.photo_collections where id = v_link.collection_id;
    select * into v_sess from public.photo_sessions where id = v_col.session_id;
    select * into v_ord from public.service_orders where id = v_sess.order_id;
    select * into v_pkg from public.packages where id = v_ord.package_id;
    select * into v_flt from public.camera_filters where id = v_ord.camera_filter_id;
    select * into v_booth from public.booths where id = v_sess.booth_id;
    select * into v_branch from public.branches where id = v_sess.branch_id;
    select * into v_prog from public.collection_progress where id = v_col.id;

    if v_link.revoked_at is not null then
        return jsonb_build_object(
            'state', 'revoked',
            'order_code', v_ord.code,
            'session_code', v_sess.code,
            'branch_name', v_branch.name
        );
    end if;

    if v_link.expires_at <= v_now or v_col.expired_cleaned_at is not null then
        return jsonb_build_object(
            'state', 'expired',
            'order_code', v_ord.code,
            'session_code', v_sess.code,
            'branch_name', v_branch.name,
            'expires_at', v_link.expires_at
        );
    end if;

    if v_prog.status <> 'complete' then
        return jsonb_build_object(
            'state', 'incomplete',
            'collection_id', v_col.id,
            'order_code', v_ord.code,
            'session_code', v_sess.code,
            'branch_name', v_branch.name,
            'booth_name', coalesce(v_booth.display_name, 'Máy chụp ' || v_booth.code),
            'stored_files', v_prog.stored_files,
            'required_files', v_prog.required_files,
            'missing_slots', coalesce(v_prog.missing_slots, array[]::text[]),
            'recovery_issue', v_col.recovery_issue
        );
    end if;

    select coalesce(jsonb_agg(
        jsonb_build_object(
            'position', m.position,
            'slot', m.slot,
            'bucket', m.bucket,
            'object_path', m.object_path,
            'mime_type', m.mime_type,
            'byte_size', m.byte_size,
            'sha256', m.sha256
        ) order by m.position
    ), '[]'::jsonb)
    into v_files
    from public.media_files m
    where m.collection_id = v_col.id
      and m.state = 'stored';

    return jsonb_build_object(
        'state', 'ready',
        'collection_id', v_col.id,
        'order_code', v_ord.code,
        'session_code', v_sess.code,
        'branch_name', v_branch.name,
        'booth_name', coalesce(v_booth.display_name, 'Máy chụp ' || v_booth.code),
        'camera_name', coalesce(v_ord.filter_name_snapshot, v_flt.name, 'Classic'),
        'frame_name', coalesce(v_ord.package_name_snapshot, v_pkg.name, ''),
        'frame_color', v_col.frame_color,
        'caption', v_col.caption,
        'capture_started_at', v_sess.capture_started_at,
        'issued_at', v_sess.issued_at,
        'expires_at', v_link.expires_at,
        'required_files', v_prog.required_files,
        'files', v_files
    );
end $$;

create or replace function public.cleanup_mark_collection_cleaned(p_collection_id uuid)
returns void
language plpgsql security definer set search_path = '' as $$
declare
    v_col public.photo_collections%rowtype;
    v_now timestamptz := clock_timestamp();
begin
    select * into v_col
    from public.photo_collections
    where id = p_collection_id
    for update;

    if not found or v_col.expires_at is null or v_col.expires_at > v_now then
        return;
    end if;

    update public.photo_collections
    set expired_cleaned_at = coalesce(expired_cleaned_at, v_now)
    where id = v_col.id;
end $$;

create or replace function public.get_customer_collection_detail(
    site uuid,
    p_collection_id uuid
)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_col public.photo_collections%rowtype;
    v_sess public.photo_sessions%rowtype;
    v_ord public.service_orders%rowtype;
    v_booth public.booths%rowtype;
    v_prog public.collection_progress%rowtype;
    v_attempts jsonb;
    v_files jsonb;
    v_print jsonb;
    v_link jsonb;
    v_audits jsonb;
begin
    if not exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.branch_id = site
          and m.user_id = auth.uid()
          and not m.locked
          and not coalesce(a.locked, false)
          and (m.role in ('owner', 'manager') or (m.role = 'staff' and m.photo_support))
    ) then
        raise exception 'Access denied' using errcode = '42501';
    end if;

    select * into v_col
    from public.photo_collections
    where id = p_collection_id and branch_id = site;
    if not found then
        return jsonb_build_object('found', false);
    end if;

    select * into v_sess from public.photo_sessions where id = v_col.session_id;
    select * into v_ord from public.service_orders where id = v_sess.order_id;
    select * into v_booth from public.booths where id = v_sess.booth_id;
    select * into v_prog from public.collection_progress where id = v_col.id;

    select coalesce(jsonb_agg(
        jsonb_build_object(
            'merchant_reference', pa.merchant_reference,
            'provider_reference', pa.provider_reference,
            'amount_vnd', pa.amount_vnd,
            'status', pa.status,
            'paid_at', pa.paid_at,
            'provider_bank_code', pa.provider_bank_code
        ) order by pa.created_at desc
    ), '[]'::jsonb)
    into v_attempts
    from public.payment_attempts pa
    where pa.order_id = v_ord.id;

    select coalesce(jsonb_agg(
        jsonb_build_object(
            'position', m.position,
            'slot', m.slot,
            'state', m.state,
            'object_path', m.object_path,
            'mime_type', m.mime_type,
            'byte_size', m.byte_size,
            'sha256', m.sha256,
            'verified_at', m.verified_at
        ) order by m.position
    ), '[]'::jsonb)
    into v_files
    from public.media_files m
    where m.collection_id = v_col.id;

    select jsonb_build_object(
        'status', pj.status,
        'requested_copies', pj.requested_copies,
        'note', pj.note,
        'created_at', pj.created_at
    )
    into v_print
    from public.print_jobs pj
    where pj.session_id = v_sess.id and pj.kind = 'initial'
    limit 1;

    select jsonb_build_object(
        'id', dl.id,
        'issued_at', dl.issued_at,
        'expires_at', dl.expires_at,
        'revoked_at', dl.revoked_at
    )
    into v_link
    from public.download_links dl
    where dl.collection_id = v_col.id
    order by dl.issued_at desc
    limit 1;

    select coalesce(jsonb_agg(
        jsonb_build_object(
            'actor_email', u.email,
            'event', al.event,
            'reason', al.reason,
            'verification_method', al.verification_method,
            'verification_note', al.verification_note,
            'recorded_at', al.recorded_at
        ) order by al.recorded_at desc
    ), '[]'::jsonb)
    into v_audits
    from public.audit_logs al
    join auth.users u on u.id = al.actor_id
    where al.collection_id = v_col.id;

    return jsonb_build_object(
        'found', true,
        'collection_id', v_col.id,
        'order_code', v_ord.code,
        'amount_vnd', v_ord.amount_vnd,
        'print_copies', v_ord.print_copies,
        'package_name', coalesce(v_ord.package_name_snapshot, ''),
        'filter_name', coalesce(v_ord.filter_name_snapshot, ''),
        'session_code', v_sess.code,
        'session_status', v_sess.status,
        'issued_at', v_sess.issued_at,
        'capture_started_at', v_sess.capture_started_at,
        'completed_at', v_sess.completed_at,
        'booth_code', v_booth.code,
        'booth_name', coalesce(v_booth.display_name, 'Máy chụp ' || v_booth.code),
        'first_completed_at', v_col.first_completed_at,
        'expires_at', v_col.expires_at,
        'expired_cleaned_at', v_col.expired_cleaned_at,
        'recovery_issue', v_col.recovery_issue,
        'stored_files', v_prog.stored_files,
        'required_files', v_prog.required_files,
        'missing_slots', coalesce(v_prog.missing_slots, array[]::text[]),
        'progress_status', v_prog.status,
        'payment_attempts', v_attempts,
        'files', v_files,
        'print_job', v_print,
        'latest_link', v_link,
        'audit_logs', v_audits
    );
end $$;

create or replace function public.mark_collection_recovery_issue(
    site uuid,
    p_collection_id uuid,
    p_issue text
)
returns void
language plpgsql security definer set search_path = '' as $$
declare
    v_col public.photo_collections%rowtype;
begin
    if not exists (
        select 1 from public.branch_memberships m
        left join public.employee_accounts a on a.user_id = m.user_id
        where m.branch_id = site
          and m.user_id = auth.uid()
          and not m.locked
          and not coalesce(a.locked, false)
          and (m.role in ('owner', 'manager') or (m.role = 'staff' and m.photo_support))
    ) then
        raise exception 'Access denied' using errcode = '42501';
    end if;
    if p_issue not in ('awaiting_kiosk', 'local_copy_lost') then
        raise exception 'Invalid recovery issue';
    end if;

    select * into v_col
    from public.photo_collections
    where id = p_collection_id and branch_id = site
    for update;
    if not found then
        raise exception 'Collection not found';
    end if;

    if v_col.expired_cleaned_at is not null or (v_col.expires_at is not null and v_col.expires_at <= clock_timestamp()) then
        raise exception 'Collection has expired';
    end if;

    update public.photo_collections
    set recovery_issue = p_issue
    where id = v_col.id;
end $$;

revoke all on function public.get_customer_collection_detail(uuid, uuid) from public, anon, authenticated;
grant execute on function public.get_customer_collection_detail(uuid, uuid) to authenticated;
revoke all on function public.mark_collection_recovery_issue(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.mark_collection_recovery_issue(uuid, uuid, text) to authenticated;

do $$
declare
    sig text;
begin
    foreach sig in array array[
        'public.kiosk_get_session_progress(text,text)',
        'public.kiosk_prepare_upload_slot(text,text,text,text)',
        'public.kiosk_confirm_media_upload(text,text,text,text,bigint,text)',
        'public.kiosk_finalize_session(text,text,text,text,text,boolean,boolean)',
        'public.kiosk_handoff_recovery(text,text,text)',
        'public.kiosk_mark_media_missing(uuid,text)',
        'public.gallery_resolve_token(text)',
        'public.cleanup_mark_collection_cleaned(uuid)'
    ] loop
        execute format('revoke all on function %s from public, anon, authenticated', sig);
        if exists (select 1 from pg_roles where rolname = 'service_role') then
            execute format('grant execute on function %s to service_role', sig);
        end if;
    end loop;
end $$;


-- ===== migrations/004_phase5_operations.sql =====
-- Phase 5 incremental migration: branch/booth/device operations, UC04 incident lifecycle,
-- warehouse inventory & accessories (with concurrency locks), print-job supply deduction,
-- private media-library bucket/folders/assets, and Phase 4 concurrent upload claim hardening.
-- Non-destructive & idempotent: safe to run on an initialized Supabase database after 003_phase4_hardening.sql.
-- ============================================================================
-- 1. Schema extensions & new operational tables
-- ============================================================================

-- 1.1 Branches: operating info & status
alter table public.branches
    add column if not exists address text not null default '',
    add column if not exists phone text not null default '',
    add column if not exists operating_status text not null default 'active',
    add column if not exists updated_at timestamptz not null default now();

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.branches'::regclass
          and conname = 'branches_operating_status_check'
    ) then
        alter table public.branches
            add constraint branches_operating_status_check
            check (operating_status in ('active', 'maintenance', 'closed'));
    end if;
end $$;

-- 1.2 Booths (shootingRooms + Kiosk): room details & in-machine supply counters
alter table public.booths
    add column if not exists concept text not null default '',
    add column if not exists description text not null default '',
    add column if not exists paper_remaining integer not null default 100,
    add column if not exists ink_remaining_percent smallint not null default 100,
    add column if not exists min_paper_required integer not null default 8,
    add column if not exists min_ink_required smallint not null default 5,
    add column if not exists paper_per_copy integer not null default 1,
    add column if not exists ink_percent_per_copy numeric(5,2) not null default 0,
    add column if not exists updated_at timestamptz not null default now();

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.booths'::regclass
          and conname = 'booths_supplies_check'
    ) then
        alter table public.booths
            add constraint booths_supplies_check
            check (
                paper_remaining >= 0
                and ink_remaining_percent between 0 and 100
                and min_paper_required >= 0
                and min_ink_required between 0 and 100
                and paper_per_copy >= 1
                and ink_percent_per_copy >= 0 and ink_percent_per_copy <= 10
            );
    end if;
end $$;

-- 1.3 Booth devices (cameras, printers, lighting, screens)
create table if not exists public.booth_devices (
    id uuid primary key default gen_random_uuid(),
    branch_id uuid not null references public.branches,
    booth_id uuid,
    foreign key (booth_id, branch_id) references public.booths (id, branch_id),
    code text not null unique,
    name text not null,
    device_type text not null check (device_type in ('camera', 'printer', 'lighting', 'screen', 'other')),
    serial_number text unique,
    status text not null default 'ready' check (status in ('ready', 'maintenance', 'faulty', 'retired')),
    technical_note text not null default '',
    purchased_at date,
    activated_at date,
    retired_at date,
    updated_at timestamptz not null default now()
);

create index if not exists booth_devices_branch_booth_idx
    on public.booth_devices (branch_id, booth_id);
create index if not exists booth_devices_filter_idx
    on public.booth_devices (branch_id, device_type, status);

-- 1.4 UC04 Booth incidents: workflow state, assignee, order impact link, dedupe key
alter table public.booth_incidents
    add column if not exists branch_id uuid references public.branches,
    add column if not exists device_id uuid references public.booth_devices,
    add column if not exists order_id uuid references public.service_orders,
    add column if not exists status text not null default 'open',
    add column if not exists severity text not null default 'medium',
    add column if not exists dedupe_key text,
    add column if not exists assigned_to uuid references auth.users,
    add column if not exists assigned_at timestamptz,
    add column if not exists resolved_by uuid references auth.users,
    add column if not exists resolution_note text not null default '',
    add column if not exists updated_at timestamptz not null default now();

update public.booth_incidents bi
set branch_id = b.branch_id,
    status = case when bi.resolved_at is not null then 'resolved' else bi.status end
from public.booths b
where bi.booth_id = b.id
  and (bi.branch_id is null or (bi.resolved_at is not null and bi.status = 'open'));

alter table public.booth_incidents
    alter column branch_id set not null;

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.booth_incidents'::regclass
          and conname = 'booth_incidents_workflow_check'
    ) then
        alter table public.booth_incidents
            add constraint booth_incidents_workflow_check
            check (
                status in ('open', 'in_progress', 'escalated', 'resolved')
                and severity in ('low', 'medium', 'high', 'critical')
            );
    end if;
end $$;

create unique index if not exists booth_incidents_active_dedupe_idx
    on public.booth_incidents (booth_id, dedupe_key)
    where status in ('open', 'in_progress', 'escalated') and dedupe_key is not null;

create index if not exists booth_incidents_branch_status_idx
    on public.booth_incidents (branch_id, status, opened_at desc);

-- 1.5 Device maintenance & inspection logs
create table if not exists public.device_maintenance_logs (
    id uuid primary key default gen_random_uuid(),
    branch_id uuid not null references public.branches,
    booth_id uuid not null references public.booths,
    device_id uuid references public.booth_devices,
    incident_id uuid references public.booth_incidents,
    actor_id uuid not null references auth.users,
    action_type text not null check (action_type in (
        'inspection', 'status_change', 'incident_opened', 'incident_claimed',
        'incident_updated', 'incident_resolved', 'supplies_loaded'
    )),
    previous_status text,
    new_status text,
    paper_remaining integer,
    ink_remaining_percent smallint,
    note text not null,
    recorded_at timestamptz not null default now()
);

create index if not exists maintenance_logs_branch_time_idx
    on public.device_maintenance_logs (branch_id, recorded_at desc);

-- 1.6 Inventory items, atomic branch balances, immutable stock movements & accessory units
alter table public.inventory_items
    add column if not exists item_type text not null default 'consumable',
    add column if not exists category_name text not null default '',
    add column if not exists specification text not null default '',
    add column if not exists tracking_method text not null default 'quantity',
    add column if not exists is_active boolean not null default true,
    add column if not exists updated_at timestamptz not null default now();

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.inventory_items'::regclass
          and conname = 'inventory_items_type_tracking_check'
    ) then
        alter table public.inventory_items
            add constraint inventory_items_type_tracking_check
            check (
                item_type in ('consumable', 'accessory')
                and tracking_method in ('quantity', 'unit')
            );
    end if;
end $$;

create table if not exists public.branch_inventories (
    id uuid primary key default gen_random_uuid(),
    branch_id uuid not null references public.branches,
    item_id uuid not null references public.inventory_items,
    quantity_on_hand integer not null default 0 check (quantity_on_hand >= 0),
    damaged_quantity integer not null default 0 check (damaged_quantity >= 0),
    minimum_quantity integer not null default 0 check (minimum_quantity >= 0),
    updated_at timestamptz not null default now(),
    unique (branch_id, item_id)
);

-- Backfill balances from any pre-existing Phase 1/2 stock_movements.
insert into public.branch_inventories (branch_id, item_id, quantity_on_hand)
select sm.branch_id, sm.item_id, greatest(coalesce(sum(sm.delta), 0)::integer, 0)
from public.stock_movements sm
group by sm.branch_id, sm.item_id
on conflict (branch_id, item_id) do nothing;

-- Replace narrow Phase 1 checks on stock_movements so damaged-only/stocktake/booth_load fit cleanly.
do $$
declare
    c record;
begin
    for c in
        select conname
        from pg_constraint
        where conrelid = 'public.stock_movements'::regclass
          and contype = 'c'
          and (
              pg_get_constraintdef(oid) like '%reason%'
              or pg_get_constraintdef(oid) like '%delta%'
          )
    loop
        execute format('alter table public.stock_movements drop constraint if exists %I', c.conname);
    end loop;
end $$;

alter table public.stock_movements
    add column if not exists damaged_delta integer not null default 0,
    add column if not exists quantity_before integer,
    add column if not exists quantity_after integer,
    add column if not exists note text not null default '',
    add column if not exists booth_id uuid references public.booths,
    add column if not exists print_job_id uuid references public.print_jobs,
    add column if not exists idempotency_key text;

create unique index if not exists stock_movements_idempotency_idx
    on public.stock_movements (idempotency_key)
    where idempotency_key is not null;

alter table public.stock_movements
    add constraint stock_movements_reason_check
    check (reason in ('opening', 'receipt', 'usage', 'adjustment', 'stocktake', 'damaged', 'booth_load', 'print_consumption'));

alter table public.stock_movements
    add constraint stock_movements_delta_check
    check (delta <> 0 or damaged_delta <> 0);

create or replace function public.prevent_stock_movement_mutation()
returns trigger
language plpgsql
set search_path = '' as $$
begin
    raise exception 'Stock movements are immutable; create an adjustment entry instead.';
end $$;

drop trigger if exists stock_movements_immutable on public.stock_movements;
create trigger stock_movements_immutable
    before update or delete on public.stock_movements
    for each row execute function public.prevent_stock_movement_mutation();

create table if not exists public.accessory_units (
    id uuid primary key default gen_random_uuid(),
    item_id uuid not null references public.inventory_items,
    branch_id uuid not null references public.branches,
    accessory_code text not null unique,
    status text not null default 'available' check (status in ('available', 'in_use', 'damaged', 'retired')),
    condition_note text not null default '',
    acquired_at date,
    retired_at date check (retired_at is null or acquired_at is null or retired_at >= acquired_at),
    updated_at timestamptz not null default now()
);

create index if not exists accessory_units_branch_item_idx
    on public.accessory_units (branch_id, item_id, status);

-- 1.7 Print jobs linkage
alter table public.print_jobs
    add column if not exists branch_id uuid references public.branches,
    add column if not exists booth_id uuid references public.booths,
    add column if not exists device_id uuid references public.booth_devices,
    add column if not exists printed_copies integer not null default 0,
    add column if not exists wasted_copies integer not null default 0,
    add column if not exists error_description text not null default '',
    add column if not exists confirmed_by uuid references auth.users,
    add column if not exists completed_at timestamptz,
    add column if not exists supplies_deducted boolean not null default false,
    add column if not exists updated_at timestamptz not null default now();

update public.print_jobs pj
set branch_id = ps.branch_id,
    booth_id = ps.booth_id
from public.photo_sessions ps
where pj.session_id = ps.id
  and (pj.branch_id is null or pj.booth_id is null);

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.print_jobs'::regclass
          and conname = 'print_jobs_result_check'
    ) then
        alter table public.print_jobs
            add constraint print_jobs_result_check
            check (printed_copies >= 0 and printed_copies <= requested_copies and wasted_copies >= 0);
    end if;
end $$;

create index if not exists print_jobs_branch_status_idx
    on public.print_jobs (branch_id, status, created_at desc);

-- 1.8 Media library folders, extended media_assets & dedicated private bucket `media-library`
create table if not exists public.media_folders (
    id uuid primary key default gen_random_uuid(),
    branch_id uuid not null references public.branches,
    parent_folder_id uuid references public.media_folders,
    name text not null,
    description text not null default '',
    created_by uuid references auth.users,
    created_at timestamptz not null default now()
);

create unique index if not exists media_folders_root_name_idx
    on public.media_folders (branch_id, lower(name))
    where parent_folder_id is null;

create unique index if not exists media_folders_child_name_idx
    on public.media_folders (branch_id, parent_folder_id, lower(name))
    where parent_folder_id is not null;

alter table public.media_assets
    add column if not exists folder_id uuid references public.media_folders,
    add column if not exists material_code text,
    add column if not exists description text not null default '',
    add column if not exists file_name text not null default '',
    add column if not exists mime_type text not null default 'application/octet-stream',
    add column if not exists byte_size bigint not null default 0,
    add column if not exists sha256 text,
    add column if not exists status text not null default 'active',
    add column if not exists created_by uuid references auth.users,
    add column if not exists updated_by uuid references auth.users,
    add column if not exists created_at timestamptz not null default now(),
    add column if not exists updated_at timestamptz not null default now();

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.media_assets'::regclass
          and conname = 'media_assets_phase5_check'
    ) then
        alter table public.media_assets
            add constraint media_assets_phase5_check
            check (byte_size >= 0 and status in ('active', 'archived'));
    end if;
end $$;

-- Ensure dedicated private bucket `media-library` exists and stays completely separate from `customer-photos`.
insert into storage.buckets (id, name, public)
values ('media-library', 'media-library', false)
on conflict (id) do nothing;

do $$
begin
    if not exists (select 1 from storage.buckets where id = 'media-library' and not public) then
        raise exception 'media-library must be private';
    end if;
end $$;

drop policy if exists photorain_private_media_library on storage.objects;
create policy photorain_private_media_library
    on storage.objects as restrictive for all to anon, authenticated
    using (bucket_id <> 'media-library')
    with check (bucket_id <> 'media-library');

-- 1.9 Operational audit logs (keeps Phase 4 public.audit_logs constraints untouched)
create table if not exists public.operational_audit_logs (
    id uuid primary key default gen_random_uuid(),
    branch_id uuid not null references public.branches,
    actor_id uuid not null references auth.users,
    entity_type text not null,
    entity_id text not null,
    action text not null,
    detail jsonb not null default '{}'::jsonb,
    recorded_at timestamptz not null default now()
);

create index if not exists op_audit_branch_time_idx
    on public.operational_audit_logs (branch_id, recorded_at desc);

-- 1.10 Phase 4 concurrency hardening on media_files (prevents simultaneous different-file upload races)
alter table public.media_files
    add column if not exists pending_sha256 text,
    add column if not exists pending_claimed_at timestamptz;

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.media_files'::regclass
          and conname = 'media_files_pending_sha_check'
    ) then
        alter table public.media_files
            add constraint media_files_pending_sha_check
            check (pending_sha256 is null or pending_sha256 ~ '^[0-9a-f]{64}$');
    end if;
end $$;

-- Lock down all new tables under RLS.
do $$
declare
    t text;
begin
    foreach t in array array[
        'booth_devices',
        'device_maintenance_logs',
        'branch_inventories',
        'accessory_units',
        'media_folders',
        'operational_audit_logs'
    ] loop
        execute format('alter table public.%I enable row level security', t);
        execute format('revoke all on public.%I from public, anon, authenticated', t);
    end loop;
end $$;

-- ============================================================================
-- 2. Phase 3 & 4 RPC refinements (eligibility gates & upload concurrency claim)
-- ============================================================================

create or replace function public.kiosk_create_order(
    p_token_hash text,
    p_filter_code text,
    p_package_code text,
    p_print_copies smallint,
    p_order_code text,
    p_merchant_ref text,
    p_expire_minutes integer default 15
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_branch public.branches%rowtype;
    v_booth public.booths%rowtype;
    v_filter public.camera_filters%rowtype;
    v_pkg public.packages%rowtype;
    v_price public.package_prices%rowtype;
    v_amount integer;
    v_now timestamptz := clock_timestamp();
    v_expires timestamptz;
    v_order_id uuid;
    v_expire_mins integer := greatest(1, least(coalesce(p_expire_minutes, 15), 60));
    v_needed_paper integer;
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select * into v_branch from public.branches where id = (v_ctx ->> 'branch_id')::uuid;
    if v_branch.operating_status <> 'active' then
        return jsonb_build_object('ok', false, 'error', 'branch_unavailable', 'operating_status', v_branch.operating_status);
    end if;

    select * into v_booth
    from public.booths
    where id = (v_ctx ->> 'booth_id')::uuid
    for update;

    if v_booth.operational_status <> 'ready' then
        return jsonb_build_object('ok', false, 'error', 'booth_unavailable', 'operational_status', v_booth.operational_status);
    end if;

    if exists (
        select 1 from public.photo_sessions
        where booth_id = v_booth.id and status in ('granted', 'capturing', 'syncing')
    ) then
        return jsonb_build_object('ok', false, 'error', 'booth_busy');
    end if;

    -- Check critical booth devices (camera / printer).
    if exists (
        select 1 from public.booth_devices
        where booth_id = v_booth.id
          and device_type in ('camera', 'printer')
          and status in ('faulty', 'maintenance')
    ) then
        return jsonb_build_object('ok', false, 'error', 'booth_device_unavailable');
    end if;

    select * into v_filter
    from public.camera_filters
    where code = trim(coalesce(p_filter_code, '')) and is_active;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'invalid_filter');
    end if;

    select * into v_pkg
    from public.packages
    where (code = trim(coalesce(p_package_code, '')) or frame_code = trim(coalesce(p_package_code, '')))
      and is_active;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'invalid_package');
    end if;

    select * into v_price
    from public.package_prices
    where package_id = v_pkg.id
      and is_active
      and effective_from <= v_now
      and (effective_to is null or effective_to > v_now)
    order by effective_from desc
    limit 1;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'price_not_configured');
    end if;

    if p_print_copies is null or p_print_copies < v_pkg.included_copies or p_print_copies > v_pkg.max_copies then
        return jsonb_build_object(
            'ok', false,
            'error', 'invalid_print_copies',
            'min', v_pkg.included_copies,
            'max', v_pkg.max_copies
        );
    end if;

    -- Check physical paper/ink sufficiency in the machine before accepting a new order.
    v_needed_paper := greatest(p_print_copies * v_booth.paper_per_copy, v_booth.min_paper_required);
    if v_booth.paper_remaining < v_needed_paper or v_booth.ink_remaining_percent < v_booth.min_ink_required then
        return jsonb_build_object(
            'ok', false,
            'error', 'booth_supplies_low',
            'paper_remaining', v_booth.paper_remaining,
            'ink_remaining_percent', v_booth.ink_remaining_percent
        );
    end if;

    if p_order_code is null or trim(p_order_code) = '' or p_merchant_ref is null or trim(p_merchant_ref) = '' then
        return jsonb_build_object('ok', false, 'error', 'invalid_reference');
    end if;

    v_amount := v_price.base_price_vnd + greatest(p_print_copies - v_pkg.included_copies, 0) * v_price.extra_copy_price_vnd;
    v_expires := v_now + make_interval(mins => v_expire_mins);

    insert into public.service_orders (
        code, branch_id, booth_id, package_id, amount_vnd, print_copies, created_at,
        status, camera_filter_id, price_id,
        package_code_snapshot, package_name_snapshot, frame_code_snapshot,
        filter_code_snapshot, filter_name_snapshot,
        base_price_vnd, included_copies_snapshot, extra_copy_price_vnd,
        capture_count_snapshot, deliver_shots_snapshot, expires_at
    ) values (
        trim(p_order_code), v_booth.branch_id, v_booth.id, v_pkg.id, v_amount, p_print_copies, v_now,
        'pending_payment', v_filter.id, v_price.id,
        v_pkg.code, v_pkg.name, coalesce(v_pkg.frame_code, v_pkg.code),
        v_filter.code, v_filter.name,
        v_price.base_price_vnd, v_pkg.included_copies, v_price.extra_copy_price_vnd,
        v_pkg.capture_count, v_pkg.deliver_shots, v_expires
    )
    returning id into v_order_id;

    insert into public.payment_attempts (
        order_id, merchant_reference, amount_vnd, status, provider, created_at, expires_at, updated_at
    ) values (
        v_order_id, trim(p_merchant_ref), v_amount, 'pending', 'vnpay', v_now, v_expires, v_now
    );

    return jsonb_build_object(
        'ok', true,
        'order_id', v_order_id,
        'order_code', trim(p_order_code),
        'merchant_reference', trim(p_merchant_ref),
        'amount_vnd', v_amount,
        'print_copies', p_print_copies,
        'expires_at', v_expires,
        'package_code', v_pkg.code,
        'package_name', v_pkg.name,
        'frame_code', coalesce(v_pkg.frame_code, v_pkg.code),
        'filter_code', v_filter.code,
        'filter_name', v_filter.name,
        'booth_code', v_booth.code,
        'booth_name', coalesce(v_booth.display_name, 'Máy chụp ' || v_booth.code),
        'branch_name', v_ctx ->> 'branch_name'
    );
end $$;

create or replace function public.kiosk_prepare_upload_slot(
    p_token_hash text,
    p_session_code text,
    p_slot text,
    p_sha256 text default null
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_session public.photo_sessions%rowtype;
    v_order_status text;
    v_col public.photo_collections%rowtype;
    v_file public.media_files%rowtype;
    v_now timestamptz := clock_timestamp();
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select * into v_session
    from public.photo_sessions
    where code = trim(coalesce(p_session_code, ''))
      and booth_id = (v_ctx ->> 'booth_id')::uuid;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'session_not_found');
    end if;

    if v_session.status = 'cancelled' then
        return jsonb_build_object('ok', false, 'error', 'session_cancelled');
    end if;

    select status into v_order_status from public.service_orders where id = v_session.order_id;
    if v_order_status <> 'paid' then
        return jsonb_build_object('ok', false, 'error', 'order_not_paid');
    end if;

    select * into v_col from public.photo_collections where session_id = v_session.id;
    if v_col.expired_cleaned_at is not null or (v_col.expires_at is not null and v_col.expires_at <= v_now) then
        return jsonb_build_object('ok', false, 'error', 'collection_expired');
    end if;

    -- Lock the slot row FOR UPDATE and atomically claim pending_sha256 so two concurrent
    -- uploads carrying different bytes cannot race past prepare before Storage upload.
    select * into v_file
    from public.media_files
    where collection_id = v_col.id
      and slot = trim(coalesce(p_slot, ''))
    for update;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'slot_not_entitled');
    end if;

    if v_file.state = 'stored' and p_sha256 is not null and v_file.sha256 is not null and v_file.sha256 <> p_sha256 then
        return jsonb_build_object('ok', false, 'error', 'slot_already_stored');
    end if;
    if v_file.state = 'missing' and p_sha256 is not null and v_file.sha256 is not null and v_file.sha256 <> p_sha256 then
        return jsonb_build_object('ok', false, 'error', 'slot_checksum_mismatch');
    end if;

    if v_file.state = 'pending' and p_sha256 is not null and p_sha256 ~ '^[0-9a-f]{64}$' then
        if v_file.pending_sha256 is not null
           and v_file.pending_sha256 <> p_sha256
           and v_file.pending_claimed_at is not null
           and v_file.pending_claimed_at >= v_now - interval '2 minutes' then
            return jsonb_build_object('ok', false, 'error', 'slot_upload_conflict');
        end if;
        update public.media_files
        set pending_sha256 = p_sha256,
            pending_claimed_at = v_now
        where id = v_file.id;
    end if;

    return jsonb_build_object(
        'ok', true,
        'collection_id', v_col.id,
        'position', v_file.position,
        'slot', v_file.slot,
        'bucket', v_file.bucket,
        'object_path', v_file.object_path,
        'current_state', v_file.state,
        'current_sha256', v_file.sha256,
        'current_mime_type', v_file.mime_type,
        'current_byte_size', v_file.byte_size,
        'expires_at', v_col.expires_at
    );
end $$;

create or replace function public.kiosk_confirm_media_upload(
    p_token_hash text,
    p_session_code text,
    p_slot text,
    p_mime_type text,
    p_byte_size bigint,
    p_sha256 text
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_session public.photo_sessions%rowtype;
    v_order_status text;
    v_col public.photo_collections%rowtype;
    v_file public.media_files%rowtype;
    v_prog public.collection_progress%rowtype;
    v_now timestamptz := clock_timestamp();
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    if p_mime_type not in ('image/jpeg', 'image/png', 'image/webp') or p_byte_size is null or p_byte_size <= 0 then
        return jsonb_build_object('ok', false, 'error', 'invalid_media_metadata');
    end if;
    if p_sha256 is null or p_sha256 !~ '^[0-9a-f]{64}$' then
        return jsonb_build_object('ok', false, 'error', 'invalid_sha256');
    end if;

    select * into v_session
    from public.photo_sessions
    where code = trim(coalesce(p_session_code, ''))
      and booth_id = (v_ctx ->> 'booth_id')::uuid
    for update;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'session_not_found');
    end if;

    if v_session.status = 'cancelled' then
        return jsonb_build_object('ok', false, 'error', 'session_cancelled');
    end if;

    select status into v_order_status from public.service_orders where id = v_session.order_id;
    if v_order_status <> 'paid' then
        return jsonb_build_object('ok', false, 'error', 'order_not_paid');
    end if;

    select * into v_col
    from public.photo_collections
    where session_id = v_session.id
    for update;

    if v_col.expired_cleaned_at is not null or (v_col.expires_at is not null and v_col.expires_at <= v_now) then
        return jsonb_build_object('ok', false, 'error', 'collection_expired');
    end if;

    select * into v_file
    from public.media_files
    where collection_id = v_col.id
      and slot = trim(coalesce(p_slot, ''))
    for update;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'slot_not_entitled');
    end if;

    if v_file.state = 'stored' and v_file.sha256 is not null and v_file.sha256 <> p_sha256 then
        return jsonb_build_object('ok', false, 'error', 'slot_already_stored');
    end if;
    if v_file.state = 'missing' and v_file.sha256 is not null and v_file.sha256 <> p_sha256 then
        return jsonb_build_object('ok', false, 'error', 'slot_checksum_mismatch');
    end if;
    if v_file.state = 'pending'
       and v_file.pending_sha256 is not null
       and v_file.pending_sha256 <> p_sha256
       and v_file.pending_claimed_at is not null
       and v_file.pending_claimed_at >= v_now - interval '2 minutes' then
        return jsonb_build_object('ok', false, 'error', 'slot_upload_conflict');
    end if;

    if v_file.state <> 'stored' then
        update public.media_files
        set state = 'stored',
            mime_type = p_mime_type,
            byte_size = p_byte_size,
            sha256 = p_sha256,
            verified_at = v_now,
            pending_sha256 = null,
            pending_claimed_at = null
        where id = v_file.id;
    end if;

    select * into v_prog from public.collection_progress where id = v_col.id;

    return jsonb_build_object(
        'ok', true,
        'collection_id', v_col.id,
        'slot', trim(p_slot),
        'required_files', v_prog.required_files,
        'stored_files', v_prog.stored_files,
        'missing_slots', coalesce(v_prog.missing_slots, array[]::text[]),
        'progress_status', v_prog.status,
        'first_completed_at', v_prog.first_completed_at,
        'expires_at', v_prog.expires_at
    );
end $$;

create or replace function public.kiosk_finalize_session(
    p_token_hash text,
    p_session_code text,
    p_frame_color text,
    p_caption text,
    p_download_token_hash text,
    p_queue_print boolean default true,
    p_recover_lost_qr boolean default false
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_session public.photo_sessions%rowtype;
    v_order public.service_orders%rowtype;
    v_col public.photo_collections%rowtype;
    v_prog public.collection_progress%rowtype;
    v_print public.print_jobs%rowtype;
    v_printer_id uuid;
    v_now timestamptz := clock_timestamp();
    v_issue_ts timestamptz;
    v_color text;
    v_caption text;
    v_link_issued boolean := false;
    v_link_exists boolean := false;
    v_link_recovered boolean := false;
    v_link_count integer := 0;
    v_max_issued timestamptz;
    v_has_staff_reissue boolean := false;
    v_is_latest_booth_session boolean := false;
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select * into v_session
    from public.photo_sessions
    where code = trim(coalesce(p_session_code, ''))
      and booth_id = (v_ctx ->> 'booth_id')::uuid
    for update;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'session_not_found');
    end if;

    if v_session.status = 'cancelled' then
        return jsonb_build_object('ok', false, 'error', 'session_cancelled');
    end if;

    select * into v_order from public.service_orders where id = v_session.order_id;
    if v_order.status <> 'paid' then
        return jsonb_build_object('ok', false, 'error', 'order_not_paid');
    end if;

    select * into v_col
    from public.photo_collections
    where session_id = v_session.id
    for update;

    if v_col.expired_cleaned_at is not null or (v_col.expires_at is not null and v_col.expires_at <= v_now) then
        return jsonb_build_object('ok', false, 'error', 'collection_expired');
    end if;

    v_color := case when coalesce(p_frame_color, '') ~ '^#[0-9a-fA-F]{6}$' then p_frame_color else v_col.frame_color end;
    v_caption := left(coalesce(p_caption, v_col.caption, ''), 48);

    update public.photo_collections
    set frame_color = v_color,
        caption = v_caption
    where id = v_col.id;

    if coalesce(p_queue_print, true) and v_order.print_copies > 0 then
        select id into v_printer_id
        from public.booth_devices
        where booth_id = v_session.booth_id
          and device_type = 'printer'
          and status <> 'retired'
        order by updated_at desc
        limit 1;

        insert into public.print_jobs (
            session_id, branch_id, booth_id, device_id, kind, status, requested_copies, note, created_at
        )
        values (
            v_session.id,
            v_session.branch_id,
            v_session.booth_id,
            v_printer_id,
            'initial',
            'queued',
            v_order.print_copies,
            'Đã ghi nhận yêu cầu in (' || v_order.print_copies || ' bản) · chờ xác nhận thực tế',
            v_now
        )
        on conflict (session_id) where kind = 'initial' do nothing;
    end if;

    select * into v_print from public.print_jobs where session_id = v_session.id and kind = 'initial';
    select * into v_prog from public.collection_progress where id = v_col.id;

    if v_prog.status = 'complete' and v_prog.expires_at is not null then
        select count(*)::integer,
               max(issued_at),
               coalesce(bool_or(revoked_at is null), false)
        into v_link_count, v_max_issued, v_link_exists
        from public.download_links
        where collection_id = v_col.id;

        v_issue_ts := greatest(v_now, coalesce(v_max_issued, v_now));

        if not v_link_exists
           and p_download_token_hash is not null
           and p_download_token_hash ~ '^[0-9a-f]{64}$'
           and v_prog.expires_at > v_issue_ts then
            insert into public.download_links (collection_id, token_hash, issued_at, expires_at)
            values (v_col.id, p_download_token_hash, v_issue_ts, v_prog.expires_at);
            v_link_issued := true;
        elsif v_link_exists
           and coalesce(p_recover_lost_qr, false)
           and p_download_token_hash is not null
           and p_download_token_hash ~ '^[0-9a-f]{64}$'
           and v_prog.expires_at > v_issue_ts then
            select exists (
                select 1 from public.audit_logs
                where collection_id = v_col.id and event = 'gallery_link_reissued'
            ) into v_has_staff_reissue;

            select not exists (
                select 1 from public.photo_sessions ps2
                where ps2.booth_id = v_session.booth_id
                  and ps2.issued_at > v_session.issued_at
            ) into v_is_latest_booth_session;

            if not v_has_staff_reissue
               and v_link_count <= 2
               and v_max_issued >= v_now - interval '10 minutes'
               and v_is_latest_booth_session then
                update public.download_links
                set revoked_at = v_issue_ts
                where collection_id = v_col.id and revoked_at is null;

                insert into public.download_links (collection_id, token_hash, issued_at, expires_at)
                values (v_col.id, p_download_token_hash, v_issue_ts, v_col.expires_at);
                v_link_issued := true;
                v_link_recovered := true;
            end if;
        end if;

        update public.photo_sessions
        set status = 'completed',
            capture_started_at = coalesce(capture_started_at, v_now),
            completed_at = coalesce(completed_at, v_now)
        where id = v_session.id;

        return jsonb_build_object(
            'ok', true,
            'complete', true,
            'order_code', v_order.code,
            'session_code', v_session.code,
            'link_issued', v_link_issued,
            'link_already_exists', v_link_exists,
            'link_recovered', v_link_recovered,
            'session_status', 'completed',
            'collection_id', v_col.id,
            'required_files', v_prog.required_files,
            'stored_files', v_prog.stored_files,
            'missing_slots', array[]::text[],
            'expires_at', v_prog.expires_at,
            'print_job', case when v_print.id is null then null else jsonb_build_object(
                'status', v_print.status,
                'requested_copies', v_print.requested_copies,
                'note', v_print.note
            ) end
        );
    end if;

    update public.photo_sessions
    set status = case when status in ('granted', 'capturing') then 'syncing' else status end,
        capture_started_at = coalesce(capture_started_at, v_now)
    where id = v_session.id;

    return jsonb_build_object(
        'ok', true,
        'complete', false,
        'order_code', v_order.code,
        'session_code', v_session.code,
        'link_issued', false,
        'link_already_exists', false,
        'link_recovered', false,
        'session_status', case when v_session.status in ('granted', 'capturing') then 'syncing' else v_session.status end,
        'collection_id', v_col.id,
        'required_files', v_prog.required_files,
        'stored_files', v_prog.stored_files,
        'missing_slots', coalesce(v_prog.missing_slots, array[]::text[]),
        'expires_at', v_prog.expires_at,
        'print_job', case when v_print.id is null then null else jsonb_build_object(
            'status', v_print.status,
            'requested_copies', v_print.requested_copies,
            'note', v_print.note
        ) end
    );
end $$;

-- ============================================================================
-- 3. Authenticated RBAC Helper
-- ============================================================================

create or replace function public._require_branch_role(site uuid, allowed_roles text[])
returns text
language plpgsql security definer set search_path = '' as $$
declare
    v_role text;
begin
    if auth.uid() is null then
        raise exception 'Access denied' using errcode = '42501';
    end if;
    if exists (select 1 from public.employee_accounts where user_id = auth.uid() and locked) then
        raise exception 'Access denied' using errcode = '42501';
    end if;

    select m.role into v_role
    from public.branch_memberships m
    where m.branch_id = site
      and m.user_id = auth.uid()
      and not m.locked
      and m.role = any(allowed_roles);

    if not found then
        raise exception 'Access denied' using errcode = '42501';
    end if;
    return v_role;
end $$;

revoke all on function public._require_branch_role(uuid, text[]) from public, anon, authenticated;

-- ============================================================================
-- 4. Branches, Booths & Devices RPCs
-- ============================================================================

create or replace function public.list_managed_branches()
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
    if auth.uid() is null
       or exists (select 1 from public.employee_accounts where user_id = auth.uid() and locked) then
        raise exception 'Access denied' using errcode = '42501';
    end if;

    return coalesce((
        select jsonb_agg(
            jsonb_build_object(
                'id', b.id,
                'code', b.code,
                'name', b.name,
                'address', b.address,
                'phone', b.phone,
                'operating_status', b.operating_status,
                'role', m.role
            )
            order by b.name, b.code
        )
        from public.branch_memberships m
        join public.branches b on b.id = m.branch_id
        where m.user_id = auth.uid()
          and not m.locked
    ), '[]'::jsonb);
end $$;

create or replace function public.upsert_branch(
    p_branch_id uuid,
    p_code text,
    p_name text,
    p_address text default '',
    p_phone text default '',
    p_status text default 'active'
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_id uuid;
    v_code text := upper(trim(coalesce(p_code, '')));
    v_name text := trim(coalesce(p_name, ''));
begin
    if auth.uid() is null
       or exists (select 1 from public.employee_accounts where user_id = auth.uid() and locked) then
        raise exception 'Access denied' using errcode = '42501';
    end if;
    if v_code = '' or v_name = '' or p_status not in ('active', 'maintenance', 'closed') then
        raise exception 'Invalid branch payload';
    end if;

    if p_branch_id is not null then
        perform public._require_branch_role(p_branch_id, array['owner']);
        update public.branches
        set code = v_code,
            name = v_name,
            address = trim(coalesce(p_address, '')),
            phone = trim(coalesce(p_phone, '')),
            operating_status = p_status,
            updated_at = clock_timestamp()
        where id = p_branch_id
        returning id into v_id;
        if not found then
            raise exception 'Branch not found';
        end if;
    else
        if not exists (
            select 1 from public.branch_memberships m
            where m.user_id = auth.uid() and m.role = 'owner' and not m.locked
        ) then
            raise exception 'Access denied' using errcode = '42501';
        end if;
        insert into public.branches (code, name, address, phone, operating_status, updated_at)
        values (v_code, v_name, trim(coalesce(p_address, '')), trim(coalesce(p_phone, '')), p_status, clock_timestamp())
        returning id into v_id;

        insert into public.branch_memberships (user_id, branch_id, role, photo_support, locked)
        values (auth.uid(), v_id, 'owner', true, false)
        on conflict (user_id, branch_id) do nothing;
    end if;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (v_id, auth.uid(), 'branch', v_id::text, case when p_branch_id is null then 'created' else 'updated' end,
        jsonb_build_object('code', v_code, 'name', v_name, 'operating_status', p_status));

    return jsonb_build_object('ok', true, 'branch_id', v_id, 'code', v_code, 'operating_status', p_status);
end $$;

create or replace function public.upsert_booth(
    site uuid,
    p_booth_id uuid,
    p_code text,
    p_display_name text,
    p_concept text default '',
    p_description text default '',
    p_min_paper integer default 8,
    p_min_ink smallint default 5,
    p_paper_per_copy integer default 1,
    p_ink_per_copy numeric default 0
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_id uuid;
    v_code text := upper(trim(coalesce(p_code, '')));
    v_name text := trim(coalesce(p_display_name, ''));
begin
    perform public._require_branch_role(site, array['owner', 'manager']);
    if v_code = '' or v_name = '' or p_min_paper < 0 or p_min_ink < 0 or p_min_ink > 100
       or p_paper_per_copy < 1 or p_ink_per_copy < 0 or p_ink_per_copy > 10 then
        raise exception 'Invalid booth payload';
    end if;

    if p_booth_id is not null then
        update public.booths
        set code = v_code,
            display_name = v_name,
            concept = trim(coalesce(p_concept, '')),
            description = trim(coalesce(p_description, '')),
            min_paper_required = p_min_paper,
            min_ink_required = p_min_ink,
            paper_per_copy = p_paper_per_copy,
            ink_percent_per_copy = p_ink_per_copy,
            updated_at = clock_timestamp()
        where id = p_booth_id and branch_id = site
        returning id into v_id;
        if not found then
            raise exception 'Booth not found';
        end if;
    else
        insert into public.booths (
            branch_id, code, display_name, concept, description,
            operational_status, min_paper_required, min_ink_required, paper_per_copy, ink_percent_per_copy, updated_at
        ) values (
            site, v_code, v_name, trim(coalesce(p_concept, '')), trim(coalesce(p_description, '')),
            'ready', p_min_paper, p_min_ink, p_paper_per_copy, p_ink_per_copy, clock_timestamp()
        )
        returning id into v_id;
    end if;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'booth', v_id::text, case when p_booth_id is null then 'created' else 'updated' end,
        jsonb_build_object('code', v_code, 'display_name', v_name, 'concept', p_concept));

    return jsonb_build_object('ok', true, 'booth_id', v_id, 'code', v_code);
end $$;

create or replace function public.list_branch_operations_booths(
    site uuid,
    p_query text default null,
    p_status text default null
)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_q text := nullif(trim(coalesce(p_query, '')), '');
    v_st text := nullif(trim(coalesce(p_status, '')), '');
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'staff', 'technician']);

    return coalesce((
        select jsonb_agg(
            jsonb_build_object(
                'booth_id', b.id,
                'booth_code', b.code,
                'display_name', coalesce(b.display_name, 'Máy chụp ' || b.code),
                'concept', b.concept,
                'description', b.description,
                'operational_status', b.operational_status,
                'paper_remaining', b.paper_remaining,
                'ink_remaining_percent', b.ink_remaining_percent,
                'min_paper_required', b.min_paper_required,
                'min_ink_required', b.min_ink_required,
                'paper_per_copy', b.paper_per_copy,
                'ink_percent_per_copy', b.ink_percent_per_copy,
                'has_active_token', (t.id is not null),
                'token_label', coalesce(t.label, ''),
                'last_seen_at', t.last_seen_at,
                'active_session_code', s.code,
                'active_session_status', s.status,
                'open_incidents', (
                    select count(*)::integer from public.booth_incidents bi
                    where bi.booth_id = b.id and bi.status in ('open', 'in_progress', 'escalated')
                ),
                'devices', coalesce((
                    select jsonb_agg(
                        jsonb_build_object(
                            'id', d.id,
                            'code', d.code,
                            'name', d.name,
                            'device_type', d.device_type,
                            'serial_number', d.serial_number,
                            'status', d.status,
                            'technical_note', d.technical_note,
                            'purchased_at', d.purchased_at,
                            'activated_at', d.activated_at
                        )
                        order by d.device_type, d.code
                    )
                    from public.booth_devices d
                    where d.booth_id = b.id
                ), '[]'::jsonb)
            )
            order by b.code, b.id
        )
        from public.booths b
        left join public.kiosk_tokens t on t.booth_id = b.id and t.revoked_at is null
        left join lateral (
            select ps.code, ps.status
            from public.photo_sessions ps
            where ps.booth_id = b.id and ps.status in ('granted', 'capturing', 'syncing')
            order by ps.issued_at desc
            limit 1
        ) s on true
        where b.branch_id = site
          and (v_st is null or b.operational_status = v_st)
          and (
              v_q is null
              or b.code ilike '%' || v_q || '%'
              or coalesce(b.display_name, '') ilike '%' || v_q || '%'
              or b.concept ilike '%' || v_q || '%'
          )
    ), '[]'::jsonb);
end $$;

create or replace function public.upsert_booth_device(
    site uuid,
    p_device_id uuid,
    p_booth_id uuid,
    p_code text,
    p_name text,
    p_device_type text,
    p_serial text default null,
    p_status text default 'ready',
    p_note text default '',
    p_purchased_at date default null,
    p_activated_at date default null
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_role text;
    v_id uuid;
    v_code text := upper(trim(coalesce(p_code, '')));
    v_name text := trim(coalesce(p_name, ''));
    v_serial text := nullif(trim(coalesce(p_serial, '')), '');
begin
    v_role := public._require_branch_role(site, array['owner', 'manager', 'technician']);
    if p_device_type not in ('camera', 'printer', 'lighting', 'screen', 'other')
       or p_status not in ('ready', 'maintenance', 'faulty', 'retired') then
        raise exception 'Invalid device payload';
    end if;
    if p_booth_id is not null and not exists (select 1 from public.booths where id = p_booth_id and branch_id = site) then
        raise exception 'Booth not found in branch';
    end if;

    if p_device_id is not null then
        update public.booth_devices
        set booth_id = case when v_role in ('owner', 'manager') then p_booth_id else booth_id end,
            code = case when v_role in ('owner', 'manager') and v_code <> '' then v_code else code end,
            name = case when v_role in ('owner', 'manager') and v_name <> '' then v_name else name end,
            serial_number = case when v_role in ('owner', 'manager') then coalesce(v_serial, serial_number) else serial_number end,
            status = p_status,
            technical_note = trim(coalesce(p_note, '')),
            purchased_at = coalesce(p_purchased_at, purchased_at),
            activated_at = coalesce(p_activated_at, activated_at),
            retired_at = case when p_status = 'retired' then coalesce(retired_at, current_date) else retired_at end,
            updated_at = clock_timestamp()
        where id = p_device_id and branch_id = site
        returning id into v_id;
        if not found then
            raise exception 'Device not found';
        end if;
    else
        if v_role not in ('owner', 'manager') then
            raise exception 'Access denied' using errcode = '42501';
        end if;
        if v_code = '' or v_name = '' then
            raise exception 'Invalid device code or name';
        end if;
        insert into public.booth_devices (
            branch_id, booth_id, code, name, device_type, serial_number, status,
            technical_note, purchased_at, activated_at, updated_at
        ) values (
            site, p_booth_id, v_code, v_name, p_device_type, v_serial, p_status,
            trim(coalesce(p_note, '')), p_purchased_at, p_activated_at, clock_timestamp()
        )
        returning id into v_id;
    end if;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'device', v_id::text, case when p_device_id is null then 'created' else 'updated' end,
        jsonb_build_object('status', p_status, 'booth_id', p_booth_id, 'note', p_note));

    return jsonb_build_object('ok', true, 'device_id', v_id, 'status', p_status);
end $$;

create or replace function public.list_branch_devices(
    site uuid,
    p_booth_id uuid default null,
    p_device_type text default null,
    p_status text default null
)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'staff', 'technician']);

    return coalesce((
        select jsonb_agg(
            jsonb_build_object(
                'id', d.id,
                'booth_id', d.booth_id,
                'booth_code', b.code,
                'booth_name', coalesce(b.display_name, 'Kho / Chưa gắn máy'),
                'code', d.code,
                'name', d.name,
                'device_type', d.device_type,
                'serial_number', d.serial_number,
                'status', d.status,
                'technical_note', d.technical_note,
                'purchased_at', d.purchased_at,
                'activated_at', d.activated_at
            )
            order by d.device_type, d.code
        )
        from public.booth_devices d
        left join public.booths b on b.id = d.booth_id
        where d.branch_id = site
          and (p_booth_id is null or d.booth_id = p_booth_id)
          and (nullif(trim(coalesce(p_device_type, '')), '') is null or d.device_type = trim(p_device_type))
          and (nullif(trim(coalesce(p_status, '')), '') is null or d.status = trim(p_status))
    ), '[]'::jsonb);
end $$;

create or replace function public.record_booth_inspection(
    site uuid,
    p_booth_id uuid,
    p_next_status text,
    p_paper integer,
    p_ink smallint,
    p_note text
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_booth public.booths%rowtype;
    v_prev_status text;
    v_clean_note text := trim(coalesce(p_note, ''));
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'technician']);

    if p_next_status not in ('ready', 'maintenance', 'disabled') then
        raise exception 'Invalid booth status';
    end if;
    if p_paper is null or p_paper < 0 or p_ink is null or p_ink < 0 or p_ink > 100 then
        raise exception 'Invalid paper or ink value';
    end if;
    if v_clean_note = '' then
        raise exception 'Inspection note is required';
    end if;

    select * into v_booth
    from public.booths
    where id = p_booth_id and branch_id = site
    for update;
    if not found then
        raise exception 'Booth not found';
    end if;
    v_prev_status := v_booth.operational_status;

    if p_next_status = 'ready' then
        if p_paper < v_booth.min_paper_required or p_ink < v_booth.min_ink_required then
            raise exception 'Booth supplies below minimum requirement for ready state';
        end if;
        if exists (
            select 1 from public.booth_devices
            where booth_id = v_booth.id
              and device_type in ('camera', 'printer')
              and status in ('faulty', 'maintenance')
        ) then
            raise exception 'Critical booth devices are not ready';
        end if;
        if exists (
            select 1 from public.booth_incidents
            where booth_id = v_booth.id
              and status in ('open', 'in_progress', 'escalated')
              and severity in ('high', 'critical')
        ) then
            raise exception 'Resolve active blocking incidents before returning booth to ready';
        end if;
    end if;

    -- Note: changing operational_status never deletes or cancels active customer sessions/orders.
    update public.booths
    set operational_status = p_next_status,
        paper_remaining = p_paper,
        ink_remaining_percent = p_ink,
        updated_at = clock_timestamp()
    where id = v_booth.id;

    insert into public.device_maintenance_logs (
        branch_id, booth_id, actor_id, action_type, previous_status, new_status,
        paper_remaining, ink_remaining_percent, note
    ) values (
        site, v_booth.id, auth.uid(), 'inspection', v_prev_status, p_next_status,
        p_paper, p_ink, v_clean_note
    );

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'booth', v_booth.id::text, 'inspection',
        jsonb_build_object('previous_status', v_prev_status, 'new_status', p_next_status, 'paper', p_paper, 'ink', p_ink));

    return jsonb_build_object('ok', true, 'operational_status', p_next_status, 'paper_remaining', p_paper, 'ink_remaining_percent', p_ink);
end $$;

create or replace function public.list_maintenance_logs(
    site uuid,
    p_booth_id uuid default null,
    p_limit integer default 40
)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'staff', 'technician']);

    return coalesce((
        select jsonb_agg(
            jsonb_build_object(
                'id', l.id,
                'booth_code', b.code,
                'booth_name', coalesce(b.display_name, 'Máy chụp ' || b.code),
                'device_name', d.name,
                'actor_email', u.email,
                'action_type', l.action_type,
                'previous_status', l.previous_status,
                'new_status', l.new_status,
                'paper_remaining', l.paper_remaining,
                'ink_remaining_percent', l.ink_remaining_percent,
                'note', l.note,
                'recorded_at', l.recorded_at
            )
            order by l.recorded_at desc
        )
        from (
            select * from public.device_maintenance_logs
            where branch_id = site
              and (p_booth_id is null or booth_id = p_booth_id)
            order by recorded_at desc
            limit greatest(1, least(coalesce(p_limit, 40), 100))
        ) l
        join public.booths b on b.id = l.booth_id
        left join public.booth_devices d on d.id = l.device_id
        join auth.users u on u.id = l.actor_id
    ), '[]'::jsonb);
end $$;

-- ============================================================================
-- 5. UC04 Incident Reporting & Resolution RPCs
-- ============================================================================

create or replace function public.list_booth_incidents(
    site uuid,
    p_status text default null,
    p_booth_id uuid default null
)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'staff', 'technician']);

    return coalesce((
        select jsonb_agg(
            jsonb_build_object(
                'id', bi.id,
                'booth_id', bi.booth_id,
                'booth_code', b.code,
                'booth_name', coalesce(b.display_name, 'Máy chụp ' || b.code),
                'booth_status', b.operational_status,
                'device_id', bi.device_id,
                'device_name', d.name,
                'order_code', o.code,
                'status', bi.status,
                'severity', bi.severity,
                'summary', bi.summary,
                'resolution_note', bi.resolution_note,
                'opened_by_email', ur.email,
                'assigned_to_email', ua.email,
                'resolved_by_email', uv.email,
                'opened_at', bi.opened_at,
                'assigned_at', bi.assigned_at,
                'resolved_at', bi.resolved_at
            )
            order by
                case bi.status when 'open' then 1 when 'in_progress' then 2 when 'escalated' then 3 else 4 end,
                bi.opened_at desc
        )
        from public.booth_incidents bi
        join public.booths b on b.id = bi.booth_id
        left join public.booth_devices d on d.id = bi.device_id
        left join public.service_orders o on o.id = bi.order_id
        join auth.users ur on ur.id = bi.opened_by
        left join auth.users ua on ua.id = bi.assigned_to
        left join auth.users uv on uv.id = bi.resolved_by
        where bi.branch_id = site
          and (nullif(trim(coalesce(p_status, '')), '') is null or bi.status = trim(p_status))
          and (p_booth_id is null or bi.booth_id = p_booth_id)
    ), '[]'::jsonb);
end $$;

create or replace function public.open_booth_incident(
    site uuid,
    p_booth_id uuid,
    p_device_id uuid default null,
    p_order_code text default null,
    p_severity text default 'medium',
    p_summary text default '',
    p_pause_booth boolean default false
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_booth public.booths%rowtype;
    v_order_id uuid;
    v_clean_summary text := trim(coalesce(p_summary, ''));
    v_dedupe text;
    v_inc_id uuid;
    v_prev_status text;
    v_pause boolean := coalesce(p_pause_booth, false) or p_severity in ('high', 'critical');
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'staff', 'technician']);

    if v_clean_summary = '' then
        raise exception 'Incident summary is required';
    end if;
    if p_severity not in ('low', 'medium', 'high', 'critical') then
        raise exception 'Invalid incident severity';
    end if;

    select * into v_booth from public.booths where id = p_booth_id and branch_id = site for update;
    if not found then
        raise exception 'Booth not found';
    end if;
    v_prev_status := v_booth.operational_status;

    if p_device_id is not null and not exists (
        select 1 from public.booth_devices where id = p_device_id and branch_id = site
    ) then
        raise exception 'Device not found in branch';
    end if;

    if nullif(trim(coalesce(p_order_code, '')), '') is not null then
        select id into v_order_id
        from public.service_orders
        where code = trim(p_order_code) and branch_id = site;
        if not found then
            raise exception 'Order not found in branch';
        end if;
    end if;

    v_dedupe := coalesce(p_device_id::text, 'booth') || ':' || lower(regexp_replace(v_clean_summary, '\s+', ' ', 'g'));
    if exists (
        select 1 from public.booth_incidents
        where booth_id = v_booth.id
          and dedupe_key = v_dedupe
          and status in ('open', 'in_progress', 'escalated')
    ) then
        raise exception 'Duplicate active incident already exists for this issue';
    end if;

    insert into public.booth_incidents (
        booth_id, branch_id, device_id, order_id, opened_by, summary, status, severity, dedupe_key
    ) values (
        v_booth.id, site, p_device_id, v_order_id, auth.uid(), v_clean_summary, 'open', p_severity, v_dedupe
    )
    returning id into v_inc_id;

    -- Pausing booth stops NEW orders only; existing customer orders/sessions/collections/files remain preserved!
    if v_pause and v_booth.operational_status = 'ready' then
        update public.booths
        set operational_status = 'maintenance',
            updated_at = clock_timestamp()
        where id = v_booth.id;
    end if;

    insert into public.device_maintenance_logs (
        branch_id, booth_id, device_id, incident_id, actor_id, action_type,
        previous_status, new_status, note
    ) values (
        site, v_booth.id, p_device_id, v_inc_id, auth.uid(), 'incident_opened',
        v_prev_status, case when v_pause and v_prev_status = 'ready' then 'maintenance' else v_prev_status end,
        v_clean_summary
    );

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'incident', v_inc_id::text, 'opened',
        jsonb_build_object('booth_id', v_booth.id, 'severity', p_severity, 'paused_booth', v_pause, 'order_id', v_order_id));

    return jsonb_build_object('ok', true, 'incident_id', v_inc_id, 'status', 'open', 'paused_booth', v_pause);
end $$;

create or replace function public.claim_booth_incident(
    site uuid,
    p_incident_id uuid,
    p_note text default ''
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_inc public.booth_incidents%rowtype;
    v_now timestamptz := clock_timestamp();
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'technician']);

    select * into v_inc
    from public.booth_incidents
    where id = p_incident_id and branch_id = site
    for update;
    if not found then
        raise exception 'Incident not found';
    end if;
    if v_inc.status <> 'open' then
        raise exception 'Incident is not open to claim';
    end if;

    update public.booth_incidents
    set status = 'in_progress',
        assigned_to = auth.uid(),
        assigned_at = v_now,
        updated_at = v_now
    where id = v_inc.id;

    insert into public.device_maintenance_logs (
        branch_id, booth_id, device_id, incident_id, actor_id, action_type, previous_status, new_status, note
    ) values (
        site, v_inc.booth_id, v_inc.device_id, v_inc.id, auth.uid(), 'incident_claimed',
        'open', 'in_progress', coalesce(nullif(trim(coalesce(p_note, '')), ''), 'Tiếp nhận xử lý sự cố')
    );

    return jsonb_build_object('ok', true, 'incident_id', v_inc.id, 'status', 'in_progress');
end $$;

create or replace function public.update_booth_incident(
    site uuid,
    p_incident_id uuid,
    p_next_status text,
    p_note text,
    p_paper integer default null,
    p_ink smallint default null
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_inc public.booth_incidents%rowtype;
    v_clean_note text := trim(coalesce(p_note, ''));
    v_now timestamptz := clock_timestamp();
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'technician']);

    if p_next_status not in ('in_progress', 'escalated') or v_clean_note = '' then
        raise exception 'Invalid incident update payload';
    end if;
    if p_paper is not null and p_paper < 0 then
        raise exception 'Invalid paper count';
    end if;
    if p_ink is not null and (p_ink < 0 or p_ink > 100) then
        raise exception 'Invalid ink percent';
    end if;

    select * into v_inc
    from public.booth_incidents
    where id = p_incident_id and branch_id = site
    for update;
    if not found then
        raise exception 'Incident not found';
    end if;
    if v_inc.status not in ('in_progress', 'escalated') then
        raise exception 'Incident must be claimed before updating';
    end if;

    update public.booth_incidents
    set status = p_next_status,
        assigned_to = coalesce(assigned_to, auth.uid()),
        assigned_at = coalesce(assigned_at, v_now),
        updated_at = v_now
    where id = v_inc.id;

    if p_paper is not null or p_ink is not null then
        update public.booths
        set paper_remaining = coalesce(p_paper, paper_remaining),
            ink_remaining_percent = coalesce(p_ink, ink_remaining_percent),
            updated_at = v_now
        where id = v_inc.booth_id;
    end if;

    insert into public.device_maintenance_logs (
        branch_id, booth_id, device_id, incident_id, actor_id, action_type,
        previous_status, new_status, paper_remaining, ink_remaining_percent, note
    ) values (
        site, v_inc.booth_id, v_inc.device_id, v_inc.id, auth.uid(), 'incident_updated',
        v_inc.status, p_next_status, p_paper, p_ink, v_clean_note
    );

    return jsonb_build_object('ok', true, 'incident_id', v_inc.id, 'status', p_next_status);
end $$;

create or replace function public.resolve_booth_incident(
    site uuid,
    p_incident_id uuid,
    p_resolution_note text,
    p_paper integer default null,
    p_ink smallint default null,
    p_return_booth_ready boolean default false
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_inc public.booth_incidents%rowtype;
    v_booth public.booths%rowtype;
    v_note text := trim(coalesce(p_resolution_note, ''));
    v_now timestamptz := clock_timestamp();
    v_final_paper integer;
    v_final_ink smallint;
    v_booth_status text;
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'technician']);

    if v_note = '' then
        raise exception 'Resolution note is required to close an incident';
    end if;
    if p_paper is not null and p_paper < 0 then
        raise exception 'Invalid paper count';
    end if;
    if p_ink is not null and (p_ink < 0 or p_ink > 100) then
        raise exception 'Invalid ink percent';
    end if;

    select * into v_inc
    from public.booth_incidents
    where id = p_incident_id and branch_id = site
    for update;
    if not found then
        raise exception 'Incident not found';
    end if;
    if v_inc.status not in ('in_progress', 'escalated') then
        raise exception 'Incident must be claimed/in_progress before resolution';
    end if;

    select * into v_booth from public.booths where id = v_inc.booth_id for update;
    v_final_paper := coalesce(p_paper, v_booth.paper_remaining);
    v_final_ink := coalesce(p_ink, v_booth.ink_remaining_percent);

    if coalesce(p_return_booth_ready, false) then
        if v_final_paper < v_booth.min_paper_required or v_final_ink < v_booth.min_ink_required then
            raise exception 'Booth does not meet ready conditions (supplies low)';
        end if;
        if exists (
            select 1 from public.booth_devices
            where booth_id = v_booth.id
              and id is distinct from v_inc.device_id
              and device_type in ('camera', 'printer')
              and status in ('faulty', 'maintenance')
        ) then
            raise exception 'Booth does not meet ready conditions (devices unhealthy)';
        end if;
        if exists (
            select 1 from public.booth_incidents
            where booth_id = v_booth.id
              and id <> v_inc.id
              and status in ('open', 'in_progress', 'escalated')
              and severity in ('high', 'critical')
        ) then
            raise exception 'Booth still has other blocking active incidents';
        end if;
    end if;

    update public.booth_incidents
    set status = 'resolved',
        assigned_to = coalesce(assigned_to, auth.uid()),
        assigned_at = coalesce(assigned_at, v_now),
        resolved_by = auth.uid(),
        resolved_at = greatest(v_now, opened_at),
        resolution_note = v_note,
        updated_at = v_now
    where id = v_inc.id;

    if v_inc.device_id is not null and coalesce(p_return_booth_ready, false) then
        update public.booth_devices
        set status = 'ready',
            updated_at = v_now
        where id = v_inc.device_id and status <> 'retired';
    end if;

    v_booth_status := case when coalesce(p_return_booth_ready, false) then 'ready' else v_booth.operational_status end;
    update public.booths
    set paper_remaining = v_final_paper,
        ink_remaining_percent = v_final_ink,
        operational_status = v_booth_status,
        updated_at = v_now
    where id = v_booth.id;

    insert into public.device_maintenance_logs (
        branch_id, booth_id, device_id, incident_id, actor_id, action_type,
        previous_status, new_status, paper_remaining, ink_remaining_percent, note
    ) values (
        site, v_booth.id, v_inc.device_id, v_inc.id, auth.uid(), 'incident_resolved',
        v_booth.operational_status, v_booth_status, v_final_paper, v_final_ink, v_note
    );

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'incident', v_inc.id::text, 'resolved',
        jsonb_build_object('return_booth_ready', coalesce(p_return_booth_ready, false), 'booth_status', v_booth_status));

    return jsonb_build_object('ok', true, 'incident_id', v_inc.id, 'status', 'resolved', 'booth_status', v_booth_status);
end $$;

-- ============================================================================
-- 6. Inventory, Accessories & Supply-to-Booth Transfer RPCs
-- ============================================================================

create or replace function public.list_branch_inventory(
    site uuid,
    p_query text default null,
    p_item_type text default null,
    p_low_only boolean default false
)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_q text := nullif(trim(coalesce(p_query, '')), '');
    v_t text := nullif(trim(coalesce(p_item_type, '')), '');
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'staff', 'technician']);

    return jsonb_build_object(
        'items', coalesce((
            select jsonb_agg(
                jsonb_build_object(
                    'item_id', ii.id,
                    'branch_inventory_id', bi.id,
                    'sku', ii.sku,
                    'name', ii.name,
                    'item_type', ii.item_type,
                    'category_name', ii.category_name,
                    'unit', ii.unit,
                    'specification', ii.specification,
                    'tracking_method', ii.tracking_method,
                    'is_active', ii.is_active,
                    'quantity_on_hand', bi.quantity_on_hand,
                    'damaged_quantity', bi.damaged_quantity,
                    'minimum_quantity', bi.minimum_quantity,
                    'is_low', (bi.quantity_on_hand <= bi.minimum_quantity)
                )
                order by ii.item_type, ii.sku, ii.name
            )
            from public.branch_inventories bi
            join public.inventory_items ii on ii.id = bi.item_id
            where bi.branch_id = site
              and (v_t is null or ii.item_type = v_t)
              and (not coalesce(p_low_only, false) or bi.quantity_on_hand <= bi.minimum_quantity)
              and (v_q is null or ii.sku ilike '%' || v_q || '%' or ii.name ilike '%' || v_q || '%')
        ), '[]'::jsonb),
        'movements', coalesce((
            select jsonb_agg(
                jsonb_build_object(
                    'id', sm.id,
                    'sku', ii.sku,
                    'item_name', ii.name,
                    'unit', ii.unit,
                    'reason', sm.reason,
                    'delta', sm.delta,
                    'damaged_delta', sm.damaged_delta,
                    'quantity_before', sm.quantity_before,
                    'quantity_after', sm.quantity_after,
                    'note', sm.note,
                    'actor_email', u.email,
                    'recorded_at', sm.recorded_at
                )
                order by sm.recorded_at desc
            )
            from (
                select * from public.stock_movements
                where branch_id = site
                order by recorded_at desc
                limit 40
            ) sm
            join public.inventory_items ii on ii.id = sm.item_id
            join auth.users u on u.id = sm.recorded_by
        ), '[]'::jsonb),
        'accessory_units', coalesce((
            select jsonb_agg(
                jsonb_build_object(
                    'id', au.id,
                    'item_id', au.item_id,
                    'item_name', ii.name,
                    'accessory_code', au.accessory_code,
                    'status', au.status,
                    'condition_note', au.condition_note,
                    'acquired_at', au.acquired_at,
                    'retired_at', au.retired_at
                )
                order by au.accessory_code
            )
            from public.accessory_units au
            join public.inventory_items ii on ii.id = au.item_id
            where au.branch_id = site
        ), '[]'::jsonb)
    );
end $$;

create or replace function public.upsert_inventory_item(
    site uuid,
    p_item_id uuid,
    p_sku text,
    p_name text,
    p_item_type text,
    p_category text default '',
    p_unit text default 'chiếc',
    p_spec text default '',
    p_tracking_method text default 'quantity',
    p_minimum_qty integer default 10,
    p_opening_qty integer default 0,
    p_is_active boolean default true
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_item_id uuid;
    v_inv_id uuid;
    v_sku text := upper(trim(coalesce(p_sku, '')));
    v_name text := trim(coalesce(p_name, ''));
    v_unit text := trim(coalesce(p_unit, ''));
    v_created_balance boolean := false;
    v_now timestamptz := clock_timestamp();
begin
    perform public._require_branch_role(site, array['owner', 'manager']);

    if v_sku = '' or v_name = '' or v_unit = ''
       or p_item_type not in ('consumable', 'accessory')
       or p_tracking_method not in ('quantity', 'unit')
       or p_minimum_qty < 0 or p_opening_qty < 0 then
        raise exception 'Invalid inventory item payload';
    end if;

    if p_item_id is not null then
        update public.inventory_items
        set sku = v_sku,
            name = v_name,
            item_type = p_item_type,
            category_name = trim(coalesce(p_category, '')),
            unit = v_unit,
            specification = trim(coalesce(p_spec, '')),
            tracking_method = p_tracking_method,
            is_active = coalesce(p_is_active, true),
            updated_at = v_now
        where id = p_item_id
        returning id into v_item_id;
        if not found then
            raise exception 'Inventory item not found';
        end if;
    else
        insert into public.inventory_items (
            sku, name, item_type, category_name, unit, specification, tracking_method, is_active, updated_at
        ) values (
            v_sku, v_name, p_item_type, trim(coalesce(p_category, '')), v_unit, trim(coalesce(p_spec, '')),
            p_tracking_method, coalesce(p_is_active, true), v_now
        )
        on conflict (sku) do update set
            name = excluded.name,
            item_type = excluded.item_type,
            category_name = excluded.category_name,
            unit = excluded.unit,
            specification = excluded.specification,
            tracking_method = excluded.tracking_method,
            is_active = excluded.is_active,
            updated_at = v_now
        returning id into v_item_id;
    end if;

    insert into public.branch_inventories (branch_id, item_id, quantity_on_hand, minimum_quantity, updated_at)
    values (site, v_item_id, p_opening_qty, p_minimum_qty, v_now)
    on conflict (branch_id, item_id) do update set
        minimum_quantity = excluded.minimum_quantity,
        updated_at = v_now
    returning id, (xmax = 0) into v_inv_id, v_created_balance;

    if v_created_balance and p_opening_qty > 0 then
        insert into public.stock_movements (
            branch_id, item_id, delta, damaged_delta, reason, quantity_before, quantity_after, note, recorded_by
        ) values (
            site, v_item_id, p_opening_qty, 0, 'opening', 0, p_opening_qty, 'Tồn đầu kỳ', auth.uid()
        );
    end if;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'inventory_item', v_item_id::text, case when p_item_id is null then 'upserted' else 'updated' end,
        jsonb_build_object('sku', v_sku, 'minimum_quantity', p_minimum_qty));

    return jsonb_build_object('ok', true, 'item_id', v_item_id, 'branch_inventory_id', v_inv_id);
end $$;

create or replace function public.record_stock_movement(
    site uuid,
    p_item_id uuid,
    p_reason text,
    p_delta integer,
    p_damaged_delta integer default 0,
    p_note text default '',
    p_idempotency_key text default null
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_role text;
    v_inv public.branch_inventories%rowtype;
    v_new_qty integer;
    v_new_dmg integer;
    v_key text := nullif(trim(coalesce(p_idempotency_key, '')), '');
    v_note text := trim(coalesce(p_note, ''));
    v_existing public.stock_movements%rowtype;
begin
    v_role := public._require_branch_role(site, array['owner', 'manager', 'staff']);
    if p_reason not in ('receipt', 'usage', 'adjustment', 'stocktake', 'damaged') then
        raise exception 'Invalid movement reason';
    end if;
    if v_role = 'staff' and p_reason not in ('usage', 'stocktake', 'damaged') then
        raise exception 'Staff cannot record this stock movement reason' using errcode = '42501';
    end if;
    if coalesce(p_delta, 0) = 0 and coalesce(p_damaged_delta, 0) = 0 then
        raise exception 'Stock change cannot be zero';
    end if;
    if p_reason in ('adjustment', 'stocktake', 'damaged') and v_note = '' then
        raise exception 'Reason/note is required for adjustment, stocktake or damaged record';
    end if;

    if v_key is not null then
        select * into v_existing from public.stock_movements where idempotency_key = v_key;
        if found then
            return jsonb_build_object('ok', true, 'idempotent', true, 'quantity_after', v_existing.quantity_after);
        end if;
    end if;

    select * into v_inv
    from public.branch_inventories
    where branch_id = site and item_id = p_item_id
    for update;
    if not found then
        raise exception 'Item not stocked in this branch';
    end if;

    v_new_qty := v_inv.quantity_on_hand + coalesce(p_delta, 0);
    v_new_dmg := v_inv.damaged_quantity + coalesce(p_damaged_delta, 0);
    if v_new_qty < 0 or v_new_dmg < 0 then
        raise exception 'insufficient_stock';
    end if;

    update public.branch_inventories
    set quantity_on_hand = v_new_qty,
        damaged_quantity = v_new_dmg,
        updated_at = clock_timestamp()
    where id = v_inv.id;

    insert into public.stock_movements (
        branch_id, item_id, delta, damaged_delta, reason, quantity_before, quantity_after,
        note, idempotency_key, recorded_by
    ) values (
        site, p_item_id, coalesce(p_delta, 0), coalesce(p_damaged_delta, 0), p_reason,
        v_inv.quantity_on_hand, v_new_qty, v_note, v_key, auth.uid()
    );

    if p_reason = 'adjustment' then
        insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
        values (site, auth.uid(), 'branch_inventory', v_inv.id::text, 'stock_adjustment',
            jsonb_build_object('before', v_inv.quantity_on_hand, 'after', v_new_qty, 'note', v_note));
    end if;

    return jsonb_build_object(
        'ok', true,
        'quantity_before', v_inv.quantity_on_hand,
        'quantity_after', v_new_qty,
        'damaged_quantity', v_new_dmg,
        'is_low', (v_new_qty <= v_inv.minimum_quantity)
    );
end $$;

create or replace function public.load_booth_supplies(
    site uuid,
    p_booth_id uuid,
    p_item_id uuid,
    p_quantity integer,
    p_target_kind text,
    p_units_added integer,
    p_note text default ''
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_inv public.branch_inventories%rowtype;
    v_booth public.booths%rowtype;
    v_new_stock integer;
    v_new_paper integer;
    v_new_ink smallint;
    v_now timestamptz := clock_timestamp();
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'technician']);

    if p_quantity <= 0 or p_units_added <= 0 or p_target_kind not in ('paper', 'ink') then
        raise exception 'Invalid booth supply transfer payload';
    end if;

    select * into v_inv
    from public.branch_inventories
    where branch_id = site and item_id = p_item_id
    for update;
    if not found then
        raise exception 'Supply item not stocked in this branch';
    end if;

    select * into v_booth
    from public.booths
    where id = p_booth_id and branch_id = site
    for update;
    if not found then
        raise exception 'Booth not found';
    end if;

    v_new_stock := v_inv.quantity_on_hand - p_quantity;
    if v_new_stock < 0 then
        raise exception 'insufficient_stock';
    end if;

    update public.branch_inventories
    set quantity_on_hand = v_new_stock,
        updated_at = v_now
    where id = v_inv.id;

    v_new_paper := case when p_target_kind = 'paper' then v_booth.paper_remaining + p_units_added else v_booth.paper_remaining end;
    v_new_ink := case when p_target_kind = 'ink' then least(100, v_booth.ink_remaining_percent + p_units_added)::smallint else v_booth.ink_remaining_percent end;

    update public.booths
    set paper_remaining = v_new_paper,
        ink_remaining_percent = v_new_ink,
        updated_at = v_now
    where id = v_booth.id;

    insert into public.stock_movements (
        branch_id, item_id, delta, damaged_delta, reason, quantity_before, quantity_after,
        note, booth_id, recorded_by
    ) values (
        site, p_item_id, -p_quantity, 0, 'booth_load', v_inv.quantity_on_hand, v_new_stock,
        coalesce(nullif(trim(coalesce(p_note, '')), ''), 'Nạp vật tư vào ' || coalesce(v_booth.display_name, v_booth.code)),
        v_booth.id, auth.uid()
    );

    insert into public.device_maintenance_logs (
        branch_id, booth_id, actor_id, action_type, paper_remaining, ink_remaining_percent, note
    ) values (
        site, v_booth.id, auth.uid(), 'supplies_loaded', v_new_paper, v_new_ink,
        'Nạp ' || p_quantity || ' từ kho -> ' || p_target_kind || ' +' || p_units_added
    );

    return jsonb_build_object(
        'ok', true,
        'warehouse_quantity_after', v_new_stock,
        'booth_paper_remaining', v_new_paper,
        'booth_ink_remaining_percent', v_new_ink
    );
end $$;

create or replace function public.upsert_accessory_unit(
    site uuid,
    p_unit_id uuid,
    p_item_id uuid,
    p_accessory_code text,
    p_status text,
    p_condition_note text default '',
    p_acquired_at date default null
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_id uuid;
    v_code text := upper(trim(coalesce(p_accessory_code, '')));
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'staff']);
    if v_code = '' or p_status not in ('available', 'in_use', 'damaged', 'retired') then
        raise exception 'Invalid accessory unit payload';
    end if;
    if not exists (select 1 from public.inventory_items where id = p_item_id and item_type = 'accessory') then
        raise exception 'Accessory inventory item not found';
    end if;

    if p_unit_id is not null then
        update public.accessory_units
        set status = p_status,
            condition_note = trim(coalesce(p_condition_note, '')),
            retired_at = case when p_status = 'retired' then coalesce(retired_at, current_date) else retired_at end,
            updated_at = clock_timestamp()
        where id = p_unit_id and branch_id = site
        returning id into v_id;
        if not found then
            raise exception 'Accessory unit not found';
        end if;
    else
        insert into public.accessory_units (
            item_id, branch_id, accessory_code, status, condition_note, acquired_at, updated_at
        ) values (
            p_item_id, site, v_code, p_status, trim(coalesce(p_condition_note, '')), p_acquired_at, clock_timestamp()
        )
        returning id into v_id;
    end if;

    return jsonb_build_object('ok', true, 'unit_id', v_id, 'status', p_status);
end $$;

-- ============================================================================
-- 7. Print Jobs Verification & Idempotent Booth Paper Deduction RPCs
-- ============================================================================

create or replace function public.list_branch_print_jobs(
    site uuid,
    p_status text default null
)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'staff', 'technician']);

    return coalesce((
        select jsonb_agg(
            jsonb_build_object(
                'id', pj.id,
                'session_id', ps.id,
                'session_code', ps.code,
                'order_code', o.code,
                'booth_code', b.code,
                'booth_name', coalesce(b.display_name, 'Máy chụp ' || b.code),
                'kind', pj.kind,
                'status', pj.status,
                'requested_copies', pj.requested_copies,
                'printed_copies', pj.printed_copies,
                'wasted_copies', pj.wasted_copies,
                'supplies_deducted', pj.supplies_deducted,
                'note', pj.note,
                'error_description', pj.error_description,
                'confirmed_by_email', uc.email,
                'created_at', pj.created_at,
                'completed_at', pj.completed_at
            )
            order by pj.created_at desc
        )
        from public.print_jobs pj
        join public.photo_sessions ps on ps.id = pj.session_id
        join public.service_orders o on o.id = ps.order_id
        join public.booths b on b.id = ps.booth_id
        left join auth.users uc on uc.id = pj.confirmed_by
        where coalesce(pj.branch_id, ps.branch_id) = site
          and (nullif(trim(coalesce(p_status, '')), '') is null or pj.status = trim(p_status))
    ), '[]'::jsonb);
end $$;

create or replace function public.confirm_print_job_result(
    site uuid,
    p_print_job_id uuid,
    p_status text,
    p_printed_copies integer,
    p_wasted_copies integer default 0,
    p_error_description text default ''
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_pj public.print_jobs%rowtype;
    v_ps public.photo_sessions%rowtype;
    v_booth public.booths%rowtype;
    v_paper_used integer;
    v_ink_used numeric;
    v_new_paper integer;
    v_new_ink smallint;
    v_now timestamptz := clock_timestamp();
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'staff', 'technician']);

    if p_status not in ('printed', 'failed')
       or p_printed_copies is null or p_printed_copies < 0
       or p_wasted_copies is null or p_wasted_copies < 0 then
        raise exception 'Invalid print confirmation payload';
    end if;

    select * into v_pj from public.print_jobs where id = p_print_job_id for update;
    if not found then
        raise exception 'Print job not found';
    end if;

    select * into v_ps from public.photo_sessions where id = v_pj.session_id;
    if coalesce(v_pj.branch_id, v_ps.branch_id) <> site then
        raise exception 'Access denied' using errcode = '42501';
    end if;
    if p_printed_copies > v_pj.requested_copies then
        raise exception 'Printed copies cannot exceed requested copies';
    end if;

    select * into v_booth from public.booths where id = coalesce(v_pj.booth_id, v_ps.booth_id) for update;

    -- Retry guard: never deduct booth supplies twice for the same print job.
    if v_pj.supplies_deducted then
        return jsonb_build_object(
            'ok', true,
            'idempotent', true,
            'print_job_id', v_pj.id,
            'status', v_pj.status,
            'paper_remaining', v_booth.paper_remaining,
            'ink_remaining_percent', v_booth.ink_remaining_percent
        );
    end if;

    v_paper_used := (p_printed_copies + p_wasted_copies) * v_booth.paper_per_copy;
    v_ink_used := (p_printed_copies + p_wasted_copies) * v_booth.ink_percent_per_copy;
    v_new_paper := greatest(0, v_booth.paper_remaining - v_paper_used);
    v_new_ink := greatest(0, round(v_booth.ink_remaining_percent - v_ink_used))::smallint;

    update public.booths
    set paper_remaining = v_new_paper,
        ink_remaining_percent = v_new_ink,
        updated_at = v_now
    where id = v_booth.id;

    update public.print_jobs
    set branch_id = site,
        booth_id = v_booth.id,
        status = p_status,
        printed_copies = p_printed_copies,
        wasted_copies = p_wasted_copies,
        error_description = trim(coalesce(p_error_description, '')),
        confirmed_by = auth.uid(),
        completed_at = v_now,
        supplies_deducted = true,
        updated_at = v_now
    where id = v_pj.id;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'print_job', v_pj.id::text, 'confirmed_' || p_status,
        jsonb_build_object('printed', p_printed_copies, 'wasted', p_wasted_copies, 'paper_remaining', v_new_paper));

    return jsonb_build_object(
        'ok', true,
        'idempotent', false,
        'print_job_id', v_pj.id,
        'status', p_status,
        'paper_used', v_paper_used,
        'paper_remaining', v_new_paper,
        'ink_remaining_percent', v_new_ink
    );
end $$;

create or replace function public.create_reprint_job(
    site uuid,
    p_session_id uuid,
    p_copies integer,
    p_note text default ''
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ps public.photo_sessions%rowtype;
    v_id uuid;
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'staff', 'technician']);

    if p_copies is null or p_copies <= 0 or p_copies > 16 then
        raise exception 'Invalid reprint copy count';
    end if;
    select * into v_ps from public.photo_sessions where id = p_session_id and branch_id = site;
    if not found then
        raise exception 'Session not found in branch';
    end if;

    insert into public.print_jobs (
        session_id, branch_id, booth_id, kind, status, requested_copies, note, supplies_deducted
    ) values (
        v_ps.id, site, v_ps.booth_id, 'reprint', 'queued', p_copies,
        coalesce(nullif(trim(coalesce(p_note, '')), ''), 'Yêu cầu in lại phần còn thiếu'), false
    )
    returning id into v_id;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'print_job', v_id::text, 'reprint_queued',
        jsonb_build_object('session_id', v_ps.id, 'copies', p_copies));

    return jsonb_build_object('ok', true, 'print_job_id', v_id);
end $$;

-- ============================================================================
-- 8. Private Media Library Folders & Assets RPCs
-- ============================================================================

create or replace function public.list_media_library(
    site uuid,
    p_folder_id uuid default null,
    p_query text default null,
    p_kind text default null,
    p_status text default 'active'
)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_q text := nullif(trim(coalesce(p_query, '')), '');
    v_kind text := nullif(trim(coalesce(p_kind, '')), '');
    v_st text := coalesce(nullif(trim(coalesce(p_status, '')), ''), 'active');
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'media']);

    return jsonb_build_object(
        'folders', coalesce((
            select jsonb_agg(
                jsonb_build_object(
                    'id', mf.id,
                    'parent_folder_id', mf.parent_folder_id,
                    'name', mf.name,
                    'description', mf.description,
                    'created_at', mf.created_at
                )
                order by mf.name, mf.id
            )
            from public.media_folders mf
            where mf.branch_id = site
        ), '[]'::jsonb),
        'assets', coalesce((
            select jsonb_agg(
                jsonb_build_object(
                    'id', ma.id,
                    'folder_id', ma.folder_id,
                    'folder_name', mf.name,
                    'material_code', ma.material_code,
                    'name', ma.name,
                    'asset_kind', ma.asset_kind,
                    'description', ma.description,
                    'file_name', ma.file_name,
                    'mime_type', ma.mime_type,
                    'byte_size', ma.byte_size,
                    'status', ma.status,
                    'created_by_email', uc.email,
                    'updated_at', ma.updated_at
                )
                order by ma.updated_at desc, ma.name
            )
            from public.media_assets ma
            left join public.media_folders mf on mf.id = ma.folder_id
            left join auth.users uc on uc.id = ma.created_by
            where ma.branch_id = site
              and ma.bucket = 'media-library'
              and (v_st = 'all' or ma.status = v_st)
              and (p_folder_id is null or ma.folder_id = p_folder_id)
              and (v_kind is null or ma.asset_kind = v_kind)
              and (v_q is null or ma.name ilike '%' || v_q || '%' or coalesce(ma.material_code, '') ilike '%' || v_q || '%' or ma.file_name ilike '%' || v_q || '%')
        ), '[]'::jsonb)
    );
end $$;

create or replace function public.upsert_media_folder(
    site uuid,
    p_folder_id uuid,
    p_parent_id uuid,
    p_name text,
    p_description text default ''
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_id uuid;
    v_name text := trim(coalesce(p_name, ''));
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'media']);
    if v_name = '' then
        raise exception 'Folder name is required';
    end if;
    if p_parent_id is not null and not exists (
        select 1 from public.media_folders where id = p_parent_id and branch_id = site
    ) then
        raise exception 'Parent folder not found in branch';
    end if;

    if p_folder_id is not null then
        update public.media_folders
        set parent_folder_id = p_parent_id,
            name = v_name,
            description = trim(coalesce(p_description, ''))
        where id = p_folder_id and branch_id = site
        returning id into v_id;
        if not found then
            raise exception 'Folder not found';
        end if;
    else
        insert into public.media_folders (branch_id, parent_folder_id, name, description, created_by)
        values (site, p_parent_id, v_name, trim(coalesce(p_description, '')), auth.uid())
        returning id into v_id;
    end if;

    return jsonb_build_object('ok', true, 'folder_id', v_id);
end $$;

create or replace function public.create_media_asset(
    site uuid,
    p_folder_id uuid,
    p_name text,
    p_asset_kind text,
    p_description text,
    p_file_name text,
    p_mime_type text,
    p_byte_size bigint,
    p_sha256 text,
    p_object_path text
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_id uuid;
    v_name text := trim(coalesce(p_name, ''));
    v_path text := lower(trim(coalesce(p_object_path, '')));
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'media']);
    if v_name = '' or p_asset_kind not in ('frame', 'background', 'decoration') then
        raise exception 'Invalid media asset payload';
    end if;
    if v_path !~ ('^' || site::text || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(jpg|jpeg|png|webp|pdf|mp4)$') then
        raise exception 'Invalid media-library object path';
    end if;
    if p_folder_id is not null and not exists (
        select 1 from public.media_folders where id = p_folder_id and branch_id = site
    ) then
        raise exception 'Folder not found in branch';
    end if;

    insert into public.media_assets (
        branch_id, folder_id, name, asset_kind, bucket, object_path, description,
        file_name, mime_type, byte_size, sha256, status, created_by, updated_by, created_at, updated_at
    ) values (
        site, p_folder_id, v_name, p_asset_kind, 'media-library', v_path, trim(coalesce(p_description, '')),
        trim(coalesce(p_file_name, '')), p_mime_type, p_byte_size, p_sha256, 'active',
        auth.uid(), auth.uid(), clock_timestamp(), clock_timestamp()
    )
    returning id into v_id;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'media_asset', v_id::text, 'uploaded',
        jsonb_build_object('name', v_name, 'kind', p_asset_kind, 'mime_type', p_mime_type));

    return jsonb_build_object('ok', true, 'asset_id', v_id, 'object_path', v_path);
end $$;

create or replace function public.update_media_asset(
    site uuid,
    p_asset_id uuid,
    p_folder_id uuid,
    p_name text,
    p_asset_kind text,
    p_description text,
    p_status text default 'active'
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_id uuid;
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'media']);
    if trim(coalesce(p_name, '')) = '' or p_asset_kind not in ('frame', 'background', 'decoration')
       or p_status not in ('active', 'archived') then
        raise exception 'Invalid media asset update payload';
    end if;
    if p_folder_id is not null and not exists (
        select 1 from public.media_folders where id = p_folder_id and branch_id = site
    ) then
        raise exception 'Folder not found in branch';
    end if;

    update public.media_assets
    set folder_id = p_folder_id,
        name = trim(p_name),
        asset_kind = p_asset_kind,
        description = trim(coalesce(p_description, '')),
        status = p_status,
        updated_by = auth.uid(),
        updated_at = clock_timestamp()
    where id = p_asset_id and branch_id = site and bucket = 'media-library'
    returning id into v_id;
    if not found then
        raise exception 'Media asset not found';
    end if;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'media_asset', v_id::text, 'updated',
        jsonb_build_object('status', p_status, 'kind', p_asset_kind));

    return jsonb_build_object('ok', true, 'asset_id', v_id, 'status', p_status);
end $$;

create or replace function public.delete_media_asset(
    site uuid,
    p_asset_id uuid
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_asset public.media_assets%rowtype;
begin
    perform public._require_branch_role(site, array['owner', 'manager']);

    delete from public.media_assets
    where id = p_asset_id and branch_id = site and bucket = 'media-library'
    returning * into v_asset;
    if not found then
        raise exception 'Media asset not found';
    end if;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'media_asset', v_asset.id::text, 'deleted',
        jsonb_build_object('name', v_asset.name));

    return jsonb_build_object('ok', true, 'bucket', v_asset.bucket, 'object_path', v_asset.object_path);
end $$;

create or replace function public.get_media_asset_download(
    site uuid,
    p_asset_id uuid
)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_asset public.media_assets%rowtype;
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'media']);

    select * into v_asset
    from public.media_assets
    where id = p_asset_id and branch_id = site and bucket = 'media-library';
    if not found then
        raise exception 'Media asset not found';
    end if;

    return jsonb_build_object(
        'ok', true,
        'id', v_asset.id,
        'bucket', v_asset.bucket,
        'object_path', v_asset.object_path,
        'file_name', coalesce(nullif(v_asset.file_name, ''), v_asset.name),
        'mime_type', v_asset.mime_type,
        'byte_size', v_asset.byte_size,
        'sha256', v_asset.sha256,
        'status', v_asset.status
    );
end $$;

-- ============================================================================
-- 9. Permissions lock-down
-- ============================================================================

do $$
declare
    sig text;
begin
    foreach sig in array array[
        'public.kiosk_create_order(text,text,text,smallint,text,text,integer)',
        'public.kiosk_prepare_upload_slot(text,text,text,text)',
        'public.kiosk_confirm_media_upload(text,text,text,text,bigint,text)',
        'public.kiosk_finalize_session(text,text,text,text,text,boolean,boolean)'
    ] loop
        execute format('revoke all on function %s from public, anon, authenticated', sig);
        if exists (select 1 from pg_roles where rolname = 'service_role') then
            execute format('grant execute on function %s to service_role', sig);
        end if;
    end loop;

    foreach sig in array array[
        'public.list_managed_branches()',
        'public.upsert_branch(uuid,text,text,text,text,text)',
        'public.upsert_booth(uuid,uuid,text,text,text,text,integer,smallint,integer,numeric)',
        'public.list_branch_operations_booths(uuid,text,text)',
        'public.upsert_booth_device(uuid,uuid,uuid,text,text,text,text,text,text,date,date)',
        'public.list_branch_devices(uuid,uuid,text,text)',
        'public.record_booth_inspection(uuid,uuid,text,integer,smallint,text)',
        'public.list_maintenance_logs(uuid,uuid,integer)',
        'public.list_booth_incidents(uuid,text,uuid)',
        'public.open_booth_incident(uuid,uuid,uuid,text,text,text,boolean)',
        'public.claim_booth_incident(uuid,uuid,text)',
        'public.update_booth_incident(uuid,uuid,text,text,integer,smallint)',
        'public.resolve_booth_incident(uuid,uuid,text,integer,smallint,boolean)',
        'public.list_branch_inventory(uuid,text,text,boolean)',
        'public.upsert_inventory_item(uuid,uuid,text,text,text,text,text,text,text,integer,integer,boolean)',
        'public.record_stock_movement(uuid,uuid,text,integer,integer,text,text)',
        'public.load_booth_supplies(uuid,uuid,uuid,integer,text,integer,text)',
        'public.upsert_accessory_unit(uuid,uuid,uuid,text,text,text,date)',
        'public.list_branch_print_jobs(uuid,text)',
        'public.confirm_print_job_result(uuid,uuid,text,integer,integer,text)',
        'public.create_reprint_job(uuid,uuid,integer,text)',
        'public.list_media_library(uuid,uuid,text,text,text)',
        'public.upsert_media_folder(uuid,uuid,uuid,text,text)',
        'public.create_media_asset(uuid,uuid,text,text,text,text,text,bigint,text,text)',
        'public.update_media_asset(uuid,uuid,uuid,text,text,text,text)',
        'public.delete_media_asset(uuid,uuid)',
        'public.get_media_asset_download(uuid,uuid)'
    ] loop
        execute format('revoke all on function %s from public, anon, authenticated', sig);
        execute format('grant execute on function %s to authenticated', sig);
    end loop;
end $$;


-- ===== migrations/005_phase5_hardening.sql =====
-- Phase 5 hardening incremental migration:
--   1. Split Owner global catalog management (upsert_inventory_item) from branch stock configuration (upsert_branch_inventory_config).
--   2. Enforce stock movement sign rules per reason, damaged consistency (delta = -damaged_delta), and restrict stocktake/adjustment/receipt away from Staff.
--   3. Add supply_kind & booth_units_per_stock_unit validation + idempotency key to load_booth_supplies.
--   4. Tighten confirm_print_job_result ('printed' full vs 'partial' vs 'failed') & create_reprint_job (valid paid session + stored final photo).
--   5. Unify branch/booth/device/supply readiness checks across kiosk_create_order, kiosk_retry_payment, process_vnpay_ipn, set_booth_operational_status, record_booth_inspection & resolve_booth_incident (preserving paid customer orders/data).
--   6. Scope stock idempotency keys per branch + canonical request_fingerprint + pg_advisory_xact_lock for concurrent retries.
--   7. Add two-phase Media upload pre-check & delete lifecycle ('deleting' state + storage_cleanup_jobs) for Storage/PostgreSQL consistency.
-- Non-destructive & idempotent: safe to run on an initialized Supabase database after 004_phase5_operations.sql.
-- ============================================================================
-- 1. Inventory Catalog Metadata & Branch Inventory Separation
-- ============================================================================

alter table public.inventory_items
    add column if not exists supply_kind text not null default 'other',
    add column if not exists booth_units_per_stock_unit integer;

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.inventory_items'::regclass
          and conname = 'inventory_items_supply_kind_check'
    ) then
        alter table public.inventory_items
            add constraint inventory_items_supply_kind_check
            check (supply_kind in ('paper', 'ink', 'accessory', 'other'));
    end if;
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.inventory_items'::regclass
          and conname = 'inventory_items_booth_conversion_check'
    ) then
        alter table public.inventory_items
            add constraint inventory_items_booth_conversion_check
            check (booth_units_per_stock_unit is null or (booth_units_per_stock_unit >= 1 and booth_units_per_stock_unit <= 1000));
    end if;
end $$;

-- Infer supply_kind cleanly for pre-existing items without overwriting already tagged items.
update public.inventory_items
set supply_kind = case
    when item_type = 'accessory' then 'accessory'
    when (sku || ' ' || name || ' ' || category_name) ~* '(paper|giấy|giay)' then 'paper'
    when (sku || ' ' || name || ' ' || category_name) ~* '(ink|mực|muc|ribbon)' then 'ink'
    else 'other'
end
where supply_kind = 'other'
  and (
      item_type = 'accessory'
      or (sku || ' ' || name || ' ' || category_name) ~* '(paper|giấy|giay|ink|mực|muc|ribbon)'
  );

drop function if exists public.upsert_inventory_item(uuid,uuid,text,text,text,text,text,text,text,integer,integer,boolean);

create or replace function public.upsert_inventory_item(
    site uuid,
    p_item_id uuid,
    p_sku text,
    p_name text,
    p_item_type text,
    p_category text default '',
    p_unit text default 'chiếc',
    p_spec text default '',
    p_tracking_method text default 'quantity',
    p_minimum_qty integer default 10,
    p_opening_qty integer default 0,
    p_is_active boolean default true,
    p_supply_kind text default null,
    p_booth_units_per_stock_unit integer default null
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_item_id uuid;
    v_inv_id uuid;
    v_sku text := upper(trim(coalesce(p_sku, '')));
    v_name text := trim(coalesce(p_name, ''));
    v_unit text := trim(coalesce(p_unit, ''));
    v_cat text := trim(coalesce(p_category, ''));
    v_supply_kind text := nullif(lower(trim(coalesce(p_supply_kind, ''))), '');
    v_conv integer := p_booth_units_per_stock_unit;
    v_created_balance boolean := false;
    v_now timestamptz := clock_timestamp();
begin
    -- Shared catalog items affect every branch, so ONLY Owner can create/modify them.
    perform public._require_branch_role(site, array['owner']);

    if v_sku = '' or v_name = '' or v_unit = ''
       or p_item_type not in ('consumable', 'accessory')
       or p_tracking_method not in ('quantity', 'unit')
       or p_minimum_qty < 0 or p_opening_qty < 0 then
        raise exception 'Invalid inventory item payload';
    end if;

    if v_supply_kind is null then
        if p_item_type = 'accessory' then
            v_supply_kind := 'accessory';
        elsif (v_sku || ' ' || v_name || ' ' || v_cat) ~* '(paper|giấy|giay)' then
            v_supply_kind := 'paper';
        elsif (v_sku || ' ' || v_name || ' ' || v_cat) ~* '(ink|mực|muc|ribbon)' then
            v_supply_kind := 'ink';
        else
            v_supply_kind := 'other';
        end if;
    end if;

    if v_supply_kind not in ('paper', 'ink', 'accessory', 'other') then
        raise exception 'Invalid supply kind';
    end if;
    if p_item_type = 'accessory' and v_supply_kind <> 'accessory' then
        raise exception 'Accessory item must have supply_kind = accessory';
    end if;
    if p_item_type = 'consumable' and v_supply_kind = 'accessory' then
        raise exception 'Consumable item cannot have supply_kind = accessory';
    end if;
    if v_conv is not null and (v_supply_kind not in ('paper', 'ink') or v_conv < 1 or v_conv > 1000) then
        raise exception 'Invalid booth conversion ratio';
    end if;

    if p_item_id is not null then
        update public.inventory_items
        set sku = v_sku,
            name = v_name,
            item_type = p_item_type,
            supply_kind = v_supply_kind,
            booth_units_per_stock_unit = v_conv,
            category_name = v_cat,
            unit = v_unit,
            specification = trim(coalesce(p_spec, '')),
            tracking_method = p_tracking_method,
            is_active = coalesce(p_is_active, true),
            updated_at = v_now
        where id = p_item_id
        returning id into v_item_id;
        if not found then
            raise exception 'Inventory item not found';
        end if;
    else
        insert into public.inventory_items (
            sku, name, item_type, supply_kind, booth_units_per_stock_unit,
            category_name, unit, specification, tracking_method, is_active, updated_at
        ) values (
            v_sku, v_name, p_item_type, v_supply_kind, v_conv,
            v_cat, v_unit, trim(coalesce(p_spec, '')),
            p_tracking_method, coalesce(p_is_active, true), v_now
        )
        on conflict (sku) do update set
            name = excluded.name,
            item_type = excluded.item_type,
            supply_kind = excluded.supply_kind,
            booth_units_per_stock_unit = excluded.booth_units_per_stock_unit,
            category_name = excluded.category_name,
            unit = excluded.unit,
            specification = excluded.specification,
            tracking_method = excluded.tracking_method,
            is_active = excluded.is_active,
            updated_at = v_now
        returning id into v_item_id;
    end if;

    insert into public.branch_inventories (branch_id, item_id, quantity_on_hand, minimum_quantity, updated_at)
    values (site, v_item_id, p_opening_qty, p_minimum_qty, v_now)
    on conflict (branch_id, item_id) do update set
        minimum_quantity = excluded.minimum_quantity,
        updated_at = v_now
    returning id, (xmax = 0) into v_inv_id, v_created_balance;

    if v_created_balance and p_opening_qty > 0 then
        insert into public.stock_movements (
            branch_id, item_id, delta, damaged_delta, reason, quantity_before, quantity_after, note, recorded_by
        ) values (
            site, v_item_id, p_opening_qty, 0, 'opening', 0, p_opening_qty, 'Tồn đầu kỳ', auth.uid()
        );
    end if;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'inventory_item', v_item_id::text, case when p_item_id is null then 'upserted' else 'updated' end,
        jsonb_build_object('sku', v_sku, 'supply_kind', v_supply_kind, 'conversion', v_conv, 'minimum_quantity', p_minimum_qty));

    return jsonb_build_object(
        'ok', true,
        'item_id', v_item_id,
        'branch_inventory_id', v_inv_id,
        'supply_kind', v_supply_kind,
        'booth_units_per_stock_unit', v_conv
    );
end $$;

create or replace function public.list_global_inventory_catalog(site uuid)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
    perform public._require_branch_role(site, array['owner', 'manager']);

    return coalesce((
        select jsonb_agg(
            jsonb_build_object(
                'id', ii.id,
                'sku', ii.sku,
                'name', ii.name,
                'item_type', ii.item_type,
                'supply_kind', ii.supply_kind,
                'booth_units_per_stock_unit', ii.booth_units_per_stock_unit,
                'category_name', ii.category_name,
                'unit', ii.unit,
                'tracking_method', ii.tracking_method,
                'is_active', ii.is_active
            )
            order by ii.item_type, ii.sku, ii.name
        )
        from public.inventory_items ii
        where ii.is_active
    ), '[]'::jsonb);
end $$;

create or replace function public.upsert_branch_inventory_config(
    site uuid,
    p_item_id uuid,
    p_minimum_qty integer,
    p_opening_qty integer default 0
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_item public.inventory_items%rowtype;
    v_inv_id uuid;
    v_created boolean := false;
    v_now timestamptz := clock_timestamp();
begin
    perform public._require_branch_role(site, array['owner', 'manager']);
    if p_minimum_qty is null or p_minimum_qty < 0 or p_opening_qty is null or p_opening_qty < 0 then
        raise exception 'Invalid branch inventory threshold or opening quantity';
    end if;

    select * into v_item from public.inventory_items where id = p_item_id and is_active;
    if not found then
        raise exception 'Active global inventory item not found';
    end if;

    insert into public.branch_inventories (branch_id, item_id, quantity_on_hand, minimum_quantity, updated_at)
    values (site, v_item.id, p_opening_qty, p_minimum_qty, v_now)
    on conflict (branch_id, item_id) do update set
        minimum_quantity = excluded.minimum_quantity,
        updated_at = v_now
    returning id, (xmax = 0) into v_inv_id, v_created;

    if v_created and p_opening_qty > 0 then
        insert into public.stock_movements (
            branch_id, item_id, delta, damaged_delta, reason, quantity_before, quantity_after, note, recorded_by
        ) values (
            site, v_item.id, p_opening_qty, 0, 'opening', 0, p_opening_qty, 'Gắn mặt hàng & tồn đầu kỳ cơ sở', auth.uid()
        );
    end if;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'branch_inventory', v_inv_id::text, 'configured',
        jsonb_build_object('item_id', v_item.id, 'sku', v_item.sku, 'minimum_quantity', p_minimum_qty));

    return jsonb_build_object(
        'ok', true,
        'branch_inventory_id', v_inv_id,
        'item_id', v_item.id,
        'minimum_quantity', p_minimum_qty,
        'created', v_created
    );
end $$;

create or replace function public.list_branch_inventory(
    site uuid,
    p_query text default null,
    p_item_type text default null,
    p_low_only boolean default false
)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_q text := nullif(trim(coalesce(p_query, '')), '');
    v_t text := nullif(trim(coalesce(p_item_type, '')), '');
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'staff', 'technician']);

    return jsonb_build_object(
        'items', coalesce((
            select jsonb_agg(
                jsonb_build_object(
                    'item_id', ii.id,
                    'branch_inventory_id', bi.id,
                    'sku', ii.sku,
                    'name', ii.name,
                    'item_type', ii.item_type,
                    'supply_kind', ii.supply_kind,
                    'booth_units_per_stock_unit', ii.booth_units_per_stock_unit,
                    'category_name', ii.category_name,
                    'unit', ii.unit,
                    'specification', ii.specification,
                    'tracking_method', ii.tracking_method,
                    'is_active', ii.is_active,
                    'quantity_on_hand', bi.quantity_on_hand,
                    'damaged_quantity', bi.damaged_quantity,
                    'minimum_quantity', bi.minimum_quantity,
                    'is_low', (bi.quantity_on_hand <= bi.minimum_quantity)
                )
                order by ii.item_type, ii.sku, ii.name
            )
            from public.branch_inventories bi
            join public.inventory_items ii on ii.id = bi.item_id
            where bi.branch_id = site
              and (v_t is null or ii.item_type = v_t)
              and (not coalesce(p_low_only, false) or bi.quantity_on_hand <= bi.minimum_quantity)
              and (v_q is null or ii.sku ilike '%' || v_q || '%' or ii.name ilike '%' || v_q || '%')
        ), '[]'::jsonb),
        'movements', coalesce((
            select jsonb_agg(
                jsonb_build_object(
                    'id', sm.id,
                    'sku', ii.sku,
                    'item_name', ii.name,
                    'unit', ii.unit,
                    'reason', sm.reason,
                    'delta', sm.delta,
                    'damaged_delta', sm.damaged_delta,
                    'quantity_before', sm.quantity_before,
                    'quantity_after', sm.quantity_after,
                    'note', sm.note,
                    'actor_email', u.email,
                    'recorded_at', sm.recorded_at
                )
                order by sm.recorded_at desc
            )
            from (
                select * from public.stock_movements
                where branch_id = site
                order by recorded_at desc
                limit 40
            ) sm
            join public.inventory_items ii on ii.id = sm.item_id
            join auth.users u on u.id = sm.recorded_by
        ), '[]'::jsonb),
        'accessory_units', coalesce((
            select jsonb_agg(
                jsonb_build_object(
                    'id', au.id,
                    'item_id', au.item_id,
                    'item_name', ii.name,
                    'accessory_code', au.accessory_code,
                    'status', au.status,
                    'condition_note', au.condition_note,
                    'acquired_at', au.acquired_at,
                    'retired_at', au.retired_at
                )
                order by au.accessory_code
            )
            from public.accessory_units au
            join public.inventory_items ii on ii.id = au.item_id
            where au.branch_id = site
        ), '[]'::jsonb)
    );
end $$;

-- ============================================================================
-- 2. Stock Movement Sign Rules, Staff Restriction & Branch Idempotency
-- ============================================================================

alter table public.stock_movements
    add column if not exists target_kind text,
    add column if not exists units_added integer,
    add column if not exists request_fingerprint text,
    add column if not exists response_payload jsonb;

drop index if exists public.stock_movements_idempotency_idx;
create unique index if not exists stock_movements_branch_idemp_idx
    on public.stock_movements (branch_id, idempotency_key)
    where idempotency_key is not null;

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.stock_movements'::regclass
          and conname = 'stock_movements_reason_sign_check'
    ) then
        alter table public.stock_movements
            add constraint stock_movements_reason_sign_check
            check (
                (reason = 'opening' and delta >= 0 and damaged_delta = 0)
                or (reason = 'receipt' and delta > 0 and damaged_delta = 0)
                or (reason in ('usage', 'booth_load', 'print_consumption') and delta < 0 and damaged_delta = 0)
                or (reason = 'damaged' and damaged_delta > 0 and delta = -damaged_delta)
                or (reason in ('stocktake', 'adjustment') and (delta <> 0 or damaged_delta <> 0))
            ) not valid;
    end if;
end $$;

create or replace function public.record_stock_movement(
    site uuid,
    p_item_id uuid,
    p_reason text,
    p_delta integer,
    p_damaged_delta integer default 0,
    p_note text default '',
    p_idempotency_key text default null
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_role text;
    v_inv public.branch_inventories%rowtype;
    v_new_qty integer;
    v_new_dmg integer;
    v_key text := nullif(trim(coalesce(p_idempotency_key, '')), '');
    v_note text := trim(coalesce(p_note, ''));
    v_delta integer := coalesce(p_delta, 0);
    v_dmg_delta integer := coalesce(p_damaged_delta, 0);
    v_fp text;
    v_existing public.stock_movements%rowtype;
    v_resp jsonb;
begin
    v_role := public._require_branch_role(site, array['owner', 'manager', 'staff']);
    if p_reason not in ('receipt', 'usage', 'adjustment', 'stocktake', 'damaged') then
        raise exception 'Invalid movement reason';
    end if;

    -- Staff can only record outbound consumption ('usage') or mark broken items ('damaged').
    -- Receipt, stocktake and adjustment require Manager or Owner authority.
    if v_role = 'staff' and p_reason not in ('usage', 'damaged') then
        raise exception 'Staff cannot record this stock movement reason' using errcode = '42501';
    end if;

    if p_reason = 'receipt' then
        if v_delta <= 0 or v_dmg_delta <> 0 then
            raise exception 'Receipt must increase usable stock (delta > 0, damaged_delta = 0)';
        end if;
    elsif p_reason = 'usage' then
        if v_delta >= 0 or v_dmg_delta <> 0 then
            raise exception 'Usage must decrease usable stock (delta < 0, damaged_delta = 0)';
        end if;
    elsif p_reason = 'damaged' then
        if v_dmg_delta <= 0 or v_delta <> -v_dmg_delta then
            raise exception 'Damaged record must convert usable stock 1-for-1 (delta = -damaged_delta, damaged_delta > 0)';
        end if;
        if v_note = '' then
            raise exception 'Reason/note is required for adjustment, stocktake or damaged record';
        end if;
    elsif p_reason in ('stocktake', 'adjustment') then
        if v_delta = 0 and v_dmg_delta = 0 then
            raise exception 'Stock change cannot be zero';
        end if;
        if v_note = '' then
            raise exception 'Reason/note is required for adjustment, stocktake or damaged record';
        end if;
    end if;

    if v_key is not null then
        v_fp := 'move|' || site::text || '|' || p_item_id::text || '|' || p_reason || '|' || v_delta::text || '|' || v_dmg_delta::text;
        perform pg_advisory_xact_lock(hashtext('stock_idemp:' || site::text || ':' || v_key));

        select * into v_existing
        from public.stock_movements
        where branch_id = site and idempotency_key = v_key;
        if found then
            if v_existing.request_fingerprint is distinct from v_fp
               and (v_existing.item_id <> p_item_id
                    or v_existing.reason <> p_reason
                    or v_existing.delta <> v_delta
                    or v_existing.damaged_delta <> v_dmg_delta) then
                raise exception 'idempotency_key_conflict';
            end if;
            if v_existing.request_fingerprint is not null and v_existing.request_fingerprint <> v_fp then
                raise exception 'idempotency_key_conflict';
            end if;
            return coalesce(
                v_existing.response_payload,
                jsonb_build_object(
                    'quantity_before', v_existing.quantity_before,
                    'quantity_after', v_existing.quantity_after
                )
            ) || jsonb_build_object('ok', true, 'idempotent', true);
        end if;
    end if;

    select * into v_inv
    from public.branch_inventories
    where branch_id = site and item_id = p_item_id
    for update;
    if not found then
        raise exception 'Item not stocked in this branch';
    end if;

    v_new_qty := v_inv.quantity_on_hand + v_delta;
    v_new_dmg := v_inv.damaged_quantity + v_dmg_delta;
    if v_new_qty < 0 or v_new_dmg < 0 then
        raise exception 'insufficient_stock';
    end if;

    update public.branch_inventories
    set quantity_on_hand = v_new_qty,
        damaged_quantity = v_new_dmg,
        updated_at = clock_timestamp()
    where id = v_inv.id;

    v_resp := jsonb_build_object(
        'ok', true,
        'idempotent', false,
        'quantity_before', v_inv.quantity_on_hand,
        'quantity_after', v_new_qty,
        'damaged_quantity', v_new_dmg,
        'is_low', (v_new_qty <= v_inv.minimum_quantity)
    );

    insert into public.stock_movements (
        branch_id, item_id, delta, damaged_delta, reason, quantity_before, quantity_after,
        note, idempotency_key, request_fingerprint, response_payload, recorded_by
    ) values (
        site, p_item_id, v_delta, v_dmg_delta, p_reason,
        v_inv.quantity_on_hand, v_new_qty, v_note, v_key, v_fp, v_resp, auth.uid()
    );

    if p_reason in ('adjustment', 'stocktake') then
        insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
        values (site, auth.uid(), 'branch_inventory', v_inv.id::text, 'stock_' || p_reason,
            jsonb_build_object('before', v_inv.quantity_on_hand, 'after', v_new_qty, 'damaged_delta', v_dmg_delta, 'note', v_note));
    end if;

    return v_resp;
end $$;

-- ============================================================================
-- 3. Load Booth Supplies: Supply Type, Conversion & Idempotency
-- ============================================================================

drop function if exists public.load_booth_supplies(uuid,uuid,uuid,integer,text,integer,text);

create or replace function public.load_booth_supplies(
    site uuid,
    p_booth_id uuid,
    p_item_id uuid,
    p_quantity integer,
    p_target_kind text,
    p_units_added integer,
    p_note text default '',
    p_idempotency_key text default null
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_item public.inventory_items%rowtype;
    v_inv public.branch_inventories%rowtype;
    v_booth public.booths%rowtype;
    v_key text := nullif(trim(coalesce(p_idempotency_key, '')), '');
    v_fp text;
    v_existing public.stock_movements%rowtype;
    v_new_stock integer;
    v_new_paper integer;
    v_new_ink smallint;
    v_now timestamptz := clock_timestamp();
    v_resp jsonb;
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'technician']);

    if p_quantity is null or p_quantity < 1 or p_quantity > 100
       or p_units_added is null or p_units_added <= 0
       or p_target_kind not in ('paper', 'ink') then
        raise exception 'Invalid booth supply transfer payload';
    end if;

    select * into v_item from public.inventory_items where id = p_item_id and is_active;
    if not found then
        raise exception 'Active supply item not found';
    end if;
    if v_item.item_type <> 'consumable' or v_item.supply_kind <> p_target_kind then
        raise exception 'Item supply kind does not match target booth supply';
    end if;

    if v_item.booth_units_per_stock_unit is not null then
        if p_units_added <> p_quantity * v_item.booth_units_per_stock_unit then
            raise exception 'Invalid supply conversion ratio';
        end if;
    elsif p_target_kind = 'paper' then
        if p_units_added < p_quantity or p_units_added > p_quantity * 1000 then
            raise exception 'Invalid paper conversion ratio';
        end if;
    else
        if p_units_added < p_quantity or p_units_added > least(100, p_quantity * 100) then
            raise exception 'Invalid ink conversion ratio';
        end if;
    end if;

    if v_key is not null then
        v_fp := 'load|' || site::text || '|' || p_booth_id::text || '|' || p_item_id::text || '|' || p_quantity::text || '|' || p_target_kind || '|' || p_units_added::text;
        perform pg_advisory_xact_lock(hashtext('stock_idemp:' || site::text || ':' || v_key));

        select * into v_existing
        from public.stock_movements
        where branch_id = site and idempotency_key = v_key;
        if found then
            if v_existing.request_fingerprint is distinct from v_fp then
                raise exception 'idempotency_key_conflict';
            end if;
            return coalesce(v_existing.response_payload, '{}'::jsonb) || jsonb_build_object('ok', true, 'idempotent', true);
        end if;
    end if;

    select * into v_inv
    from public.branch_inventories
    where branch_id = site and item_id = p_item_id
    for update;
    if not found then
        raise exception 'Supply item not stocked in this branch';
    end if;

    select * into v_booth
    from public.booths
    where id = p_booth_id and branch_id = site
    for update;
    if not found then
        raise exception 'Booth not found';
    end if;

    if p_target_kind = 'paper' and (v_booth.paper_remaining + p_units_added) > 5000 then
        raise exception 'Booth paper capacity limit exceeded';
    end if;
    if p_target_kind = 'ink' and v_booth.ink_remaining_percent >= 100 then
        raise exception 'Booth ink is already at 100 percent';
    end if;

    v_new_stock := v_inv.quantity_on_hand - p_quantity;
    if v_new_stock < 0 then
        raise exception 'insufficient_stock';
    end if;

    update public.branch_inventories
    set quantity_on_hand = v_new_stock,
        updated_at = v_now
    where id = v_inv.id;

    v_new_paper := case when p_target_kind = 'paper' then v_booth.paper_remaining + p_units_added else v_booth.paper_remaining end;
    v_new_ink := case when p_target_kind = 'ink' then least(100, v_booth.ink_remaining_percent + p_units_added)::smallint else v_booth.ink_remaining_percent end;

    update public.booths
    set paper_remaining = v_new_paper,
        ink_remaining_percent = v_new_ink,
        updated_at = v_now
    where id = v_booth.id;

    v_resp := jsonb_build_object(
        'ok', true,
        'idempotent', false,
        'warehouse_quantity_after', v_new_stock,
        'booth_paper_remaining', v_new_paper,
        'booth_ink_remaining_percent', v_new_ink
    );

    insert into public.stock_movements (
        branch_id, item_id, delta, damaged_delta, reason, quantity_before, quantity_after,
        note, booth_id, target_kind, units_added, idempotency_key, request_fingerprint, response_payload, recorded_by
    ) values (
        site, p_item_id, -p_quantity, 0, 'booth_load', v_inv.quantity_on_hand, v_new_stock,
        coalesce(nullif(trim(coalesce(p_note, '')), ''), 'Nạp vật tư vào ' || coalesce(v_booth.display_name, v_booth.code)),
        v_booth.id, p_target_kind, p_units_added, v_key, v_fp, v_resp, auth.uid()
    );

    insert into public.device_maintenance_logs (
        branch_id, booth_id, actor_id, action_type, paper_remaining, ink_remaining_percent, note
    ) values (
        site, v_booth.id, auth.uid(), 'supplies_loaded', v_new_paper, v_new_ink,
        'Nạp ' || p_quantity || ' từ kho -> ' || p_target_kind || ' +' || p_units_added
    );

    return v_resp;
end $$;

-- ============================================================================
-- 4. Print Jobs Tightening: Full / Partial / Failed & Valid Reprint Guard
-- ============================================================================

do $$
declare
    c record;
begin
    for c in
        select conname
        from pg_constraint
        where conrelid = 'public.print_jobs'::regclass
          and contype = 'c'
          and pg_get_constraintdef(oid) like '%queued%'
          and pg_get_constraintdef(oid) like '%printed%'
    loop
        execute format('alter table public.print_jobs drop constraint if exists %I', c.conname);
    end loop;

    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.print_jobs'::regclass
          and conname = 'print_jobs_status_check'
    ) then
        alter table public.print_jobs
            add constraint print_jobs_status_check
            check (status in ('queued', 'printed', 'partial', 'failed'));
    end if;
end $$;

create or replace function public.confirm_print_job_result(
    site uuid,
    p_print_job_id uuid,
    p_status text,
    p_printed_copies integer,
    p_wasted_copies integer default 0,
    p_error_description text default ''
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_pj public.print_jobs%rowtype;
    v_ps public.photo_sessions%rowtype;
    v_booth public.booths%rowtype;
    v_paper_used integer;
    v_ink_used numeric;
    v_new_paper integer;
    v_new_ink smallint;
    v_desc text := trim(coalesce(p_error_description, ''));
    v_now timestamptz := clock_timestamp();
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'staff', 'technician']);

    if p_status not in ('printed', 'partial', 'failed')
       or p_printed_copies is null or p_printed_copies < 0
       or p_wasted_copies is null or p_wasted_copies < 0 then
        raise exception 'Invalid print confirmation payload';
    end if;

    select * into v_pj from public.print_jobs where id = p_print_job_id for update;
    if not found then
        raise exception 'Print job not found';
    end if;

    select * into v_ps from public.photo_sessions where id = v_pj.session_id;
    if coalesce(v_pj.branch_id, v_ps.branch_id) <> site then
        raise exception 'Access denied' using errcode = '42501';
    end if;
    if p_printed_copies > v_pj.requested_copies then
        raise exception 'Printed copies cannot exceed requested copies';
    end if;

    if p_status = 'printed' and p_printed_copies <> v_pj.requested_copies then
        raise exception 'Cannot confirm printed when printed copies are less than requested; use partial or failed';
    end if;
    if p_status = 'partial' and (p_printed_copies <= 0 or p_printed_copies >= v_pj.requested_copies or v_desc = '') then
        raise exception 'Partial print confirmation requires 0 < printed < requested and a note/reason';
    end if;
    if p_status = 'failed' and (p_printed_copies <> 0 or v_desc = '') then
        raise exception 'Failed print confirmation requires printed_copies = 0 and error description';
    end if;

    select * into v_booth from public.booths where id = coalesce(v_pj.booth_id, v_ps.booth_id) for update;

    if v_pj.supplies_deducted or v_pj.status <> 'queued' then
        if v_pj.status = p_status
           and v_pj.printed_copies = p_printed_copies
           and v_pj.wasted_copies = p_wasted_copies then
            return jsonb_build_object(
                'ok', true,
                'idempotent', true,
                'print_job_id', v_pj.id,
                'status', v_pj.status,
                'paper_remaining', v_booth.paper_remaining,
                'ink_remaining_percent', v_booth.ink_remaining_percent
            );
        end if;
        raise exception 'print_job_already_confirmed';
    end if;

    v_paper_used := (p_printed_copies + p_wasted_copies) * v_booth.paper_per_copy;
    v_ink_used := (p_printed_copies + p_wasted_copies) * v_booth.ink_percent_per_copy;
    v_new_paper := greatest(0, v_booth.paper_remaining - v_paper_used);
    v_new_ink := greatest(0, round(v_booth.ink_remaining_percent - v_ink_used))::smallint;

    update public.booths
    set paper_remaining = v_new_paper,
        ink_remaining_percent = v_new_ink,
        updated_at = v_now
    where id = v_booth.id;

    update public.print_jobs
    set branch_id = site,
        booth_id = v_booth.id,
        status = p_status,
        printed_copies = p_printed_copies,
        wasted_copies = p_wasted_copies,
        error_description = v_desc,
        confirmed_by = auth.uid(),
        completed_at = v_now,
        supplies_deducted = true,
        updated_at = v_now
    where id = v_pj.id;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'print_job', v_pj.id::text, 'confirmed_' || p_status,
        jsonb_build_object('printed', p_printed_copies, 'wasted', p_wasted_copies, 'paper_remaining', v_new_paper));

    return jsonb_build_object(
        'ok', true,
        'idempotent', false,
        'print_job_id', v_pj.id,
        'status', p_status,
        'paper_used', v_paper_used,
        'paper_remaining', v_new_paper,
        'ink_remaining_percent', v_new_ink
    );
end $$;

create or replace function public.create_reprint_job(
    site uuid,
    p_session_id uuid,
    p_copies integer,
    p_note text default ''
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ps public.photo_sessions%rowtype;
    v_order_status text;
    v_col public.photo_collections%rowtype;
    v_id uuid;
    v_now timestamptz := clock_timestamp();
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'staff', 'technician']);

    if p_copies is null or p_copies <= 0 or p_copies > 16 then
        raise exception 'Invalid reprint copy count';
    end if;

    select * into v_ps from public.photo_sessions where id = p_session_id and branch_id = site;
    if not found then
        raise exception 'Session not found in branch';
    end if;
    if v_ps.status = 'cancelled' then
        raise exception 'Cannot reprint cancelled session';
    end if;

    select status into v_order_status from public.service_orders where id = v_ps.order_id;
    if v_order_status <> 'paid' then
        raise exception 'Valid paid order is required for reprint';
    end if;

    select * into v_col from public.photo_collections where session_id = v_ps.id;
    if not found
       or v_col.expired_cleaned_at is not null
       or (v_col.expires_at is not null and v_col.expires_at <= v_now) then
        raise exception 'Valid stored final photo is required for reprint';
    end if;

    if not exists (
        select 1 from public.media_files mf
        where mf.collection_id = v_col.id
          and mf.position = 0
          and mf.slot = 'final'
          and mf.state = 'stored'
    ) then
        raise exception 'Valid stored final photo is required for reprint';
    end if;

    insert into public.print_jobs (
        session_id, branch_id, booth_id, kind, status, requested_copies, note, supplies_deducted
    ) values (
        v_ps.id, site, v_ps.booth_id, 'reprint', 'queued', p_copies,
        coalesce(nullif(trim(coalesce(p_note, '')), ''), 'Yêu cầu in lại phần còn thiếu'), false
    )
    returning id into v_id;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'print_job', v_id::text, 'reprint_queued',
        jsonb_build_object('session_id', v_ps.id, 'copies', p_copies));

    return jsonb_build_object('ok', true, 'print_job_id', v_id);
end $$;

-- ============================================================================
-- 5. Unified Branch / Booth / Critical Device / Supply Readiness Helper
-- ============================================================================

create or replace function public._evaluate_booth_readiness(
    p_booth_id uuid,
    p_requested_copies integer default null,
    p_check_booth_status boolean default true,
    p_check_active_session boolean default false,
    p_exclude_order_id uuid default null,
    p_exclude_incident_id uuid default null,
    p_exclude_device_id uuid default null,
    p_override_paper integer default null,
    p_override_ink smallint default null
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_booth public.booths%rowtype;
    v_branch public.branches%rowtype;
    v_paper integer;
    v_ink smallint;
    v_needed_paper integer;
begin
    select * into v_booth from public.booths where id = p_booth_id;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'booth_unavailable', 'detail', 'booth_not_found');
    end if;

    select * into v_branch from public.branches where id = v_booth.branch_id;
    if v_branch.operating_status <> 'active' then
        return jsonb_build_object('ok', false, 'error', 'branch_unavailable', 'operating_status', v_branch.operating_status);
    end if;

    if p_check_booth_status and v_booth.operational_status <> 'ready' then
        return jsonb_build_object('ok', false, 'error', 'booth_unavailable', 'operational_status', v_booth.operational_status);
    end if;

    if p_check_active_session and exists (
        select 1 from public.photo_sessions ps
        where ps.booth_id = v_booth.id
          and ps.status in ('granted', 'capturing', 'syncing')
          and (p_exclude_order_id is null or ps.order_id <> p_exclude_order_id)
    ) then
        return jsonb_build_object('ok', false, 'error', 'booth_busy');
    end if;

    if exists (
        select 1 from public.booth_incidents bi
        where bi.booth_id = v_booth.id
          and (p_exclude_incident_id is null or bi.id <> p_exclude_incident_id)
          and bi.status in ('open', 'in_progress', 'escalated')
          and bi.severity in ('high', 'critical')
    ) then
        return jsonb_build_object('ok', false, 'error', 'booth_has_blocking_incident');
    end if;

    if exists (
        select 1 from public.booth_devices d
        where d.booth_id = v_booth.id
          and (p_exclude_device_id is null or d.id <> p_exclude_device_id)
          and d.device_type in ('camera', 'printer')
          and d.status in ('faulty', 'maintenance')
    ) then
        return jsonb_build_object('ok', false, 'error', 'booth_device_unavailable', 'detail', 'unhealthy_critical_device');
    end if;

    if not exists (
        select 1 from public.booth_devices d
        where d.booth_id = v_booth.id
          and d.device_type = 'camera'
          and (d.status = 'ready' or (p_exclude_device_id is not null and d.id = p_exclude_device_id and d.status <> 'retired'))
    ) or not exists (
        select 1 from public.booth_devices d
        where d.booth_id = v_booth.id
          and d.device_type = 'printer'
          and (d.status = 'ready' or (p_exclude_device_id is not null and d.id = p_exclude_device_id and d.status <> 'retired'))
    ) then
        return jsonb_build_object('ok', false, 'error', 'booth_device_unavailable', 'detail', 'missing_or_retired_critical_device');
    end if;

    v_paper := coalesce(p_override_paper, v_booth.paper_remaining);
    v_ink := coalesce(p_override_ink, v_booth.ink_remaining_percent);
    v_needed_paper := greatest(coalesce(p_requested_copies, 0) * v_booth.paper_per_copy, v_booth.min_paper_required);

    if v_paper < v_needed_paper or v_ink < v_booth.min_ink_required then
        return jsonb_build_object(
            'ok', false,
            'error', 'booth_supplies_low',
            'paper_remaining', v_paper,
            'ink_remaining_percent', v_ink
        );
    end if;

    return jsonb_build_object('ok', true);
end $$;

revoke all on function public._evaluate_booth_readiness(uuid,integer,boolean,boolean,uuid,uuid,uuid,integer,smallint) from public, anon, authenticated;

-- New booths start in 'maintenance' until required camera & printer devices are attached and verified.
create or replace function public.upsert_booth(
    site uuid,
    p_booth_id uuid,
    p_code text,
    p_display_name text,
    p_concept text default '',
    p_description text default '',
    p_min_paper integer default 8,
    p_min_ink smallint default 5,
    p_paper_per_copy integer default 1,
    p_ink_per_copy numeric default 0
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_id uuid;
    v_code text := upper(trim(coalesce(p_code, '')));
    v_name text := trim(coalesce(p_display_name, ''));
begin
    perform public._require_branch_role(site, array['owner', 'manager']);
    if v_code = '' or v_name = '' or p_min_paper < 0 or p_min_ink < 0 or p_min_ink > 100
       or p_paper_per_copy < 1 or p_ink_per_copy < 0 or p_ink_per_copy > 10 then
        raise exception 'Invalid booth payload';
    end if;

    if p_booth_id is not null then
        update public.booths
        set code = v_code,
            display_name = v_name,
            concept = trim(coalesce(p_concept, '')),
            description = trim(coalesce(p_description, '')),
            min_paper_required = p_min_paper,
            min_ink_required = p_min_ink,
            paper_per_copy = p_paper_per_copy,
            ink_percent_per_copy = p_ink_per_copy,
            updated_at = clock_timestamp()
        where id = p_booth_id and branch_id = site
        returning id into v_id;
        if not found then
            raise exception 'Booth not found';
        end if;
    else
        insert into public.booths (
            branch_id, code, display_name, concept, description,
            operational_status, min_paper_required, min_ink_required, paper_per_copy, ink_percent_per_copy, updated_at
        ) values (
            site, v_code, v_name, trim(coalesce(p_concept, '')), trim(coalesce(p_description, '')),
            'maintenance', p_min_paper, p_min_ink, p_paper_per_copy, p_ink_per_copy, clock_timestamp()
        )
        returning id into v_id;
    end if;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'booth', v_id::text, case when p_booth_id is null then 'created' else 'updated' end,
        jsonb_build_object('code', v_code, 'display_name', v_name, 'concept', p_concept));

    return jsonb_build_object('ok', true, 'booth_id', v_id, 'code', v_code);
end $$;

create or replace function public.set_booth_operational_status(site uuid, target_booth uuid, next_status text)
returns void
language plpgsql security definer set search_path = '' as $$
declare
    v_booth public.booths%rowtype;
    v_ready jsonb;
begin
    perform public._require_branch_role(site, array['owner', 'manager']);
    if next_status not in ('ready', 'maintenance', 'disabled') or next_status is null then
        raise exception 'Invalid booth status';
    end if;

    select * into v_booth from public.booths where id = target_booth and branch_id = site for update;
    if not found then
        raise exception 'Booth not found';
    end if;

    if next_status = 'ready' then
        v_ready := public._evaluate_booth_readiness(v_booth.id, null, false, false);
        if not coalesce((v_ready ->> 'ok')::boolean, false) then
            raise exception 'Booth does not meet ready conditions (%)', coalesce(v_ready ->> 'detail', v_ready ->> 'error');
        end if;
    end if;

    update public.booths
    set operational_status = next_status,
        updated_at = clock_timestamp()
    where id = v_booth.id;

    insert into public.device_maintenance_logs (
        branch_id, booth_id, actor_id, action_type, previous_status, new_status,
        paper_remaining, ink_remaining_percent, note
    ) values (
        site, v_booth.id, auth.uid(), 'status_change', v_booth.operational_status, next_status,
        v_booth.paper_remaining, v_booth.ink_remaining_percent, 'Cập nhật trạng thái máy chụp'
    );

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'booth', v_booth.id::text, 'status_change',
        jsonb_build_object('previous_status', v_booth.operational_status, 'new_status', next_status));
end $$;

create or replace function public.record_booth_inspection(
    site uuid,
    p_booth_id uuid,
    p_next_status text,
    p_paper integer,
    p_ink smallint,
    p_note text
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_booth public.booths%rowtype;
    v_prev_status text;
    v_clean_note text := trim(coalesce(p_note, ''));
    v_ready jsonb;
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'technician']);

    if p_next_status not in ('ready', 'maintenance', 'disabled') then
        raise exception 'Invalid booth status';
    end if;
    if p_paper is null or p_paper < 0 or p_ink is null or p_ink < 0 or p_ink > 100 then
        raise exception 'Invalid paper or ink value';
    end if;
    if v_clean_note = '' then
        raise exception 'Inspection note is required';
    end if;

    select * into v_booth
    from public.booths
    where id = p_booth_id and branch_id = site
    for update;
    if not found then
        raise exception 'Booth not found';
    end if;
    v_prev_status := v_booth.operational_status;

    if p_next_status = 'ready' then
        v_ready := public._evaluate_booth_readiness(v_booth.id, null, false, false, null, null, null, p_paper, p_ink);
        if not coalesce((v_ready ->> 'ok')::boolean, false) then
            raise exception 'Booth does not meet ready conditions (%)', coalesce(v_ready ->> 'detail', v_ready ->> 'error');
        end if;
    end if;

    update public.booths
    set operational_status = p_next_status,
        paper_remaining = p_paper,
        ink_remaining_percent = p_ink,
        updated_at = clock_timestamp()
    where id = v_booth.id;

    insert into public.device_maintenance_logs (
        branch_id, booth_id, actor_id, action_type, previous_status, new_status,
        paper_remaining, ink_remaining_percent, note
    ) values (
        site, v_booth.id, auth.uid(), 'inspection', v_prev_status, p_next_status,
        p_paper, p_ink, v_clean_note
    );

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'booth', v_booth.id::text, 'inspection',
        jsonb_build_object('previous_status', v_prev_status, 'new_status', p_next_status, 'paper', p_paper, 'ink', p_ink));

    return jsonb_build_object('ok', true, 'operational_status', p_next_status, 'paper_remaining', p_paper, 'ink_remaining_percent', p_ink);
end $$;

create or replace function public.resolve_booth_incident(
    site uuid,
    p_incident_id uuid,
    p_resolution_note text,
    p_paper integer default null,
    p_ink smallint default null,
    p_return_booth_ready boolean default false
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_inc public.booth_incidents%rowtype;
    v_booth public.booths%rowtype;
    v_dev public.booth_devices%rowtype;
    v_note text := trim(coalesce(p_resolution_note, ''));
    v_now timestamptz := clock_timestamp();
    v_final_paper integer;
    v_final_ink smallint;
    v_booth_status text;
    v_ready jsonb;
    v_usable_inc_device uuid := null;
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'technician']);

    if v_note = '' then
        raise exception 'Resolution note is required to close an incident';
    end if;
    if p_paper is not null and p_paper < 0 then
        raise exception 'Invalid paper count';
    end if;
    if p_ink is not null and (p_ink < 0 or p_ink > 100) then
        raise exception 'Invalid ink percent';
    end if;

    select * into v_inc
    from public.booth_incidents
    where id = p_incident_id and branch_id = site
    for update;
    if not found then
        raise exception 'Incident not found';
    end if;
    if v_inc.status not in ('in_progress', 'escalated') then
        raise exception 'Incident must be claimed/in_progress before resolution';
    end if;

    select * into v_booth from public.booths where id = v_inc.booth_id for update;
    v_final_paper := coalesce(p_paper, v_booth.paper_remaining);
    v_final_ink := coalesce(p_ink, v_booth.ink_remaining_percent);

    if v_inc.device_id is not null then
        select * into v_dev from public.booth_devices where id = v_inc.device_id for update;
        if found and v_dev.status <> 'retired' then
            v_usable_inc_device := v_dev.id;
        end if;
    end if;

    if coalesce(p_return_booth_ready, false) then
        v_ready := public._evaluate_booth_readiness(
            v_booth.id,
            null,
            false,
            false,
            null,
            v_inc.id,
            v_usable_inc_device,
            v_final_paper,
            v_final_ink
        );
        if not coalesce((v_ready ->> 'ok')::boolean, false) then
            raise exception 'Booth does not meet ready conditions (%)', coalesce(v_ready ->> 'detail', v_ready ->> 'error');
        end if;
    end if;

    update public.booth_incidents
    set status = 'resolved',
        assigned_to = coalesce(assigned_to, auth.uid()),
        assigned_at = coalesce(assigned_at, v_now),
        resolved_by = auth.uid(),
        resolved_at = greatest(v_now, opened_at),
        resolution_note = v_note,
        updated_at = v_now
    where id = v_inc.id;

    if v_usable_inc_device is not null and coalesce(p_return_booth_ready, false) then
        update public.booth_devices
        set status = 'ready',
            updated_at = v_now
        where id = v_usable_inc_device and status <> 'retired';
    end if;

    v_booth_status := case when coalesce(p_return_booth_ready, false) then 'ready' else v_booth.operational_status end;
    update public.booths
    set paper_remaining = v_final_paper,
        ink_remaining_percent = v_final_ink,
        operational_status = v_booth_status,
        updated_at = v_now
    where id = v_booth.id;

    insert into public.device_maintenance_logs (
        branch_id, booth_id, device_id, incident_id, actor_id, action_type,
        previous_status, new_status, paper_remaining, ink_remaining_percent, note
    ) values (
        site, v_booth.id, v_inc.device_id, v_inc.id, auth.uid(), 'incident_resolved',
        v_booth.operational_status, v_booth_status, v_final_paper, v_final_ink, v_note
    );

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'incident', v_inc.id::text, 'resolved',
        jsonb_build_object('return_booth_ready', coalesce(p_return_booth_ready, false), 'booth_status', v_booth_status));

    return jsonb_build_object('ok', true, 'incident_id', v_inc.id, 'status', 'resolved', 'booth_status', v_booth_status);
end $$;

create or replace function public.kiosk_create_order(
    p_token_hash text,
    p_filter_code text,
    p_package_code text,
    p_print_copies smallint,
    p_order_code text,
    p_merchant_ref text,
    p_expire_minutes integer default 15
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_booth public.booths%rowtype;
    v_ready jsonb;
    v_filter public.camera_filters%rowtype;
    v_pkg public.packages%rowtype;
    v_price public.package_prices%rowtype;
    v_amount integer;
    v_now timestamptz := clock_timestamp();
    v_expires timestamptz;
    v_order_id uuid;
    v_expire_mins integer := greatest(1, least(coalesce(p_expire_minutes, 15), 60));
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select * into v_booth
    from public.booths
    where id = (v_ctx ->> 'booth_id')::uuid
    for update;

    select * into v_filter
    from public.camera_filters
    where code = trim(coalesce(p_filter_code, '')) and is_active;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'invalid_filter');
    end if;

    select * into v_pkg
    from public.packages
    where (code = trim(coalesce(p_package_code, '')) or frame_code = trim(coalesce(p_package_code, '')))
      and is_active;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'invalid_package');
    end if;

    select * into v_price
    from public.package_prices
    where package_id = v_pkg.id
      and is_active
      and effective_from <= v_now
      and (effective_to is null or effective_to > v_now)
    order by effective_from desc
    limit 1;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'price_not_configured');
    end if;

    if p_print_copies is null or p_print_copies < v_pkg.included_copies or p_print_copies > v_pkg.max_copies then
        return jsonb_build_object(
            'ok', false,
            'error', 'invalid_print_copies',
            'min', v_pkg.included_copies,
            'max', v_pkg.max_copies
        );
    end if;

    v_ready := public._evaluate_booth_readiness(v_booth.id, p_print_copies::integer, true, true);
    if not coalesce((v_ready ->> 'ok')::boolean, false) then
        return v_ready;
    end if;

    if p_order_code is null or trim(p_order_code) = '' or p_merchant_ref is null or trim(p_merchant_ref) = '' then
        return jsonb_build_object('ok', false, 'error', 'invalid_reference');
    end if;

    v_amount := v_price.base_price_vnd + greatest(p_print_copies - v_pkg.included_copies, 0) * v_price.extra_copy_price_vnd;
    v_expires := v_now + make_interval(mins => v_expire_mins);

    insert into public.service_orders (
        code, branch_id, booth_id, package_id, amount_vnd, print_copies, created_at,
        status, camera_filter_id, price_id,
        package_code_snapshot, package_name_snapshot, frame_code_snapshot,
        filter_code_snapshot, filter_name_snapshot,
        base_price_vnd, included_copies_snapshot, extra_copy_price_vnd,
        capture_count_snapshot, deliver_shots_snapshot, expires_at
    ) values (
        trim(p_order_code), v_booth.branch_id, v_booth.id, v_pkg.id, v_amount, p_print_copies, v_now,
        'pending_payment', v_filter.id, v_price.id,
        v_pkg.code, v_pkg.name, coalesce(v_pkg.frame_code, v_pkg.code),
        v_filter.code, v_filter.name,
        v_price.base_price_vnd, v_pkg.included_copies, v_price.extra_copy_price_vnd,
        v_pkg.capture_count, v_pkg.deliver_shots, v_expires
    )
    returning id into v_order_id;

    insert into public.payment_attempts (
        order_id, merchant_reference, amount_vnd, status, provider, created_at, expires_at, updated_at
    ) values (
        v_order_id, trim(p_merchant_ref), v_amount, 'pending', 'vnpay', v_now, v_expires, v_now
    );

    return jsonb_build_object(
        'ok', true,
        'order_id', v_order_id,
        'order_code', trim(p_order_code),
        'merchant_reference', trim(p_merchant_ref),
        'amount_vnd', v_amount,
        'print_copies', p_print_copies,
        'expires_at', v_expires,
        'package_code', v_pkg.code,
        'package_name', v_pkg.name,
        'frame_code', coalesce(v_pkg.frame_code, v_pkg.code),
        'filter_code', v_filter.code,
        'filter_name', v_filter.name,
        'booth_code', v_booth.code,
        'booth_name', coalesce(v_booth.display_name, 'Máy chụp ' || v_booth.code),
        'branch_name', v_ctx ->> 'branch_name'
    );
end $$;

create or replace function public.kiosk_retry_payment(
    p_token_hash text,
    p_order_code text,
    p_merchant_ref text,
    p_expire_minutes integer default 15
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_ctx jsonb;
    v_booth public.booths%rowtype;
    v_order public.service_orders%rowtype;
    v_pending public.payment_attempts%rowtype;
    v_session public.photo_sessions%rowtype;
    v_ready jsonb;
    v_collection_id uuid;
    v_required integer;
    v_now timestamptz := clock_timestamp();
    v_expires timestamptz;
    v_expire_mins integer := greatest(1, least(coalesce(p_expire_minutes, 15), 60));
begin
    v_ctx := public.kiosk_resolve_context(p_token_hash);
    if not coalesce((v_ctx ->> 'ok')::boolean, false) then
        return v_ctx;
    end if;

    select * into v_booth
    from public.booths
    where id = (v_ctx ->> 'booth_id')::uuid
    for update;

    select * into v_order
    from public.service_orders
    where code = trim(coalesce(p_order_code, ''))
      and booth_id = v_booth.id
    for update;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'order_not_found');
    end if;

    update public.payment_attempts
    set status = 'expired',
        updated_at = v_now
    where order_id = v_order.id
      and status = 'pending'
      and expires_at is not null
      and expires_at <= v_now;

    -- Always preserve paid customer order & session even if booth state changed after payment.
    if v_order.status = 'paid' then
        select * into v_session from public.photo_sessions where order_id = v_order.id;
        select id into v_collection_id from public.photo_collections where session_id = v_session.id;
        select count(*) into v_required from public.media_files where collection_id = v_collection_id;
        return jsonb_build_object(
            'ok', true,
            'already_paid', true,
            'order_code', v_order.code,
            'amount_vnd', v_order.amount_vnd,
            'session_code', v_session.code,
            'session_status', v_session.status,
            'collection_id', v_collection_id,
            'required_files', v_required
        );
    end if;

    if v_order.status = 'cancelled' then
        return jsonb_build_object('ok', false, 'error', 'order_cancelled');
    end if;

    v_ready := public._evaluate_booth_readiness(v_booth.id, v_order.print_copies::integer, true, true, v_order.id);
    if not coalesce((v_ready ->> 'ok')::boolean, false) then
        return v_ready;
    end if;

    select * into v_pending
    from public.payment_attempts
    where order_id = v_order.id and status = 'pending'
    order by created_at desc
    limit 1;

    if found then
        return jsonb_build_object(
            'ok', false,
            'error', 'active_attempt_pending',
            'order_code', v_order.code,
            'merchant_reference', v_pending.merchant_reference,
            'amount_vnd', v_pending.amount_vnd,
            'expires_at', v_pending.expires_at
        );
    end if;

    if p_merchant_ref is null or trim(p_merchant_ref) = '' then
        return jsonb_build_object('ok', false, 'error', 'invalid_reference');
    end if;

    v_expires := v_now + make_interval(mins => v_expire_mins);

    update public.service_orders
    set status = 'pending_payment',
        expires_at = v_expires
    where id = v_order.id;

    insert into public.payment_attempts (
        order_id, merchant_reference, amount_vnd, status, provider, created_at, expires_at, updated_at
    ) values (
        v_order.id, trim(p_merchant_ref), v_order.amount_vnd, 'pending', 'vnpay', v_now, v_expires, v_now
    );

    return jsonb_build_object(
        'ok', true,
        'already_paid', false,
        'order_code', v_order.code,
        'merchant_reference', trim(p_merchant_ref),
        'amount_vnd', v_order.amount_vnd,
        'expires_at', v_expires,
        'package_name', coalesce(v_order.package_name_snapshot, '')
    );
end $$;

create or replace function public.process_vnpay_ipn(
    p_merchant_ref text,
    p_provider_ref text,
    p_amount_vnd integer,
    p_tmn_code text,
    p_response_code text,
    p_txn_status text,
    p_bank_code text,
    p_pay_date text
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_attempt public.payment_attempts%rowtype;
    v_order public.service_orders%rowtype;
    v_ready jsonb;
    v_existing_session public.photo_sessions%rowtype;
    v_provider_ref text;
    v_is_paid boolean;
    v_now timestamptz := clock_timestamp();
    v_session_code text;
begin
    v_provider_ref := nullif(nullif(trim(coalesce(p_provider_ref, '')), ''), '0');
    v_is_paid := (coalesce(p_response_code, '') = '00' and coalesce(p_txn_status, '') = '00');

    select * into v_attempt
    from public.payment_attempts
    where merchant_reference = trim(coalesce(p_merchant_ref, ''))
    for update;

    if not found then
        insert into public.payment_anomalies (
            merchant_reference, provider_reference, anomaly_type, received_amount_vnd,
            provider_response_code, detail, recorded_at
        ) values (
            left(trim(coalesce(p_merchant_ref, '')), 120), v_provider_ref, 'unknown_reference', p_amount_vnd,
            p_response_code, 'IPN không khớp mã tham chiếu đơn hàng', v_now
        );
        return jsonb_build_object('rsp_code', '01', 'message', 'Order not found');
    end if;

    select * into v_order
    from public.service_orders
    where id = v_attempt.order_id
    for update;

    if p_amount_vnd is null or p_amount_vnd <> v_attempt.amount_vnd then
        insert into public.payment_anomalies (
            branch_id, order_id, attempt_id, merchant_reference, provider_reference,
            anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
        ) values (
            v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
            'amount_mismatch', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
            'Số tiền VNPay gửi về không khớp với đơn hàng', v_now
        );
        return jsonb_build_object('rsp_code', '04', 'message', 'Invalid amount');
    end if;

    if v_attempt.status = 'pending' and v_attempt.expires_at is not null and v_attempt.expires_at <= v_now then
        update public.payment_attempts
        set status = 'expired',
            updated_at = v_now
        where id = v_attempt.id;
        v_attempt.status := 'expired';

        if v_order.status = 'pending_payment' then
            update public.service_orders
            set status = 'expired'
            where id = v_order.id and status = 'pending_payment';
            v_order.status := 'expired';
        end if;
    end if;

    if v_attempt.status = 'paid' then
        if not v_is_paid then
            insert into public.payment_anomalies (
                branch_id, order_id, attempt_id, merchant_reference, provider_reference,
                anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
            ) values (
                v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
                'failed_after_paid', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
                'Nhận callback thất bại sau khi giao dịch đã thanh toán thành công', v_now
            );
        end if;
        return jsonb_build_object('rsp_code', '02', 'message', 'Order already confirmed');
    end if;

    if v_attempt.status = 'failed' then
        if v_is_paid then
            insert into public.payment_anomalies (
                branch_id, order_id, attempt_id, merchant_reference, provider_reference,
                anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
            ) values (
                v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
                'duplicate_paid_attempt', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
                'Nhận callback thành công trên lần thử đã đánh dấu thất bại', v_now
            );
            update public.service_orders
            set reconciliation_required = true,
                reconciliation_note = coalesce(reconciliation_note || '; ', '') || 'Callback thành công trên giao dịch đã thất bại'
            where id = v_order.id;
        end if;
        return jsonb_build_object('rsp_code', '02', 'message', 'Order already confirmed');
    end if;

    if v_attempt.status = 'expired' then
        if v_is_paid then
            insert into public.payment_anomalies (
                branch_id, order_id, attempt_id, merchant_reference, provider_reference,
                anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
            ) values (
                v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
                'late_paid_after_expiry', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
                'Thanh toán thành công đến sau khi mã QR đã hết hạn', v_now
            );
            update public.service_orders
            set reconciliation_required = true,
                reconciliation_note = coalesce(reconciliation_note || '; ', '') || 'Thanh toán thành công đến sau khi QR hết hạn'
            where id = v_order.id;
            return jsonb_build_object('rsp_code', '00', 'message', 'Confirm Success', 'late_paid_after_expiry', true);
        end if;
        return jsonb_build_object('rsp_code', '02', 'message', 'Order already confirmed');
    end if;

    if v_is_paid then
        update public.payment_attempts
        set status = 'paid',
            paid_at = v_now,
            provider_reference = coalesce(v_provider_ref, provider_reference),
            provider_tmn_code = p_tmn_code,
            provider_response_code = p_response_code,
            provider_transaction_status = p_txn_status,
            provider_bank_code = p_bank_code,
            provider_pay_date = p_pay_date,
            processed_at = v_now,
            updated_at = v_now
        where id = v_attempt.id;

        select * into v_existing_session
        from public.photo_sessions
        where order_id = v_order.id;

        if v_order.status = 'paid' or found then
            insert into public.payment_anomalies (
                branch_id, order_id, attempt_id, merchant_reference, provider_reference,
                anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
            ) values (
                v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
                'duplicate_paid_attempt', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
                'Phát hiện nhiều lần thử thanh toán thành công trên cùng một đơn hàng', v_now
            );
            update public.service_orders
            set reconciliation_required = true,
                reconciliation_note = coalesce(reconciliation_note || '; ', '') || 'Nhiều lần thử thanh toán thành công trên cùng một đơn'
            where id = v_order.id;

            return jsonb_build_object(
                'rsp_code', '00',
                'message', 'Confirm Success',
                'duplicate_paid', true,
                'session_code', v_existing_session.code
            );
        end if;

        update public.service_orders
        set status = 'paid',
            paid_at = v_now
        where id = v_order.id;

        v_session_code := 'SS-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));

        insert into public.photo_sessions (code, order_id, booth_id, branch_id, issued_at, status)
        values (v_session_code, v_order.id, v_order.booth_id, v_order.branch_id, v_now, 'granted');

        -- Always preserve paid customer order/session; flag anomaly if branch/booth/devices/supplies turned non-ready meanwhile.
        v_ready := public._evaluate_booth_readiness(v_order.booth_id, v_order.print_copies::integer, true, false);
        if not coalesce((v_ready ->> 'ok')::boolean, false) then
            insert into public.payment_anomalies (
                branch_id, order_id, attempt_id, merchant_reference, provider_reference,
                anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
            ) values (
                v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
                'booth_unavailable_on_paid', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
                'Thanh toán thành công nhưng máy/cơ sở/thiết bị/vật tư chưa sẵn sàng: ' || coalesce(v_ready ->> 'detail', v_ready ->> 'error'),
                v_now
            );
            update public.service_orders
            set reconciliation_required = true,
                reconciliation_note = coalesce(reconciliation_note || '; ', '') || 'Đơn đã thanh toán khi điều kiện máy chưa sẵn sàng (' || coalesce(v_ready ->> 'error', '') || ')'
            where id = v_order.id;
        end if;

        return jsonb_build_object(
            'rsp_code', '00',
            'message', 'Confirm Success',
            'session_code', v_session_code,
            'booth_ready_on_paid', coalesce((v_ready ->> 'ok')::boolean, true),
            'booth_not_ready_reason', v_ready ->> 'error'
        );
    end if;

    update public.payment_attempts
    set status = 'failed',
        provider_reference = coalesce(v_provider_ref, provider_reference),
        provider_tmn_code = p_tmn_code,
        provider_response_code = p_response_code,
        provider_transaction_status = p_txn_status,
        provider_bank_code = p_bank_code,
        provider_pay_date = p_pay_date,
        failure_reason = coalesce(nullif(p_response_code, ''), 'failed'),
        processed_at = v_now,
        updated_at = v_now
    where id = v_attempt.id;

    return jsonb_build_object('rsp_code', '00', 'message', 'Confirm Success');
end $$;

-- ============================================================================
-- 6. Two-Phase Media Library Upload/Delete Consistency & Cleanup Queue
-- ============================================================================

do $$
declare
    c record;
begin
    for c in
        select conname
        from pg_constraint
        where conrelid = 'public.media_assets'::regclass
          and conname = 'media_assets_phase5_check'
    loop
        execute format('alter table public.media_assets drop constraint if exists %I', c.conname);
    end loop;

    alter table public.media_assets
        add constraint media_assets_phase5_check
        check (byte_size >= 0 and status in ('active', 'archived', 'deleting'));
end $$;

create table if not exists public.storage_cleanup_jobs (
    id uuid primary key default gen_random_uuid(),
    branch_id uuid not null references public.branches,
    asset_id uuid references public.media_assets on delete set null,
    bucket text not null check (bucket = 'media-library'),
    object_path text not null,
    reason text not null check (reason in ('upload_rollback_failed', 'delete_failed')),
    last_error text not null default '',
    status text not null default 'pending' check (status in ('pending', 'resolved')),
    retry_count integer not null default 1 check (retry_count >= 1),
    created_by uuid references auth.users,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    resolved_at timestamptz
);

create unique index if not exists storage_cleanup_jobs_pending_idx
    on public.storage_cleanup_jobs (bucket, object_path)
    where status = 'pending';

alter table public.storage_cleanup_jobs enable row level security;
revoke all on public.storage_cleanup_jobs from public, anon, authenticated;

create or replace function public.prepare_media_asset_upload(
    site uuid,
    p_folder_id uuid,
    p_name text,
    p_asset_kind text,
    p_object_path text
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_name text := trim(coalesce(p_name, ''));
    v_path text := lower(trim(coalesce(p_object_path, '')));
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'media']);
    if v_name = '' or p_asset_kind not in ('frame', 'background', 'decoration') then
        raise exception 'Invalid media asset payload';
    end if;
    if v_path !~ ('^' || site::text || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(jpg|jpeg|png|webp|pdf|mp4)$') then
        raise exception 'Invalid media-library object path';
    end if;
    if p_folder_id is not null and not exists (
        select 1 from public.media_folders where id = p_folder_id and branch_id = site
    ) then
        raise exception 'Folder not found in branch';
    end if;
    if exists (
        select 1 from public.media_assets
        where bucket = 'media-library' and object_path = v_path
    ) then
        raise exception 'Media object path already exists';
    end if;

    return jsonb_build_object('ok', true, 'object_path', v_path);
end $$;

create or replace function public.list_media_library(
    site uuid,
    p_folder_id uuid default null,
    p_query text default null,
    p_kind text default null,
    p_status text default 'active'
)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_q text := nullif(trim(coalesce(p_query, '')), '');
    v_kind text := nullif(trim(coalesce(p_kind, '')), '');
    v_st text := coalesce(nullif(trim(coalesce(p_status, '')), ''), 'active');
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'media']);

    return jsonb_build_object(
        'folders', coalesce((
            select jsonb_agg(
                jsonb_build_object(
                    'id', mf.id,
                    'parent_folder_id', mf.parent_folder_id,
                    'name', mf.name,
                    'description', mf.description,
                    'created_at', mf.created_at
                )
                order by mf.name, mf.id
            )
            from public.media_folders mf
            where mf.branch_id = site
        ), '[]'::jsonb),
        'assets', coalesce((
            select jsonb_agg(
                jsonb_build_object(
                    'id', ma.id,
                    'folder_id', ma.folder_id,
                    'folder_name', mf.name,
                    'material_code', ma.material_code,
                    'name', ma.name,
                    'asset_kind', ma.asset_kind,
                    'description', ma.description,
                    'file_name', ma.file_name,
                    'mime_type', ma.mime_type,
                    'byte_size', ma.byte_size,
                    'status', ma.status,
                    'created_by_email', uc.email,
                    'updated_at', ma.updated_at
                )
                order by ma.updated_at desc, ma.name
            )
            from public.media_assets ma
            left join public.media_folders mf on mf.id = ma.folder_id
            left join auth.users uc on uc.id = ma.created_by
            where ma.branch_id = site
              and ma.bucket = 'media-library'
              and (v_st = 'all' or ma.status = v_st)
              and (p_folder_id is null or ma.folder_id = p_folder_id)
              and (v_kind is null or ma.asset_kind = v_kind)
              and (v_q is null or ma.name ilike '%' || v_q || '%' or coalesce(ma.material_code, '') ilike '%' || v_q || '%' or ma.file_name ilike '%' || v_q || '%')
        ), '[]'::jsonb)
    );
end $$;

create or replace function public.get_media_asset_download(
    site uuid,
    p_asset_id uuid
)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_asset public.media_assets%rowtype;
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'media']);

    select * into v_asset
    from public.media_assets
    where id = p_asset_id and branch_id = site and bucket = 'media-library';
    if not found then
        raise exception 'Media asset not found';
    end if;
    if v_asset.status = 'deleting' then
        raise exception 'Media asset is pending deletion';
    end if;

    return jsonb_build_object(
        'ok', true,
        'id', v_asset.id,
        'bucket', v_asset.bucket,
        'object_path', v_asset.object_path,
        'file_name', coalesce(nullif(v_asset.file_name, ''), v_asset.name),
        'mime_type', v_asset.mime_type,
        'byte_size', v_asset.byte_size,
        'sha256', v_asset.sha256,
        'status', v_asset.status
    );
end $$;

create or replace function public.update_media_asset(
    site uuid,
    p_asset_id uuid,
    p_folder_id uuid,
    p_name text,
    p_asset_kind text,
    p_description text,
    p_status text default 'active'
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_asset public.media_assets%rowtype;
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'media']);
    if trim(coalesce(p_name, '')) = '' or p_asset_kind not in ('frame', 'background', 'decoration')
       or p_status not in ('active', 'archived') then
        raise exception 'Invalid media asset update payload';
    end if;
    if p_folder_id is not null and not exists (
        select 1 from public.media_folders where id = p_folder_id and branch_id = site
    ) then
        raise exception 'Folder not found in branch';
    end if;

    select * into v_asset
    from public.media_assets
    where id = p_asset_id and branch_id = site and bucket = 'media-library'
    for update;
    if not found then
        raise exception 'Media asset not found';
    end if;
    if v_asset.status = 'deleting' then
        raise exception 'Media asset is pending deletion';
    end if;

    update public.media_assets
    set folder_id = p_folder_id,
        name = trim(p_name),
        asset_kind = p_asset_kind,
        description = trim(coalesce(p_description, '')),
        status = p_status,
        updated_by = auth.uid(),
        updated_at = clock_timestamp()
    where id = v_asset.id;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'media_asset', v_asset.id::text, 'updated',
        jsonb_build_object('status', p_status, 'kind', p_asset_kind));

    return jsonb_build_object('ok', true, 'asset_id', v_asset.id, 'status', p_status);
end $$;

create or replace function public.begin_delete_media_asset(
    site uuid,
    p_asset_id uuid
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_asset public.media_assets%rowtype;
    v_now timestamptz := clock_timestamp();
begin
    perform public._require_branch_role(site, array['owner', 'manager']);

    select * into v_asset
    from public.media_assets
    where id = p_asset_id and branch_id = site and bucket = 'media-library'
    for update;
    if not found then
        raise exception 'Media asset not found';
    end if;

    if v_asset.status <> 'deleting' then
        update public.media_assets
        set status = 'deleting',
            updated_by = auth.uid(),
            updated_at = v_now
        where id = v_asset.id;

        insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
        values (site, auth.uid(), 'media_asset', v_asset.id::text, 'delete_started',
            jsonb_build_object('name', v_asset.name));
    end if;

    return jsonb_build_object(
        'ok', true,
        'asset_id', v_asset.id,
        'bucket', v_asset.bucket,
        'object_path', v_asset.object_path
    );
end $$;

create or replace function public.finalize_delete_media_asset(
    site uuid,
    p_asset_id uuid
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_asset public.media_assets%rowtype;
    v_now timestamptz := clock_timestamp();
begin
    perform public._require_branch_role(site, array['owner', 'manager']);

    select * into v_asset
    from public.media_assets
    where id = p_asset_id and branch_id = site and bucket = 'media-library'
    for update;
    if not found then
        raise exception 'Media asset not found';
    end if;
    if v_asset.status <> 'deleting' then
        raise exception 'Media asset must be marked deleting before finalizing';
    end if;

    delete from public.media_assets where id = v_asset.id;

    update public.storage_cleanup_jobs
    set status = 'resolved',
        resolved_at = v_now,
        updated_at = v_now
    where bucket = 'media-library'
      and object_path = v_asset.object_path
      and status = 'pending';

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'media_asset', v_asset.id::text, 'deleted',
        jsonb_build_object('name', v_asset.name));

    return jsonb_build_object('ok', true, 'asset_id', v_asset.id, 'object_path', v_asset.object_path);
end $$;

create or replace function public.record_media_cleanup_failure(
    site uuid,
    p_asset_id uuid,
    p_object_path text,
    p_reason text,
    p_error text default ''
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_role text;
    v_path text := lower(trim(coalesce(p_object_path, '')));
    v_now timestamptz := clock_timestamp();
    v_job_id uuid;
begin
    v_role := public._require_branch_role(site, array['owner', 'manager', 'media']);
    if p_reason not in ('upload_rollback_failed', 'delete_failed') then
        raise exception 'Invalid cleanup failure reason';
    end if;
    if v_role = 'media' and p_reason <> 'upload_rollback_failed' then
        raise exception 'Access denied' using errcode = '42501';
    end if;
    if v_path !~ ('^' || site::text || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(jpg|jpeg|png|webp|pdf|mp4)$') then
        raise exception 'Invalid media-library object path';
    end if;

    insert into public.storage_cleanup_jobs (
        branch_id, asset_id, bucket, object_path, reason, last_error, status, retry_count, created_by, updated_at
    ) values (
        site, p_asset_id, 'media-library', v_path, p_reason, left(trim(coalesce(p_error, '')), 400), 'pending', 1, auth.uid(), v_now
    )
    on conflict (bucket, object_path) where status = 'pending' do update set
        asset_id = coalesce(excluded.asset_id, public.storage_cleanup_jobs.asset_id),
        reason = excluded.reason,
        last_error = excluded.last_error,
        retry_count = public.storage_cleanup_jobs.retry_count + 1,
        updated_at = v_now
    returning id into v_job_id;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'media_cleanup', v_job_id::text, p_reason,
        jsonb_build_object('object_path', v_path, 'error', left(trim(coalesce(p_error, '')), 200)));

    return jsonb_build_object('ok', true, 'cleanup_job_id', v_job_id, 'status', 'pending');
end $$;

create or replace function public.list_media_cleanup_jobs(site uuid)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
    perform public._require_branch_role(site, array['owner', 'manager']);

    return coalesce((
        select jsonb_agg(
            jsonb_build_object(
                'id', j.id,
                'asset_id', j.asset_id,
                'object_path', j.object_path,
                'reason', j.reason,
                'last_error', j.last_error,
                'retry_count', j.retry_count,
                'updated_at', j.updated_at
            )
            order by j.updated_at desc
        )
        from public.storage_cleanup_jobs j
        where j.branch_id = site and j.status = 'pending'
    ), '[]'::jsonb);
end $$;

-- ============================================================================
-- 7. Permissions lock-down for all new & updated Phase 5 Hardening RPCs
-- ============================================================================

do $$
declare
    sig text;
begin
    foreach sig in array array[
        'public.kiosk_create_order(text,text,text,smallint,text,text,integer)',
        'public.kiosk_retry_payment(text,text,text,integer)',
        'public.process_vnpay_ipn(text,text,integer,text,text,text,text,text)'
    ] loop
        execute format('revoke all on function %s from public, anon, authenticated', sig);
        if exists (select 1 from pg_roles where rolname = 'service_role') then
            execute format('grant execute on function %s to service_role', sig);
        end if;
    end loop;

    foreach sig in array array[
        'public.upsert_inventory_item(uuid,uuid,text,text,text,text,text,text,text,integer,integer,boolean,text,integer)',
        'public.list_global_inventory_catalog(uuid)',
        'public.upsert_branch_inventory_config(uuid,uuid,integer,integer)',
        'public.list_branch_inventory(uuid,text,text,boolean)',
        'public.record_stock_movement(uuid,uuid,text,integer,integer,text,text)',
        'public.load_booth_supplies(uuid,uuid,uuid,integer,text,integer,text,text)',
        'public.confirm_print_job_result(uuid,uuid,text,integer,integer,text)',
        'public.create_reprint_job(uuid,uuid,integer,text)',
        'public.upsert_booth(uuid,uuid,text,text,text,text,integer,smallint,integer,numeric)',
        'public.set_booth_operational_status(uuid,uuid,text)',
        'public.record_booth_inspection(uuid,uuid,text,integer,smallint,text)',
        'public.resolve_booth_incident(uuid,uuid,text,integer,smallint,boolean)',
        'public.prepare_media_asset_upload(uuid,uuid,text,text,text)',
        'public.list_media_library(uuid,uuid,text,text,text)',
        'public.get_media_asset_download(uuid,uuid)',
        'public.update_media_asset(uuid,uuid,uuid,text,text,text,text)',
        'public.begin_delete_media_asset(uuid,uuid)',
        'public.finalize_delete_media_asset(uuid,uuid)',
        'public.record_media_cleanup_failure(uuid,uuid,text,text,text)',
        'public.list_media_cleanup_jobs(uuid)'
    ] loop
        execute format('revoke all on function %s from public, anon, authenticated', sig);
        execute format('grant execute on function %s to authenticated', sig);
    end loop;
end $$;


-- ===== migrations/006_phase6_workforce.sql =====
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

-- ===== migrations/007_phase7_finance.sql =====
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

-- ===== migrations/008_frame_prices.sql =====
-- Preserve previous rates and the price snapshots on existing orders.
update public.packages
set name = case code when 'STRIP_4' then 'Khung nhỏ' else 'Khung lớn' end,
    price_vnd = case code when 'STRIP_4' then 80000 else 100000 end
where code in ('STRIP_4', 'GRID_4');

with previous as (
    update public.package_prices pp
    set is_active = false,
        effective_to = greatest(clock_timestamp(), pp.effective_from + interval '1 microsecond')
    from public.packages p
    where pp.package_id = p.id and p.code in ('STRIP_4', 'GRID_4')
      and pp.is_active and pp.effective_to is null
      and pp.base_price_vnd <> p.price_vnd
    returning pp.package_id, p.price_vnd, pp.extra_copy_price_vnd, pp.effective_to
)
insert into public.package_prices (package_id, base_price_vnd, extra_copy_price_vnd, effective_from)
select package_id, price_vnd, extra_copy_price_vnd, effective_to from previous;


-- ===== migrations/009_large_frame_shots.sql =====
-- Keep the existing package code and price. New orders snapshot five captures.
update public.packages
set capture_count = 5, description = '5 khoảnh khắc · 10 × 15 cm'
where code = 'GRID_4' and capture_count = 4;

-- ===== migrations/010_simulated_printing.sql =====
-- Simulation only. No physical printer is contacted. Do not replay historical jobs.
alter table public.print_jobs
    add column simulated_at timestamptz,
    add column paper_rate integer,
    add column ink_rate numeric(5,2),
    add column reprint_key text;
create unique index print_reprint_key_idx on public.print_jobs(session_id, reprint_key)
    where reprint_key is not null;

-- Only the paid-session and reprint entry points below can call this helper.
create function public._simulate_print(job_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    j public.print_jobs%rowtype;
    b public.booths%rowtype;
    printer uuid;
    problem text := '';
begin
    select * into strict j from public.print_jobs where id = job_id for update;
    if j.status = 'queued' and not j.supplies_deducted then
        select * into strict b from public.booths where id = j.booth_id and branch_id = j.branch_id for update;
        select id into printer from public.booth_devices
        where booth_id = b.id and device_type = 'printer' and status = 'ready'
        order by updated_at desc limit 1 for share;
        if printer is null or b.operational_status <> 'ready' then
            problem := 'Máy in hoặc phòng chụp chưa sẵn sàng.';
        elsif b.paper_remaining < j.requested_copies * b.paper_per_copy then
            problem := 'Không đủ giấy in.';
        elsif b.ink_remaining_percent <= 0 or b.ink_remaining_percent < j.requested_copies * b.ink_percent_per_copy then
            problem := 'Không đủ mực in.';
        else
            update public.booths
            set paper_remaining = paper_remaining - j.requested_copies * paper_per_copy,
                ink_remaining_percent = ink_remaining_percent - round(j.requested_copies * ink_percent_per_copy),
                updated_at = clock_timestamp()
            where id = b.id;
        end if;
        update public.print_jobs
        set status = case when problem = '' then 'printed' else 'failed' end,
            device_id = printer, simulated_at = now(), completed_at = now(), updated_at = now(),
            paper_rate = b.paper_per_copy, ink_rate = b.ink_percent_per_copy,
            printed_copies = case when problem = '' then requested_copies else 0 end,
            supplies_deducted = problem = '', error_description = problem,
            note = case when kind = 'reprint' then note
                when problem = '' then 'Đã mô phỏng in tự động.'
                else 'Mô phỏng in thất bại. ' || problem end
        where id = j.id returning * into j;
    end if;
    return jsonb_build_object('status', j.status, 'requested_copies', j.requested_copies,
        'printed_copies', j.printed_copies, 'simulated', j.simulated_at is not null, 'note', j.note);
end $$;
revoke all on function public._simulate_print(uuid) from public, anon, authenticated, service_role;

-- Preserve all existing authorization, upload completion and QR recovery checks.
alter function public.kiosk_finalize_session(text,text,text,text,text,boolean,boolean)
    rename to _finalize_photo_delivery;
revoke all on function public._finalize_photo_delivery(text,text,text,text,text,boolean,boolean)
    from public, anon, authenticated, service_role;
create function public.kiosk_finalize_session(
    p_token_hash text, p_session_code text, p_frame_color text, p_caption text,
    p_download_token_hash text, p_queue_print boolean default true, p_recover_lost_qr boolean default false
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    result jsonb;
    job_id uuid;
begin
    result := public._finalize_photo_delivery(p_token_hash, p_session_code, p_frame_color,
        p_caption, p_download_token_hash, false, p_recover_lost_qr);
    if result->>'complete' = 'true' and result->>'ok' = 'true' and coalesce(p_queue_print, true) then
        insert into public.print_jobs(session_id, branch_id, booth_id, kind, requested_copies)
        select s.id, s.branch_id, s.booth_id, 'initial', o.print_copies
        from public.photo_sessions s join public.service_orders o on o.id = s.order_id
        where s.code = result->>'session_code' and o.status = 'paid' and o.print_copies > 0
        on conflict (session_id) where kind = 'initial' do nothing;
        select j.id into job_id from public.print_jobs j join public.photo_sessions s on s.id = j.session_id
        where s.code = result->>'session_code' and j.kind = 'initial';
        if job_id is not null then
            result := jsonb_set(result, '{print_job}', public._simulate_print(job_id));
        end if;
    end if;
    return result;
end $$;
revoke all on function public.kiosk_finalize_session(text,text,text,text,text,boolean,boolean)
    from public, anon, authenticated;
grant execute on function public.kiosk_finalize_session(text,text,text,text,text,boolean,boolean) to service_role;

-- An issue reclassifies already charged copies. Only unconsumed copies are refunded.
revoke all on function public.confirm_print_job_result(uuid,uuid,text,integer,integer,text)
    from public, anon, authenticated, service_role;
create function public.report_print_issue(site uuid, p_print_job_id uuid,
    p_printed_copies integer, p_wasted_copies integer, p_error_description text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    j public.print_jobs%rowtype;
    reason text := trim(coalesce(p_error_description,''));
    used integer;
    outcome text := case when p_printed_copies = 0 then 'failed' else 'partial' end;
begin
    perform public._require_branch_role(site, array['owner','manager','staff','technician']);
    select * into j from public.print_jobs where id = p_print_job_id and branch_id = site for update;
    if not found then raise exception 'Print job not found'; end if;
    if reason = '' or length(reason) > 500 or p_printed_copies is null or p_wasted_copies is null
        or p_printed_copies < 0 or p_printed_copies >= j.requested_copies
        or p_wasted_copies < 0 or p_wasted_copies > j.requested_copies - p_printed_copies then
        raise exception 'invalid_print_issue';
    end if;
    if j.confirmed_by is not null and j.status = outcome and j.printed_copies = p_printed_copies
        and j.wasted_copies = p_wasted_copies and j.error_description = reason then
        return jsonb_build_object('ok',true,'idempotent',true,'status',outcome);
    end if;
    if j.status = 'queued' and j.simulated_at is null then
        return public.confirm_print_job_result(site, j.id, outcome, p_printed_copies, p_wasted_copies, reason);
    end if;
    if j.status <> 'printed' or j.simulated_at is null or not j.supplies_deducted then
        raise exception 'print_issue_locked';
    end if;
    used := p_printed_copies + p_wasted_copies;
    if used < j.requested_copies then
        update public.booths set paper_remaining = paper_remaining + (j.requested_copies-used)*j.paper_rate,
            ink_remaining_percent = least(100, ink_remaining_percent + round(j.requested_copies*j.ink_rate) - round(used*j.ink_rate)),
            updated_at = now() where id = j.booth_id;
    end if;
    update public.print_jobs set status = outcome, printed_copies = p_printed_copies,
        wasted_copies = p_wasted_copies, error_description = reason, confirmed_by = auth.uid(),
        updated_at = now(), note = case when kind = 'initial' then 'Đã ghi nhận lỗi in.' else note end
    where id = j.id;
    insert into public.operational_audit_logs(branch_id,actor_id,entity_type,entity_id,action,detail)
    values(site,auth.uid(),'print_job',j.id::text,'print_issue_reported',
        jsonb_build_object('printed',p_printed_copies,'wasted',p_wasted_copies,
            'unused',j.requested_copies-used,'reason',reason));
    return jsonb_build_object('ok',true,'idempotent',false,'status',outcome);
end $$;

-- The original helper verifies the paid order, expiry and stored final image.
revoke all on function public.create_reprint_job(uuid,uuid,integer,text) from public, anon, authenticated, service_role;
create function public.request_reprint(site uuid, p_session_id uuid, p_copies integer,
    p_note text, p_request_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    j public.print_jobs%rowtype;
    job_id uuid;
begin
    perform public._require_branch_role(site, array['owner','manager','staff','technician']);
    if trim(coalesce(p_note,'')) = '' or length(p_note) > 500 or coalesce(p_request_key,'') !~ '^[0-9a-f]{32}$'
        or p_copies is null or p_copies not between 1 and 8 then raise exception 'invalid_reprint'; end if;
    perform 1 from public.photo_sessions where id = p_session_id and branch_id = site for update;
    if not found then raise exception 'Session not found in branch'; end if;
    select * into j from public.print_jobs where session_id = p_session_id and reprint_key = p_request_key;
    if found then
        if j.requested_copies <> p_copies or j.note <> trim(p_note) then raise exception 'invalid_reprint'; end if;
        job_id := j.id;
    else
        job_id := (public.create_reprint_job(site,p_session_id,p_copies,trim(p_note))->>'print_job_id')::uuid;
        update public.print_jobs set reprint_key = p_request_key where id = job_id;
    end if;
    return public._simulate_print(job_id) || jsonb_build_object('ok',true,'print_job_id',job_id);
end $$;
revoke all on function public.report_print_issue(uuid,uuid,integer,integer,text),
    public.request_reprint(uuid,uuid,integer,text,text) from public, anon;
grant execute on function public.report_print_issue(uuid,uuid,integer,integer,text),
    public.request_reprint(uuid,uuid,integer,text,text) to authenticated;

create or replace function public.list_branch_print_jobs(
    site uuid,
    p_status text default null
)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'staff', 'technician']);

    return coalesce((
        select jsonb_agg(
            jsonb_build_object(
                'id', pj.id,
                'session_id', ps.id,
                'session_code', ps.code,
                'order_code', o.code,
                'booth_code', b.code,
                'booth_name', coalesce(b.display_name, 'Máy chụp ' || b.code),
                'kind', pj.kind,
                'status', pj.status,
                'simulated', pj.simulated_at is not null,
                'requested_copies', pj.requested_copies,
                'printed_copies', pj.printed_copies,
                'wasted_copies', pj.wasted_copies,
                'supplies_deducted', pj.supplies_deducted,
                'note', pj.note,
                'error_description', pj.error_description,
                'confirmed_by_email', uc.email,
                'created_at', pj.created_at,
                'completed_at', pj.completed_at
            )
            order by pj.created_at desc
        )
        from public.print_jobs pj
        join public.photo_sessions ps on ps.id = pj.session_id
        join public.service_orders o on o.id = ps.order_id
        join public.booths b on b.id = ps.booth_id
        left join auth.users uc on uc.id = pj.confirmed_by
        where coalesce(pj.branch_id, ps.branch_id) = site
          and (nullif(trim(coalesce(p_status, '')), '') is null or pj.status = trim(p_status))
    ), '[]'::jsonb);
end $$;


-- ===== migrations/011_shift_reconciliation.sql =====
-- Keep historical declared_vnd values separate from new VNPay comparisons.
create table public.shift_reconciliations (
    closure_id uuid primary key references public.shift_closures,
    vnpay_total_vnd bigint not null check (vnpay_total_vnd >= 0),
    reason text,
    reviewed_by uuid not null references auth.users,
    reviewed_at timestamptz not null default now()
);
alter table public.shift_reconciliations enable row level security;
revoke all on public.shift_reconciliations from public, anon, authenticated;

-- Remove the signature accepting a staff-entered amount.
drop function public.close_revenue(uuid,timestamptz,timestamptz,bigint,text);
create function public.close_revenue(site uuid, starts timestamptz, ends timestamptz, reason text)
returns void language plpgsql security definer set search_path='' as $$
declare
    role_name text;
    closure uuid;
    explanation text;
begin
    role_name := public._require_branch_role(site,array['owner','manager','staff']);
    if starts is null or ends is null or ends<=starts or ends>now() then
        raise exception 'Invalid closing interval';
    end if;
    if role_name='staff' and not exists (
        select from public.staff_shifts where branch_id=site and user_id=auth.uid()
        and starts_at=starts and ends_at=ends
    ) then raise exception 'Shift not assigned'; end if;

    perform pg_advisory_xact_lock(hashtextextended(site::text,7));
    if exists(select from public.shift_closures where branch_id=site and starts_at<ends and ends_at>starts)
        then raise exception 'Closing overlap'; end if;
    if exists(select from public.payment_anomalies where branch_id=site and not resolved
        and recorded_at>=starts and recorded_at<ends) then
        explanation := nullif(btrim(reason, E' \t\r\n'),'');
        if explanation is null then raise exception 'Payment issue reason required'; end if;
    end if;
    insert into public.shift_closures(branch_id,starts_at,ends_at,paid_total_vnd,closed_by,note)
        values(site,starts,ends,0,auth.uid(),explanation) returning id into closure;
    insert into public.closure_payments(closure_id,attempt_id,amount_vnd)
        select closure,a.id,a.amount_vnd from public.payment_attempts a
        join public.service_orders o on o.id=a.order_id
        where o.branch_id=site and a.status='paid' and a.paid_at>=starts and a.paid_at<ends;
    update public.shift_closures set (paid_total_vnd, transaction_count) = (
        select coalesce(sum(amount_vnd),0),count(*) from public.closure_payments where closure_id=closure
    ) where id=closure;
end $$;

create function public.reconcile_revenue(site uuid, closure uuid, vnpay_total bigint, reason text)
returns void language plpgsql security definer set search_path='' as $$
declare
    expected bigint;
    explanation text;
begin
    perform public._require_branch_role(site,array['owner','manager']);
    select paid_total_vnd into expected from public.shift_closures
        where id=closure and branch_id=site for update;
    if not found then raise exception 'Access denied' using errcode='42501'; end if;
    if vnpay_total is null or vnpay_total<0 then raise exception 'Invalid VNPay amount'; end if;
    if expected<>vnpay_total then
        explanation := nullif(btrim(reason, E' \t\r\n'),'');
        if explanation is null then raise exception 'Discrepancy reason required'; end if;
    end if;
    insert into public.shift_reconciliations(closure_id,vnpay_total_vnd,reason,reviewed_by)
        values(closure,vnpay_total,explanation,auth.uid()) on conflict (closure_id) do nothing;
    if not found then raise exception 'Already reconciled'; end if;
end $$;

revoke all on function public.close_revenue(uuid,timestamptz,timestamptz,text),
    public.reconcile_revenue(uuid,uuid,bigint,text) from public,anon,authenticated;
grant execute on function public.close_revenue(uuid,timestamptz,timestamptz,text),
    public.reconcile_revenue(uuid,uuid,bigint,text) to authenticated;

-- Retain the existing payment, booth and late-payment aggregates.
alter function public.finance_report(uuid,timestamptz,timestamptz) rename to _finance_totals;
revoke all on function public._finance_totals(uuid,timestamptz,timestamptz) from public,anon,authenticated;
create function public.finance_report(site uuid, starts timestamptz, ends timestamptz)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
    summary jsonb;
    issues jsonb;
    history jsonb;
    my_shifts jsonb;
begin
    summary := public._finance_totals(site,starts,ends);
    select jsonb_agg(jsonb_build_object('type',a.anomaly_type,'reference',a.merchant_reference,
        'time',a.recorded_at,'expected',a.expected_amount_vnd,'received',a.received_amount_vnd)
        order by a.recorded_at desc) into issues
    from public.payment_anomalies a where a.branch_id=site and not a.resolved
        and a.recorded_at>=starts and a.recorded_at<ends;
    select jsonb_agg(c.value || jsonb_build_object('vnpay_total_vnd',r.vnpay_total_vnd,
        'reviewed_at',r.reviewed_at,'review_reason',r.reason) order by c.ordinality)
    into history from jsonb_array_elements(nullif(summary->'closures','null'::jsonb))
        with ordinality as c(value,ordinality)
    left join public.shift_reconciliations r on r.closure_id=(c.value->>'id')::uuid;
    select jsonb_agg(to_jsonb(s) order by s.ends_at desc) into my_shifts from (
        select starts_at,ends_at from public.staff_shifts
        where branch_id=site and user_id=auth.uid() and ends_at<=now()
        order by ends_at desc limit 10
    ) s;
    return summary || jsonb_build_object('issues',coalesce(issues,'[]'::jsonb),
        'closures',coalesce(history,'[]'::jsonb),'my_shifts',coalesce(my_shifts,'[]'::jsonb),
        'can_close',ends<=now() and (public._require_branch_role(site,array['owner','manager','staff'])<>'staff'
            or exists(select from public.staff_shifts where branch_id=site and user_id=auth.uid()
                and starts_at=starts and ends_at=ends)));
end $$;
revoke all on function public.finance_report(uuid,timestamptz,timestamptz) from public,anon;
grant execute on function public.finance_report(uuid,timestamptz,timestamptz) to authenticated;

-- ===== migrations/012_revenue_controls.sql =====
-- Preserve unknown timestamps on closures recorded before this migration.
alter table public.shift_closures add column closed_at timestamptz, add column closed_by_name text;
alter table public.shift_closures alter column closed_at set default now();
drop function public.close_revenue(uuid,timestamptz,timestamptz,text);
create function public.close_revenue(site uuid, starts timestamptz, ends timestamptz,
    declared bigint, expected_total bigint, expected_count bigint, reason text)
returns void language plpgsql security definer set search_path='' as $$
declare
    role_name text;
    closure uuid;
    explanation text := nullif(btrim(reason, E' \t\r\n'), '');
    actual_total bigint;
    actual_count integer;
begin
    role_name := public._require_branch_role(site,array['owner','manager','staff']);
    if starts is null or ends is null or ends<=starts or ends>now() then
        raise exception 'Invalid closing interval';
    end if;
    if declared is null or declared<0 then raise exception 'Invalid declared amount'; end if;
    if role_name='staff' and not exists (
        select from public.staff_shifts where branch_id=site and user_id=auth.uid()
        and starts_at=starts and ends_at=ends
    ) then raise exception 'Shift not assigned'; end if;

    perform pg_advisory_xact_lock(hashtextextended(site::text,7));
    if exists(select from public.shift_closures where branch_id=site and starts_at<ends and ends_at>starts)
        then raise exception 'Closing overlap'; end if;
    if exists(select from public.payment_anomalies where branch_id=site and not resolved
        and recorded_at>=starts and recorded_at<ends) then
        if explanation is null then raise exception 'Payment issue reason required'; end if;
    end if;
    insert into public.shift_closures(branch_id,starts_at,ends_at,paid_total_vnd,closed_by,declared_vnd,note)
        values(site,starts,ends,0,auth.uid(),declared,explanation) returning id into closure;
    insert into public.closure_payments(closure_id,attempt_id,amount_vnd)
        select closure,a.id,a.amount_vnd from public.payment_attempts a
        join public.service_orders o on o.id=a.order_id
        where o.branch_id=site and a.status='paid' and a.paid_at>=starts and a.paid_at<ends;
    -- Validate the actual rows being saved. A stale report rolls back the entire closure.
    select coalesce(sum(amount_vnd),0),count(*) into actual_total,actual_count
    from public.closure_payments where closure_id=closure;
    if actual_total is distinct from expected_total or actual_count is distinct from expected_count then
        raise exception 'Revenue report changed';
    end if;
    if declared<>actual_total and explanation is null then
        raise exception 'Declared amount reason required';
    end if;
    update public.shift_closures set paid_total_vnd=actual_total, transaction_count=actual_count,
        closed_by_name=(select full_name from public.staff_profiles where user_id=auth.uid())
    where id=closure;
end $$;

revoke all on function public.close_revenue(uuid,timestamptz,timestamptz,bigint,bigint,bigint,text) from public,anon;
grant execute on function public.close_revenue(uuid,timestamptz,timestamptz,bigint,bigint,bigint,text) to authenticated;

-- Aggregate only active management memberships. A branch with no payments still appears.
create function public.managed_revenue_report(site uuid, starts timestamptz, ends timestamptz)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare summary jsonb;
begin
    perform public._require_branch_role(site,array['owner','manager']);
    if starts is null or ends is null or ends<=starts then raise exception 'Invalid interval'; end if;
    with totals as (
        select b.id,b.name,b.code,count(a.id) as count,coalesce(sum(a.amount_vnd),0) as total
        from public.branch_memberships m
        join public.branches b on b.id=m.branch_id
        left join public.service_orders o on o.branch_id=b.id
        left join public.payment_attempts a on a.order_id=o.id and a.status='paid'
            and a.paid_at>=starts and a.paid_at<ends
        where m.user_id=auth.uid() and not m.locked and m.role in ('owner','manager')
        group by b.id
    )
    select jsonb_build_object('total',coalesce(sum(total),0),'count',coalesce(sum(count),0),
        'branches',coalesce(jsonb_agg(to_jsonb(t) order by name,code),'[]'::jsonb))
    into summary from totals t;
    return summary;
end $$;
revoke all on function public.managed_revenue_report(uuid,timestamptz,timestamptz) from public,anon;
grant execute on function public.managed_revenue_report(uuid,timestamptz,timestamptz) to authenticated;

-- ===== migrations/013_close_paid_transactions.sql =====
-- Keep historical declarations and VNPay reviews. New closures use paid transactions only.
drop function public.close_revenue(uuid,timestamptz,timestamptz,bigint,bigint,bigint,text);
create function public.close_revenue(site uuid, starts timestamptz, ends timestamptz,
    expected_total bigint, expected_count bigint)
returns void language plpgsql security definer set search_path='' as $$
declare
    role_name text;
    closure uuid;
    actual_total bigint;
    actual_count integer;
begin
    role_name := public._require_branch_role(site,array['owner','manager','staff']);
    if starts is null or ends is null or ends<=starts or ends>now() then
        raise exception 'Invalid closing interval';
    end if;
    if role_name='staff' and not exists (
        select from public.staff_shifts where branch_id=site and user_id=auth.uid()
        and starts_at=starts and ends_at=ends
    ) then raise exception 'Shift not assigned'; end if;

    perform pg_advisory_xact_lock(hashtextextended(site::text,7));
    if exists(select from public.shift_closures where branch_id=site and starts_at<ends and ends_at>starts)
        then raise exception 'Closing overlap'; end if;
    insert into public.shift_closures(branch_id,starts_at,ends_at,paid_total_vnd,closed_by)
        values(site,starts,ends,0,auth.uid()) returning id into closure;
    insert into public.closure_payments(closure_id,attempt_id,amount_vnd)
        select closure,a.id,a.amount_vnd from public.payment_attempts a
        join public.service_orders o on o.id=a.order_id
        where o.branch_id=site and a.status='paid' and a.paid_at>=starts and a.paid_at<ends;
    -- Validate the actual rows being saved. A stale report rolls back the entire closure.
    select coalesce(sum(amount_vnd),0),count(*) into actual_total,actual_count
    from public.closure_payments where closure_id=closure;
    if actual_total is distinct from expected_total or actual_count is distinct from expected_count then
        raise exception 'Revenue report changed';
    end if;
    update public.shift_closures set paid_total_vnd=actual_total, transaction_count=actual_count,
        closed_by_name=(select full_name from public.staff_profiles where user_id=auth.uid())
    where id=closure;
end $$;

revoke all on function public.close_revenue(uuid,timestamptz,timestamptz,bigint,bigint) from public,anon;
grant execute on function public.close_revenue(uuid,timestamptz,timestamptz,bigint,bigint) to authenticated;


-- ===== migrations/014_payment_and_account_audit.sql =====
create or replace function public.process_vnpay_ipn(
    p_merchant_ref text,
    p_provider_ref text,
    p_amount_vnd integer,
    p_tmn_code text,
    p_response_code text,
    p_txn_status text,
    p_bank_code text,
    p_pay_date text
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_attempt public.payment_attempts%rowtype;
    v_order public.service_orders%rowtype;
    v_ready jsonb;
    v_existing_session public.photo_sessions%rowtype;
    v_provider_ref text;
    v_is_paid boolean;
    v_now timestamptz := clock_timestamp();
    v_session_code text;
begin
    v_provider_ref := nullif(nullif(trim(coalesce(p_provider_ref, '')), ''), '0');
    v_is_paid := (coalesce(p_response_code, '') = '00' and coalesce(p_txn_status, '') = '00');

    select * into v_attempt
    from public.payment_attempts
    where merchant_reference = trim(coalesce(p_merchant_ref, ''))
    for update;

    if not found then
        insert into public.payment_anomalies (
            merchant_reference, provider_reference, anomaly_type, received_amount_vnd,
            provider_response_code, detail, recorded_at
        ) values (
            left(trim(coalesce(p_merchant_ref, '')), 120), v_provider_ref, 'unknown_reference', p_amount_vnd,
            p_response_code, 'IPN không khớp mã tham chiếu đơn hàng', v_now
        );
        return jsonb_build_object('rsp_code', '01', 'message', 'Order not found');
    end if;

    select * into v_order
    from public.service_orders
    where id = v_attempt.order_id
    for update;

    if p_amount_vnd is null or p_amount_vnd <> v_attempt.amount_vnd then
        insert into public.payment_anomalies (
            branch_id, order_id, attempt_id, merchant_reference, provider_reference,
            anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
        ) values (
            v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
            'amount_mismatch', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
            'Số tiền VNPay gửi về không khớp với đơn hàng', v_now
        );
        return jsonb_build_object('rsp_code', '04', 'message', 'Invalid amount');
    end if;

    if v_attempt.status = 'pending' and v_attempt.expires_at is not null and v_attempt.expires_at <= v_now then
        update public.payment_attempts
        set status = 'expired',
            updated_at = v_now
        where id = v_attempt.id;
        v_attempt.status := 'expired';

        if v_order.status = 'pending_payment' then
            update public.service_orders
            set status = 'expired'
            where id = v_order.id and status = 'pending_payment';
            v_order.status := 'expired';
        end if;
    end if;

    if v_attempt.status = 'paid' then
        if not v_is_paid then
            insert into public.payment_anomalies (
                branch_id, order_id, attempt_id, merchant_reference, provider_reference,
                anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
            ) values (
                v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
                'failed_after_paid', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
                'Nhận callback thất bại sau khi giao dịch đã thanh toán thành công', v_now
            );
        end if;
        return jsonb_build_object('rsp_code', '02', 'message', 'Order already confirmed');
    end if;

    if v_attempt.status = 'failed' then
        if v_is_paid then
            insert into public.payment_anomalies (
                branch_id, order_id, attempt_id, merchant_reference, provider_reference,
                anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
            ) values (
                v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
                'duplicate_paid_attempt', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
                'Nhận callback thành công trên lần thử đã đánh dấu thất bại', v_now
            );
            update public.service_orders
            set reconciliation_required = true,
                reconciliation_note = coalesce(reconciliation_note || '; ', '') || 'Callback thành công trên giao dịch đã thất bại'
            where id = v_order.id;
        end if;
        return jsonb_build_object('rsp_code', '02', 'message', 'Order already confirmed');
    end if;

    if v_attempt.status = 'expired' then
        if v_is_paid then
            insert into public.payment_anomalies (
                branch_id, order_id, attempt_id, merchant_reference, provider_reference,
                anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
            ) values (
                v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
                'late_paid_after_expiry', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
                'Thanh toán thành công đến sau khi mã QR đã hết hạn', v_now
            );
            update public.service_orders
            set reconciliation_required = true,
                reconciliation_note = coalesce(reconciliation_note || '; ', '') || 'Thanh toán thành công đến sau khi QR hết hạn'
            where id = v_order.id;
            return jsonb_build_object('rsp_code', '00', 'message', 'Confirm Success', 'late_paid_after_expiry', true);
        end if;
        return jsonb_build_object('rsp_code', '02', 'message', 'Order already confirmed');
    end if;

    if v_is_paid then
        update public.payment_attempts
        set status = 'paid',
            paid_at = v_now,
            provider_reference = coalesce(v_provider_ref, provider_reference),
            provider_tmn_code = p_tmn_code,
            provider_response_code = p_response_code,
            provider_transaction_status = p_txn_status,
            provider_bank_code = p_bank_code,
            provider_pay_date = p_pay_date,
            processed_at = v_now,
            updated_at = v_now
        where id = v_attempt.id;

        select * into v_existing_session
        from public.photo_sessions
        where order_id = v_order.id;

        if v_order.status = 'paid' or found then
            insert into public.payment_anomalies (
                branch_id, order_id, attempt_id, merchant_reference, provider_reference,
                anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
            ) values (
                v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
                'duplicate_paid_attempt', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
                'Phát hiện nhiều lần thử thanh toán thành công trên cùng một đơn hàng', v_now
            );
            update public.service_orders
            set reconciliation_required = true,
                reconciliation_note = coalesce(reconciliation_note || '; ', '') || 'Nhiều lần thử thanh toán thành công trên cùng một đơn'
            where id = v_order.id;

            return jsonb_build_object(
                'rsp_code', '00',
                'message', 'Confirm Success',
                'duplicate_paid', true,
                'session_code', v_existing_session.code
            );
        end if;

        update public.service_orders
        set status = 'paid',
            paid_at = v_now
        where id = v_order.id;

        -- Serialize the final readiness check with booth status updates.
        perform 1 from public.booths where id=v_order.booth_id for update;
        v_ready := public._evaluate_booth_readiness(v_order.booth_id, v_order.print_copies::integer, true, true, v_order.id);
        if not coalesce((v_ready ->> 'ok')::boolean, false) then
            insert into public.payment_anomalies (
                branch_id, order_id, attempt_id, merchant_reference, provider_reference,
                anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
            ) values (
                v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
                'booth_unavailable_on_paid', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
                'Thanh toán thành công nhưng máy/cơ sở/thiết bị/vật tư chưa sẵn sàng: ' || coalesce(v_ready ->> 'detail', v_ready ->> 'error'),
                v_now
            );
            update public.service_orders
            set reconciliation_required = true,
                reconciliation_note = coalesce(reconciliation_note || '; ', '') || 'Đơn đã thanh toán khi điều kiện máy chưa sẵn sàng (' || coalesce(v_ready ->> 'error', '') || ')'
            where id = v_order.id;
        else
            v_session_code := 'SS-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));

            insert into public.photo_sessions (code, order_id, booth_id, branch_id, issued_at, status)
            values (v_session_code, v_order.id, v_order.booth_id, v_order.branch_id, v_now, 'granted');
        end if;

        return jsonb_build_object(
            'rsp_code', '00',
            'message', 'Confirm Success',
            'session_code', v_session_code,
            'booth_ready_on_paid', coalesce((v_ready ->> 'ok')::boolean, false),
            'booth_not_ready_reason', v_ready ->> 'error'
        );
    end if;

    update public.payment_attempts
    set status = 'failed',
        provider_reference = coalesce(v_provider_ref, provider_reference),
        provider_tmn_code = p_tmn_code,
        provider_response_code = p_response_code,
        provider_transaction_status = p_txn_status,
        provider_bank_code = p_bank_code,
        provider_pay_date = p_pay_date,
        failure_reason = coalesce(nullif(p_response_code, ''), 'failed'),
        processed_at = v_now,
        updated_at = v_now
    where id = v_attempt.id;

    return jsonb_build_object('rsp_code', '00', 'message', 'Confirm Success');
end $$;

-- Use the existing private log. Global lock changes are visible in each affected branch.
create function public._log_employee_lock() returns trigger
language plpgsql security definer set search_path='' as $$
declare was_locked boolean := false;
begin
    if tg_op='UPDATE' then was_locked := old.locked; end if;
    if was_locked is distinct from new.locked and auth.uid() is not null then
        insert into public.operational_audit_logs(branch_id,actor_id,entity_type,entity_id,action,detail)
        select m.branch_id, auth.uid(), 'employee', new.user_id::text, 'employee_lock',
               jsonb_build_object('before',was_locked,'after',new.locked)
        from public.branch_memberships m where m.user_id=new.user_id;
    end if;
    return new;
end $$;
revoke all on function public._log_employee_lock() from public,anon,authenticated;
create trigger audit_employee_lock after insert or update of locked on public.employee_accounts
    for each row execute function public._log_employee_lock();

create function public._log_photo_support() returns trigger
language plpgsql security definer set search_path='' as $$
declare was_enabled boolean := false;
begin
    if tg_op='UPDATE' then was_enabled := old.photo_support; end if;
    if was_enabled is distinct from new.photo_support and auth.uid() is not null then
        insert into public.operational_audit_logs(branch_id,actor_id,entity_type,entity_id,action,detail)
        values (new.branch_id,auth.uid(),'employee',new.user_id::text,'photo_support',
                jsonb_build_object('before',was_enabled,'after',new.photo_support));
    end if;
    return new;
end $$;
revoke all on function public._log_photo_support() from public,anon,authenticated;
create trigger audit_photo_support after insert or update of photo_support on public.branch_memberships
    for each row execute function public._log_photo_support();

create function public.account_change_history(site uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
    perform public._require_branch_role(site,array['owner']);
    return coalesce((
        select jsonb_agg(to_jsonb(x) order by x.recorded_at desc) from (
            select l.recorded_at, l.action, a.email as actor, t.email as employee,
                   (l.detail->>'before')::boolean as previous, (l.detail->>'after')::boolean as current_value
            from public.operational_audit_logs l
            join auth.users a on a.id=l.actor_id
            join auth.users t on t.id::text=l.entity_id
            where l.branch_id=site and l.entity_type='employee' and l.action in ('employee_lock','photo_support')
            order by l.recorded_at desc limit 100
        ) x
    ),'[]'::jsonb);
end $$;
revoke all on function public.account_change_history(uuid) from public,anon;
grant execute on function public.account_change_history(uuid) to authenticated;


-- ===== migrations/015_social_photo_consent.sql =====
-- Existing collections cannot be opted in by replaying a finalize request.
alter table public.photo_collections add column social_decision_pending boolean not null default false;
alter table public.photo_collections alter column social_decision_pending set default true;
create table public.social_photo_consents (
    id uuid primary key default gen_random_uuid(),
    collection_id uuid not null unique references public.photo_collections(id) on delete cascade,
    purpose text not null default 'photorain_social_final_v1' check (purpose='photorain_social_final_v1'),
    agreed_at timestamptz not null default clock_timestamp(),
    withdrawn_at timestamptz,
    selected_by uuid references auth.users,
    selected_at timestamptz
);
alter table public.social_photo_consents enable row level security;
revoke all on public.social_photo_consents from public,anon,authenticated;
create index social_photo_recent on public.social_photo_consents(agreed_at desc) where withdrawn_at is null;

alter function public.kiosk_finalize_session(text,text,text,text,text,boolean,boolean) rename to _deliver_and_print;
revoke all on function public._deliver_and_print(text,text,text,text,text,boolean,boolean)
    from public,anon,authenticated,service_role;
create function public.kiosk_finalize_session(
    p_token_hash text, p_session_code text, p_frame_color text, p_caption text,
    p_download_token_hash text, p_queue_print boolean default true, p_recover_lost_qr boolean default false,
    p_social_consent boolean default false
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
    result jsonb;
    eligible uuid;
begin
    result := public._deliver_and_print(p_token_hash,p_session_code,p_frame_color,p_caption,
        p_download_token_hash,p_queue_print,p_recover_lost_qr);
    -- A handoff may already have closed the session before uploads finish.
    if result->>'ok'='true' and result->>'complete'='true' then
        update public.photo_collections set social_decision_pending=false
        where id=(result->>'collection_id')::uuid and social_decision_pending
        returning id into eligible;
        if eligible is not null and p_social_consent is true then
            insert into public.social_photo_consents(collection_id) values(eligible);
        end if;
    end if;
    return result;
end $$;
revoke all on function public.kiosk_finalize_session(text,text,text,text,text,boolean,boolean,boolean) from public,anon,authenticated;
grant execute on function public.kiosk_finalize_session(text,text,text,text,text,boolean,boolean,boolean) to service_role;

-- Only a current customer gallery link can withdraw permission. Never grant it here.
create function public.gallery_social_consent(p_token_hash text,p_withdraw boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare cid uuid;
begin
    select c.id into cid from public.download_links l join public.photo_collections c on c.id=l.collection_id
    where l.token_hash=p_token_hash and l.revoked_at is null and l.expires_at>now()
        and c.expires_at>now() and c.expired_cleaned_at is null;
    if cid is null then return jsonb_build_object('ok',false); end if;
    if p_withdraw then
        update public.social_photo_consents set withdrawn_at=clock_timestamp(),selected_at=null,selected_by=null
        where collection_id=cid and withdrawn_at is null;
    end if;
    return jsonb_build_object('ok',true,'active',exists(
        select from public.social_photo_consents where collection_id=cid and withdrawn_at is null));
end $$;
revoke all on function public.gallery_social_consent(text,boolean) from public,anon,authenticated;
grant execute on function public.gallery_social_consent(text,boolean) to service_role;

-- Every preview, download and selection must still qualify at request time.
create view public._active_social_photos as
select a.id,a.agreed_at,a.selected_at,c.branch_id,c.expires_at,f.object_path,f.mime_type,f.sha256
from public.social_photo_consents a join public.photo_collections c on c.id=a.collection_id
join public.media_files f on f.collection_id=c.id and f.position=0 and f.state='stored'
where a.withdrawn_at is null and c.expires_at>now() and c.expired_cleaned_at is null;
revoke all on public._active_social_photos from public,anon,authenticated;

create function public.list_social_photos(site uuid,p_offset integer,p_selected boolean)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
    perform public._require_branch_role(site,array['owner','manager','media']);
    return coalesce((select jsonb_agg(to_jsonb(x) order by x.agreed_at desc,x.id) from (
        select id,agreed_at,expires_at,selected_at from public._active_social_photos
        where branch_id=site and (not p_selected or selected_at is not null)
        order by agreed_at desc,id limit 13 offset greatest(0,p_offset)
    ) x),'[]'::jsonb);
end $$;

create function public.select_social_photo(site uuid,p_id uuid,p_selected boolean)
returns void language plpgsql security definer set search_path='' as $$
begin
    perform public._require_branch_role(site,array['owner','manager','media']);
    update public.social_photo_consents set
        selected_at=case when p_selected then clock_timestamp() end,
        selected_by=case when p_selected then auth.uid() end
    where id=p_id and withdrawn_at is null and exists(
        select from public._active_social_photos where id=p_id and branch_id=site);
    if not found then raise exception 'Social photo unavailable'; end if;
end $$;

create function public.get_social_photo(site uuid,p_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
    perform public._require_branch_role(site,array['owner','manager','media']);
    return coalesce((select jsonb_build_object('object_path',object_path,'mime_type',mime_type,'sha256',sha256)
        from public._active_social_photos where branch_id=site and id=p_id),'{}'::jsonb);
end $$;
revoke all on function public.list_social_photos(uuid,integer,boolean),public.select_social_photo(uuid,uuid,boolean),
    public.get_social_photo(uuid,uuid) from public,anon,authenticated;
grant execute on function public.list_social_photos(uuid,integer,boolean),public.select_social_photo(uuid,uuid,boolean),
    public.get_social_photo(uuid,uuid) to authenticated;

-- ===== migrations/016_media_photo_folders.sql =====
-- Keep only references. Access to the underlying composite still requires live consent.
create table public.media_photo_folders (
    consent_id uuid not null references public.social_photo_consents on delete cascade,
    folder_id uuid references public.media_folders on delete cascade,
    added_by uuid references auth.users,
    added_at timestamptz not null default now(),
    unique nulls not distinct (consent_id,folder_id)
);
alter table public.media_photo_folders enable row level security;
revoke all on public.media_photo_folders from public,anon,authenticated;

insert into public.media_photo_folders(consent_id,added_by,added_at)
select id,selected_by,selected_at from public.social_photo_consents
where selected_at is not null and withdrawn_at is null;

drop function public.select_social_photo(uuid,uuid,boolean);
drop function public.list_social_photos(uuid,integer,boolean);

create function public.list_media_photos(site uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
    perform public._require_branch_role(site,array['owner','manager','media']);
    return (select coalesce(jsonb_agg(to_jsonb(p) order by p.agreed_at desc,p.id),'[]')
        from (
            select a.id,a.agreed_at,a.expires_at,
                coalesce((select jsonb_agg(jsonb_build_object('folder',coalesce(m.folder_id::text,''),'added_at',m.added_at))
                          from public.media_photo_folders m where m.consent_id=a.id),'[]') as placements
            from public._active_social_photos a where a.branch_id=site
        ) p);
end $$;

create function public.set_media_photos(site uuid,p_folder_id uuid,p_ids uuid[],p_add boolean)
returns void language plpgsql security definer set search_path='' as $$
begin
    perform public._require_branch_role(site,array['owner','manager','media']);
    if p_folder_id is not null and not exists (
        select from public.media_folders where id=p_folder_id and branch_id=site
    ) then raise exception 'Invalid media folder'; end if;

    if coalesce(cardinality(p_ids),0)=0 or p_add is null then
        raise exception 'Social photo unavailable';
    end if;
    perform 1 from public.social_photo_consents c
        join public._active_social_photos a on a.id=c.id
        where c.id=any(p_ids) and c.withdrawn_at is null and a.branch_id=site
        order by c.id for update of c;
    if exists (
        select unnest(p_ids) except select id from public._active_social_photos
        where branch_id=site and id=any(p_ids)
    ) then raise exception 'Social photo unavailable'; end if;

    if p_add then
        insert into public.media_photo_folders(consent_id,folder_id,added_by)
        select unnest(p_ids),p_folder_id,auth.uid() on conflict do nothing;
    else
        delete from public.media_photo_folders where consent_id=any(p_ids)
            and folder_id is not distinct from p_folder_id;
    end if;
end $$;

revoke all on function public.list_media_photos(uuid), public.set_media_photos(uuid,uuid,uuid[],boolean)
    from public,anon,authenticated;
grant execute on function public.list_media_photos(uuid), public.set_media_photos(uuid,uuid,uuid[],boolean)
    to authenticated;

commit;

-- Kiểm tra cơ sở và máy mẫu sau khi cài đặt.
select b.code as co_so, k.code as may
from public.branches b join public.booths k on k.branch_id = b.id
where b.code = 'DEMO' and k.code = 'K02';
