-- Phase 5 hardening incremental migration:
--   1. Split Owner global catalog management (upsert_inventory_item) from branch stock configuration (upsert_branch_inventory_config).
--   2. Enforce stock movement sign rules per reason, damaged consistency (delta = -damaged_delta), and restrict stocktake/adjustment/receipt away from Staff.
--   3. Add supply_kind & booth_units_per_stock_unit validation + idempotency key to load_booth_supplies.
--   4. Tighten confirm_print_job_result ('printed' full vs 'partial' vs 'failed') & create_reprint_job (valid paid session + stored final photo).
--   5. Unify branch/booth/device/supply readiness checks across kiosk_create_order, kiosk_retry_payment, process_vnpay_ipn, set_booth_operational_status, record_booth_inspection & resolve_booth_incident (preserving paid customer orders/data).
--   6. Scope stock idempotency keys per branch + canonical request_fingerprint + pg_advisory_xact_lock for concurrent retries.
--   7. Add two-phase Media upload pre-check & delete lifecycle ('deleting' state + storage_cleanup_jobs) for Storage/PostgreSQL consistency.
-- Non-destructive & idempotent: safe to run on an initialized Supabase database after 004_phase5_operations.sql.
begin;

-- ============================================================================
-- 1. Inventory Catalog Metadata & Branch Inventory Separation
-- ============================================================================

alter table public.inventory_items
    add column if not exists supply_kind text not null default 'other',
    add column if not exists booth_units_per_stock_unit integer;

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.inventory_items'::regclass
          and conname = 'inventory_items_supply_kind_check'
    ) then
        alter table public.inventory_items
            add constraint inventory_items_supply_kind_check
            check (supply_kind in ('paper', 'ink', 'accessory', 'other'));
    end if;
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.inventory_items'::regclass
          and conname = 'inventory_items_booth_conversion_check'
    ) then
        alter table public.inventory_items
            add constraint inventory_items_booth_conversion_check
            check (booth_units_per_stock_unit is null or (booth_units_per_stock_unit >= 1 and booth_units_per_stock_unit <= 1000));
    end if;
end $$;

-- Infer supply_kind cleanly for pre-existing items without overwriting already tagged items.
update public.inventory_items
set supply_kind = case
    when item_type = 'accessory' then 'accessory'
    when (sku || ' ' || name || ' ' || category_name) ~* '(paper|giấy|giay)' then 'paper'
    when (sku || ' ' || name || ' ' || category_name) ~* '(ink|mực|muc|ribbon)' then 'ink'
    else 'other'
end
where supply_kind = 'other'
  and (
      item_type = 'accessory'
      or (sku || ' ' || name || ' ' || category_name) ~* '(paper|giấy|giay|ink|mực|muc|ribbon)'
  );

drop function if exists public.upsert_inventory_item(uuid,uuid,text,text,text,text,text,text,text,integer,integer,boolean);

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
    p_is_active boolean default true,
    p_supply_kind text default null,
    p_booth_units_per_stock_unit integer default null
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_item_id uuid;
    v_inv_id uuid;
    v_sku text := upper(trim(coalesce(p_sku, '')));
    v_name text := trim(coalesce(p_name, ''));
    v_unit text := trim(coalesce(p_unit, ''));
    v_cat text := trim(coalesce(p_category, ''));
    v_supply_kind text := nullif(lower(trim(coalesce(p_supply_kind, ''))), '');
    v_conv integer := p_booth_units_per_stock_unit;
    v_created_balance boolean := false;
    v_now timestamptz := clock_timestamp();
begin
    -- Shared catalog items affect every branch, so ONLY Owner can create/modify them.
    perform public._require_branch_role(site, array['owner']);

    if v_sku = '' or v_name = '' or v_unit = ''
       or p_item_type not in ('consumable', 'accessory')
       or p_tracking_method not in ('quantity', 'unit')
       or p_minimum_qty < 0 or p_opening_qty < 0 then
        raise exception 'Invalid inventory item payload';
    end if;

    if v_supply_kind is null then
        if p_item_type = 'accessory' then
            v_supply_kind := 'accessory';
        elsif (v_sku || ' ' || v_name || ' ' || v_cat) ~* '(paper|giấy|giay)' then
            v_supply_kind := 'paper';
        elsif (v_sku || ' ' || v_name || ' ' || v_cat) ~* '(ink|mực|muc|ribbon)' then
            v_supply_kind := 'ink';
        else
            v_supply_kind := 'other';
        end if;
    end if;

    if v_supply_kind not in ('paper', 'ink', 'accessory', 'other') then
        raise exception 'Invalid supply kind';
    end if;
    if p_item_type = 'accessory' and v_supply_kind <> 'accessory' then
        raise exception 'Accessory item must have supply_kind = accessory';
    end if;
    if p_item_type = 'consumable' and v_supply_kind = 'accessory' then
        raise exception 'Consumable item cannot have supply_kind = accessory';
    end if;
    if v_conv is not null and (v_supply_kind not in ('paper', 'ink') or v_conv < 1 or v_conv > 1000) then
        raise exception 'Invalid booth conversion ratio';
    end if;

    if p_item_id is not null then
        update public.inventory_items
        set sku = v_sku,
            name = v_name,
            item_type = p_item_type,
            supply_kind = v_supply_kind,
            booth_units_per_stock_unit = v_conv,
            category_name = v_cat,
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
            sku, name, item_type, supply_kind, booth_units_per_stock_unit,
            category_name, unit, specification, tracking_method, is_active, updated_at
        ) values (
            v_sku, v_name, p_item_type, v_supply_kind, v_conv,
            v_cat, v_unit, trim(coalesce(p_spec, '')),
            p_tracking_method, coalesce(p_is_active, true), v_now
        )
        on conflict (sku) do update set
            name = excluded.name,
            item_type = excluded.item_type,
            supply_kind = excluded.supply_kind,
            booth_units_per_stock_unit = excluded.booth_units_per_stock_unit,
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
        jsonb_build_object('sku', v_sku, 'supply_kind', v_supply_kind, 'conversion', v_conv, 'minimum_quantity', p_minimum_qty));

    return jsonb_build_object(
        'ok', true,
        'item_id', v_item_id,
        'branch_inventory_id', v_inv_id,
        'supply_kind', v_supply_kind,
        'booth_units_per_stock_unit', v_conv
    );
