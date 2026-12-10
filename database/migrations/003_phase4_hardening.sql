-- Phase 4 hardening migration: expiry/cleanup guards & serialization, media overwrite protection,
-- recovery checksum enforcement, lost-finalize QR recovery, and Storage SHA-256 verification fields.
-- Non-destructive & idempotent: safe to run on an initialized Supabase database after 002_phase4_photo_storage.sql.
begin;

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

commit;
