-- 단톡방 확장 (2026-12-04) — 공감 · 투표 · @멘션 · 글 고정 · 부방장 · 모아보기 · 일정 · 회비 장부 · 출석 · 제비뽑기
--                            · 들어오기 질문/승인 · 예약 메시지 · 번역/링크 저장칸
--   ⚠ 가림 서버(qmwaraittiurkynszjts) SQL Editor 에서 Run. 다시 돌려도 안전합니다.
--   맨 아래 'dantok plus ok' 가 나오면 끝.

-- 0) 칸 더하기 --------------------------------------------------------------
alter table public.dt_msgs    add column if not exists meta jsonb;                         -- 투표 · 일정 · 장부 · 제비뽑기 내용
alter table public.dt_rooms   add column if not exists join_q text;                        -- 들어오기 질문
alter table public.dt_rooms   add column if not exists join_approval boolean not null default false;  -- 방장 승인 뒤 입장

-- 방장 또는 부방장
create or replace function public._dt_staff(p_room uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from dt_members where room_id = p_room and user_id = auth.uid() and state = 'in' and role in ('owner', 'admin'))
$$;
create or replace function public._dt_my_nick(p_room uuid) returns text language sql stable security definer set search_path = public as $$
  select nick from dt_members where room_id = p_room and user_id = auth.uid()
$$;
-- 특별한 글(투표 · 일정 · …) 넣기 공통
create or replace function public._dt_post(p_room uuid, p_kind text, p_body text, p_meta jsonb, p_user uuid default null) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint; v_u uuid := coalesce(p_user, auth.uid());
begin
  insert into dt_msgs (room_id, user_id, kind, body, meta) values (p_room, v_u, p_kind, left(p_body, 2000), p_meta) returning id into v_id;
  update dt_rooms set last_msg_at = now() where id = p_room;
  if v_u is not null then update dt_members set last_read = greatest(last_read, v_id) where room_id = p_room and user_id = v_u; end if;
  return v_id;
end $$;
create or replace function public._dt_can_post(p_room uuid) returns text language plpgsql stable security definer set search_path = public as $$
declare r dt_rooms;
begin
  if not dt_is_member(p_room) then return 'not_member'; end if;
  select * into r from dt_rooms where id = p_room;
  if not _dt_live(r) then return case when r.until <= now() then 'expired' else 'closed' end; end if;
  return null;
end $$;