end $$;

create or replace function public.list_global_inventory_catalog(site uuid)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
    perform public._require_branch_role(site, array['owner', 'manager']);

    return coalesce((
        select jsonb_agg(
            jsonb_build_object(
                'id', ii.id,
                'sku', ii.sku,
                'name', ii.name,
                'item_type', ii.item_type,
                'supply_kind', ii.supply_kind,
                'booth_units_per_stock_unit', ii.booth_units_per_stock_unit,
                'category_name', ii.category_name,
                'unit', ii.unit,
                'tracking_method', ii.tracking_method,
                'is_active', ii.is_active
            )
            order by ii.item_type, ii.sku, ii.name
        )
        from public.inventory_items ii
        where ii.is_active
    ), '[]'::jsonb);
end $$;

create or replace function public.upsert_branch_inventory_config(
    site uuid,
    p_item_id uuid,
    p_minimum_qty integer,
    p_opening_qty integer default 0
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_item public.inventory_items%rowtype;
    v_inv_id uuid;
    v_created boolean := false;
    v_now timestamptz := clock_timestamp();
begin
    perform public._require_branch_role(site, array['owner', 'manager']);
    if p_minimum_qty is null or p_minimum_qty < 0 or p_opening_qty is null or p_opening_qty < 0 then
        raise exception 'Invalid branch inventory threshold or opening quantity';
    end if;

    select * into v_item from public.inventory_items where id = p_item_id and is_active;
    if not found then
        raise exception 'Active global inventory item not found';
    end if;

    insert into public.branch_inventories (branch_id, item_id, quantity_on_hand, minimum_quantity, updated_at)
    values (site, v_item.id, p_opening_qty, p_minimum_qty, v_now)
    on conflict (branch_id, item_id) do update set
        minimum_quantity = excluded.minimum_quantity,
        updated_at = v_now
    returning id, (xmax = 0) into v_inv_id, v_created;

    if v_created and p_opening_qty > 0 then
        insert into public.stock_movements (
            branch_id, item_id, delta, damaged_delta, reason, quantity_before, quantity_after, note, recorded_by
        ) values (
            site, v_item.id, p_opening_qty, 0, 'opening', 0, p_opening_qty, 'Gắn mặt hàng & tồn đầu kỳ cơ sở', auth.uid()
        );
    end if;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'branch_inventory', v_inv_id::text, 'configured',
        jsonb_build_object('item_id', v_item.id, 'sku', v_item.sku, 'minimum_quantity', p_minimum_qty));

    return jsonb_build_object(
        'ok', true,
        'branch_inventory_id', v_inv_id,
        'item_id', v_item.id,
        'minimum_quantity', p_minimum_qty,
        'created', v_created
    );
end $$;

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
                    'supply_kind', ii.supply_kind,
                    'booth_units_per_stock_unit', ii.booth_units_per_stock_unit,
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

-- ============================================================================
-- 2. Stock Movement Sign Rules, Staff Restriction & Branch Idempotency
-- ============================================================================

alter table public.stock_movements
    add column if not exists target_kind text,
    add column if not exists units_added integer,
    add column if not exists request_fingerprint text,
    add column if not exists response_payload jsonb;

drop index if exists public.stock_movements_idempotency_idx;
create unique index if not exists stock_movements_branch_idemp_idx
    on public.stock_movements (branch_id, idempotency_key)
    where idempotency_key is not null;

do $$
begin
    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.stock_movements'::regclass
          and conname = 'stock_movements_reason_sign_check'
    ) then
        alter table public.stock_movements
            add constraint stock_movements_reason_sign_check
            check (
                (reason = 'opening' and delta >= 0 and damaged_delta = 0)
                or (reason = 'receipt' and delta > 0 and damaged_delta = 0)
                or (reason in ('usage', 'booth_load', 'print_consumption') and delta < 0 and damaged_delta = 0)
                or (reason = 'damaged' and damaged_delta > 0 and delta = -damaged_delta)
                or (reason in ('stocktake', 'adjustment') and (delta <> 0 or damaged_delta <> 0))
            ) not valid;
    end if;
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
    v_delta integer := coalesce(p_delta, 0);
    v_dmg_delta integer := coalesce(p_damaged_delta, 0);
    v_fp text;
    v_existing public.stock_movements%rowtype;
    v_resp jsonb;
