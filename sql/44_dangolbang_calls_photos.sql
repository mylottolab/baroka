-- =====================================================================
-- 🏠 단골방: 번호 없는 통화 · 사진 올리기 (2026-12-10) — 43 다음에 가림 서버(qmwaraittiurkynszjts) SQL Editor 에서 Run.
--   여러 번 실행해도 됩니다. 맨 아래 'dangolbang calls photos ok'
--   · 통화: 단골창구(dg_call_*)와 같은 방식. 소리 · 영상은 기기끼리(WebRTC), 신호는 Supabase 방송 채널 'dgbc-<통화 번호>'.
--     걸기 dgb_call_start → 받는 사람 화면이 dgb_call_ring 으로 봄(+ dangolbang-notify 가 휴대폰 알림)
--     → 받기/거절/끊기 dgb_call_set → 끝나면 dgb_call_charge 로 방 한도(분, 올림)에서 깎음.
--     통화 기록은 방 대화에 남기지 않습니다(누가 누구와 통화했는지는 두 사람만 압니다).
--   · 사진: Storage 버킷 'dangolbang'(공개 읽기 · 한 장 5MB · 사진만).
--       <방 번호>/chat/…  실용형 · 프리미엄형 방의 참여자 (방 사진 한도 store_gb 안에서)
--       <방 번호>/shop/… · <방 번호>/deal/…  그 가게 사장님 (어느 상품이든)
--     대화 · 특가 · 가게 사진 주소는 이 버킷 주소만 받습니다(다른 사이트 그림 주소는 지움).
-- =====================================================================

-- ① 통화 ---------------------------------------------------------------
create table if not exists public.dgb_call_sess (
  id          uuid primary key default gen_random_uuid(),
  room_id     uuid not null references public.dgb_rooms(id) on delete cascade,
  caller      uuid not null,
  callee      uuid not null,
  video       boolean not null default false,
  state       text not null default 'ring' check (state in ('ring', 'live', 'done', 'missed', 'declined')),
  created_at  timestamptz not null default now(),
  answered_at timestamptz,
  ended_at    timestamptz,
  secs        int,
  notified    boolean not null default false
);
create index if not exists dgb_call_sess_callee_idx on public.dgb_call_sess (callee, created_at desc);
create index if not exists dgb_call_sess_caller_idx on public.dgb_call_sess (caller, created_at desc);
alter table public.dgb_call_sess enable row level security;
revoke all on public.dgb_call_sess from anon, authenticated;
grant all on public.dgb_call_sess to service_role;

-- 통화 끝: 상태 · 길이 적고, 받은 통화면 방 한도에서 깎음. 한도 10% 남으면 방에 한 줄
create or replace function public._dgb_call_end(p_call uuid, p_state text)
returns void language plpgsql security definer set search_path = public as $$
declare c dgb_call_sess; s int; ch jsonb; left_min int;
begin
  select * into c from dgb_call_sess where id = p_call for update;
  if c.id is null or c.state in ('done', 'missed', 'declined') then return; end if;
  if p_state = 'done' and c.answered_at is null then p_state := 'missed'; end if;
  s := case when c.answered_at is not null then greatest(0, extract(epoch from (now() - c.answered_at))::int) end;
  update dgb_call_sess set state = p_state, ended_at = now(), secs = s where id = p_call;
  if coalesce(s, 0) > 0 then
    ch := dgb_call_charge(c.room_id, c.caller, c.callee, c.video, s);
    if coalesce((ch->>'low')::boolean, false) then
      left_min := case when c.video then (ch->>'video_left')::int else (ch->>'voice_left')::int end;
      insert into dgb_msgs (room_id, kind, body) values (c.room_id, 'system',
        '이 방의 ' || case when c.video then '영상 통화' else '음성 통화' end || ' 한도가 ' || left_min || '분 남았어요. ☰ → 이용권에서 보충할 수 있어요');
    end if;
  end if;
end $$;

