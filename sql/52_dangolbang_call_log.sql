-- =====================================================================
-- ☎ 단골방 통화: 받는 화면에 구내번호 · 최근 통화 · 부재중 (2026-12-11) — 51 다음에 가림 서버(qmwaraittiurkynszjts) SQL Editor 에서 Run.
--   여러 번 실행해도 됩니다. 맨 아래 'dangolbang call log ok'
--   · dgb_call_ring  : 받는 분께 건 분의 구내번호(ext)도 함께
--   · dgb_call_log   : 이 방에서 내가 건 · 받은 · 못 받은 전화 최근 50통 + 아직 안 본 부재중 수
--   · dgb_call_log_seen : 최근 통화를 열어 보면 부재중 표시를 지움
-- =====================================================================

alter table public.dgb_members add column if not exists calls_seen_at timestamptz not null default now();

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
    'max_min', least(30, greatest(1, (select case when c.video then video_left else voice_left end from dgb_rooms where id = c.room_id))));
end $$;

-- 최근 통화: dir = out(내가 건) · in(내가 받은); state = done · missed · declined · live · ring
create or replace function public.dgb_call_log(p_room uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me dgb_members := _dgb_member(p_room);
begin
  if me.room_id is null or me.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  -- 오래 울리고 끝나지 않은 전화는 부재중으로 정리
  perform _dgb_call_end(c.id, 'missed') from dgb_call_sess c
   where c.room_id = p_room and c.state = 'ring' and c.created_at < now() - interval '45 seconds' and auth.uid() in (c.caller, c.callee);
  return jsonb_build_object('ok', true,
    'missed', (select count(*) from dgb_call_sess c where c.room_id = p_room and c.callee = auth.uid() and c.state = 'missed' and c.created_at > me.calls_seen_at),
    'list', coalesce((select jsonb_agg(x order by x->>'at' desc) from (
      select jsonb_build_object(
        'id', c.id, 'dir', case when c.caller = auth.uid() then 'out' else 'in' end,
        'state', c.state, 'video', c.video, 'at', c.created_at, 'secs', coalesce(c.secs, 0),
        'mid', m.mid, 'ext', m.ext, 'nick', coalesce(m.nick, '나간 단골'), 'gone', coalesce(m.state, 'left') <> 'in',
        'is_owner', coalesce(m.role = 'owner', false),
        'new', c.callee = auth.uid() and c.state = 'missed' and c.created_at > me.calls_seen_at) as x
      from dgb_call_sess c
      left join dgb_members m on m.room_id = c.room_id and m.user_id = case when c.caller = auth.uid() then c.callee else c.caller end
      where c.room_id = p_room and auth.uid() in (c.caller, c.callee)
      order by c.created_at desc limit 50) t), '[]'::jsonb));
end $$;

create or replace function public.dgb_call_log_seen(p_room uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  update dgb_members set calls_seen_at = now() where room_id = p_room and user_id = auth.uid();
  return jsonb_build_object('ok', true);
end $$;

do $$ declare f text; begin
  foreach f in array array['dgb_call_ring()', 'dgb_call_log(uuid)', 'dgb_call_log_seen(uuid)', 'dgb_phonebook(uuid)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
end $$;

select 'dangolbang call log ok' as result,
  (select count(*) from public.dgb_call_sess) as calls_so_far;