begin
    v_role := public._require_branch_role(site, array['owner', 'manager', 'staff']);
    if p_reason not in ('receipt', 'usage', 'adjustment', 'stocktake', 'damaged') then
        raise exception 'Invalid movement reason';
    end if;

    -- Staff can only record outbound consumption ('usage') or mark broken items ('damaged').
    -- Receipt, stocktake and adjustment require Manager or Owner authority.
    if v_role = 'staff' and p_reason not in ('usage', 'damaged') then
        raise exception 'Staff cannot record this stock movement reason' using errcode = '42501';
    end if;

    if p_reason = 'receipt' then
        if v_delta <= 0 or v_dmg_delta <> 0 then
            raise exception 'Receipt must increase usable stock (delta > 0, damaged_delta = 0)';
        end if;
    elsif p_reason = 'usage' then
        if v_delta >= 0 or v_dmg_delta <> 0 then
            raise exception 'Usage must decrease usable stock (delta < 0, damaged_delta = 0)';
        end if;
    elsif p_reason = 'damaged' then
        if v_dmg_delta <= 0 or v_delta <> -v_dmg_delta then
            raise exception 'Damaged record must convert usable stock 1-for-1 (delta = -damaged_delta, damaged_delta > 0)';
        end if;
        if v_note = '' then
            raise exception 'Reason/note is required for adjustment, stocktake or damaged record';
        end if;
    elsif p_reason in ('stocktake', 'adjustment') then
        if v_delta = 0 and v_dmg_delta = 0 then
            raise exception 'Stock change cannot be zero';
        end if;
        if v_note = '' then
            raise exception 'Reason/note is required for adjustment, stocktake or damaged record';
        end if;
    end if;

    if v_key is not null then
        v_fp := 'move|' || site::text || '|' || p_item_id::text || '|' || p_reason || '|' || v_delta::text || '|' || v_dmg_delta::text;
        perform pg_advisory_xact_lock(hashtext('stock_idemp:' || site::text || ':' || v_key));

        select * into v_existing
        from public.stock_movements
        where branch_id = site and idempotency_key = v_key;
        if found then
            if v_existing.request_fingerprint is distinct from v_fp
               and (v_existing.item_id <> p_item_id
                    or v_existing.reason <> p_reason
                    or v_existing.delta <> v_delta
                    or v_existing.damaged_delta <> v_dmg_delta) then
                raise exception 'idempotency_key_conflict';
            end if;
            if v_existing.request_fingerprint is not null and v_existing.request_fingerprint <> v_fp then
                raise exception 'idempotency_key_conflict';
            end if;
            return coalesce(
                v_existing.response_payload,
                jsonb_build_object(
                    'quantity_before', v_existing.quantity_before,
                    'quantity_after', v_existing.quantity_after
                )
            ) || jsonb_build_object('ok', true, 'idempotent', true);
        end if;
    end if;

    select * into v_inv
    from public.branch_inventories
    where branch_id = site and item_id = p_item_id
    for update;
    if not found then
        raise exception 'Item not stocked in this branch';
    end if;

    v_new_qty := v_inv.quantity_on_hand + v_delta;
    v_new_dmg := v_inv.damaged_quantity + v_dmg_delta;
    if v_new_qty < 0 or v_new_dmg < 0 then
        raise exception 'insufficient_stock';
    end if;

    update public.branch_inventories
    set quantity_on_hand = v_new_qty,
        damaged_quantity = v_new_dmg,
        updated_at = clock_timestamp()
    where id = v_inv.id;

    v_resp := jsonb_build_object(
        'ok', true,
        'idempotent', false,
        'quantity_before', v_inv.quantity_on_hand,
        'quantity_after', v_new_qty,
        'damaged_quantity', v_new_dmg,
        'is_low', (v_new_qty <= v_inv.minimum_quantity)
    );

    insert into public.stock_movements (
        branch_id, item_id, delta, damaged_delta, reason, quantity_before, quantity_after,
        note, idempotency_key, request_fingerprint, response_payload, recorded_by
    ) values (
        site, p_item_id, v_delta, v_dmg_delta, p_reason,
        v_inv.quantity_on_hand, v_new_qty, v_note, v_key, v_fp, v_resp, auth.uid()
    );

    if p_reason in ('adjustment', 'stocktake') then
        insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
        values (site, auth.uid(), 'branch_inventory', v_inv.id::text, 'stock_' || p_reason,
            jsonb_build_object('before', v_inv.quantity_on_hand, 'after', v_new_qty, 'damaged_delta', v_dmg_delta, 'note', v_note));
    end if;

    return v_resp;
end $$;

-- ============================================================================
-- 3. Load Booth Supplies: Supply Type, Conversion & Idempotency
-- ============================================================================

drop function if exists public.load_booth_supplies(uuid,uuid,uuid,integer,text,integer,text);