-- 걸기: p_mid = 받을 사람(방 안 번호). 사장님께 걸 때는 dgb_owner_mid 로 번호를 얻음
create or replace function public.dgb_call_start(p_room uuid, p_mid bigint, p_video boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare chk jsonb; t dgb_members; c uuid; s dgb_call_sess; mx int;
begin
  chk := dgb_call_check(p_room, p_mid, coalesce(p_video, false));
  if not coalesce((chk->>'ok')::boolean, false) then return chk; end if;
  select * into t from dgb_members where room_id = p_room and mid = p_mid;
  -- 오래 울린 전화 · 끝을 못 남긴 통화 정리
  for s in select * from dgb_call_sess where state = 'ring' and created_at < now() - interval '45 seconds' and (callee = t.user_id or caller = auth.uid()) loop
    perform _dgb_call_end(s.id, 'missed'); end loop;
  update dgb_call_sess set state = 'done', ended_at = coalesce(ended_at, now()) where state = 'live' and answered_at < now() - interval '2 hours';
  if exists (select 1 from dgb_call_sess where (callee = t.user_id or caller = t.user_id) and (state = 'ring' or state = 'live')) then
    return jsonb_build_object('ok', false, 'error', 'line_busy'); end if;
  if (select count(*) from dgb_call_sess where caller = auth.uid() and created_at > now() - interval '1 hour') >= 10 then
    return jsonb_build_object('ok', false, 'error', 'too_many'); end if;
  insert into dgb_call_sess (room_id, caller, callee, video) values (p_room, auth.uid(), t.user_id, coalesce(p_video, false)) returning id into c;
  mx := least(30, greatest(1, coalesce((chk->>'left')::int, 30)));   -- 한 통화 최대 30분(남은 한도가 적으면 그만큼)
  return jsonb_build_object('ok', true, 'call', c, 'who', t.nick, 'max_min', mx);
end $$;

-- 받는 사람 화면이 몇 초마다 봄: 나에게 울리는 전화(45초 지나면 부재중)
create or replace function public.dgb_call_ring()
returns jsonb language plpgsql security definer set search_path = public as $$
declare c dgb_call_sess;
begin
  if auth.uid() is null then return null; end if;
  for c in select * from dgb_call_sess where callee = auth.uid() and state = 'ring' and created_at < now() - interval '45 seconds' loop
    perform _dgb_call_end(c.id, 'missed'); end loop;
  select * into c from dgb_call_sess where callee = auth.uid() and state = 'ring' order by created_at desc limit 1;
  if c.id is null then return null; end if;
  return jsonb_build_object('call', c.id, 'room', c.room_id, 'video', c.video, 'at', c.created_at,
    'who', (select nick from dgb_members where room_id = c.room_id and user_id = c.caller),
    'is_owner', exists (select 1 from dgb_rooms r join dgb_shops sh on sh.id = r.shop_id where r.id = c.room_id and sh.owner_id = c.caller),
    'shop', (select sh.name from dgb_rooms r join dgb_shops sh on sh.id = r.shop_id where r.id = c.room_id),
    'max_min', least(30, greatest(1, (select case when c.video then video_left else voice_left end from dgb_rooms where id = c.room_id))));
end $$;

-- 받기 'live' · 거절 'declined'(받는 사람) · 끊기 'done'(두 사람 다)
create or replace function public.dgb_call_set(p_call uuid, p_state text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c dgb_call_sess;
begin
  select * into c from dgb_call_sess where id = p_call;
  if c.id is null or auth.uid() not in (c.caller, c.callee) then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if p_state = 'live' and auth.uid() = c.callee then
    if c.state <> 'ring' or c.created_at < now() - interval '50 seconds' then return jsonb_build_object('ok', false, 'error', 'gone', 'state', c.state); end if;
    update dgb_call_sess set state = 'live', answered_at = now() where id = p_call;
  elsif p_state = 'declined' and auth.uid() = c.callee then perform _dgb_call_end(p_call, 'declined');
  elsif p_state = 'done' then perform _dgb_call_end(p_call, 'done');
  else return jsonb_build_object('ok', false, 'error', 'bad'); end if;
  return jsonb_build_object('ok', true);
end $$;

-- 거는 사람 화면: 받았나 · 거절했나 · 끝났나
create or replace function public.dgb_call_state(p_call uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('state', c.state, 'video', c.video) from dgb_call_sess c
   where c.id = p_call and auth.uid() in (c.caller, c.callee)
$$;

-- 「사장님께 통화」 단추: 사장님의 방 안 번호
create or replace function public.dgb_owner_mid(p_room uuid)
returns bigint language sql stable security definer set search_path = public as $$
  select m.mid from dgb_rooms r join dgb_shops s on s.id = r.shop_id join dgb_members m on m.room_id = r.id and m.user_id = s.owner_id and m.state = 'in'
   where r.id = p_room and exists (select 1 from dgb_members me where me.room_id = r.id and me.user_id = auth.uid() and me.state = 'in')
$$;

-- dangolbang-notify: 울리는 전화 → 받는 사람 휴대폰 (한 통에 한 번만 · 건 사람만 부를 수 있음)
create or replace function public.dgb_call_notify_targets(p_call uuid, p_caller uuid)
returns table (push_token text, title text, body text, room_id uuid, video boolean) language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare c dgb_call_sess; nk text; sn text;
begin
  select * into c from dgb_call_sess where id = p_call and caller = p_caller and state = 'ring' and not notified and created_at > now() - interval '45 seconds';
  if c.id is null then return; end if;
  update dgb_call_sess set notified = true where id = c.id;
  select nick into nk from dgb_members where room_id = c.room_id and user_id = c.caller;
  select sh.name into sn from dgb_rooms r join dgb_shops sh on sh.id = r.shop_id where r.id = c.room_id;
  return query select p.token, (case when c.video then '🎥 ' else '📞 ' end) || coalesce(sn, '단골방'),
                      coalesce(nk, '단골') || '님이 ' || case when c.video then '영상 통화' else '전화' end || '를 걸었어요 · 눌러서 받기',
                      c.room_id, c.video
                 from dgb_push p where p.user_id = c.callee;
end $$;

-- ② 사진 (Storage) -----------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('dangolbang', 'dangolbang', true, 5242880, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update set public = true, file_size_limit = 5242880, allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp'];

-- 올려도 되나: <방>/<chat|shop|deal>/<파일>
create or replace function public._dgb_can_upload(p_name text)
returns boolean language plpgsql stable security definer set search_path = public, storage as $$
declare parts text[] := string_to_array(coalesce(p_name, ''), '/'); rid uuid; r dgb_rooms; own uuid; used bigint;
begin
  if auth.uid() is null or array_length(parts, 1) <> 3 or parts[3] !~ '^[A-Za-z0-9_-]{8,64}\.(jpg|jpeg|png|webp)$' then return false; end if;
  begin rid := parts[1]::uuid; exception when others then return false; end;
  select * into r from dgb_rooms where id = rid; if r.id is null then return false; end if;
  if exists (select 1 from dgb_users where user_id = auth.uid() and banned_until > now()) or r.blocked then return false; end if;
  select owner_id into own from dgb_shops where id = r.shop_id;
  if parts[2] in ('shop', 'deal') then
    return own = auth.uid() and (select count(*) from storage.objects o where o.bucket_id = 'dangolbang' and o.name like rid::text || '/' || parts[2] || '/%') < 200;
  elsif parts[2] = 'chat' then
    if _dgb_state(r) <> 'live' or r.plan not in ('plus', 'premium') then return false; end if;
    if not exists (select 1 from dgb_members m where m.room_id = rid and m.user_id = auth.uid() and m.state = 'in') then return false; end if;
    select coalesce(sum((o.metadata->>'size')::bigint), 0) into used from storage.objects o where o.bucket_id = 'dangolbang' and o.name like rid::text || '/chat/%';
    return used < coalesce(r.store_gb, 0)::bigint * 1073741824;
  end if;
  return false;
end $$;

-- 올리기 전에 화면이 묻는 곳(이유를 알려 줌)
create or replace function public.dgb_photo_ok(p_room uuid, p_kind text)
returns jsonb language plpgsql stable security definer set search_path = public, storage as $$
declare r dgb_rooms; used bigint;
begin
  select * into r from dgb_rooms where id = p_room; if r.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if p_kind = 'chat' then
    if _dgb_state(r) <> 'live' or r.plan not in ('plus', 'premium') then return jsonb_build_object('ok', false, 'error', 'photo_plan'); end if;
    select coalesce(sum((o.metadata->>'size')::bigint), 0) into used from storage.objects o where o.bucket_id = 'dangolbang' and o.name like p_room::text || '/chat/%';
    if used >= coalesce(r.store_gb, 0)::bigint * 1073741824 then return jsonb_build_object('ok', false, 'error', 'photo_full'); end if;
    return jsonb_build_object('ok', true, 'used_mb', round(used / 1048576.0), 'limit_gb', r.store_gb);
  end if;
  return jsonb_build_object('ok', _dgb_can_upload(p_room::text || '/' || p_kind || '/check0000.jpg'));
end $$;

drop policy if exists "dangolbang upload" on storage.objects;
create policy "dangolbang upload" on storage.objects for insert to authenticated
  with check (bucket_id = 'dangolbang' and public._dgb_can_upload(name));
drop policy if exists "dangolbang read" on storage.objects;
create policy "dangolbang read" on storage.objects for select to anon, authenticated using (bucket_id = 'dangolbang');

-- 사진 주소는 이 버킷 것만(다른 사이트 그림 주소 · 이상한 글자는 지움)
create or replace function public._dgb_pic(p text) returns text language sql immutable as $$
  select case when p ~ '^https://qmwaraittiurkynszjts\.supabase\.co/storage/v1/object/public/dangolbang/[0-9a-f-]{36}/(chat|shop|deal)/[A-Za-z0-9_-]{8,64}\.(jpg|jpeg|png|webp)$' then p end $$;
create or replace function public._dgb_pic_guard() returns trigger language plpgsql as $$
begin
  if tg_table_name = 'dgb_msgs' then
    new.file_path := _dgb_pic(new.file_path);
    if new.kind = 'photo' and new.file_path is null and new.body is null then raise exception 'empty'; end if;
    if new.kind = 'photo' and new.file_path is null then new.kind := 'text'; end if;
  elsif tg_table_name in ('dgb_deals', 'dgb_shops') then
    new.photos := coalesce(array(select x from unnest(new.photos) x where _dgb_pic(x) is not null), '{}');
  end if;
  return new;
end $$;
do $$ declare t text; begin
  foreach t in array array['dgb_msgs', 'dgb_deals', 'dgb_shops'] loop
    execute format('drop trigger if exists dgb_pic_guard on public.%I', t);
    execute format('create trigger dgb_pic_guard before insert or update on public.%I for each row execute function public._dgb_pic_guard()', t);
  end loop;
end $$;

-- ③ 권한 ---------------------------------------------------------------
do $$ declare f text; begin
  foreach f in array array['_dgb_call_end(uuid, text)', 'dgb_call_notify_targets(uuid, uuid)', '_dgb_pic_guard()'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
    execute 'grant execute on function public.' || f || ' to service_role';
  end loop;
  foreach f in array array['dgb_call_start(uuid, bigint, boolean)', 'dgb_call_ring()', 'dgb_call_set(uuid, text)', 'dgb_call_state(uuid)',
                           'dgb_owner_mid(uuid)', 'dgb_photo_ok(uuid, text)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
  -- 저장소 규칙이 부르는 함수(로그인한 사람 권한으로 불림)
  execute 'revoke all on function public._dgb_can_upload(text) from public, anon';
  execute 'grant execute on function public._dgb_can_upload(text) to authenticated, service_role';
  execute 'grant execute on function public._dgb_pic(text) to authenticated, service_role';
end $$;

select 'dangolbang calls photos ok' as result, (select count(*) from storage.buckets where id = 'dangolbang') as bucket;
