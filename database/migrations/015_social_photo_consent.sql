begin;

-- Existing collections cannot be opted in by replaying a finalize request.
alter table public.photo_collections add column social_decision_pending boolean not null default false;
alter table public.photo_collections alter column social_decision_pending set default true;
create table public.social_photo_consents (
    id uuid primary key default gen_random_uuid(),
    collection_id uuid not null unique references public.photo_collections(id) on delete cascade,
    purpose text not null default 'photorain_social_final_v1' check (purpose='photorain_social_final_v1'),
    agreed_at timestamptz not null default clock_timestamp(),
    withdrawn_at timestamptz,
    selected_by uuid references auth.users,
    selected_at timestamptz
);
alter table public.social_photo_consents enable row level security;
revoke all on public.social_photo_consents from public,anon,authenticated;
create index social_photo_recent on public.social_photo_consents(agreed_at desc) where withdrawn_at is null;

alter function public.kiosk_finalize_session(text,text,text,text,text,boolean,boolean) rename to _deliver_and_print;
revoke all on function public._deliver_and_print(text,text,text,text,text,boolean,boolean)
    from public,anon,authenticated,service_role;
create function public.kiosk_finalize_session(
    p_token_hash text, p_session_code text, p_frame_color text, p_caption text,
    p_download_token_hash text, p_queue_print boolean default true, p_recover_lost_qr boolean default false,
    p_social_consent boolean default false
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
    result jsonb;
    eligible uuid;
begin
    result := public._deliver_and_print(p_token_hash,p_session_code,p_frame_color,p_caption,
        p_download_token_hash,p_queue_print,p_recover_lost_qr);
    -- A handoff may already have closed the session before uploads finish.
    if result->>'ok'='true' and result->>'complete'='true' then
        update public.photo_collections set social_decision_pending=false
        where id=(result->>'collection_id')::uuid and social_decision_pending
        returning id into eligible;
        if eligible is not null and p_social_consent is true then
            insert into public.social_photo_consents(collection_id) values(eligible);
        end if;
    end if;
    return result;
end $$;
revoke all on function public.kiosk_finalize_session(text,text,text,text,text,boolean,boolean,boolean) from public,anon,authenticated;
grant execute on function public.kiosk_finalize_session(text,text,text,text,text,boolean,boolean,boolean) to service_role;

-- Only a current customer gallery link can withdraw permission. Never grant it here.
create function public.gallery_social_consent(p_token_hash text,p_withdraw boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare cid uuid;
begin
    select c.id into cid from public.download_links l join public.photo_collections c on c.id=l.collection_id
    where l.token_hash=p_token_hash and l.revoked_at is null and l.expires_at>now()
        and c.expires_at>now() and c.expired_cleaned_at is null;
    if cid is null then return jsonb_build_object('ok',false); end if;
    if p_withdraw then
        update public.social_photo_consents set withdrawn_at=clock_timestamp(),selected_at=null,selected_by=null
        where collection_id=cid and withdrawn_at is null;
    end if;
    return jsonb_build_object('ok',true,'active',exists(
        select from public.social_photo_consents where collection_id=cid and withdrawn_at is null));
end $$;
revoke all on function public.gallery_social_consent(text,boolean) from public,anon,authenticated;
grant execute on function public.gallery_social_consent(text,boolean) to service_role;

-- Every preview, download and selection must still qualify at request time.
create view public._active_social_photos as
select a.id,a.agreed_at,a.selected_at,c.branch_id,c.expires_at,f.object_path,f.mime_type,f.sha256
from public.social_photo_consents a join public.photo_collections c on c.id=a.collection_id
join public.media_files f on f.collection_id=c.id and f.position=0 and f.state='stored'
where a.withdrawn_at is null and c.expires_at>now() and c.expired_cleaned_at is null;
revoke all on public._active_social_photos from public,anon,authenticated;

create function public.list_social_photos(site uuid,p_offset integer,p_selected boolean)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
    perform public._require_branch_role(site,array['owner','manager','media']);
    return coalesce((select jsonb_agg(to_jsonb(x) order by x.agreed_at desc,x.id) from (
        select id,agreed_at,expires_at,selected_at from public._active_social_photos
        where branch_id=site and (not p_selected or selected_at is not null)
        order by agreed_at desc,id limit 13 offset greatest(0,p_offset)
    ) x),'[]'::jsonb);
end $$;

create function public.select_social_photo(site uuid,p_id uuid,p_selected boolean)
returns void language plpgsql security definer set search_path='' as $$
begin
    perform public._require_branch_role(site,array['owner','manager','media']);
    update public.social_photo_consents set
        selected_at=case when p_selected then clock_timestamp() end,
        selected_by=case when p_selected then auth.uid() end
    where id=p_id and withdrawn_at is null and exists(
        select from public._active_social_photos where id=p_id and branch_id=site);
    if not found then raise exception 'Social photo unavailable'; end if;
end $$;

create function public.get_social_photo(site uuid,p_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
    perform public._require_branch_role(site,array['owner','manager','media']);
    return coalesce((select jsonb_build_object('object_path',object_path,'mime_type',mime_type,'sha256',sha256)
        from public._active_social_photos where branch_id=site and id=p_id),'{}'::jsonb);
end $$;
revoke all on function public.list_social_photos(uuid,integer,boolean),public.select_social_photo(uuid,uuid,boolean),
    public.get_social_photo(uuid,uuid) from public,anon,authenticated;
grant execute on function public.list_social_photos(uuid,integer,boolean),public.select_social_photo(uuid,uuid,boolean),
    public.get_social_photo(uuid,uuid) to authenticated;
commit;
