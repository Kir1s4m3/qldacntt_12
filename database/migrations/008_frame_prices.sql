-- Preserve previous rates and the price snapshots on existing orders.
begin;

update public.packages
set name = case code when 'STRIP_4' then 'Khung nhỏ' else 'Khung lớn' end,
    price_vnd = case code when 'STRIP_4' then 80000 else 100000 end
where code in ('STRIP_4', 'GRID_4');

with previous as (
    update public.package_prices pp
    set is_active = false,
        effective_to = greatest(clock_timestamp(), pp.effective_from + interval '1 microsecond')
    from public.packages p
    where pp.package_id = p.id and p.code in ('STRIP_4', 'GRID_4')
      and pp.is_active and pp.effective_to is null
      and pp.base_price_vnd <> p.price_vnd
    returning pp.package_id, p.price_vnd, pp.extra_copy_price_vnd, pp.effective_to
)
insert into public.package_prices (package_id, base_price_vnd, extra_copy_price_vnd, effective_from)
select package_id, price_vnd, extra_copy_price_vnd, effective_to from previous;

commit;
