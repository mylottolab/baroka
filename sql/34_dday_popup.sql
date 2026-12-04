-- 단톡방 D-day · 알림 팝업 (2026-12-05) — 가림 서버. 30_dantok_plus.sql 다음 아무 때나
--   ① D-day: 방장 · 부방장이 행사 이름과 날짜를 정하면 방 위에 「단체 독일여행 D-3」 · 「D-DAY」 · 「D+5」
--      방마다 3개까지. 지난 뒤에도 보일지(경과일 표시)를 고를 수 있어요.
--   ② 알림 팝업: 방장 · 부방장이 짧은 알림(경조사 · 축하 · 안내)을 올리면 방에 들어올 때 작은 팝업으로.
--      보이는 기간 1~14일. 대화에도 한 줄 남아요.
--   방 사람은 각자 ✕ 로 끌 수 있어요(그 휴대폰에서만 — 화면에서 처리).
--   팝업을 올릴 때 방장 · 부방장이 「휴대폰 알림도 보내기」를 고르면 방 사람들에게 알림이 가요(알림 끈 사람 · 올린 사람 차단한 사람 빼고).
--   여러 번 실행해도 괜찮아요.
--   맨 아래 'dday popup ok' 가 나오면 끝.

create table if not exists public.dt_ddays (
  id         bigserial primary key,
  room_id    uuid not null references public.dt_rooms(id) on delete cascade,
  title      text not null,
  day        date not null,
  show_after boolean not null default true,
  by_user    uuid not null,
  created_at timestamptz not null default now()
);
create index if not exists dt_ddays_room_idx on public.dt_ddays (room_id, day);

create table if not exists public.dt_popups (
  id         bigserial primary key,
  room_id    uuid not null references public.dt_rooms(id) on delete cascade,
  kind       text not null default 'info' check (kind in ('info', 'sad', 'joy')),
  body       text not null,
  until      timestamptz not null,
  by_user    uuid not null,
  by_nick    text,
  created_at timestamptz not null default now()
);
create index if not exists dt_popups_room_idx on public.dt_popups (room_id, until desc);
alter table public.dt_popups add column if not exists push boolean not null default false;
alter table public.dt_popups add column if not exists msg_id bigint;
create index if not exists dt_popups_msg_idx on public.dt_popups (msg_id);

