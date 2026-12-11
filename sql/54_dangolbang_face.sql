-- =====================================================================
-- 🙂 단골방 프로필 사진 (2026-12-11) — 53 다음에 가림 서버(qmwaraittiurkynszjts) SQL Editor 에서 Run.
--   여러 번 실행해도 됩니다. 맨 아래 'dangolbang face ok'
--   · 방에 들어온 사람 누구나 「내 사진」 또는 「그림(이모지)」을 프로필로 (이용권 · 보관 용량과 상관없음)
--   · 사진은 단골방 저장소의 '<방>/face/<내 계정 번호>…' 에만 올릴 수 있고, 다른 곳 주소는 저장되지 않습니다
--   · 그림은 'e:🐶' 처럼 짧은 글자만
-- =====================================================================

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
  elsif parts[2] = 'face' then   -- 54: 내 프로필 사진 — 방에 들어온 사람 누구나 · 이용권과 상관없이 · 사진만 · 파일 이름은 내 계정 번호로 시작
    if parts[3] ~ '\.(mp4|mov|webm)$' or parts[3] not like auth.uid()::text || '%' then return false; end if;
    if not exists (select 1 from dgb_members m where m.room_id = rid and m.user_id = auth.uid() and m.state = 'in') then return false; end if;
    return (select count(*) from storage.objects o where o.bucket_id = 'dangolbang' and o.name like '%/face/' || auth.uid()::text || '%') < 30;
  elsif parts[2] = 'chat' then
    if _dgb_state(r) <> 'live' then return false; end if;
    if not exists (select 1 from dgb_members m where m.room_id = rid and m.user_id = auth.uid() and m.state = 'in') then return false; end if;
    select coalesce(sum((o.metadata->>'size')::bigint), 0) into used from storage.objects o where o.bucket_id = 'dangolbang' and o.name like rid::text || '/chat/%';
    return used < coalesce(r.store_gb, 0)::bigint * 1073741824;
  end if;
  return false;
end $$;

create or replace function public._dgb_pic(p text) returns text language sql immutable as $$
  select case when p ~ '^https://qmwaraittiurkynszjts\.supabase\.co/storage/v1/object/public/dangolbang/[0-9a-f-]{36}/(chat|shop|deal|face)/[A-Za-z0-9_-]{8,80}\.(jpg|jpeg|png|webp)$' then p end $$;

-- 프로필: 단골방 사진 주소 또는 'e:' + 그림 한두 글자
create or replace function public._dgb_face(p text) returns text language sql immutable as $$
  select case when p is null or p = '' then null
              when p ~ '^e:.{1,8}$' and p !~ '[<>"''&]' then p
              when p ~ '/dangolbang/[0-9a-f-]{36}/face/' then _dgb_pic(p) end $$;

create or replace function public._dgb_pic_guard() returns trigger language plpgsql as $$
begin
  if tg_table_name = 'dgb_msgs' then
    new.file_path := _dgb_pic(new.file_path);
    if new.kind = 'photo' and new.file_path is null and new.body is null then raise exception 'empty'; end if;
    if new.kind = 'photo' and new.file_path is null then new.kind := 'text'; end if;
  elsif tg_table_name in ('dgb_deals', 'dgb_shops') then
    new.photos := coalesce(array(select x from unnest(new.photos) x where _dgb_pic(x) is not null), '{}');
  elsif tg_table_name = 'dgb_members' then
    new.photo := _dgb_face(new.photo);
  end if;
  return new;
end $$;
drop trigger if exists dgb_face_guard on public.dgb_members;
create trigger dgb_face_guard before insert or update of photo on public.dgb_members for each row execute function public._dgb_pic_guard();
update public.dgb_members set photo = null where photo is not null and _dgb_face(photo) is null;

