begin;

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
    v_ready jsonb;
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

        -- Serialize the final readiness check with booth status updates.
        perform 1 from public.booths where id=v_order.booth_id for update;
        v_ready := public._evaluate_booth_readiness(v_order.booth_id, v_order.print_copies::integer, true, true, v_order.id);
        if not coalesce((v_ready ->> 'ok')::boolean, false) then
            insert into public.payment_anomalies (
                branch_id, order_id, attempt_id, merchant_reference, provider_reference,
                anomaly_type, expected_amount_vnd, received_amount_vnd, provider_response_code, detail, recorded_at
            ) values (
                v_order.branch_id, v_order.id, v_attempt.id, v_attempt.merchant_reference, v_provider_ref,
                'booth_unavailable_on_paid', v_attempt.amount_vnd, p_amount_vnd, p_response_code,
                'Thanh toán thành công nhưng máy/cơ sở/thiết bị/vật tư chưa sẵn sàng: ' || coalesce(v_ready ->> 'detail', v_ready ->> 'error'),
                v_now
            );
            update public.service_orders
            set reconciliation_required = true,
                reconciliation_note = coalesce(reconciliation_note || '; ', '') || 'Đơn đã thanh toán khi điều kiện máy chưa sẵn sàng (' || coalesce(v_ready ->> 'error', '') || ')'
            where id = v_order.id;
        else
            v_session_code := 'SS-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));

            insert into public.photo_sessions (code, order_id, booth_id, branch_id, issued_at, status)
            values (v_session_code, v_order.id, v_order.booth_id, v_order.branch_id, v_now, 'granted');
        end if;

        return jsonb_build_object(
            'rsp_code', '00',
            'message', 'Confirm Success',
            'session_code', v_session_code,
            'booth_ready_on_paid', coalesce((v_ready ->> 'ok')::boolean, false),
            'booth_not_ready_reason', v_ready ->> 'error'
        );
    end if;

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

-- Use the existing private log. Global lock changes are visible in each affected branch.
create function public._log_employee_lock() returns trigger
language plpgsql security definer set search_path='' as $$
declare was_locked boolean := false;
begin
    if tg_op='UPDATE' then was_locked := old.locked; end if;
    if was_locked is distinct from new.locked and auth.uid() is not null then
        insert into public.operational_audit_logs(branch_id,actor_id,entity_type,entity_id,action,detail)
        select m.branch_id, auth.uid(), 'employee', new.user_id::text, 'employee_lock',
               jsonb_build_object('before',was_locked,'after',new.locked)
        from public.branch_memberships m where m.user_id=new.user_id;
    end if;
    return new;
end $$;
revoke all on function public._log_employee_lock() from public,anon,authenticated;
create trigger audit_employee_lock after insert or update of locked on public.employee_accounts
    for each row execute function public._log_employee_lock();

create function public._log_photo_support() returns trigger
language plpgsql security definer set search_path='' as $$
declare was_enabled boolean := false;
begin
    if tg_op='UPDATE' then was_enabled := old.photo_support; end if;
    if was_enabled is distinct from new.photo_support and auth.uid() is not null then
        insert into public.operational_audit_logs(branch_id,actor_id,entity_type,entity_id,action,detail)
        values (new.branch_id,auth.uid(),'employee',new.user_id::text,'photo_support',
                jsonb_build_object('before',was_enabled,'after',new.photo_support));
    end if;
    return new;
end $$;
revoke all on function public._log_photo_support() from public,anon,authenticated;
create trigger audit_photo_support after insert or update of photo_support on public.branch_memberships
    for each row execute function public._log_photo_support();

create function public.account_change_history(site uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
    perform public._require_branch_role(site,array['owner']);
    return coalesce((
        select jsonb_agg(to_jsonb(x) order by x.recorded_at desc) from (
            select l.recorded_at, l.action, a.email as actor, t.email as employee,
                   (l.detail->>'before')::boolean as previous, (l.detail->>'after')::boolean as current_value
            from public.operational_audit_logs l
            join auth.users a on a.id=l.actor_id
            join auth.users t on t.id::text=l.entity_id
            where l.branch_id=site and l.entity_type='employee' and l.action in ('employee_lock','photo_support')
            order by l.recorded_at desc limit 100
        ) x
    ),'[]'::jsonb);
end $$;
revoke all on function public.account_change_history(uuid) from public,anon;
grant execute on function public.account_change_history(uuid) to authenticated;

commit;
