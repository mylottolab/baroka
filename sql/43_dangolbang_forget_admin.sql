-- =====================================================================
-- 🏠 단골방: 계정 삭제 · 운영팀 신고 처리 (2026-12-10) — 42 다음에 가림 서버(qmwaraittiurkynszjts) SQL Editor 에서 Run.
--   여러 번 실행해도 됩니다. 맨 아래 'dangolbang forget admin ok'
--   · dgb_forget_me()      계정 삭제 화면(dangolbang.kr/delete.html)이 부름. 방에서 모두 나가고 닉네임은 「탈퇴한 단골」로,
--                          프로필 사진 · 알림 번호 · 차단 목록 · 이용자 정보를 지움. 그다음 화면이 self-delete-account 로 로그인 계정을 지움.
--   · 이용 정지: dgb_users.banned_until — 정지된 사람은 글 · 주문 · 쪽지 · 방 들어가기 · 방 만들기가 막힘.
--   · 방 멈춤: dgb_rooms.blocked — 멈춘 방은 상태가 'blocked'(읽기만), 새 글 · 주문 · 쪽지가 막힘.
--   · 관리자(is_global_admin) 함수: admin_dgb_report() · admin_dgb_act() · admin_dgb_room() · admin_dgb_unban()
--     → aliascall.com/aliascall_admin_dangolbang.html (위브앱 통합 관리 → 🛡 신고 · 정지 → 단골방)
--   · 위치정보 이용 · 제공 사실 확인자료(dgb_loc_logs)와 결제 기록(dgb_passes)은 법에 따라 보관하므로 지우지 않습니다.
-- =====================================================================

-- ① 표 ---------------------------------------------------------------
alter table public.dgb_users add column if not exists banned_until timestamptz;    -- 이용 정지 끝
alter table public.dgb_users add column if not exists ban_note text;
alter table public.dgb_rooms add column if not exists blocked boolean not null default false;   -- 운영팀이 멈춘 방
alter table public.dgb_reports add column if not exists action text;                -- 처리: hide · ban · block_room · kick · none
alter table public.dgb_reports add column if not exists handled_by uuid;
create index if not exists dgb_reports_open_idx on public.dgb_reports (created_at desc) where handled_at is null;

-- ② 방 상태: 멈춘 방은 'blocked' ------------------------------------
create or replace function public._dgb_state(r dgb_rooms) returns text language sql stable security definer set search_path = public as $$
  select case when (select status from dgb_shops where id = r.shop_id) = 'closed' then 'closed'
              when r.blocked then 'blocked'
              when r.plan_until > now() then 'live'
              when r.trial_until > now() then 'trial'
              when r.wants_owner and r.plan_until is null then 'wait_pay'
              else 'locked' end $$;

-- ③ 정지된 사람 · 멈춘 방 막기(넣을 때 검사) ---------------------------
create or replace function public._dgb_guard() returns trigger language plpgsql security definer set search_path = public as $$
declare u uuid; rm uuid;
begin
  if tg_table_name = 'dgb_msgs' then u := new.user_id; rm := new.room_id;
  elsif tg_table_name = 'dgb_orders' then u := new.user_id; rm := new.room_id;
  elsif tg_table_name = 'dgb_members' then u := new.user_id; rm := null;
  elsif tg_table_name = 'dgb_dm_msgs' then u := new.user_id; select room_id into rm from dgb_dm_threads where id = new.thread_id;
  elsif tg_table_name = 'dgb_shops' then u := new.created_by; rm := null;
  end if;
  if u is not null and exists (select 1 from dgb_users where user_id = u and banned_until > now()) then raise exception 'banned'; end if;
  if rm is not null and u is not null and exists (select 1 from dgb_rooms where id = rm and blocked) then raise exception 'room_blocked'; end if;
  return new;
end $$;

do $$ declare t text; begin
  foreach t in array array['dgb_msgs', 'dgb_orders', 'dgb_members', 'dgb_dm_msgs', 'dgb_shops'] loop
    execute format('drop trigger if exists dgb_guard on public.%I', t);
    execute format('create trigger dgb_guard before insert on public.%I for each row execute function public._dgb_guard()', t);
  end loop;