do $$ declare t text; begin
  foreach t in array array['dt_ddays', 'dt_popups'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant all on public.%I to service_role', t);
  end loop;
  grant usage, select on sequence public.dt_ddays_id_seq, public.dt_popups_id_seq to service_role;
end $$;

create or replace function public._dt_dday_label(p_day date) returns text language sql stable as $$
  select case when n > 0 then 'D-' || n when n = 0 then 'D-DAY' else 'D+' || (-n) end
    from (select p_day - (now() at time zone 'Asia/Seoul')::date as n) x
$$;

-- D-day 추가 (방장 · 부방장)
create or replace function public.dt_dday_add(p_room uuid, p_title text, p_day date, p_show_after boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_t text := left(btrim(coalesce(p_title, '')), 30); v_id bigint;
begin
  if not coalesce(_dt_staff(p_room), false) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if char_length(v_t) < 1 then return jsonb_build_object('ok', false, 'error', 'no_title'); end if;
  if p_day is null or p_day < (now() at time zone 'Asia/Seoul')::date - 3650 or p_day > (now() at time zone 'Asia/Seoul')::date + 3650 then
    return jsonb_build_object('ok', false, 'error', 'bad_time'); end if;
  if (select count(*) from dt_ddays where room_id = p_room) >= 3 then return jsonb_build_object('ok', false, 'error', 'too_many_ddays'); end if;
  insert into dt_ddays (room_id, title, day, show_after, by_user) values (p_room, v_t, p_day, coalesce(p_show_after, true), auth.uid()) returning id into v_id;
  perform _dt_sys(p_room, '📅 D-day — ' || v_t || ' (' || to_char(p_day, 'YYYY.MM.DD') || ') ' || _dt_dday_label(p_day));
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

create or replace function public.dt_dday_del(p_room uuid, p_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not coalesce(_dt_staff(p_room), false) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  delete from dt_ddays where id = p_id and room_id = p_room;
  return jsonb_build_object('ok', true);
end $$;

-- 알림 팝업 올리기 (방장 · 부방장) · p_push = 휴대폰 알림도 보낼지
drop function if exists public.dt_popup_add(uuid, text, text, int);
create or replace function public.dt_popup_add(p_room uuid, p_body text, p_kind text default 'info', p_days int default 3, p_push boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_b text := left(btrim(coalesce(p_body, '')), 120); v_id bigint; v_k text := coalesce(p_kind, 'info'); v_nick text; v_msg bigint;
begin
  if not coalesce(_dt_staff(p_room), false) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if char_length(v_b) < 2 then return jsonb_build_object('ok', false, 'error', 'no_title'); end if;
  if v_k not in ('info', 'sad', 'joy') then v_k := 'info'; end if;
  if (select count(*) from dt_popups where room_id = p_room and until > now()) >= 3 then return jsonb_build_object('ok', false, 'error', 'too_many_popups'); end if;
  select nick into v_nick from dt_members where room_id = p_room and user_id = auth.uid();
  insert into dt_msgs (room_id, kind, body) values (p_room, 'system', case v_k when 'sad' then '🎗 ' when 'joy' then '🎉 ' else '📣 ' end || '알림 — ' || v_b) returning id into v_msg;
  update dt_rooms set last_msg_at = now() where id = p_room;
  insert into dt_popups (room_id, kind, body, until, by_user, by_nick, push, msg_id)
    values (p_room, v_k, v_b, now() + make_interval(days => least(greatest(coalesce(p_days, 3), 1), 14)), auth.uid(), v_nick, coalesce(p_push, false), v_msg) returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id, 'msg', v_msg, 'push', coalesce(p_push, false));
end $$;

-- 휴대폰 알림 받을 사람: 보통 글은 예전 그대로, 「알림도 보내기」 팝업 한 줄은 올린 사람 이름으로
create or replace function public.dt_notify_targets(p_msg bigint, p_user uuid)
returns table (token text, room_name text, room_id uuid, nick text, preview text) language plpgsql security definer set search_path = public as $$
declare g dt_msgs; v_all boolean; pp dt_popups;
begin
  select * into g from dt_msgs where id = p_msg;
  if g.id is null or g.created_at < now() - interval '2 minutes' then return; end if;
  if g.user_id is null then
    select * into pp from dt_popups where msg_id = g.id and push and by_user = p_user;
    if pp.id is null then return; end if;
    return query
      select p.token, r.name, r.id, coalesce(pp.by_nick, '방장'), g.body
        from dt_members m join dt_push p on p.user_id = m.user_id
        join dt_rooms r on r.id = m.room_id
       where m.room_id = g.room_id and m.state = 'in' and m.user_id <> p_user and not m.muted
         and not exists (select 1 from dt_blocks b where b.user_id = m.user_id and b.blocked = p_user);
    return;
  end if;
  if g.user_id is distinct from p_user then return; end if;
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
revoke all on function public.dt_notify_targets(bigint, uuid) from public, anon, authenticated;
grant execute on function public.dt_notify_targets(bigint, uuid) to service_role;

create or replace function public.dt_popup_del(p_room uuid, p_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not coalesce(_dt_staff(p_room), false) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  delete from dt_popups where id = p_id and room_id = p_room;
  return jsonb_build_object('ok', true);
end $$;

-- 방 안에서 한 번에 읽기: D-day 목록 + 지금 보일 팝업
create or replace function public.dt_marks(p_room uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_today date := (now() at time zone 'Asia/Seoul')::date;
begin
  if not dt_is_member(p_room) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  return jsonb_build_object('ok', true,
    'ddays', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'title', d.title, 'day', d.day, 'label', _dt_dday_label(d.day),
                                 'n', d.day - v_today, 'show_after', d.show_after) order by d.day)
                         from dt_ddays d where d.room_id = p_room and (d.day >= v_today or d.show_after)), '[]'::jsonb),
    'all_ddays', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'title', d.title, 'day', d.day, 'label', _dt_dday_label(d.day), 'show_after', d.show_after) order by d.day)
                         from dt_ddays d where d.room_id = p_room), '[]'::jsonb),
    'popups', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'kind', x.kind, 'body', x.body, 'until', x.until, 'by', x.by_nick, 'at', x.created_at) order by x.created_at desc)
                         from dt_popups x where x.room_id = p_room and x.until > now()), '[]'::jsonb));
end $$;

do $$ declare f text; begin
  foreach f in array array['dt_dday_add(uuid,text,date,boolean)', 'dt_dday_del(uuid,bigint)', 'dt_popup_add(uuid,text,text,int,boolean)', 'dt_popup_del(uuid,bigint)', 'dt_marks(uuid)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
end $$;

select 'dday popup ok' as result;
