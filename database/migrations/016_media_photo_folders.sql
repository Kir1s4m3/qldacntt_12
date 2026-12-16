begin;

-- Keep only references. Access to the underlying composite still requires live consent.
create table public.media_photo_folders (
    consent_id uuid not null references public.social_photo_consents on delete cascade,
    folder_id uuid references public.media_folders on delete cascade,
    added_by uuid references auth.users,
    added_at timestamptz not null default now(),
    unique nulls not distinct (consent_id,folder_id)
);
alter table public.media_photo_folders enable row level security;
revoke all on public.media_photo_folders from public,anon,authenticated;

insert into public.media_photo_folders(consent_id,added_by,added_at)
select id,selected_by,selected_at from public.social_photo_consents
where selected_at is not null and withdrawn_at is null;

drop function public.select_social_photo(uuid,uuid,boolean);
drop function public.list_social_photos(uuid,integer,boolean);

create function public.list_media_photos(site uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
    perform public._require_branch_role(site,array['owner','manager','media']);
    return (select coalesce(jsonb_agg(to_jsonb(p) order by p.agreed_at desc,p.id),'[]')
        from (
            select a.id,a.agreed_at,a.expires_at,
                coalesce((select jsonb_agg(jsonb_build_object('folder',coalesce(m.folder_id::text,''),'added_at',m.added_at))
                          from public.media_photo_folders m where m.consent_id=a.id),'[]') as placements
            from public._active_social_photos a where a.branch_id=site
        ) p);
end $$;

create function public.set_media_photos(site uuid,p_folder_id uuid,p_ids uuid[],p_add boolean)
returns void language plpgsql security definer set search_path='' as $$
begin
    perform public._require_branch_role(site,array['owner','manager','media']);
    if p_folder_id is not null and not exists (
        select from public.media_folders where id=p_folder_id and branch_id=site
    ) then raise exception 'Invalid media folder'; end if;

    if coalesce(cardinality(p_ids),0)=0 or p_add is null then
        raise exception 'Social photo unavailable';
    end if;
    perform 1 from public.social_photo_consents c
        join public._active_social_photos a on a.id=c.id
        where c.id=any(p_ids) and c.withdrawn_at is null and a.branch_id=site
        order by c.id for update of c;
    if exists (
        select unnest(p_ids) except select id from public._active_social_photos
        where branch_id=site and id=any(p_ids)
    ) then raise exception 'Social photo unavailable'; end if;

    if p_add then
        insert into public.media_photo_folders(consent_id,folder_id,added_by)
        select unnest(p_ids),p_folder_id,auth.uid() on conflict do nothing;
    else
        delete from public.media_photo_folders where consent_id=any(p_ids)
            and folder_id is not distinct from p_folder_id;
    end if;
end $$;

revoke all on function public.list_media_photos(uuid), public.set_media_photos(uuid,uuid,uuid[],boolean)
    from public,anon,authenticated;
grant execute on function public.list_media_photos(uuid), public.set_media_photos(uuid,uuid,uuid[],boolean)
    to authenticated;
commit;