end $$;

-- ④ 계정 삭제 ---------------------------------------------------------
create or replace function public.dgb_forget_me()
returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid(); r record; paths jsonb;
begin
  if u is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  -- 사진 파일(화면이 저장소에서 지움): 프로필 사진
  select coalesce(jsonb_agg(photo), '[]'::jsonb) into paths from dgb_members where user_id = u and photo is not null and photo !~ '^https?:';
  -- 방에서 나가기: 들어와 있던 방에는 「나갔어요」 알림
  for r in select m.room_id, m.nick from dgb_members m where m.user_id = u and m.state = 'in' loop
    insert into dgb_msgs (room_id, kind, body) values (r.room_id, 'system', '탈퇴한 단골이 방을 나갔어요');
  end loop;
  update dgb_members set state = case when state = 'kicked' then 'kicked' else 'left' end,
         nick = '탈퇴한 단골', photo = null, dm_ok = false, call_ok = false, notify_all = false, notify_owner = false
   where user_id = u;
  -- 사장님이던 가게: 사장님 자리를 비움(방 · 이용권 기간은 그대로, 단골들이 계속 씀)
  update dgb_shops set owner_id = null, updated_at = now() where owner_id = u;
  -- 쪽지: 아직 수락 안 된 대화는 닫고, 내가 쓴 쪽지는 가림
  update dgb_dm_threads set state = 'declined' where (u1 = u or u2 = u) and state = 'pending';
  update dgb_dm_msgs set hidden = true where user_id = u;
  delete from dgb_push where user_id = u;
  delete from dgb_blocks where user_id = u or blocked_id = u;
  delete from dgb_users where user_id = u;
  return jsonb_build_object('ok', true, 'paths', paths);
end $$;

-- ⑤ 관리자: 신고 목록 · 요약 -------------------------------------------
-- 신고 하나마다 무엇을 신고했는지(글 한 줄 · 닉네임 · 가게 이름)만 보여 줍니다. 방 대화 전체는 보이지 않습니다.
create or replace function public._dgb_report_user(p dgb_reports) returns uuid language plpgsql stable security definer set search_path = public as $$
declare v uuid;
begin
  if p.target = 'msg' then select user_id into v from dgb_msgs where id = nullif(regexp_replace(p.target_id, '\D', '', 'g'), '')::bigint;
  elsif p.target = 'dm' then select user_id into v from dgb_dm_msgs where id = nullif(regexp_replace(p.target_id, '\D', '', 'g'), '')::bigint;
  elsif p.target in ('user', 'nick', 'photo') and p.target_id ~ ':[0-9]+$' then
    select user_id into v from dgb_members where room_id = p.room_id and mid = substring(p.target_id from ':([0-9]+)$')::bigint;
  elsif p.target = 'owner' then select s.owner_id into v from dgb_rooms r join dgb_shops s on s.id = r.shop_id where r.id = p.room_id;
  end if;
  return v;
end $$;

