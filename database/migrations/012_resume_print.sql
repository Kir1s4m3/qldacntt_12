-- Explicit recovery only. Never replay the queue on upgrade or on page load.
begin;

do $$
begin
    if to_regprocedure('public._simulate_print(uuid)') is null then
        raise exception 'Apply 010_simulated_printing.sql before 012_resume_print.sql';
    end if;
end $$;

create function public.resume_print_job(site uuid, p_print_job_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    job public.print_jobs%rowtype;
    result jsonb;
begin
    perform public._require_branch_role(site, array['owner','manager','staff']);
    select j.* into job
    from public.print_jobs j
    join public.photo_sessions s on s.id = j.session_id and s.booth_id = j.booth_id
    join public.service_orders o on o.id = s.order_id
    join public.photo_collections c on c.session_id = s.id
    where j.id = p_print_job_id and j.branch_id = site and s.branch_id = site
      and s.status <> 'cancelled' and o.status = 'paid'
      and c.expired_cleaned_at is null and c.expires_at > clock_timestamp()
    for update of s, c, j;
    if not found or not exists (
        select 1 from public.collection_progress p
        where p.session_id = job.session_id and p.status = 'complete'
    ) then
        return jsonb_build_object('ok',false,'error','print_unavailable');
    end if;
    if job.status <> 'queued' or job.supplies_deducted then
        return jsonb_build_object('ok',true,'status',job.status,'printed_copies',job.printed_copies);
    end if;
    result := public._simulate_print(job.id);
    insert into public.operational_audit_logs(branch_id,actor_id,entity_type,entity_id,action,detail)
    values(site,auth.uid(),'print_job',job.id::text,'print_resumed',result);
    return result || jsonb_build_object('ok',true);
end $$;
revoke all on function public.resume_print_job(uuid,uuid) from public, anon;
grant execute on function public.resume_print_job(uuid,uuid) to authenticated;

commit;
