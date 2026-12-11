-- =====================================================================
-- 🎥 영상 통화는 한 번에 최대 5분 (2026-12-12) — 54 다음에 가림 서버(qmwaraittiurkynszjts) SQL Editor 에서 Run.
--   단골방 · 단톡방 · 야자 · BOSS 모두. 음성은 지금처럼 한 번에 최대 30분. 여러 번 실행해도 됩니다. 맨 아래 'video 5min ok'
--   (걸 때마다 「영상 통화 주의」 창은 화면 쪽에서 띄웁니다)
-- =====================================================================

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
  mx := least(case when coalesce(p_video, false) then 5 else 30 end, greatest(1, coalesce((chk->>'left')::int, 30)));   -- 55: 영상은 한 번에 최대 5분   -- 한 통화 최대 30분(남은 한도가 적으면 그만큼)
  return jsonb_build_object('ok', true, 'call', c, 'who', t.nick, 'max_min', mx);
end $$;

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
    'ext', (select ext from dgb_members where room_id = c.room_id and user_id = c.caller),
    'is_owner', exists (select 1 from dgb_rooms r join dgb_shops sh on sh.id = r.shop_id where r.id = c.room_id and sh.owner_id = c.caller),
    'shop', (select sh.name from dgb_rooms r join dgb_shops sh on sh.id = r.shop_id where r.id = c.room_id),
    'max_min', least(case when c.video then 5 else 30 end, greatest(1, (select case when c.video then video_left else voice_left end from dgb_rooms where id = c.room_id))));
end $$;

create or replace function public.dt_call_start(p_room uuid, p_to uuid, p_video boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare chk jsonb; t dt_members; c uuid; s dt_call_sess; mx int;
begin
  chk := dt_call_check(p_room, p_to, coalesce(p_video, false));
  if not coalesce((chk->>'ok')::boolean, false) then return chk; end if;
  select * into t from dt_members where room_id = p_room and user_id = p_to;
  for s in select * from dt_call_sess where state = 'ring' and created_at < now() - interval '45 seconds' and (callee = t.user_id or caller = auth.uid()) loop
    perform _dt_call_end(s.id, 'missed'); end loop;
  update dt_call_sess set state = 'done', ended_at = coalesce(ended_at, now()) where state = 'live' and answered_at < now() - interval '2 hours';
  if exists (select 1 from dt_call_sess where (callee = t.user_id or caller = t.user_id) and state in ('ring', 'live')) then
    return jsonb_build_object('ok', false, 'error', 'line_busy'); end if;
  if (select count(*) from dt_call_sess where caller = auth.uid() and created_at > now() - interval '1 hour') >= 15 then
    return jsonb_build_object('ok', false, 'error', 'too_many'); end if;
  insert into dt_call_sess (room_id, caller, callee, video) values (p_room, auth.uid(), t.user_id, coalesce(p_video, false)) returning id into c;
  mx := least(case when coalesce(p_video, false) then 5 else 30 end, greatest(1, coalesce((chk->>'left')::int, 30)));
  return jsonb_build_object('ok', true, 'call', c, 'who', t.nick, 'ext', t.ext, 'max_min', mx);
end $$;

create or replace function public.dt_call_ring()
returns jsonb language plpgsql security definer set search_path = public as $$
declare c dt_call_sess;
begin
  if auth.uid() is null then return null; end if;
  for c in select * from dt_call_sess where callee = auth.uid() and state = 'ring' and created_at < now() - interval '45 seconds' loop
    perform _dt_call_end(c.id, 'missed'); end loop;
  select * into c from dt_call_sess where callee = auth.uid() and state = 'ring' order by created_at desc limit 1;
  if c.id is null then return null; end if;
  return jsonb_build_object('call', c.id, 'room', c.room_id, 'video', c.video, 'at', c.created_at,
    'who', (select nick from dt_members where room_id = c.room_id and user_id = c.caller),
    'ext', (select ext from dt_members where room_id = c.room_id and user_id = c.caller),
    'is_owner', exists (select 1 from dt_rooms r where r.id = c.room_id and r.owner_id = c.caller),
    'shop', (select name from dt_rooms where id = c.room_id),
    'max_min', least(case when c.video then 5 else 30 end, greatest(1, (select case when c.video then video_left else voice_left end from dt_rooms where id = c.room_id))));
end $$;

select 'video 5min ok' as result;