-- 내 프로필 바꾸기: 이 방만 또는 내 모든 단골방
create or replace function public.dgb_set_photo(p_room uuid, p_photo text, p_all boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v text := _dgb_face(nullif(btrim(coalesce(p_photo, '')), ''));
begin
  if not exists (select 1 from dgb_members where room_id = p_room and user_id = auth.uid() and state = 'in') then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  if p_photo is not null and p_photo <> '' and v is null then return jsonb_build_object('ok', false, 'error', 'photo_bad'); end if;
  update dgb_members set photo = v where user_id = auth.uid() and state = 'in' and (coalesce(p_all, false) or room_id = p_room);
  return jsonb_build_object('ok', true, 'photo', v);
end $$;

-- 쪽지함 · 구름 쪽지에도 얼굴
create or replace function public.dgb_dm_list()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x->>'last_at' desc), '[]') from (
    select jsonb_build_object('id', th.id, 'room', th.room_id, 'shop', s.name, 'area', s.area, 'state', th.state,
      'starter_me', th.starter = auth.uid(), 'last_at', th.last_at,
      'nick', om.nick, 'photo', om.photo, 'mid', om.mid, 'is_owner', om.user_id = s.owner_id,
      'last', (select case when hidden then '가려진 쪽지' else left(body, 60) end from dgb_dm_msgs where thread_id = th.id order by id desc limit 1),
      'unread', (select count(*) from dgb_dm_msgs d where d.thread_id = th.id and d.user_id <> auth.uid()
                  and d.id > case when th.u1 = auth.uid() then th.u1_read else th.u2_read end)) x
    from dgb_dm_threads th
    join dgb_rooms r on r.id = th.room_id join dgb_shops s on s.id = r.shop_id
    join dgb_members om on om.room_id = th.room_id and om.user_id = case when th.u1 = auth.uid() then th.u2 else th.u1 end
    where auth.uid() in (th.u1, th.u2) and not (th.state = 'declined' and th.starter <> auth.uid())
      and not exists (select 1 from dgb_blocks bl where bl.user_id = auth.uid() and bl.blocked_id = om.user_id)) q $$;

create or replace function public.dgb_dm_msgs(p_thread bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare th dgb_dm_threads; other dgb_members; s dgb_shops; out jsonb; top bigint;
begin
  select * into th from dgb_dm_threads where id = p_thread and auth.uid() in (u1, u2);
  if th.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  select * into other from dgb_members where room_id = th.room_id and user_id = case when th.u1 = auth.uid() then th.u2 else th.u1 end;
  select sh.* into s from dgb_rooms r join dgb_shops sh on sh.id = r.shop_id where r.id = th.room_id;
  select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'mine', d.user_id = auth.uid(), 'body', case when d.hidden then null else d.body end,
           'hidden', d.hidden, 'warn', d.warn, 'at', d.created_at) order by d.id), '[]'), max(d.id)
    into out, top
  from (select * from dgb_dm_msgs where thread_id = th.id order by id desc limit 200) d;
  update dgb_dm_threads set u1_read = case when u1 = auth.uid() then greatest(u1_read, coalesce(top, 0)) else u1_read end,
                            u2_read = case when u2 = auth.uid() then greatest(u2_read, coalesce(top, 0)) else u2_read end where id = th.id;
  return jsonb_build_object('ok', true, 'thread', th.id, 'room', th.room_id, 'shop', s.name, 'area', s.area, 'state', th.state,
    'starter_me', th.starter = auth.uid(), 'nick', other.nick, 'photo', other.photo, 'mid', other.mid, 'is_owner', other.user_id = s.owner_id,
    'blocked', exists (select 1 from dgb_blocks where user_id = auth.uid() and blocked_id = other.user_id), 'msgs', out);
end $$;

do $$ begin
  execute 'revoke all on function public.dgb_set_photo(uuid, text, boolean) from public, anon';
  execute 'grant execute on function public.dgb_set_photo(uuid, text, boolean) to authenticated';
  execute 'revoke all on function public._dgb_can_upload(text) from public, anon';
  execute 'grant execute on function public._dgb_can_upload(text) to authenticated, service_role';
  execute 'grant execute on function public._dgb_pic(text) to authenticated, service_role';
  execute 'grant execute on function public._dgb_face(text) to authenticated, service_role';
  execute 'revoke all on function public.dgb_dm_list() from public, anon';
  execute 'grant execute on function public.dgb_dm_list() to authenticated';
  execute 'revoke all on function public.dgb_dm_msgs(bigint) from public, anon';
  execute 'grant execute on function public.dgb_dm_msgs(bigint) to authenticated';
end $$;

select 'dangolbang face ok' as result, (select count(*) from public.dgb_members where photo is not null) as with_photo;
