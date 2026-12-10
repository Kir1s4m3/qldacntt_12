-- Phase 5 incremental migration: branch/booth/device operations, UC04 incident lifecycle,
-- warehouse inventory & accessories (with concurrency locks), print-job supply deduction,
-- private media-library bucket/folders/assets, and Phase 4 concurrent upload claim hardening.
-- Non-destructive & idempotent: safe to run on an initialized Supabase database after 003_phase4_hardening.sql.
begin;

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

commit;
