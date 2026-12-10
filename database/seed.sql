-- Synthetic development catalogue only. No customer data, accounts, tokens or credentials.
-- Assign the first owner to an actual auth.users id manually (see README).
begin;
insert into public.branches (code, name) values ('DEMO','Cơ sở thử nghiệm') on conflict (code) do nothing;
insert into public.booths (branch_id, code) select id, 'K02' from public.branches where code = 'DEMO'
on conflict (branch_id, code) do nothing;
insert into public.packages (code, name, price_vnd, capture_count, deliver_shots) values
    ('DEMO_STANDARD','Bốn ảnh lẻ và một ảnh ghép', 60000, 4, true),
    ('DEMO_FINAL','Một ảnh ghép', 60000, 4, false)
on conflict (code) do nothing;
commit;