create or replace function public.admin_dgb_report(p_show text default 'open')
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  if not coalesce(public.is_global_admin(), false) then raise exception 'not_admin'; end if;
  select jsonb_build_object(
    'totals', jsonb_build_object(
      'rooms', (select count(*) from dgb_rooms),
      'live', (select count(*) from dgb_rooms r where _dgb_state(r) in ('live', 'trial')),
      'owners', (select count(*) from dgb_shops where owner_id is not null),
      'new7', (select count(*) from dgb_rooms where created_at > now() - interval '7 days'),
      'people', (select count(distinct user_id) from dgb_members where state = 'in'),
      'msgs7', (select count(*) from dgb_msgs where created_at > now() - interval '7 days' and user_id is not null),
      'reports', (select count(*) from dgb_reports where handled_at is null),
      'blocked', (select count(*) from dgb_rooms where blocked),
      'banned', (select count(*) from dgb_users where banned_until > now()),
      'passes', (select count(*) from dgb_passes)),
    'reports', (select coalesce(jsonb_agg(x order by x->>'at' desc), '[]'::jsonb) from (
      select jsonb_build_object('id', p.id, 'room', p.room_id, 'target', p.target, 'reason', p.reason, 'at', p.created_at,
               'handled_at', p.handled_at, 'action', p.action,
               'shop', s.name, 'area', s.area, 'room_state', case when r.id is null then null else _dgb_state(r) end, 'room_blocked', r.blocked,
               'reporter', (select nick from dgb_members m where m.room_id = p.room_id and m.user_id = p.reporter),
               'body', case p.target
                         when 'msg' then (select left(coalesce(m.body, m.kind), 160) from dgb_msgs m where m.id = nullif(regexp_replace(p.target_id, '\D', '', 'g'), '')::bigint)
                         when 'dm'  then (select left(m.body, 160) from dgb_dm_msgs m where m.id = nullif(regexp_replace(p.target_id, '\D', '', 'g'), '')::bigint) end,
               'hidden', case p.target
                         when 'msg' then (select m.hidden from dgb_msgs m where m.id = nullif(regexp_replace(p.target_id, '\D', '', 'g'), '')::bigint)
                         when 'dm'  then (select m.hidden from dgb_dm_msgs m where m.id = nullif(regexp_replace(p.target_id, '\D', '', 'g'), '')::bigint) end,
               'who', (select nick from dgb_members m where m.room_id = p.room_id and m.user_id = _dgb_report_user(p)),
               'who_banned', (select banned_until from dgb_users w where w.user_id = _dgb_report_user(p) and banned_until > now()),
               'who_reports', (select count(*) from dgb_reports q where q.room_id is not null and _dgb_report_user(q) = _dgb_report_user(p))) x
        from dgb_reports p left join dgb_rooms r on r.id = p.room_id left join dgb_shops s on s.id = r.shop_id
       where case when p_show = 'open' then p.handled_at is null
                  when p_show = 'done' then p.handled_at > now() - interval '90 days'
                  else p.created_at > now() - interval '90 days' end
       order by p.created_at desc limit 500) q(x)),
    'banned', (select coalesce(jsonb_agg(jsonb_build_object('user', u.user_id, 'until', u.banned_until, 'note', u.ban_note,
                 'nicks', (select string_agg(distinct m.nick, ', ') from dgb_members m where m.user_id = u.user_id)) order by u.banned_until desc), '[]'::jsonb)
                 from dgb_users u where u.banned_until > now()),
    'rooms', (select coalesce(jsonb_agg(z order by (z->>'reports')::int desc, z->>'last' desc nulls last), '[]'::jsonb) from (
      select jsonb_build_object('id', r.id, 'shop', s.name, 'area', s.area, 'category', s.category, 'state', _dgb_state(r), 'blocked', r.blocked,
               'plan', r.plan, 'plan_until', r.plan_until, 'trial_until', r.trial_until, 'has_owner', s.owner_id is not null, 'mode', r.mode,
               'people', (select count(*) from dgb_members m where m.room_id = r.id and m.state = 'in'),
               'msgs', (select count(*) from dgb_msgs m where m.room_id = r.id and m.user_id is not null),
               'reports', (select count(*) from dgb_reports p where p.room_id = r.id and p.handled_at is null),
               'last', r.last_msg_at, 'created', r.created_at) z
        from dgb_rooms r join dgb_shops s on s.id = r.shop_id order by r.created_at desc limit 1000) q2(z))
  ) into v;
  return v;
end $$;

