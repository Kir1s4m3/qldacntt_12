begin;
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

commit;
