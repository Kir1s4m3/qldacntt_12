-- Keep historical declared_vnd values separate from new VNPay comparisons.
begin;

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
commit;
