-- Phase 4 incremental migration: photo capture lifecycle, IndexedDB sync recovery,
-- private Supabase Storage verification, Gallery tokens, customer support lookup, QR reissue & cleanup.
-- Non-destructive: safe to run on an already-initialized Supabase database after 001_phase3_services_payments.sql.
begin;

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

commit;