-- ⑥ 관리자: 신고 처리 ---------------------------------------------------
--   p_action: hide(그 글 가리기) · unhide · ban(그 사람 p_days 일 이용 정지, 0이면 영구) · kick(그 방에서 내보내기)
--             block_room(방 멈춤) · none(문제없음, 처리만)
--   처리하면 같은 대상의 열린 신고도 함께 「처리함」이 됩니다.
create or replace function public.admin_dgb_act(p_report bigint, p_action text, p_days int default 7, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p dgb_reports; u uuid; mid bigint;
begin
  if not coalesce(public.is_global_admin(), false) then raise exception 'not_admin'; end if;
  select * into p from dgb_reports where id = p_report;
  if p.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if p_action not in ('hide', 'unhide', 'ban', 'kick', 'block_room', 'none') then return jsonb_build_object('ok', false, 'error', 'action'); end if;
  mid := nullif(regexp_replace(p.target_id, '\D', '', 'g'), '')::bigint;
  u := _dgb_report_user(p);
  if p_action in ('hide', 'unhide') then
    if p.target = 'msg' then update dgb_msgs set hidden = (p_action = 'hide') where id = mid;
    elsif p.target = 'dm' then update dgb_dm_msgs set hidden = (p_action = 'hide') where id = mid;
    else return jsonb_build_object('ok', false, 'error', 'not_msg'); end if;
  elsif p_action = 'ban' then
    if u is null then return jsonb_build_object('ok', false, 'error', 'no_user'); end if;
    insert into dgb_users (user_id) values (u) on conflict do nothing;
    update dgb_users set banned_until = case when coalesce(p_days, 0) <= 0 then 'infinity'::timestamptz else greatest(coalesce(banned_until, now()), now()) + make_interval(days => p_days) end,
           ban_note = left(coalesce(p_note, p.reason, p.target), 200) where user_id = u;
    if p.target in ('msg', 'dm') then
      update dgb_msgs set hidden = true where p.target = 'msg' and id = mid;
      update dgb_dm_msgs set hidden = true where p.target = 'dm' and id = mid;
    end if;
  elsif p_action = 'kick' then
    if u is null or p.room_id is null then return jsonb_build_object('ok', false, 'error', 'no_user'); end if;
    if exists (select 1 from dgb_rooms r join dgb_shops s on s.id = r.shop_id where r.id = p.room_id and s.owner_id = u) then
      return jsonb_build_object('ok', false, 'error', 'is_owner'); end if;
    update dgb_members set state = 'kicked' where room_id = p.room_id and user_id = u and state in ('in', 'pending');
  elsif p_action = 'block_room' then
    if p.room_id is null then return jsonb_build_object('ok', false, 'error', 'no_room'); end if;
    update dgb_rooms set blocked = true where id = p.room_id;
  end if;
  update dgb_reports set handled_at = now(), action = p_action, handled_by = auth.uid()
   where id = p.id or (handled_at is null and room_id is not distinct from p.room_id and target = p.target and target_id = p.target_id);
  return jsonb_build_object('ok', true);
end $$;

-- 방 멈춤 / 다시 열기 (방 목록에서)
create or replace function public.admin_dgb_room(p_room uuid, p_blocked boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not coalesce(public.is_global_admin(), false) then raise exception 'not_admin'; end if;
  update dgb_rooms set blocked = coalesce(p_blocked, false) where id = p_room;
  if found then
    insert into dgb_msgs (room_id, kind, body) values (p_room, 'system',
      case when p_blocked then '운영 규칙 때문에 운영팀이 이 방을 잠시 멈췄어요' else '운영팀이 이 방을 다시 열었어요' end);
  end if;
  return jsonb_build_object('ok', found);
end $$;

-- 이용 정지 풀기
create or replace function public.admin_dgb_unban(p_user uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not coalesce(public.is_global_admin(), false) then raise exception 'not_admin'; end if;
  update dgb_users set banned_until = null, ban_note = null where user_id = p_user;
  return jsonb_build_object('ok', found);
end $$;

-- ⑦ 권한 ---------------------------------------------------------------
do $$ declare f text; begin
  foreach f in array array['_dgb_state(dgb_rooms)', '_dgb_guard()', '_dgb_report_user(dgb_reports)'] loop
    execute 'revoke all on function public.' || f || ' from public';
    execute 'grant execute on function public.' || f || ' to service_role';
  end loop;
  foreach f in array array['dgb_forget_me()', 'admin_dgb_report(text)', 'admin_dgb_act(bigint, text, int, text)', 'admin_dgb_room(uuid, boolean)', 'admin_dgb_unban(uuid)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
end $$;

select 'dangolbang forget admin ok' as result, (select count(*) from public.dgb_reports where handled_at is null) as open_reports;
