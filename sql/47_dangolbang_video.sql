-- =====================================================================
-- 🏠 단골방: 짧은 동영상(30초) 보내기 (2026-12-11) — 45 다음에 가림 서버(qmwaraittiurkynszjts) SQL Editor 에서 Run.
--   여러 번 실행해도 됩니다. 맨 아래 'dangolbang video ok'
--   · 대화에서 사진과 함께 30초까지의 동영상(mp4 · mov · webm, 한 개 30MB까지)을 보낼 수 있습니다. 단골창구와 같은 크기.
--   · 사진 · 동영상 모두 방 「보관」 한도(이용권 1GB · 3GB · 6GB + 보충) 안에서만 올라갑니다.
--   · 가게 사진 · 특가 사진은 지금처럼 사진만.
-- =====================================================================

update storage.buckets set file_size_limit = 31457280,
       allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/quicktime', 'video/webm']
 where id = 'dangolbang';

create or replace function public._dgb_can_upload(p_name text)
returns boolean language plpgsql stable security definer set search_path = public, storage as $$
declare parts text[] := string_to_array(coalesce(p_name, ''), '/'); rid uuid; r dgb_rooms; own uuid; used bigint;
begin
  if auth.uid() is null or array_length(parts, 1) <> 3 or parts[3] !~ '^[A-Za-z0-9_-]{8,64}\.(jpg|jpeg|png|webp|mp4|mov|webm)$' then return false; end if;
  begin rid := parts[1]::uuid; exception when others then return false; end;
  select * into r from dgb_rooms where id = rid; if r.id is null then return false; end if;
  if exists (select 1 from dgb_users where user_id = auth.uid() and banned_until > now()) or r.blocked then return false; end if;
  select owner_id into own from dgb_shops where id = r.shop_id;
  if parts[2] in ('shop', 'deal') then
    if parts[3] ~ '\.(mp4|mov|webm)$' then return false; end if;
    return own = auth.uid() and (select count(*) from storage.objects o where o.bucket_id = 'dangolbang' and o.name like rid::text || '/' || parts[2] || '/%') < 200;
  elsif parts[2] = 'chat' then
    if _dgb_state(r) <> 'live' then return false; end if;
    if not exists (select 1 from dgb_members m where m.room_id = rid and m.user_id = auth.uid() and m.state = 'in') then return false; end if;
    select coalesce(sum((o.metadata->>'size')::bigint), 0) into used from storage.objects o where o.bucket_id = 'dangolbang' and o.name like rid::text || '/chat/%';
    return used < coalesce(r.store_gb, 0)::bigint * 1073741824;
  end if;
  return false;
end $$;

create or replace function public._dgb_pic(p text) returns text language sql immutable as $$
  select case when p ~ '^https://qmwaraittiurkynszjts\.supabase\.co/storage/v1/object/public/dangolbang/[0-9a-f-]{36}/(chat|shop|deal)/[A-Za-z0-9_-]{8,64}\.(jpg|jpeg|png|webp|mp4|mov|webm)$' then p end $$;

select 'dangolbang video ok' as result, (select file_size_limit from storage.buckets where id = 'dangolbang') as max_bytes;
