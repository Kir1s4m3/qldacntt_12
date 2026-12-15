-- Only needed for databases that previously applied 012_resume_print.sql.
drop function if exists public.resume_print_job(uuid, uuid);