create or replace function public.load_booth_supplies(
    site uuid,
    p_booth_id uuid,
    p_item_id uuid,
    p_quantity integer,
    p_target_kind text,
    p_units_added integer,
    p_note text default '',
    p_idempotency_key text default null
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_item public.inventory_items%rowtype;
    v_inv public.branch_inventories%rowtype;
    v_booth public.booths%rowtype;
    v_key text := nullif(trim(coalesce(p_idempotency_key, '')), '');
    v_fp text;
    v_existing public.stock_movements%rowtype;
    v_new_stock integer;
    v_new_paper integer;
    v_new_ink smallint;
    v_now timestamptz := clock_timestamp();
    v_resp jsonb;
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'technician']);

    if p_quantity is null or p_quantity < 1 or p_quantity > 100
       or p_units_added is null or p_units_added <= 0
       or p_target_kind not in ('paper', 'ink') then
        raise exception 'Invalid booth supply transfer payload';
    end if;

    select * into v_item from public.inventory_items where id = p_item_id and is_active;
    if not found then
        raise exception 'Active supply item not found';
    end if;
    if v_item.item_type <> 'consumable' or v_item.supply_kind <> p_target_kind then
        raise exception 'Item supply kind does not match target booth supply';
    end if;

    if v_item.booth_units_per_stock_unit is not null then
        if p_units_added <> p_quantity * v_item.booth_units_per_stock_unit then
            raise exception 'Invalid supply conversion ratio';
        end if;
    elsif p_target_kind = 'paper' then
        if p_units_added < p_quantity or p_units_added > p_quantity * 1000 then
            raise exception 'Invalid paper conversion ratio';
        end if;
    else
        if p_units_added < p_quantity or p_units_added > least(100, p_quantity * 100) then
            raise exception 'Invalid ink conversion ratio';
        end if;
    end if;

    if v_key is not null then
        v_fp := 'load|' || site::text || '|' || p_booth_id::text || '|' || p_item_id::text || '|' || p_quantity::text || '|' || p_target_kind || '|' || p_units_added::text;
        perform pg_advisory_xact_lock(hashtext('stock_idemp:' || site::text || ':' || v_key));

        select * into v_existing
        from public.stock_movements
        where branch_id = site and idempotency_key = v_key;
        if found then
            if v_existing.request_fingerprint is distinct from v_fp then
                raise exception 'idempotency_key_conflict';
            end if;
            return coalesce(v_existing.response_payload, '{}'::jsonb) || jsonb_build_object('ok', true, 'idempotent', true);
        end if;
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

    if p_target_kind = 'paper' and (v_booth.paper_remaining + p_units_added) > 5000 then
        raise exception 'Booth paper capacity limit exceeded';
    end if;
    if p_target_kind = 'ink' and v_booth.ink_remaining_percent >= 100 then
        raise exception 'Booth ink is already at 100 percent';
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

    v_resp := jsonb_build_object(
        'ok', true,
        'idempotent', false,
        'warehouse_quantity_after', v_new_stock,
        'booth_paper_remaining', v_new_paper,
        'booth_ink_remaining_percent', v_new_ink
    );

    insert into public.stock_movements (
        branch_id, item_id, delta, damaged_delta, reason, quantity_before, quantity_after,
        note, booth_id, target_kind, units_added, idempotency_key, request_fingerprint, response_payload, recorded_by
    ) values (
        site, p_item_id, -p_quantity, 0, 'booth_load', v_inv.quantity_on_hand, v_new_stock,
        coalesce(nullif(trim(coalesce(p_note, '')), ''), 'Nạp vật tư vào ' || coalesce(v_booth.display_name, v_booth.code)),
        v_booth.id, p_target_kind, p_units_added, v_key, v_fp, v_resp, auth.uid()
    );

    insert into public.device_maintenance_logs (
        branch_id, booth_id, actor_id, action_type, paper_remaining, ink_remaining_percent, note
    ) values (
        site, v_booth.id, auth.uid(), 'supplies_loaded', v_new_paper, v_new_ink,
        'Nạp ' || p_quantity || ' từ kho -> ' || p_target_kind || ' +' || p_units_added
    );

    return v_resp;
end $$;

-- ============================================================================
-- 4. Print Jobs Tightening: Full / Partial / Failed & Valid Reprint Guard
-- ============================================================================

do $$
declare
    c record;
begin
    for c in
        select conname
        from pg_constraint
        where conrelid = 'public.print_jobs'::regclass
          and contype = 'c'
          and pg_get_constraintdef(oid) like '%queued%'
          and pg_get_constraintdef(oid) like '%printed%'
    loop
        execute format('alter table public.print_jobs drop constraint if exists %I', c.conname);
    end loop;

    if not exists (
        select 1 from pg_constraint
        where conrelid = 'public.print_jobs'::regclass
          and conname = 'print_jobs_status_check'
    ) then
        alter table public.print_jobs
            add constraint print_jobs_status_check
            check (status in ('queued', 'printed', 'partial', 'failed'));
    end if;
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
    v_desc text := trim(coalesce(p_error_description, ''));
    v_now timestamptz := clock_timestamp();
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'staff', 'technician']);

    if p_status not in ('printed', 'partial', 'failed')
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

    if p_status = 'printed' and p_printed_copies <> v_pj.requested_copies then
        raise exception 'Cannot confirm printed when printed copies are less than requested; use partial or failed';
    end if;
    if p_status = 'partial' and (p_printed_copies <= 0 or p_printed_copies >= v_pj.requested_copies or v_desc = '') then
        raise exception 'Partial print confirmation requires 0 < printed < requested and a note/reason';
    end if;
    if p_status = 'failed' and (p_printed_copies <> 0 or v_desc = '') then
        raise exception 'Failed print confirmation requires printed_copies = 0 and error description';
    end if;

    select * into v_booth from public.booths where id = coalesce(v_pj.booth_id, v_ps.booth_id) for update;

    if v_pj.supplies_deducted or v_pj.status <> 'queued' then
        if v_pj.status = p_status
           and v_pj.printed_copies = p_printed_copies
           and v_pj.wasted_copies = p_wasted_copies then
            return jsonb_build_object(
                'ok', true,
                'idempotent', true,
                'print_job_id', v_pj.id,
                'status', v_pj.status,
                'paper_remaining', v_booth.paper_remaining,
                'ink_remaining_percent', v_booth.ink_remaining_percent
            );
        end if;
        raise exception 'print_job_already_confirmed';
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
        error_description = v_desc,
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
    v_order_status text;
    v_col public.photo_collections%rowtype;
    v_id uuid;
    v_now timestamptz := clock_timestamp();
