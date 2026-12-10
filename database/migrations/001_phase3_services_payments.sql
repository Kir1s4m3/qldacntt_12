-- Phase 3 incremental migration: service catalogue, kiosk identity, VNPay Sandbox attempts,
-- atomic session issuance, payment anomaly tracking, and RBAC/RLS rules.
-- Non-destructive: safe to run on an already-initialized Supabase PhotoRain database.
begin;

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

commit;
