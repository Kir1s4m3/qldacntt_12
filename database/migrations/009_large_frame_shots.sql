-- Keep the existing package code and price. New orders snapshot five captures.
begin;
update public.packages
set capture_count = 5, description = '5 khoảnh khắc · 10 × 15 cm'
where code = 'GRID_4' and capture_count = 4;
commit;
