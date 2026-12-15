begin;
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
commit;
