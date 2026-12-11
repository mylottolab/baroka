-- =====================================================================
-- 알림에서 바로 [답장] · [읽음] 넓히기 (2026-12-12) · 가림 Supabase SQL Editor 에서 Run
--   지금까지: 단톡방 · 야자타임 · BOSS 의 단체방 글만.
--   이번에 더함: ① 단골방 새 글  ② 둘만 쪽지 (단톡방 · 야자타임 · BOSS · 단골방)
--   서버 함수(dantok-quick-reply)만 부를 수 있습니다. 화면 · 손님은 못 부릅니다.
--   방식: 알림에 실린 1회용 열쇠로 「누구인지」를 서버가 확인한 뒤, 그 사람으로서 기존 함수
--         (dgb_send · dt_dm_reply · dgb_dm_reply)를 그대로 부릅니다. 검사(방 사람인지 · 차단 · 방 상태)는 기존과 같습니다.
--   새 표 없음. 다시 돌려도 안전합니다. 맨 아래 'quick reply more ok'
-- =====================================================================

-- 이 거래(한 번의 부름) 동안만 「이 사람」으로 — auth.uid() 가 이 사람을 가리키게
create or replace function public._qr_as(p_user uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform set_config('request.jwt.claim.sub', p_user::text, true);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p_user::text, 'role', 'authenticated')::text, true);
end $$;

-- ① 단골방 새 글: 답장 · 읽음
create or replace function public.dgb_send_as(p_user uuid, p_room uuid, p_body text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if p_user is null or p_room is null then return jsonb_build_object('ok', false, 'error', 'bad'); end if;
  perform _qr_as(p_user);
  return dgb_send(p_room, p_body, null::text, null::bigint);
end $$;

create or replace function public.dgb_read_as(p_user uuid, p_room uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  update dgb_members set last_read = greatest(last_read, coalesce((select max(id) from dgb_msgs where room_id = p_room), 0))
   where room_id = p_room and user_id = p_user and state = 'in';
  return jsonb_build_object('ok', found);
end $$;

-- ② 단톡방 · 야자 · BOSS 쪽지: p_dm = 알림이 온 쪽지 번호. 읽음 · 답장(받은 쪽지에 답하면 수락한 것으로)
create or replace function public.dt_dm_qr_as(p_user uuid, p_dm bigint, p_reply boolean, p_body text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare th dt_dm_threads; top bigint;
begin
  select t.* into th from dt_dm_msgs d join dt_dm_threads t on t.id = d.thread_id where d.id = p_dm and p_user in (t.u1, t.u2);
  if th.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if not p_reply then
    select max(id) into top from dt_dm_msgs where thread_id = th.id;
    update dt_dm_threads set u1_read = case when u1 = p_user then greatest(u1_read, coalesce(top, 0)) else u1_read end,
                             u2_read = case when u2 = p_user then greatest(u2_read, coalesce(top, 0)) else u2_read end where id = th.id;
    return jsonb_build_object('ok', true);
  end if;
  if th.state = 'declined' then return jsonb_build_object('ok', false, 'error', 'dm_declined'); end if;
  if th.state = 'pending' and th.starter <> p_user then update dt_dm_threads set state = 'open' where id = th.id; end if;
  perform _qr_as(p_user);
  return dt_dm_reply(th.id, p_body);
end $$;

-- ③ 단골방 쪽지: 같은 방식
create or replace function public.dgb_dm_qr_as(p_user uuid, p_dm bigint, p_reply boolean, p_body text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare th dgb_dm_threads; top bigint;
begin
  select t.* into th from dgb_dm_msgs d join dgb_dm_threads t on t.id = d.thread_id where d.id = p_dm and p_user in (t.u1, t.u2);
  if th.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if not p_reply then
    select max(id) into top from dgb_dm_msgs where thread_id = th.id;
    update dgb_dm_threads set u1_read = case when u1 = p_user then greatest(u1_read, coalesce(top, 0)) else u1_read end,
                              u2_read = case when u2 = p_user then greatest(u2_read, coalesce(top, 0)) else u2_read end where id = th.id;
    return jsonb_build_object('ok', true);
  end if;
  if th.state = 'declined' then return jsonb_build_object('ok', false, 'error', 'dm_declined'); end if;
  if th.state = 'pending' and th.starter <> p_user then update dgb_dm_threads set state = 'open' where id = th.id; end if;
  perform _qr_as(p_user);
  return dgb_dm_reply(th.id, p_body);
end $$;

revoke all on function public._qr_as(uuid), public.dgb_send_as(uuid, uuid, text), public.dgb_read_as(uuid, uuid),
  public.dt_dm_qr_as(uuid, bigint, boolean, text), public.dgb_dm_qr_as(uuid, bigint, boolean, text) from public, anon, authenticated;
grant execute on function public.dgb_send_as(uuid, uuid, text), public.dgb_read_as(uuid, uuid),
  public.dt_dm_qr_as(uuid, bigint, boolean, text), public.dgb_dm_qr_as(uuid, bigint, boolean, text) to service_role;

-- 알림 보내는 함수가 받는 사람의 휴대폰 종류(qr1 = 알림 답장되는 새 앱)를 알 수 있게
grant select on table public.dgb_push to service_role;
grant select on table public.dt_push to service_role;

select 'quick reply more ok' as result,
  (select count(*) from public.dgb_push where platform like '%qr1%') as dangolbang_qr_phones;
