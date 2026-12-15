-- Simulation only. No physical printer is contacted. Do not replay historical jobs.
begin;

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

commit;