-- 1) 공감(반응) -------------------------------------------------------------
create table if not exists public.dt_reacts (
  msg_id   bigint not null references public.dt_msgs(id) on delete cascade,
  user_id  uuid not null,
  emoji    text not null,
  at       timestamptz not null default now(),
  primary key (msg_id, user_id)
);
create or replace function public.dt_react(p_room uuid, p_msg bigint, p_emoji text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not dt_is_member(p_room) or not exists (select 1 from dt_msgs where id = p_msg and room_id = p_room and not deleted) then
    return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  if p_emoji is null or p_emoji = '' then delete from dt_reacts where msg_id = p_msg and user_id = auth.uid();
  elsif p_emoji not in ('👍', '❤️', '😂', '😮', '😢', '🙏') then return jsonb_build_object('ok', false, 'error', 'emoji');
  else insert into dt_reacts (msg_id, user_id, emoji) values (p_msg, auth.uid(), p_emoji)
       on conflict (msg_id, user_id) do update set emoji = excluded.emoji, at = now(); end if;
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.dt_react_who(p_room uuid, p_msg bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not dt_is_member(p_room) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  return jsonb_build_object('ok', true, 'list', (select coalesce(jsonb_agg(jsonb_build_object('emoji', x.emoji, 'nick', m.nick) order by x.at), '[]'::jsonb)
    from dt_reacts x join dt_msgs g on g.id = x.msg_id and g.room_id = p_room left join dt_members m on m.room_id = p_room and m.user_id = x.user_id where x.msg_id = p_msg));
end $$;

-- 2) 투표 ---------------------------------------------------------------------
create table if not exists public.dt_poll_votes (
  msg_id   bigint not null references public.dt_msgs(id) on delete cascade,
  user_id  uuid not null,
  opt      int not null,
  at       timestamptz not null default now(),
  primary key (msg_id, user_id, opt)
);
-- p_opts: ["토요일","일요일",…] 2~10개 · p_multi 여러 개 고르기 · p_anon 누가 골랐는지 숨김 · p_hours 마감(없으면 null)
create or replace function public.dt_poll_new(p_room uuid, p_q text, p_opts jsonb, p_multi boolean default false, p_anon boolean default false, p_hours int default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e text := _dt_can_post(p_room); v_opts jsonb; v_id bigint;
begin
  if e is not null then return jsonb_build_object('ok', false, 'error', e); end if;
  if char_length(btrim(coalesce(p_q, ''))) < 1 then return jsonb_build_object('ok', false, 'error', 'empty'); end if;
  select coalesce(jsonb_agg(left(btrim(x), 60)), '[]'::jsonb) into v_opts from jsonb_array_elements_text(coalesce(p_opts, '[]'::jsonb)) x where btrim(x) <> '';
  if jsonb_array_length(v_opts) < 2 or jsonb_array_length(v_opts) > 10 then return jsonb_build_object('ok', false, 'error', 'opts'); end if;
  if p_hours is not null and p_hours not between 1 and 720 then return jsonb_build_object('ok', false, 'error', 'hours'); end if;
  v_id := _dt_post(p_room, 'poll', btrim(p_q), jsonb_build_object('opts', v_opts, 'multi', coalesce(p_multi, false), 'anon', coalesce(p_anon, false),
                    'closes', case when p_hours is null then null else now() + make_interval(hours => p_hours) end, 'closed', false));
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;
create or replace function public.dt_poll_vote(p_room uuid, p_msg bigint, p_opts int[])
returns jsonb language plpgsql security definer set search_path = public as $$
declare g dt_msgs; n int;
begin
  select * into g from dt_msgs where id = p_msg and room_id = p_room and kind = 'poll' and not deleted;
  if g.id is null or not dt_is_member(p_room) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  if coalesce((g.meta->>'closed')::boolean, false) or (g.meta->>'closes' is not null and (g.meta->>'closes')::timestamptz < now()) then
    return jsonb_build_object('ok', false, 'error', 'closed'); end if;
  n := jsonb_array_length(g.meta->'opts');
  if exists (select 1 from unnest(coalesce(p_opts, '{}')) o where o < 0 or o >= n) then return jsonb_build_object('ok', false, 'error', 'opts'); end if;
  if not coalesce((g.meta->>'multi')::boolean, false) and coalesce(array_length(p_opts, 1), 0) > 1 then return jsonb_build_object('ok', false, 'error', 'one'); end if;
  delete from dt_poll_votes where msg_id = p_msg and user_id = auth.uid();
  insert into dt_poll_votes (msg_id, user_id, opt) select p_msg, auth.uid(), o from (select distinct unnest(coalesce(p_opts, '{}')) o) x;
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.dt_poll_close(p_room uuid, p_msg bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  update dt_msgs set meta = meta || '{"closed": true}' where id = p_msg and room_id = p_room and kind = 'poll'
     and (user_id = auth.uid() or _dt_staff(p_room));
  if not found then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.dt_poll_who(p_room uuid, p_msg bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare g dt_msgs;
begin
  select * into g from dt_msgs where id = p_msg and room_id = p_room and kind = 'poll';
  if g.id is null or not dt_is_member(p_room) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  if coalesce((g.meta->>'anon')::boolean, false) then return jsonb_build_object('ok', false, 'error', 'anon'); end if;
  return jsonb_build_object('ok', true, 'list', (select coalesce(jsonb_agg(jsonb_build_object('opt', v.opt, 'nick', m.nick) order by v.opt, v.at), '[]'::jsonb)
    from dt_poll_votes v left join dt_members m on m.room_id = p_room and m.user_id = v.user_id where v.msg_id = p_msg));
end $$;

-- 3) 일정(약속) — 참석 · 불참 · 미정, 미리 알림은 예약 메시지(12)로 ---------------
create table if not exists public.dt_rsvp (
  msg_id   bigint not null references public.dt_msgs(id) on delete cascade,
  user_id  uuid not null,
  ans      text not null check (ans in ('yes', 'no', 'maybe')),
  at       timestamptz not null default now(),
  primary key (msg_id, user_id)
);
create table if not exists public.dt_sched (
  id        bigserial primary key,
  room_id   uuid not null references public.dt_rooms(id) on delete cascade,
  user_id   uuid not null,
  kind      text not null default 'text' check (kind in ('text', 'remind')),
  body      text not null,
  ref_msg   bigint,                                -- 일정 알림이면 그 일정 글
  at        timestamptz not null,
  sent_msg  bigint,
  created_at timestamptz not null default now()
);
create index if not exists dt_sched_due on public.dt_sched (at) where sent_msg is null;
create or replace function public.dt_event_new(p_room uuid, p_title text, p_at timestamptz, p_place text default null, p_remind_min int default 60)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e text := _dt_can_post(p_room); v_id bigint; v_t text := left(btrim(coalesce(p_title, '')), 60);
begin
  if e is not null then return jsonb_build_object('ok', false, 'error', e); end if;
  if char_length(v_t) < 1 then return jsonb_build_object('ok', false, 'error', 'empty'); end if;
  if p_at is null or p_at < now() or p_at > now() + interval '400 days' then return jsonb_build_object('ok', false, 'error', 'bad_date'); end if;
  v_id := _dt_post(p_room, 'event', v_t, jsonb_build_object('at', p_at, 'place', left(nullif(btrim(coalesce(p_place, '')), ''), 80), 'remind', p_remind_min));
  insert into dt_rsvp (msg_id, user_id, ans) values (v_id, auth.uid(), 'yes');
  if p_remind_min is not null and p_remind_min > 0 and p_at - make_interval(mins => p_remind_min) > now() then
    insert into dt_sched (room_id, user_id, kind, body, ref_msg, at)
    values (p_room, auth.uid(), 'remind', '⏰ 일정 알림 — ' || v_t || case when p_remind_min >= 1440 then ' (' || (p_remind_min / 1440) || '일 전)'
            when p_remind_min >= 60 then ' (' || (p_remind_min / 60) || '시간 전)' else ' (' || p_remind_min || '분 전)' end, v_id, p_at - make_interval(mins => p_remind_min));
  end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;
create or replace function public.dt_rsvp_set(p_room uuid, p_msg bigint, p_ans text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not dt_is_member(p_room) or not exists (select 1 from dt_msgs where id = p_msg and room_id = p_room and kind = 'event' and not deleted) then
    return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  if p_ans is null then delete from dt_rsvp where msg_id = p_msg and user_id = auth.uid();
  else insert into dt_rsvp (msg_id, user_id, ans) values (p_msg, auth.uid(), p_ans) on conflict (msg_id, user_id) do update set ans = excluded.ans, at = now(); end if;
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.dt_rsvp_who(p_room uuid, p_msg bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not dt_is_member(p_room) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  return jsonb_build_object('ok', true, 'list', (select coalesce(jsonb_agg(jsonb_build_object('ans', v.ans, 'nick', m.nick) order by v.ans, v.at), '[]'::jsonb)
    from dt_rsvp v join dt_msgs g on g.id = v.msg_id and g.room_id = p_room left join dt_members m on m.room_id = p_room and m.user_id = v.user_id where v.msg_id = p_msg));
end $$;

-- 4) 회비 · 정산 장부 (돈은 옮기지 않고 「냈어요」만 기록) -------------------------
create table if not exists public.dt_ledger_marks (
  msg_id   bigint not null references public.dt_msgs(id) on delete cascade,
  user_id  uuid not null,
  state    text not null check (state in ('paid', 'ok')),   -- paid = 본인이 냈다고 표시 · ok = 방장/부방장 확인
  at       timestamptz not null default now(),
  primary key (msg_id, user_id)
);
create or replace function public.dt_ledger_new(p_room uuid, p_title text, p_amount int, p_due date default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e text := _dt_can_post(p_room); v_id bigint;
begin
  if e is not null then return jsonb_build_object('ok', false, 'error', e); end if;
  if char_length(btrim(coalesce(p_title, ''))) < 1 then return jsonb_build_object('ok', false, 'error', 'empty'); end if;
  if p_amount is null or p_amount < 0 or p_amount > 100000000 then return jsonb_build_object('ok', false, 'error', 'amount'); end if;
  v_id := _dt_post(p_room, 'ledger', left(btrim(p_title), 60), jsonb_build_object('amount', p_amount, 'due', p_due));
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;
-- 본인: 냈어요/취소 · 방장 · 부방장 · 글쓴이: 아무나 확인/취소
create or replace function public.dt_ledger_mark(p_room uuid, p_msg bigint, p_user uuid, p_state text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare g dt_msgs; v_boss boolean;
begin
  select * into g from dt_msgs where id = p_msg and room_id = p_room and kind = 'ledger' and not deleted;
  if g.id is null or not dt_is_member(p_room) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  v_boss := _dt_staff(p_room) or g.user_id = auth.uid();
  if p_user <> auth.uid() and not v_boss then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if p_state = 'ok' and not v_boss then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if p_state is null then delete from dt_ledger_marks where msg_id = p_msg and user_id = p_user;
  elsif p_state in ('paid', 'ok') then
    insert into dt_ledger_marks (msg_id, user_id, state) values (p_msg, p_user, p_state)
    on conflict (msg_id, user_id) do update set state = case when dt_ledger_marks.state = 'ok' and excluded.state = 'paid' then 'ok' else excluded.state end, at = now();
  else return jsonb_build_object('ok', false, 'error', 'state'); end if;
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.dt_ledger_list(p_room uuid, p_msg bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not dt_is_member(p_room) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  return jsonb_build_object('ok', true, 'list', (select coalesce(jsonb_agg(jsonb_build_object('uid', m.user_id, 'nick', m.nick, 'state', k.state) order by k.state nulls last, m.joined_at), '[]'::jsonb)
    from dt_members m left join dt_ledger_marks k on k.msg_id = p_msg and k.user_id = m.user_id
    where m.room_id = p_room and m.state = 'in' and exists (select 1 from dt_msgs where id = p_msg and room_id = p_room)));
end $$;

-- 5) 출석 체크 · 오늘의 한마디 --------------------------------------------------
create table if not exists public.dt_checkins (
  room_id  uuid not null references public.dt_rooms(id) on delete cascade,
  user_id  uuid not null,
  day      date not null,
  word     text,
  at       timestamptz not null default now(),
  primary key (room_id, user_id, day)
);
create or replace function public._dt_streak(p_room uuid, p_user uuid) returns int language sql stable security definer set search_path = public as $$
  with d as (select day, day - (row_number() over (order by day))::int as grp from dt_checkins where room_id = p_room and user_id = p_user)
  select coalesce((select count(*)::int from d where grp = (select grp from d order by day desc limit 1)), 0)
$$;
create or replace function public.dt_checkin(p_room uuid, p_word text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e text := _dt_can_post(p_room); v_day date := (now() at time zone 'Asia/Seoul')::date; v_s int; v_w text := left(nullif(btrim(coalesce(p_word, '')), ''), 60);
begin
  if e is not null then return jsonb_build_object('ok', false, 'error', e); end if;
  insert into dt_checkins (room_id, user_id, day, word) values (p_room, auth.uid(), v_day, v_w) on conflict do nothing;
  if not found then return jsonb_build_object('ok', false, 'error', 'already'); end if;
  v_s := _dt_streak(p_room, auth.uid());
  perform _dt_sys(p_room, '✅ ' || coalesce(_dt_my_nick(p_room), '') || '님 출석' || case when v_s > 1 then ' (' || v_s || '일 연속)' else '' end
                          || coalesce(' — ' || v_w, ''));
  return jsonb_build_object('ok', true, 'streak', v_s);
end $$;
create or replace function public.dt_checkin_board(p_room uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_day date := (now() at time zone 'Asia/Seoul')::date;
begin
  if not dt_is_member(p_room) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  return jsonb_build_object('ok', true, 'day', v_day,
    'mine', exists (select 1 from dt_checkins where room_id = p_room and user_id = auth.uid() and day = v_day),
    'today', (select coalesce(jsonb_agg(jsonb_build_object('nick', m.nick, 'word', c.word, 'streak', _dt_streak(p_room, c.user_id)) order by c.at), '[]'::jsonb)
                from dt_checkins c join dt_members m on m.room_id = c.room_id and m.user_id = c.user_id and m.state = 'in' where c.room_id = p_room and c.day = v_day),
    'members', (select count(*) from dt_members where room_id = p_room and state = 'in'));
end $$;

-- 6) 제비뽑기 · 사다리 · 룰렛 (결과는 서버가 정해서 누구도 조작 못 함) --------------
--   p_type: pick(사람/항목 중 n명 뽑기) · ladder(사람 ↔ 결과 짝짓기) · roulette(항목 하나)
create or replace function public.dt_lottery(p_room uuid, p_type text, p_items jsonb, p_results jsonb default null, p_n int default 1)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e text := _dt_can_post(p_room); v_items jsonb; v_res jsonb; v_out jsonb; v_id bigint; v_k int;
begin
  if e is not null then return jsonb_build_object('ok', false, 'error', e); end if;
  select coalesce(jsonb_agg(left(btrim(x), 30)), '[]'::jsonb) into v_items from jsonb_array_elements_text(coalesce(p_items, '[]'::jsonb)) x where btrim(x) <> '';
  v_k := jsonb_array_length(v_items);
  if v_k < 2 or v_k > 30 then return jsonb_build_object('ok', false, 'error', 'opts'); end if;
  if p_type = 'pick' then
    if coalesce(p_n, 1) < 1 or p_n >= v_k then return jsonb_build_object('ok', false, 'error', 'n'); end if;
    select jsonb_agg(x) into v_out from (select x from jsonb_array_elements_text(v_items) x order by random() limit p_n) t;
  elsif p_type = 'roulette' then
    select to_jsonb(x) into v_out from jsonb_array_elements_text(v_items) x order by random() limit 1;
  elsif p_type = 'ladder' then
    select coalesce(jsonb_agg(left(btrim(x), 30)), '[]'::jsonb) into v_res from jsonb_array_elements_text(coalesce(p_results, '[]'::jsonb)) x;
    if jsonb_array_length(v_res) <> v_k then return jsonb_build_object('ok', false, 'error', 'results'); end if;
    select jsonb_agg(jsonb_build_array(a.x, b.x) order by a.i) into v_out
      from (select x, row_number() over () i from jsonb_array_elements_text(v_items) x) a
      join (select x, row_number() over (order by random()) i from jsonb_array_elements_text(v_res) x) b on a.i = b.i;
  else return jsonb_build_object('ok', false, 'error', 'type'); end if;
  v_id := _dt_post(p_room, 'lottery', case p_type when 'pick' then '🎲 제비뽑기' when 'ladder' then '🪜 사다리' else '🎡 룰렛' end,
                   jsonb_build_object('type', p_type, 'items', v_items, 'results', v_res, 'out', v_out));
  return jsonb_build_object('ok', true, 'id', v_id, 'out', v_out);
end $$;

-- 7) 글 고정 (방마다 5개까지 · 방장 · 부방장) ----------------------------------
create table if not exists public.dt_pins (
  room_id  uuid not null references public.dt_rooms(id) on delete cascade,
  msg_id   bigint not null references public.dt_msgs(id) on delete cascade,
  by_user  uuid not null,
  at       timestamptz not null default now(),
  primary key (room_id, msg_id)
);
create or replace function public.dt_pin(p_room uuid, p_msg bigint, p_on boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not _dt_staff(p_room) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if coalesce(p_on, true) then
    if not exists (select 1 from dt_msgs where id = p_msg and room_id = p_room and not deleted and expires_at is null) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
    if (select count(*) from dt_pins where room_id = p_room) >= 5 then return jsonb_build_object('ok', false, 'error', 'pin_full'); end if;
    insert into dt_pins (room_id, msg_id, by_user) values (p_room, p_msg, auth.uid()) on conflict do nothing;
    if found then perform _dt_sys(p_room, '📌 ' || coalesce(_dt_my_nick(p_room), '') || '님이 글을 고정했어요.'); end if;
  else delete from dt_pins where room_id = p_room and msg_id = p_msg; end if;
  return jsonb_build_object('ok', true);
end $$;

-- 8) 부방장 (방장이 3명까지) · 내보내기 · 공지는 부방장도 ----------------------------
create or replace function public.dt_set_admin(p_room uuid, p_user uuid, p_on boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nick text;
begin
  if not _dt_owner(p_room) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if coalesce(p_on, true) and (select count(*) from dt_members where room_id = p_room and role = 'admin' and state = 'in') >= 3 then
    return jsonb_build_object('ok', false, 'error', 'admin_full'); end if;
  update dt_members set role = case when coalesce(p_on, true) then 'admin' else 'member' end
   where room_id = p_room and user_id = p_user and state = 'in' and role <> 'owner' returning nick into v_nick;
  if v_nick is null then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  perform _dt_sys(p_room, case when coalesce(p_on, true) then '🛡 ' || v_nick || '님이 부방장이 되었어요.' else v_nick || '님이 부방장에서 물러났어요.' end);
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.dt_kick(p_room uuid, p_user uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_nick text; v_role text;
begin
  if not _dt_staff(p_room) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if p_user = auth.uid() then return jsonb_build_object('ok', false, 'error', 'self'); end if;
  select role into v_role from dt_members where room_id = p_room and user_id = p_user;
  if v_role in ('owner', 'admin') and not _dt_owner(p_room) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  update dt_members set state = 'kicked', role = 'member' where room_id = p_room and user_id = p_user and state = 'in' returning nick into v_nick;
  if v_nick is null then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  perform _dt_sys(p_room, v_nick || '님을 ' || case when _dt_owner(p_room) then '방장' else '부방장' end || '이 내보냈어요.');
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.dt_set_notice(p_room uuid, p_notice text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_n text := left(nullif(btrim(coalesce(p_notice, '')), ''), 200);
begin
  if not _dt_staff(p_room) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  update dt_rooms set notice = v_n, updated_at = now() where id = p_room;
  if v_n is not null then perform _dt_sys(p_room, '📢 공지가 바뀌었어요.'); end if;
  return jsonb_build_object('ok', true);
end $$;

-- 9) 모아보기 (사진 · 동영상 / 파일 / 링크) ------------------------------------
create or replace function public.dt_drawer(p_room uuid, p_type text, p_before bigint default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not dt_is_member(p_room) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  return jsonb_build_object('ok', true, 'msgs', (select coalesce(jsonb_agg(_dt_msg_json(g, auth.uid()) order by g.id desc), '[]'::jsonb) from (
    select * from dt_msgs g0 where g0.room_id = p_room and not g0.deleted and (g0.expires_at is null or g0.expires_at > now())
       and (p_before is null or g0.id < p_before)
       and case p_type when 'media' then g0.kind in ('photo', 'video')
                       when 'file' then g0.kind in ('file', 'audio', 'voice')
                       when 'link' then g0.kind = 'text' and g0.body ~* 'https?://'
                       else false end
     order by g0.id desc limit 60) g));
end $$;

-- 10) 들어오기 질문 · 방장 승인 -------------------------------------------------
create table if not exists public.dt_join_reqs (
  room_id  uuid not null references public.dt_rooms(id) on delete cascade,
  user_id  uuid not null,
  nick     text not null,
  answer   text,
  status   text not null default 'wait' check (status in ('wait', 'no')),
  at       timestamptz not null default now(),
  primary key (room_id, user_id)
);
create or replace function public.dt_set_join(p_room uuid, p_q text, p_approval boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not _dt_staff(p_room) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  update dt_rooms set join_q = left(nullif(btrim(coalesce(p_q, '')), ''), 100), join_approval = coalesce(p_approval, false), updated_at = now() where id = p_room;
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.dt_peek(p_code text)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce((select jsonb_build_object('ok', true, 'name', r.name, 'count', (select count(*) from dt_members m where m.room_id = r.id and m.state = 'in'),
                     'live', _dt_live(r), 'full', (select count(*) from dt_members m where m.room_id = r.id and m.state = 'in') >= r.max_members,
                     'joined', exists (select 1 from dt_members m where m.room_id = r.id and m.user_id = auth.uid() and m.state = 'in'), 'id', r.id,
                     'join_q', r.join_q, 'approval', r.join_approval,
                     'waiting', exists (select 1 from dt_join_reqs q where q.room_id = r.id and q.user_id = auth.uid() and q.status = 'wait'))
                     from dt_rooms r where r.code = upper(btrim(p_code)) and r.status <> 'closed'),
                  jsonb_build_object('ok', false, 'error', 'no_room'))
$$;
-- 실제로 방에 넣기(승인 뒤에도 씀)
create or replace function public._dt_admit(p_room uuid, p_user uuid, p_nick text) returns void language plpgsql security definer set search_path = public as $$
begin
  insert into dt_members (room_id, user_id, nick, color, last_read) values (p_room, p_user, p_nick, floor(random() * 8)::int,
         coalesce((select max(id) from dt_msgs where room_id = p_room), 0))
  on conflict (room_id, user_id) do update set state = 'in', role = 'member', nick = excluded.nick, joined_at = now(), last_read = excluded.last_read;
  delete from dt_join_reqs where room_id = p_room and user_id = p_user;
  perform _dt_sys(p_room, p_nick || '님이 들어왔어요.');
end $$;
create or replace function public.dt_join2(p_code text, p_nick text, p_answer text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); r dt_rooms; m dt_members; v_nick text := _dt_nick(p_nick); v_a text := left(nullif(btrim(coalesce(p_answer, '')), ''), 200);
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  select * into r from dt_rooms where code = upper(btrim(p_code)) and status <> 'closed';
  if r.id is null then return jsonb_build_object('ok', false, 'error', 'no_room'); end if;
  select * into m from dt_members where room_id = r.id and user_id = v_uid;
  if m.state = 'in' then return jsonb_build_object('ok', true, 'id', r.id, 'again', true); end if;
  if m.state = 'kicked' then return jsonb_build_object('ok', false, 'error', 'kicked'); end if;
  if r.status <> 'active' then return jsonb_build_object('ok', false, 'error', 'blocked'); end if;
  if v_nick is null then return jsonb_build_object('ok', false, 'error', 'no_nick'); end if;
  if r.join_q is not null and v_a is null then return jsonb_build_object('ok', false, 'error', 'need_answer', 'join_q', r.join_q); end if;
  if (select count(*) from dt_members where room_id = r.id and state = 'in') >= r.max_members then return jsonb_build_object('ok', false, 'error', 'full'); end if;
  if r.join_approval then
    insert into dt_join_reqs (room_id, user_id, nick, answer) values (r.id, v_uid, v_nick, v_a)
    on conflict (room_id, user_id) do update set nick = excluded.nick, answer = excluded.answer, status = 'wait', at = now();
    perform _dt_sys(r.id, '🚪 ' || v_nick || '님이 들어오기를 신청했어요. (방장 · 부방장 메뉴 ☰ → 들어오기 신청)');
    return jsonb_build_object('ok', false, 'error', 'pending', 'id', r.id);
  end if;
  perform _dt_admit(r.id, v_uid, v_nick);
  if v_a is not null then perform _dt_sys(r.id, '💬 ' || v_nick || '님의 답: ' || v_a); end if;
  return jsonb_build_object('ok', true, 'id', r.id);
end $$;
create or replace function public.dt_join(p_code text, p_nick text)
returns jsonb language sql security definer set search_path = public as $$ select dt_join2(p_code, p_nick, null) $$;
create or replace function public.dt_join_reqs_list(p_room uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not _dt_staff(p_room) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  return jsonb_build_object('ok', true, 'list', (select coalesce(jsonb_agg(jsonb_build_object('uid', user_id, 'nick', nick, 'answer', answer, 'at', at) order by at), '[]'::jsonb)
    from dt_join_reqs where room_id = p_room and status = 'wait'));
end $$;
create or replace function public.dt_join_decide(p_room uuid, p_user uuid, p_ok boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare q dt_join_reqs;
begin
  if not _dt_staff(p_room) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  select * into q from dt_join_reqs where room_id = p_room and user_id = p_user and status = 'wait';
  if q.user_id is null then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  if coalesce(p_ok, false) then
    if (select count(*) from dt_members where room_id = p_room and state = 'in') >= (select max_members from dt_rooms where id = p_room) then return jsonb_build_object('ok', false, 'error', 'full'); end if;
    perform _dt_admit(p_room, p_user, q.nick);
    if q.answer is not null then perform _dt_sys(p_room, '💬 ' || q.nick || '님의 답: ' || q.answer); end if;
  else update dt_join_reqs set status = 'no' where room_id = p_room and user_id = p_user; end if;
  return jsonb_build_object('ok', true);
end $$;

-- 11) 예약 메시지 ------------------------------------------------------------------
create or replace function public.dt_sched_add(p_room uuid, p_body text, p_at timestamptz)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e text := _dt_can_post(p_room); v_id bigint;
begin
  if e is not null then return jsonb_build_object('ok', false, 'error', e); end if;
  if char_length(btrim(coalesce(p_body, ''))) < 1 then return jsonb_build_object('ok', false, 'error', 'empty'); end if;
  if p_at is null or p_at < now() + interval '1 minute' or p_at > now() + interval '60 days' then return jsonb_build_object('ok', false, 'error', 'bad_date'); end if;
  if (select count(*) from dt_sched where room_id = p_room and user_id = auth.uid() and sent_msg is null and kind = 'text') >= 10 then
    return jsonb_build_object('ok', false, 'error', 'sched_full'); end if;
  insert into dt_sched (room_id, user_id, body, at) values (p_room, auth.uid(), left(btrim(p_body), 2000), p_at) returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;
create or replace function public.dt_sched_list(p_room uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not dt_is_member(p_room) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  return jsonb_build_object('ok', true, 'list', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'body', body, 'at', at) order by at), '[]'::jsonb)
    from dt_sched where room_id = p_room and user_id = auth.uid() and sent_msg is null and kind = 'text'));
end $$;
create or replace function public.dt_sched_del(p_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  delete from dt_sched where id = p_id and user_id = auth.uid() and sent_msg is null and kind = 'text';
  return jsonb_build_object('ok', found);
end $$;
-- 때가 된 예약을 글로 올림 → [{msg, user}] (dantok-notify 가 1분마다 불러 알림까지 보냄 · service_role 만)
create or replace function public.dt_sched_run()
returns jsonb language plpgsql security definer set search_path = public as $$
declare s dt_sched; v_id bigint; v_out jsonb := '[]'::jsonb; r dt_rooms;
begin
  for s in select * from dt_sched where sent_msg is null and at <= now() order by at limit 200 for update skip locked loop
    select * into r from dt_rooms where id = s.room_id;
    if r.id is null or not _dt_live(r) or not exists (select 1 from dt_members where room_id = s.room_id and user_id = s.user_id and state = 'in')
       or (s.kind = 'remind' and not exists (select 1 from dt_msgs where id = s.ref_msg and not deleted)) then
      update dt_sched set sent_msg = 0 where id = s.id; continue;
    end if;
    insert into dt_msgs (room_id, user_id, kind, body, reply_to) values (s.room_id, s.user_id, 'text', s.body, s.ref_msg) returning id into v_id;
    update dt_rooms set last_msg_at = now() where id = s.room_id;
    update dt_sched set sent_msg = v_id where id = s.id;
    v_out := v_out || jsonb_build_array(jsonb_build_object('msg', v_id, 'user', s.user_id));
  end loop;
  return v_out;
end $$;
revoke all on function public.dt_sched_run() from public, anon, authenticated;
grant execute on function public.dt_sched_run() to service_role;

-- 12) 번역 · 링크 미리보기 저장칸 (서버 함수만 씀) --------------------------------
create table if not exists public.dt_trans (
  msg_id   bigint not null references public.dt_msgs(id) on delete cascade,
  lang     text not null,
  text     text not null,
  at       timestamptz not null default now(),
  primary key (msg_id, lang)
);
create table if not exists public.dt_trans_use (user_id uuid not null, day date not null, n int not null default 0, primary key (user_id, day));
create table if not exists public.dt_links (
  url      text primary key,
  title    text, descr text, image text, site text,
  ok       boolean not null default true,
  at       timestamptz not null default now()
);

-- 13) 글 모양(JSON)에 공감 · 투표 · 일정 · 장부 결과 더하기 ---------------------------
create or replace function public._dt_extra(g dt_msgs, p_me uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare n int;
begin
  if g.kind = 'poll' then
    n := jsonb_array_length(g.meta->'opts');
    return jsonb_build_object('counts', (select jsonb_agg((select count(*) from dt_poll_votes v where v.msg_id = g.id and v.opt = i)) from generate_series(0, n - 1) i),
      'mine', (select coalesce(jsonb_agg(opt order by opt), '[]'::jsonb) from dt_poll_votes where msg_id = g.id and user_id = p_me),
      'voters', (select count(distinct user_id) from dt_poll_votes where msg_id = g.id),
      'closed', coalesce((g.meta->>'closed')::boolean, false) or (g.meta->>'closes' is not null and (g.meta->>'closes')::timestamptz < now()));
  elsif g.kind = 'event' then
    return jsonb_build_object('yes', (select count(*) from dt_rsvp where msg_id = g.id and ans = 'yes'), 'no', (select count(*) from dt_rsvp where msg_id = g.id and ans = 'no'),
      'maybe', (select count(*) from dt_rsvp where msg_id = g.id and ans = 'maybe'), 'mine', (select ans from dt_rsvp where msg_id = g.id and user_id = p_me));
  elsif g.kind = 'ledger' then
    return jsonb_build_object('paid', (select count(*) from dt_ledger_marks where msg_id = g.id), 'ok', (select count(*) from dt_ledger_marks where msg_id = g.id and state = 'ok'),
      'members', (select count(*) from dt_members where room_id = g.room_id and state = 'in'), 'mine', (select state from dt_ledger_marks where msg_id = g.id and user_id = p_me));
  end if;
  return null;
end $$;
create or replace function public._dt_msg_json(g dt_msgs, p_me uuid) returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', g.id, 'uid', g.user_id, 'kind', g.kind,
    'body', case when g.deleted then null else g.body end, 'deleted', g.deleted,
    'path', case when g.deleted then null else g.file_path end, 'fname', g.file_name, 'size', g.file_size, 'secs', g.secs, 't', g.created_at,
    'edited', g.edited_at is not null, 'exp', g.expires_at,
    'nick', n.nick, 'color', n.color, 'avatar', n.avatar, 'mine', g.user_id = p_me,
    'star', exists (select 1 from dt_stars s where s.user_id = p_me and s.msg_id = g.id),
    'reply', case when g.reply_to is null then null else
       (select jsonb_build_object('id', q.id, 'kind', q.kind, 'nick', qn.nick,
                 'body', case when q.deleted or (q.expires_at is not null and q.expires_at < now()) then null else left(q.body, 80) end)
          from dt_msgs q left join dt_members qn on qn.room_id = q.room_id and qn.user_id = q.user_id where q.id = g.reply_to) end,
    'meta', case when g.deleted then null else g.meta end,
    'reacts', (select jsonb_object_agg(emoji, c) from (select emoji, count(*) c from dt_reacts where msg_id = g.id group by emoji) x),
    'my_react', (select emoji from dt_reacts where msg_id = g.id and user_id = p_me),
    'x', case when g.deleted or g.kind not in ('poll', 'event', 'ledger') then null else _dt_extra(g, p_me) end,
    'pinned', exists (select 1 from dt_pins p where p.msg_id = g.id))
  from (select 1) x left join dt_members n on n.room_id = g.room_id and n.user_id = g.user_id
$$;

-- 방 정보에 고정 글 · 들어오기 설정 · 신청 수 · 부방장 여부
create or replace function public.dt_room(p_room uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r dt_rooms; v_seen timestamptz;
begin
  if not dt_is_member(p_room) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  perform _dt_seen(p_room);
  select * into r from dt_rooms where id = p_room;
  select last_seen into v_seen from dt_members where room_id = p_room and user_id = r.owner_id;
  return jsonb_build_object('ok', true, 'room', _dt_room_json(r, auth.uid()) || jsonb_build_object(
    'away_days', r.away_days, 'owner_seen', v_seen, 'claim', r.claim,
    'can_claim', r.owner_id <> auth.uid() and r.claim is null and r.status = 'active' and coalesce(v_seen, r.created_at) < now() - make_interval(days => r.away_days),
    'staff', _dt_staff(p_room), 'join_q', r.join_q, 'join_approval', r.join_approval,
    'join_wait', case when _dt_staff(p_room) then (select count(*) from dt_join_reqs where room_id = p_room and status = 'wait') else 0 end,
    'pins', (select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'kind', g.kind, 'body', left(g.body, 80), 'nick', m.nick) order by p.at desc), '[]'::jsonb)
               from dt_pins p join dt_msgs g on g.id = p.msg_id and not g.deleted left join dt_members m on m.room_id = g.room_id and m.user_id = g.user_id
              where p.room_id = p_room)));
end $$;

-- 14) 알림: 알림 꺼 둔 사람도 @별명 으로 부르면 알림 · 새 글 종류 미리보기 --------------
create or replace function public.dt_notify_targets(p_msg bigint, p_user uuid)
returns table (token text, room_name text, room_id uuid, nick text, preview text) language plpgsql security definer set search_path = public as $$
declare g dt_msgs; v_all boolean;
begin
  select * into g from dt_msgs where id = p_msg;
  if g.id is null or g.user_id is distinct from p_user or g.created_at < now() - interval '2 minutes' then return; end if;
  v_all := g.kind = 'text' and g.body ~ '@(모두|all)' and exists (select 1 from dt_members x where x.room_id = g.room_id and x.user_id = g.user_id and x.role in ('owner', 'admin'));
  return query
    select p.token, r.name, r.id, s.nick,
           case when g.expires_at is not null then '⏳ 사라지는 메시지' else
           (case when g.kind = 'text' and (v_all or position('@' || m.nick in g.body) > 0) then '📣 ' else '' end) ||
           case g.kind when 'photo' then '📷 사진' when 'video' then '🎬 동영상' when 'audio' then '🎵 음원' when 'voice' then '🎤 음성 메시지'
                       when 'file' then '📎 파일' when 'poll' then '📊 투표: ' || left(g.body, 60) when 'event' then '📅 일정: ' || left(g.body, 60)
                       when 'ledger' then '💰 회비: ' || left(g.body, 60) when 'lottery' then left(g.body, 60) else left(g.body, 80) end end
      from dt_members m join dt_push p on p.user_id = m.user_id
      join dt_rooms r on r.id = m.room_id
      join dt_members s on s.room_id = m.room_id and s.user_id = g.user_id
     where m.room_id = g.room_id and m.state = 'in' and m.user_id <> g.user_id
       and (not m.muted or (g.kind = 'text' and (v_all or position('@' || m.nick in g.body) > 0)))
       and not exists (select 1 from dt_blocks b where b.user_id = m.user_id and b.blocked = g.user_id);
end $$;

-- 15) 표 잠금 · 권한 ----------------------------------------------------------------
do $$ declare t text; f text; begin
  foreach t in array array['dt_reacts', 'dt_poll_votes', 'dt_rsvp', 'dt_sched', 'dt_ledger_marks', 'dt_checkins', 'dt_pins', 'dt_join_reqs', 'dt_trans', 'dt_trans_use', 'dt_links'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant all on public.%I to service_role', t);
  end loop;
  grant usage, select on sequence public.dt_sched_id_seq to service_role;
  foreach f in array array['dt_react(uuid,bigint,text)', 'dt_react_who(uuid,bigint)', 'dt_poll_new(uuid,text,jsonb,boolean,boolean,int)', 'dt_poll_vote(uuid,bigint,int[])',
      'dt_poll_close(uuid,bigint)', 'dt_poll_who(uuid,bigint)', 'dt_event_new(uuid,text,timestamptz,text,int)', 'dt_rsvp_set(uuid,bigint,text)', 'dt_rsvp_who(uuid,bigint)',
      'dt_ledger_new(uuid,text,int,date)', 'dt_ledger_mark(uuid,bigint,uuid,text)', 'dt_ledger_list(uuid,bigint)', 'dt_checkin(uuid,text)', 'dt_checkin_board(uuid)',
      'dt_lottery(uuid,text,jsonb,jsonb,int)', 'dt_pin(uuid,bigint,boolean)', 'dt_set_admin(uuid,uuid,boolean)', 'dt_kick(uuid,uuid)', 'dt_set_notice(uuid,text)',
      'dt_drawer(uuid,text,bigint)', 'dt_set_join(uuid,text,boolean)', 'dt_peek(text)', 'dt_join2(text,text,text)', 'dt_join(text,text)', 'dt_join_reqs_list(uuid)',
      'dt_join_decide(uuid,uuid,boolean)', 'dt_sched_add(uuid,text,timestamptz)', 'dt_sched_list(uuid)', 'dt_sched_del(bigint)', 'dt_room(uuid)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
  foreach f in array array['_dt_post(uuid,text,text,jsonb,uuid)', '_dt_admit(uuid,uuid,text)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
  end loop;
end $$;

select 'dantok plus ok' as result;