begin
    perform public._require_branch_role(site, array['owner', 'manager', 'staff', 'technician']);

    if p_copies is null or p_copies <= 0 or p_copies > 16 then
        raise exception 'Invalid reprint copy count';
    end if;

    select * into v_ps from public.photo_sessions where id = p_session_id and branch_id = site;
    if not found then
        raise exception 'Session not found in branch';
    end if;
    if v_ps.status = 'cancelled' then
        raise exception 'Cannot reprint cancelled session';
    end if;

    select status into v_order_status from public.service_orders where id = v_ps.order_id;
    if v_order_status <> 'paid' then
        raise exception 'Valid paid order is required for reprint';
    end if;

    select * into v_col from public.photo_collections where session_id = v_ps.id;
    if not found
       or v_col.expired_cleaned_at is not null
       or (v_col.expires_at is not null and v_col.expires_at <= v_now) then
        raise exception 'Valid stored final photo is required for reprint';
    end if;

    if not exists (
        select 1 from public.media_files mf
        where mf.collection_id = v_col.id
          and mf.position = 0
          and mf.slot = 'final'
          and mf.state = 'stored'
    ) then
        raise exception 'Valid stored final photo is required for reprint';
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
-- 5. Unified Branch / Booth / Critical Device / Supply Readiness Helper
-- ============================================================================

create or replace function public._evaluate_booth_readiness(
    p_booth_id uuid,
    p_requested_copies integer default null,
    p_check_booth_status boolean default true,
    p_check_active_session boolean default false,
    p_exclude_order_id uuid default null,
    p_exclude_incident_id uuid default null,
    p_exclude_device_id uuid default null,
    p_override_paper integer default null,
    p_override_ink smallint default null
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_booth public.booths%rowtype;
    v_branch public.branches%rowtype;
    v_paper integer;
    v_ink smallint;
    v_needed_paper integer;
begin
    select * into v_booth from public.booths where id = p_booth_id;
    if not found then
        return jsonb_build_object('ok', false, 'error', 'booth_unavailable', 'detail', 'booth_not_found');
    end if;

    select * into v_branch from public.branches where id = v_booth.branch_id;
    if v_branch.operating_status <> 'active' then
        return jsonb_build_object('ok', false, 'error', 'branch_unavailable', 'operating_status', v_branch.operating_status);
    end if;

    if p_check_booth_status and v_booth.operational_status <> 'ready' then
        return jsonb_build_object('ok', false, 'error', 'booth_unavailable', 'operational_status', v_booth.operational_status);
    end if;

    if p_check_active_session and exists (
        select 1 from public.photo_sessions ps
        where ps.booth_id = v_booth.id
          and ps.status in ('granted', 'capturing', 'syncing')
          and (p_exclude_order_id is null or ps.order_id <> p_exclude_order_id)
    ) then
        return jsonb_build_object('ok', false, 'error', 'booth_busy');
    end if;

    if exists (
        select 1 from public.booth_incidents bi
        where bi.booth_id = v_booth.id
          and (p_exclude_incident_id is null or bi.id <> p_exclude_incident_id)
          and bi.status in ('open', 'in_progress', 'escalated')
          and bi.severity in ('high', 'critical')
    ) then
        return jsonb_build_object('ok', false, 'error', 'booth_has_blocking_incident');
    end if;

    if exists (
        select 1 from public.booth_devices d
        where d.booth_id = v_booth.id
          and (p_exclude_device_id is null or d.id <> p_exclude_device_id)
          and d.device_type in ('camera', 'printer')
          and d.status in ('faulty', 'maintenance')
    ) then
        return jsonb_build_object('ok', false, 'error', 'booth_device_unavailable', 'detail', 'unhealthy_critical_device');
    end if;

    if not exists (
        select 1 from public.booth_devices d
        where d.booth_id = v_booth.id
          and d.device_type = 'camera'
          and (d.status = 'ready' or (p_exclude_device_id is not null and d.id = p_exclude_device_id and d.status <> 'retired'))
    ) or not exists (
        select 1 from public.booth_devices d
        where d.booth_id = v_booth.id
          and d.device_type = 'printer'
          and (d.status = 'ready' or (p_exclude_device_id is not null and d.id = p_exclude_device_id and d.status <> 'retired'))
    ) then
        return jsonb_build_object('ok', false, 'error', 'booth_device_unavailable', 'detail', 'missing_or_retired_critical_device');
    end if;

    v_paper := coalesce(p_override_paper, v_booth.paper_remaining);
    v_ink := coalesce(p_override_ink, v_booth.ink_remaining_percent);
    v_needed_paper := greatest(coalesce(p_requested_copies, 0) * v_booth.paper_per_copy, v_booth.min_paper_required);

    if v_paper < v_needed_paper or v_ink < v_booth.min_ink_required then
        return jsonb_build_object(
            'ok', false,
            'error', 'booth_supplies_low',
            'paper_remaining', v_paper,
            'ink_remaining_percent', v_ink
        );
    end if;

    return jsonb_build_object('ok', true);
end $$;

revoke all on function public._evaluate_booth_readiness(uuid,integer,boolean,boolean,uuid,uuid,uuid,integer,smallint) from public, anon, authenticated;

-- New booths start in 'maintenance' until required camera & printer devices are attached and verified.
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
            'maintenance', p_min_paper, p_min_ink, p_paper_per_copy, p_ink_per_copy, clock_timestamp()
        )
        returning id into v_id;
    end if;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'booth', v_id::text, case when p_booth_id is null then 'created' else 'updated' end,
        jsonb_build_object('code', v_code, 'display_name', v_name, 'concept', p_concept));

    return jsonb_build_object('ok', true, 'booth_id', v_id, 'code', v_code);
