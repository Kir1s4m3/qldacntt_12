-- Initial migration for a new Supabase PostgreSQL database. Run as migration owner.
begin;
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
commit;