end $$;

create or replace function public.set_booth_operational_status(site uuid, target_booth uuid, next_status text)
returns void
language plpgsql security definer set search_path = '' as $$
declare
    v_booth public.booths%rowtype;
    v_ready jsonb;
begin
    perform public._require_branch_role(site, array['owner', 'manager']);
    if next_status not in ('ready', 'maintenance', 'disabled') or next_status is null then
        raise exception 'Invalid booth status';
    end if;

    select * into v_booth from public.booths where id = target_booth and branch_id = site for update;
    if not found then
        raise exception 'Booth not found';
    end if;

    if next_status = 'ready' then
        v_ready := public._evaluate_booth_readiness(v_booth.id, null, false, false);
        if not coalesce((v_ready ->> 'ok')::boolean, false) then
            raise exception 'Booth does not meet ready conditions (%)', coalesce(v_ready ->> 'detail', v_ready ->> 'error');
        end if;
    end if;

    update public.booths
    set operational_status = next_status,
        updated_at = clock_timestamp()
    where id = v_booth.id;

    insert into public.device_maintenance_logs (
        branch_id, booth_id, actor_id, action_type, previous_status, new_status,
        paper_remaining, ink_remaining_percent, note
    ) values (
        site, v_booth.id, auth.uid(), 'status_change', v_booth.operational_status, next_status,
        v_booth.paper_remaining, v_booth.ink_remaining_percent, 'Cập nhật trạng thái máy chụp'
    );

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'booth', v_booth.id::text, 'status_change',
        jsonb_build_object('previous_status', v_booth.operational_status, 'new_status', next_status));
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
    v_ready jsonb;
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
        v_ready := public._evaluate_booth_readiness(v_booth.id, null, false, false, null, null, null, p_paper, p_ink);
        if not coalesce((v_ready ->> 'ok')::boolean, false) then
            raise exception 'Booth does not meet ready conditions (%)', coalesce(v_ready ->> 'detail', v_ready ->> 'error');
        end if;
    end if;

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
    v_dev public.booth_devices%rowtype;
    v_note text := trim(coalesce(p_resolution_note, ''));
    v_now timestamptz := clock_timestamp();
    v_final_paper integer;
    v_final_ink smallint;
    v_booth_status text;
    v_ready jsonb;
    v_usable_inc_device uuid := null;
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

    if v_inc.device_id is not null then
        select * into v_dev from public.booth_devices where id = v_inc.device_id for update;
        if found and v_dev.status <> 'retired' then
            v_usable_inc_device := v_dev.id;
        end if;
    end if;

    if coalesce(p_return_booth_ready, false) then
        v_ready := public._evaluate_booth_readiness(
            v_booth.id,
            null,
            false,
            false,
            null,
            v_inc.id,
            v_usable_inc_device,
            v_final_paper,
            v_final_ink
        );
        if not coalesce((v_ready ->> 'ok')::boolean, false) then
            raise exception 'Booth does not meet ready conditions (%)', coalesce(v_ready ->> 'detail', v_ready ->> 'error');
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

    if v_usable_inc_device is not null and coalesce(p_return_booth_ready, false) then
        update public.booth_devices
        set status = 'ready',
            updated_at = v_now
        where id = v_usable_inc_device and status <> 'retired';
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
    v_ready jsonb;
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

    v_ready := public._evaluate_booth_readiness(v_booth.id, p_print_copies::integer, true, true);
    if not coalesce((v_ready ->> 'ok')::boolean, false) then
        return v_ready;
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
    v_ready jsonb;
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

    -- Always preserve paid customer order & session even if booth state changed after payment.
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

    v_ready := public._evaluate_booth_readiness(v_booth.id, v_order.print_copies::integer, true, true, v_order.id);
    if not coalesce((v_ready ->> 'ok')::boolean, false) then
        return v_ready;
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

        v_session_code := 'SS-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));

        insert into public.photo_sessions (code, order_id, booth_id, branch_id, issued_at, status)
        values (v_session_code, v_order.id, v_order.booth_id, v_order.branch_id, v_now, 'granted');

        -- Always preserve paid customer order/session; flag anomaly if branch/booth/devices/supplies turned non-ready meanwhile.
        v_ready := public._evaluate_booth_readiness(v_order.booth_id, v_order.print_copies::integer, true, false);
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
        end if;

        return jsonb_build_object(
            'rsp_code', '00',
            'message', 'Confirm Success',
            'session_code', v_session_code,
            'booth_ready_on_paid', coalesce((v_ready ->> 'ok')::boolean, true),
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

-- ============================================================================
-- 6. Two-Phase Media Library Upload/Delete Consistency & Cleanup Queue
-- ============================================================================

do $$
declare
    c record;
begin
    for c in
        select conname
        from pg_constraint
        where conrelid = 'public.media_assets'::regclass
          and conname = 'media_assets_phase5_check'
    loop
        execute format('alter table public.media_assets drop constraint if exists %I', c.conname);
    end loop;

    alter table public.media_assets
        add constraint media_assets_phase5_check
        check (byte_size >= 0 and status in ('active', 'archived', 'deleting'));
end $$;

create table if not exists public.storage_cleanup_jobs (
    id uuid primary key default gen_random_uuid(),
    branch_id uuid not null references public.branches,
    asset_id uuid references public.media_assets on delete set null,
    bucket text not null check (bucket = 'media-library'),
    object_path text not null,
    reason text not null check (reason in ('upload_rollback_failed', 'delete_failed')),
    last_error text not null default '',
    status text not null default 'pending' check (status in ('pending', 'resolved')),
    retry_count integer not null default 1 check (retry_count >= 1),
    created_by uuid references auth.users,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    resolved_at timestamptz
);

create unique index if not exists storage_cleanup_jobs_pending_idx
    on public.storage_cleanup_jobs (bucket, object_path)
    where status = 'pending';

alter table public.storage_cleanup_jobs enable row level security;
revoke all on public.storage_cleanup_jobs from public, anon, authenticated;

create or replace function public.prepare_media_asset_upload(
    site uuid,
    p_folder_id uuid,
    p_name text,
    p_asset_kind text,
    p_object_path text
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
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
    if exists (
        select 1 from public.media_assets
        where bucket = 'media-library' and object_path = v_path
    ) then
        raise exception 'Media object path already exists';
    end if;

    return jsonb_build_object('ok', true, 'object_path', v_path);
end $$;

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
    if v_asset.status = 'deleting' then
        raise exception 'Media asset is pending deletion';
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
    v_asset public.media_assets%rowtype;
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

    select * into v_asset
    from public.media_assets
    where id = p_asset_id and branch_id = site and bucket = 'media-library'
    for update;
    if not found then
        raise exception 'Media asset not found';
    end if;
    if v_asset.status = 'deleting' then
        raise exception 'Media asset is pending deletion';
    end if;

    update public.media_assets
    set folder_id = p_folder_id,
        name = trim(p_name),
        asset_kind = p_asset_kind,
        description = trim(coalesce(p_description, '')),
        status = p_status,
        updated_by = auth.uid(),
        updated_at = clock_timestamp()
    where id = v_asset.id;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'media_asset', v_asset.id::text, 'updated',
        jsonb_build_object('status', p_status, 'kind', p_asset_kind));

    return jsonb_build_object('ok', true, 'asset_id', v_asset.id, 'status', p_status);
end $$;

create or replace function public.begin_delete_media_asset(
    site uuid,
    p_asset_id uuid
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_asset public.media_assets%rowtype;
    v_now timestamptz := clock_timestamp();
begin
    perform public._require_branch_role(site, array['owner', 'manager']);

    select * into v_asset
    from public.media_assets
    where id = p_asset_id and branch_id = site and bucket = 'media-library'
    for update;
    if not found then
        raise exception 'Media asset not found';
    end if;

    if v_asset.status <> 'deleting' then
        update public.media_assets
        set status = 'deleting',
            updated_by = auth.uid(),
            updated_at = v_now
        where id = v_asset.id;

        insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
        values (site, auth.uid(), 'media_asset', v_asset.id::text, 'delete_started',
            jsonb_build_object('name', v_asset.name));
    end if;

    return jsonb_build_object(
        'ok', true,
        'asset_id', v_asset.id,
        'bucket', v_asset.bucket,
        'object_path', v_asset.object_path
    );
end $$;

create or replace function public.finalize_delete_media_asset(
    site uuid,
    p_asset_id uuid
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_asset public.media_assets%rowtype;
    v_now timestamptz := clock_timestamp();
begin
    perform public._require_branch_role(site, array['owner', 'manager']);

    select * into v_asset
    from public.media_assets
    where id = p_asset_id and branch_id = site and bucket = 'media-library'
    for update;
    if not found then
        raise exception 'Media asset not found';
    end if;
    if v_asset.status <> 'deleting' then
        raise exception 'Media asset must be marked deleting before finalizing';
    end if;

    delete from public.media_assets where id = v_asset.id;

    update public.storage_cleanup_jobs
    set status = 'resolved',
        resolved_at = v_now,
        updated_at = v_now
    where bucket = 'media-library'
      and object_path = v_asset.object_path
      and status = 'pending';

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'media_asset', v_asset.id::text, 'deleted',
        jsonb_build_object('name', v_asset.name));

    return jsonb_build_object('ok', true, 'asset_id', v_asset.id, 'object_path', v_asset.object_path);
end $$;

create or replace function public.record_media_cleanup_failure(
    site uuid,
    p_asset_id uuid,
    p_object_path text,
    p_reason text,
    p_error text default ''
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_role text;
    v_path text := lower(trim(coalesce(p_object_path, '')));
    v_now timestamptz := clock_timestamp();
    v_job_id uuid;
begin
    v_role := public._require_branch_role(site, array['owner', 'manager', 'media']);
    if p_reason not in ('upload_rollback_failed', 'delete_failed') then
        raise exception 'Invalid cleanup failure reason';
    end if;
    if v_role = 'media' and p_reason <> 'upload_rollback_failed' then
        raise exception 'Access denied' using errcode = '42501';
    end if;
    if v_path !~ ('^' || site::text || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(jpg|jpeg|png|webp|pdf|mp4)$') then
        raise exception 'Invalid media-library object path';
    end if;

    insert into public.storage_cleanup_jobs (
        branch_id, asset_id, bucket, object_path, reason, last_error, status, retry_count, created_by, updated_at
    ) values (
        site, p_asset_id, 'media-library', v_path, p_reason, left(trim(coalesce(p_error, '')), 400), 'pending', 1, auth.uid(), v_now
    )
    on conflict (bucket, object_path) where status = 'pending' do update set
        asset_id = coalesce(excluded.asset_id, public.storage_cleanup_jobs.asset_id),
        reason = excluded.reason,
        last_error = excluded.last_error,
        retry_count = public.storage_cleanup_jobs.retry_count + 1,
        updated_at = v_now
    returning id into v_job_id;

    insert into public.operational_audit_logs (branch_id, actor_id, entity_type, entity_id, action, detail)
    values (site, auth.uid(), 'media_cleanup', v_job_id::text, p_reason,
        jsonb_build_object('object_path', v_path, 'error', left(trim(coalesce(p_error, '')), 200)));

    return jsonb_build_object('ok', true, 'cleanup_job_id', v_job_id, 'status', 'pending');
end $$;

create or replace function public.list_media_cleanup_jobs(site uuid)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
    perform public._require_branch_role(site, array['owner', 'manager']);

    return coalesce((
        select jsonb_agg(
            jsonb_build_object(
                'id', j.id,
                'asset_id', j.asset_id,
                'object_path', j.object_path,
                'reason', j.reason,
                'last_error', j.last_error,
                'retry_count', j.retry_count,
                'updated_at', j.updated_at
            )
            order by j.updated_at desc
        )
        from public.storage_cleanup_jobs j
        where j.branch_id = site and j.status = 'pending'
    ), '[]'::jsonb);
end $$;

-- ============================================================================
-- 7. Permissions lock-down for all new & updated Phase 5 Hardening RPCs
-- ============================================================================

do $$
declare
    sig text;
begin
    foreach sig in array array[
        'public.kiosk_create_order(text,text,text,smallint,text,text,integer)',
        'public.kiosk_retry_payment(text,text,text,integer)',
        'public.process_vnpay_ipn(text,text,integer,text,text,text,text,text)'
    ] loop
        execute format('revoke all on function %s from public, anon, authenticated', sig);
        if exists (select 1 from pg_roles where rolname = 'service_role') then
            execute format('grant execute on function %s to service_role', sig);
        end if;
    end loop;

    foreach sig in array array[
        'public.upsert_inventory_item(uuid,uuid,text,text,text,text,text,text,text,integer,integer,boolean,text,integer)',
        'public.list_global_inventory_catalog(uuid)',
        'public.upsert_branch_inventory_config(uuid,uuid,integer,integer)',
        'public.list_branch_inventory(uuid,text,text,boolean)',
        'public.record_stock_movement(uuid,uuid,text,integer,integer,text,text)',
        'public.load_booth_supplies(uuid,uuid,uuid,integer,text,integer,text,text)',
        'public.confirm_print_job_result(uuid,uuid,text,integer,integer,text)',
        'public.create_reprint_job(uuid,uuid,integer,text)',
        'public.upsert_booth(uuid,uuid,text,text,text,text,integer,smallint,integer,numeric)',
        'public.set_booth_operational_status(uuid,uuid,text)',
        'public.record_booth_inspection(uuid,uuid,text,integer,smallint,text)',
        'public.resolve_booth_incident(uuid,uuid,text,integer,smallint,boolean)',
        'public.prepare_media_asset_upload(uuid,uuid,text,text,text)',
        'public.list_media_library(uuid,uuid,text,text,text)',
        'public.get_media_asset_download(uuid,uuid)',
        'public.update_media_asset(uuid,uuid,uuid,text,text,text,text)',
        'public.begin_delete_media_asset(uuid,uuid)',
        'public.finalize_delete_media_asset(uuid,uuid)',
        'public.record_media_cleanup_failure(uuid,uuid,text,text,text)',
        'public.list_media_cleanup_jobs(uuid)'
    ] loop
        execute format('revoke all on function %s from public, anon, authenticated', sig);
        execute format('grant execute on function %s to authenticated', sig);
    end loop;
end $$;

commit;
