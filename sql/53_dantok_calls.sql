-- =====================================================================
-- 📞 단톡방 · 야자타임 · BOSS공화국: 번호 없는 통화 · 구내 공중전화 · 쪽지 (2026-12-11) — 52 다음에
--   가림 서버(qmwaraittiurkynszjts) SQL Editor 에서 Run. 여러 번 실행해도 됩니다. 맨 아래 'dantok calls ok'
--   · 통화 시간: 방마다. 「방 1년 연장(dantok_room_1y)」을 살 때마다 음성 600분 · 영상 60분이 더해집니다.
--     모자라면 보충권 dantok_voice_300(음성 +300분) · dantok_video_100(영상 +100분) 각 3,300원 (야자 yaja_ · BOSS boss_).
--     방이 열려 있는 동안 누구나 씁니다(방 전체가 함께). 한 통화 최대 30분, 분 단위 올림.
--   · 구내번호: 방장 100, 나머지는 들어온 순서대로 101 · 102 … (방장이 바뀌면 100번도 넘어감)
--   · 프로필을 누르면 통화 · 영상 통화 · 쪽지. 쪽지는 첫 쪽지를 상대가 수락해야 열립니다.
--   · 통화 받기 · 쪽지 받기는 방마다 끌 수 있고, 차단하면 서로 걸 수 · 보낼 수 없습니다.
-- =====================================================================

-- ① 표 ---------------------------------------------------------------
alter table public.dt_rooms   add column if not exists voice_left   int not null default 0;
alter table public.dt_rooms   add column if not exists video_left   int not null default 0;
alter table public.dt_rooms   add column if not exists low_alert_at timestamptz;
alter table public.dt_members add column if not exists ext           smallint;
alter table public.dt_members add column if not exists call_ok       boolean not null default true;
alter table public.dt_members add column if not exists dm_ok         boolean not null default true;
alter table public.dt_members add column if not exists calls_seen_at timestamptz not null default now();
create unique index if not exists dt_members_ext_uq on public.dt_members (room_id, ext) where ext is not null;

create table if not exists public.dt_call_sess (
  id          uuid primary key default gen_random_uuid(),
  room_id     uuid not null references public.dt_rooms(id) on delete cascade,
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
create index if not exists dt_call_sess_callee_idx on public.dt_call_sess (callee, created_at desc);
create index if not exists dt_call_sess_caller_idx on public.dt_call_sess (caller, created_at desc);
create index if not exists dt_call_sess_room_idx on public.dt_call_sess (room_id, created_at desc);

create table if not exists public.dt_dm_threads (
  id          bigserial primary key,
  room_id     uuid not null references public.dt_rooms(id) on delete cascade,
  u1          uuid not null,
  u2          uuid not null,
  starter     uuid not null,
  state       text not null default 'pending',   -- pending(수락 기다림) · open · declined
  u1_read     bigint not null default 0,
  u2_read     bigint not null default 0,
  last_at     timestamptz not null default now(),
  created_at  timestamptz not null default now(),
  unique (room_id, u1, u2)
);
create table if not exists public.dt_dm_msgs (
  id          bigserial primary key,
  thread_id   bigint not null references public.dt_dm_threads(id) on delete cascade,
  user_id     uuid not null,
  body        text not null,
  warn        boolean not null default false,
  created_at  timestamptz not null default now()
);
create index if not exists dt_dm_msgs_thread_idx on public.dt_dm_msgs (thread_id, id desc);

alter table public.dt_call_sess  enable row level security;
alter table public.dt_dm_threads enable row level security;
alter table public.dt_dm_msgs    enable row level security;
revoke all on public.dt_call_sess, public.dt_dm_threads, public.dt_dm_msgs from anon, authenticated;
grant all on public.dt_call_sess, public.dt_dm_threads, public.dt_dm_msgs to service_role;
grant usage, select on sequence public.dt_dm_threads_id_seq, public.dt_dm_msgs_id_seq to service_role;

-- ② 구내번호 ----------------------------------------------------------
create or replace function public._dt_ext_set() returns trigger language plpgsql security definer set search_path = public as $$
declare own uuid;
begin
  perform pg_advisory_xact_lock(hashtext('dt_ext:' || new.room_id::text));
  select owner_id into own from dt_rooms where id = new.room_id;
  if new.user_id = own then
    if new.ext is distinct from 100 then
      update dt_members set ext = null where room_id = new.room_id and ext = 100 and user_id <> new.user_id;
      new.ext := 100;
    end if;
  elsif new.ext is null or new.ext = 100 then
    new.ext := (select coalesce(max(ext), 100) + 1 from dt_members where room_id = new.room_id and ext between 101 and 999 and user_id <> new.user_id);
    if new.ext > 999 then new.ext := null; end if;
  end if;
  return new;
end $$;

-- 지금 있는 방들: 방장 100, 나머지는 들어온 순서대로
update public.dt_members m set ext = 100 from public.dt_rooms r where r.id = m.room_id and m.user_id = r.owner_id and m.ext is null;
update public.dt_members m set ext = x.n
from (select mm.room_id, mm.user_id, 100 + row_number() over (partition by mm.room_id order by mm.joined_at, mm.user_id) as n
      from public.dt_members mm join public.dt_rooms r on r.id = mm.room_id
      where mm.ext is null and mm.user_id <> r.owner_id) x
where m.room_id = x.room_id and m.user_id = x.user_id and x.n <= 999;

drop trigger if exists dt_members_ext on public.dt_members;
create trigger dt_members_ext before insert or update of ext on public.dt_members for each row execute function public._dt_ext_set();

-- 방장이 바뀌면: 옛 방장은 새 번호, 새 방장은 100
create or replace function public._dt_owner_ext() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.owner_id is distinct from old.owner_id then
    update dt_members set ext = null where room_id = new.id and user_id = old.owner_id;
    update dt_members set ext = null where room_id = new.id and user_id = new.owner_id;
  end if;
  return null;
end $$;
drop trigger if exists dt_rooms_owner_ext on public.dt_rooms;
create trigger dt_rooms_owner_ext after update of owner_id on public.dt_rooms for each row execute function public._dt_owner_ext();

-- ③ 도움 --------------------------------------------------------------
create or replace function public._dt_me(p_room uuid) returns dt_members language sql stable security definer set search_path = public as $$
  select * from dt_members where room_id = p_room and user_id = auth.uid() $$;
create or replace function public._dt_blocked(a uuid, b uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from dt_blocks where (user_id = a and blocked = b) or (user_id = b and blocked = a)) $$;
create or replace function public._dt_money(t text) returns boolean language sql immutable as $$
  select coalesce(t, '') ~* '(계좌|입금|송금|이체|보내\s*줘|빌려|대출|코인|투자|수익|원금|[0-9]{2,6}-[0-9]{2,6}-[0-9]{2,8})' $$;

-- ④ 통화 --------------------------------------------------------------
create or replace function public.dt_call_check(p_room uuid, p_to uuid, p_video boolean default false)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r dt_rooms; me dt_members := _dt_me(p_room); t dt_members;
begin
  if me.room_id is null or me.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  select * into r from dt_rooms where id = p_room;
  select * into t from dt_members where room_id = p_room and user_id = p_to;
  if t.room_id is null or t.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if t.user_id = auth.uid() then return jsonb_build_object('ok', false, 'error', 'self'); end if;
  if not _dt_live(r) then return jsonb_build_object('ok', false, 'error', 'call_plan'); end if;
  if (p_video and r.video_left <= 0) or (not p_video and r.voice_left <= 0) then return jsonb_build_object('ok', false, 'error', 'call_used_up'); end if;
  if not t.call_ok then return jsonb_build_object('ok', false, 'error', 'call_off'); end if;
  if _dt_blocked(auth.uid(), t.user_id) then return jsonb_build_object('ok', false, 'error', 'dm_blocked'); end if;
  return jsonb_build_object('ok', true, 'left', case when p_video then r.video_left else r.voice_left end);
end $$;

create or replace function public._dt_call_end(p_call uuid, p_state text)
returns void language plpgsql security definer set search_path = public as $$
declare c dt_call_sess; s int; mins int; r dt_rooms; lft int; base int;
begin
  select * into c from dt_call_sess where id = p_call for update;
  if c.id is null or c.state in ('done', 'missed', 'declined') then return; end if;
  if p_state = 'done' and c.answered_at is null then p_state := 'missed'; end if;
  s := case when c.answered_at is not null then greatest(0, extract(epoch from (now() - c.answered_at))::int) end;
  update dt_call_sess set state = p_state, ended_at = now(), secs = s where id = p_call;
  if coalesce(s, 0) > 0 then
    mins := greatest(1, ceil(s / 60.0)::int);
    update dt_rooms set voice_left = case when c.video then voice_left else greatest(0, voice_left - mins) end,
                        video_left = case when c.video then greatest(0, video_left - mins) else video_left end
     where id = c.room_id returning * into r;
    lft := case when c.video then r.video_left else r.voice_left end; base := case when c.video then 60 else 600 end;
    if r.low_alert_at is null and lft <= base / 10 then
      update dt_rooms set low_alert_at = now() where id = c.room_id;
      perform _dt_sys(c.room_id, '📞 이 방의 ' || case when c.video then '영상 통화' else '음성 통화' end || ' 시간이 ' || lft || '분 남았어요. 메뉴(☰)에서 보충할 수 있어요.');
    end if;
  end if;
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
  mx := least(30, greatest(1, coalesce((chk->>'left')::int, 30)));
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
    'max_min', least(30, greatest(1, (select case when c.video then video_left else voice_left end from dt_rooms where id = c.room_id))));
end $$;

create or replace function public.dt_call_set(p_call uuid, p_state text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c dt_call_sess;
begin
  select * into c from dt_call_sess where id = p_call;
  if c.id is null or auth.uid() not in (c.caller, c.callee) then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if p_state = 'live' and auth.uid() = c.callee then
    if c.state <> 'ring' or c.created_at < now() - interval '50 seconds' then return jsonb_build_object('ok', false, 'error', 'gone', 'state', c.state); end if;
    update dt_call_sess set state = 'live', answered_at = now() where id = p_call;
  elsif p_state = 'declined' and auth.uid() = c.callee then perform _dt_call_end(p_call, 'declined');
  elsif p_state = 'done' then perform _dt_call_end(p_call, 'done');
  else return jsonb_build_object('ok', false, 'error', 'bad'); end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.dt_call_state(p_call uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('state', c.state, 'video', c.video) from dt_call_sess c where c.id = p_call and auth.uid() in (c.caller, c.callee) $$;

-- dantok-notify: 울리는 전화 → 받는 사람 휴대폰 (한 통에 한 번 · 건 사람만)
create or replace function public.dt_call_notify_targets(p_call uuid, p_caller uuid)
returns table (push_token text, title text, body text, room_id uuid, video boolean) language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare c dt_call_sess; nk text; ex int; rn text;
begin
  select * into c from dt_call_sess where id = p_call and caller = p_caller and state = 'ring' and not notified and created_at > now() - interval '45 seconds';
  if c.id is null then return; end if;
  update dt_call_sess set notified = true where id = c.id;
  select nick, ext into nk, ex from dt_members where room_id = c.room_id and user_id = c.caller;
  select name into rn from dt_rooms where id = c.room_id;
  return query select p.token, (case when c.video then '🎥 ' else '📞 ' end) || coalesce(rn, '단톡방'),
                      case when ex is not null then '☎ ' || ex || ' · ' else '' end || coalesce(nk, '') || '님이 ' || case when c.video then '영상 통화' else '전화' end || '를 걸었어요 · 눌러서 받기',
                      c.room_id, c.video
                 from dt_push p where p.user_id = c.callee;
end $$;

-- ⑤ 전화번호부 · 최근 통화 --------------------------------------------
create or replace function public.dt_phonebook(p_room uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me dt_members := _dt_me(p_room); r dt_rooms;
begin
  if me.room_id is null or me.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  select * into r from dt_rooms where id = p_room;
  return jsonb_build_object('ok', true, 'installed', true, 'live', _dt_live(r), 'me', me.ext, 'call_ok', me.call_ok, 'dm_ok', me.dm_ok,
    'voice_left', r.voice_left, 'video_left', r.video_left,
    'list', coalesce((select jsonb_agg(jsonb_build_object('ext', m.ext, 'uid', m.user_id, 'nick', m.nick, 'color', m.color, 'avatar', m.avatar,
              'is_owner', m.user_id = r.owner_id, 'call_ok', m.call_ok, 'me', m.user_id = auth.uid(), 'blocked', _dt_blocked(auth.uid(), m.user_id)) order by m.ext)
            from dt_members m where m.room_id = p_room and m.state = 'in' and m.ext is not null), '[]'::jsonb));
end $$;

create or replace function public.dt_call_log(p_room uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me dt_members := _dt_me(p_room); own uuid;
begin
  if me.room_id is null or me.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  select owner_id into own from dt_rooms where id = p_room;
  perform _dt_call_end(c.id, 'missed') from dt_call_sess c
   where c.room_id = p_room and c.state = 'ring' and c.created_at < now() - interval '45 seconds' and auth.uid() in (c.caller, c.callee);
  return jsonb_build_object('ok', true,
    'missed', (select count(*) from dt_call_sess c where c.room_id = p_room and c.callee = auth.uid() and c.state = 'missed' and c.created_at > me.calls_seen_at),
    'list', coalesce((select jsonb_agg(x order by x->>'at' desc) from (
      select jsonb_build_object('id', c.id, 'dir', case when c.caller = auth.uid() then 'out' else 'in' end,
        'state', c.state, 'video', c.video, 'at', c.created_at, 'secs', coalesce(c.secs, 0),
        'uid', m.user_id, 'ext', m.ext, 'nick', coalesce(m.nick, '나간 사람'), 'gone', coalesce(m.state, 'left') <> 'in',
        'is_owner', coalesce(m.user_id = own, false),
        'new', c.callee = auth.uid() and c.state = 'missed' and c.created_at > me.calls_seen_at) as x
      from dt_call_sess c
      left join dt_members m on m.room_id = c.room_id and m.user_id = case when c.caller = auth.uid() then c.callee else c.caller end
      where c.room_id = p_room and auth.uid() in (c.caller, c.callee)
      order by c.created_at desc limit 50) t), '[]'::jsonb));
end $$;

create or replace function public.dt_call_log_seen(p_room uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  update dt_members set calls_seen_at = now() where room_id = p_room and user_id = auth.uid();
  return jsonb_build_object('ok', true);
end $$;

-- 내 통화 · 쪽지 받기 (방마다)
create or replace function public.dt_call_prefs(p_room uuid, p_call_ok boolean default null, p_dm_ok boolean default null)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  update dt_members set call_ok = coalesce(p_call_ok, call_ok), dm_ok = coalesce(p_dm_ok, dm_ok) where room_id = p_room and user_id = auth.uid() and state = 'in';
  if not found then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  return jsonb_build_object('ok', true);
end $$;

-- ⑥ 프로필 카드 -------------------------------------------------------
create or replace function public.dt_member_card(p_room uuid, p_uid uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me dt_members := _dt_me(p_room); t dt_members; r dt_rooms; th dt_dm_threads;
begin
  if me.room_id is null or me.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  select * into t from dt_members where room_id = p_room and user_id = p_uid;
  if t.room_id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  select * into r from dt_rooms where id = p_room;
  select * into th from dt_dm_threads where room_id = p_room and u1 = least(me.user_id, t.user_id) and u2 = greatest(me.user_id, t.user_id);
  return jsonb_build_object('ok', true, 'uid', t.user_id, 'nick', t.nick, 'color', t.color, 'avatar', t.avatar, 'ext', t.ext,
    'is_me', t.user_id = auth.uid(), 'is_owner', t.user_id = r.owner_id, 'role', t.role, 'in_room', t.state = 'in', 'joined_at', t.joined_at,
    'live', _dt_live(r), 'voice_left', r.voice_left, 'video_left', r.video_left,
    'call_ok', t.call_ok and t.state = 'in', 'dm_ok', t.dm_ok and t.state = 'in',
    'blocked', exists (select 1 from dt_blocks where user_id = auth.uid() and blocked = t.user_id),
    'thread', case when th.id is null then null else jsonb_build_object('id', th.id, 'state', th.state, 'starter_me', th.starter = auth.uid()) end);
end $$;

-- ⑦ 쪽지 --------------------------------------------------------------
create or replace function public.dt_dm_send(p_room uuid, p_to uuid, p_body text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me dt_members := _dt_me(p_room); t dt_members; th dt_dm_threads; a uuid; b uuid; bd text := left(btrim(coalesce(p_body, '')), 1000); nid bigint; r dt_rooms;
begin
  if me.room_id is null or me.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  select * into t from dt_members where room_id = p_room and user_id = p_to;
  if t.room_id is null or t.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if t.user_id = auth.uid() then return jsonb_build_object('ok', false, 'error', 'self'); end if;
  if bd = '' then return jsonb_build_object('ok', false, 'error', 'empty'); end if;
  if _dt_blocked(auth.uid(), t.user_id) then return jsonb_build_object('ok', false, 'error', 'dm_blocked'); end if;
  select * into r from dt_rooms where id = p_room;
  if r.status <> 'active' then return jsonb_build_object('ok', false, 'error', 'closed'); end if;
  a := least(me.user_id, t.user_id); b := greatest(me.user_id, t.user_id);
  select * into th from dt_dm_threads where room_id = p_room and u1 = a and u2 = b for update;
  if th.id is null then
    if not t.dm_ok then return jsonb_build_object('ok', false, 'error', 'dm_off'); end if;
    insert into dt_dm_threads (room_id, u1, u2, starter) values (p_room, a, b, auth.uid()) returning * into th;
  elsif th.state = 'declined' then return jsonb_build_object('ok', false, 'error', 'dm_declined');
  elsif th.state = 'pending' then
    if th.starter <> auth.uid() then return jsonb_build_object('ok', false, 'error', 'dm_answer_first'); end if;
    return jsonb_build_object('ok', false, 'error', 'dm_pending');
  end if;
  insert into dt_dm_msgs (thread_id, user_id, body, warn) values (th.id, auth.uid(), bd, _dt_money(bd)) returning id into nid;
  update dt_dm_threads set last_at = now(),
    u1_read = case when u1 = auth.uid() then nid else u1_read end, u2_read = case when u2 = auth.uid() then nid else u2_read end
  where id = th.id;
  return jsonb_build_object('ok', true, 'thread', th.id, 'id', nid, 'state', th.state, 'warn', _dt_money(bd));
end $$;

create or replace function public.dt_dm_reply(p_thread bigint, p_body text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare th dt_dm_threads;
begin
  select * into th from dt_dm_threads where id = p_thread and auth.uid() in (u1, u2);
  if th.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  return dt_dm_send(th.room_id, case when th.u1 = auth.uid() then th.u2 else th.u1 end, p_body);
end $$;

create or replace function public.dt_dm_answer(p_thread bigint, p_accept boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare th dt_dm_threads;
begin
  select * into th from dt_dm_threads where id = p_thread and auth.uid() in (u1, u2) for update;
  if th.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if th.starter = auth.uid() or th.state <> 'pending' then return jsonb_build_object('ok', false, 'error', 'not_allowed'); end if;
  update dt_dm_threads set state = case when p_accept then 'open' else 'declined' end where id = p_thread;
  return jsonb_build_object('ok', true, 'state', case when p_accept then 'open' else 'declined' end);
end $$;

create or replace function public.dt_dm_list()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x->>'last_at' desc), '[]') from (
    select jsonb_build_object('id', th.id, 'room', th.room_id, 'room_name', r.name, 'kind', r.kind, 'state', th.state,
      'starter_me', th.starter = auth.uid(), 'last_at', th.last_at,
      'nick', om.nick, 'color', om.color, 'avatar', om.avatar, 'uid', om.user_id, 'ext', om.ext, 'is_owner', om.user_id = r.owner_id,
      'last', (select left(body, 60) from dt_dm_msgs where thread_id = th.id order by id desc limit 1),
      'unread', (select count(*) from dt_dm_msgs d where d.thread_id = th.id and d.user_id <> auth.uid()
                  and d.id > case when th.u1 = auth.uid() then th.u1_read else th.u2_read end)) x
    from dt_dm_threads th
    join dt_rooms r on r.id = th.room_id
    join dt_members om on om.room_id = th.room_id and om.user_id = case when th.u1 = auth.uid() then th.u2 else th.u1 end
    where auth.uid() in (th.u1, th.u2) and not (th.state = 'declined' and th.starter <> auth.uid())
      and not exists (select 1 from dt_blocks bl where bl.user_id = auth.uid() and bl.blocked = om.user_id)) q $$;

create or replace function public.dt_dm_msgs(p_thread bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare th dt_dm_threads; other dt_members; r dt_rooms; out jsonb; top bigint;
begin
  select * into th from dt_dm_threads where id = p_thread and auth.uid() in (u1, u2);
  if th.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  select * into other from dt_members where room_id = th.room_id and user_id = case when th.u1 = auth.uid() then th.u2 else th.u1 end;
  select * into r from dt_rooms where id = th.room_id;
  select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'mine', d.user_id = auth.uid(), 'body', d.body, 'warn', d.warn, 'at', d.created_at) order by d.id), '[]'), max(d.id)
    into out, top from (select * from dt_dm_msgs where thread_id = th.id order by id desc limit 200) d;
  update dt_dm_threads set u1_read = case when u1 = auth.uid() then greatest(u1_read, coalesce(top, 0)) else u1_read end,
                           u2_read = case when u2 = auth.uid() then greatest(u2_read, coalesce(top, 0)) else u2_read end where id = th.id;
  return jsonb_build_object('ok', true, 'thread', th.id, 'room', th.room_id, 'room_name', r.name, 'kind', r.kind, 'state', th.state,
    'starter_me', th.starter = auth.uid(), 'nick', other.nick, 'color', other.color, 'avatar', other.avatar, 'uid', other.user_id, 'ext', other.ext,
    'is_owner', other.user_id = r.owner_id, 'blocked', exists (select 1 from dt_blocks where user_id = auth.uid() and blocked = other.user_id), 'msgs', out);
end $$;

create or replace function public.dt_dm_unread()
returns int language sql stable security definer set search_path = public as $$
  select coalesce(sum((select count(*) from dt_dm_msgs d where d.thread_id = th.id and d.user_id <> auth.uid()
           and d.id > case when th.u1 = auth.uid() then th.u1_read else th.u2_read end)), 0)::int
    from dt_dm_threads th where auth.uid() in (th.u1, th.u2) and th.state <> 'declined' $$;

-- dantok-notify: 쪽지 → 상대 휴대폰
create or replace function public.dt_dm_notify_targets(p_dm bigint, p_user uuid)
returns table (token text, title text, body text, room_id uuid, kind text) language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare d dt_dm_msgs; th dt_dm_threads; other uuid; sender text; rn text;
begin
  select * into d from dt_dm_msgs where id = p_dm;
  if d.id is null or d.user_id is distinct from p_user or d.created_at < now() - interval '2 minutes' then return; end if;
  select * into th from dt_dm_threads where id = d.thread_id;
  other := case when th.u1 = p_user then th.u2 else th.u1 end;
  if _dt_blocked(p_user, other) then return; end if;
  select nick into sender from dt_members where room_id = th.room_id and user_id = p_user;
  select name into rn from dt_rooms where id = th.room_id;
  return query select p.token,
    case when th.state = 'pending' then '✉️ 새 쪽지 (수락 기다림) · ' || rn else '✉️ ' || coalesce(sender, '') || ' · ' || rn end,
    case when th.state = 'pending' then coalesce(sender, '') || '님이 쪽지를 보냈어요. 열어서 수락하거나 거절해 주세요.' else left(d.body, 80) end,
    th.room_id, 'dm'
  from dt_push p where p.user_id = other;
end $$;

-- ⑧ 결제: 방 1년 연장에 통화 시간 · 보충권 ------------------------------
create or replace function public.dt_can_pay(p_user uuid, p_sku text, p_target text)
returns boolean language plpgsql stable security definer set search_path = public as $$
begin
  if p_user is null then return false; end if;
  if p_sku in ('dantok_room_1y', 'dantok_room_10g', 'dantok_voice_300', 'dantok_video_100') then
    return p_target ~ '^[0-9a-f-]{36}$' and exists (select 1 from dt_rooms r join dt_members m on m.room_id = r.id
             where r.id = p_target::uuid and r.status = 'active' and m.user_id = p_user and m.state = 'in'
               and (p_sku not in ('dantok_voice_300', 'dantok_video_100') or _dt_live(r)));
  end if;
  return p_sku in ('dantok_gal_5g', 'dantok_gal_15g');
end $$;

create or replace function public.dt_grant_paid(p_user uuid, p_sku text, p_target text, p_payment uuid, p_source text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare l dt_pay_log; r dt_rooms; v jsonb; v_until timestamptz; v_bytes bigint; v_nick text;
begin
  select * into l from dt_pay_log where payment_id = p_payment;
  if l.payment_id is not null then return coalesce(l.result, '{}'::jsonb) || jsonb_build_object('already', true); end if;
  if not dt_can_pay(p_user, p_sku, p_target) then return jsonb_build_object('ok', false, 'error', 'no_target'); end if;
  if p_sku in ('dantok_room_1y', 'dantok_room_10g', 'dantok_voice_300', 'dantok_video_100') then
    select nick into v_nick from dt_members where room_id = p_target::uuid and user_id = p_user;
  end if;
  if p_sku = 'dantok_room_1y' then   -- 53: 1년 연장마다 음성 600분 · 영상 60분
    update dt_rooms set until = greatest(until, now()) + interval '12 months', voice_left = voice_left + 600, video_left = video_left + 60,
                        low_alert_at = null, updated_at = now() where id = p_target::uuid returning * into r;
    perform _dt_sys(r.id, '🎉 ' || coalesce(v_nick, '') || '님이 이용 기간을 ' || to_char(r.until at time zone 'Asia/Seoul', 'YYYY.MM.DD') || '까지 늘렸어요. 통화 시간도 음성 600분 · 영상 60분 더해졌어요. 고마워요!');
    v := jsonb_build_object('ok', true, 'kind', 'dantok', 'what', 'room', 'until', r.until);
  elsif p_sku = 'dantok_room_10g' then
    insert into dt_room_packs (room_id, bytes, until, payment_id) values (p_target::uuid, 10737418240, now() + interval '12 months', p_payment);
    v := jsonb_build_object('ok', true, 'kind', 'dantok', 'what', 'room_storage', 'quota', _dt_requota(p_target::uuid));
    perform _dt_sys(p_target::uuid, '💾 ' || coalesce(v_nick, '') || '님이 방 저장 공간을 10GB 늘렸어요. 고마워요!');
  elsif p_sku in ('dantok_voice_300', 'dantok_video_100') then
    update dt_rooms set voice_left = voice_left + case when p_sku = 'dantok_voice_300' then 300 else 0 end,
                        video_left = video_left + case when p_sku = 'dantok_video_100' then 100 else 0 end,
                        low_alert_at = null, updated_at = now() where id = p_target::uuid returning * into r;
    perform _dt_sys(r.id, '📞 ' || coalesce(v_nick, '') || '님이 ' || case when p_sku = 'dantok_voice_300' then '음성 통화 300분' else '영상 통화 100분' end || '을 보충해 주셨어요. 고마워요!');
    v := jsonb_build_object('ok', true, 'kind', 'dantok', 'what', 'call', 'voice_left', r.voice_left, 'video_left', r.video_left);
  else
    v_bytes := case p_sku when 'dantok_gal_15g' then 16106127360 else 5368709120 end;
    insert into dt_user_plan (user_id, gal_bytes, until) values (p_user, v_bytes, now() + interval '12 months')
    on conflict (user_id) do update set
      gal_bytes = case when dt_user_plan.until > now() then greatest(dt_user_plan.gal_bytes, excluded.gal_bytes) else excluded.gal_bytes end,
      until = greatest(coalesce(dt_user_plan.until, now()), now()) + interval '12 months', updated_at = now()
    returning until, gal_bytes into v_until, v_bytes;
    v := jsonb_build_object('ok', true, 'kind', 'dantok', 'what', 'gallery', 'until', v_until, 'bytes', v_bytes);
  end if;
  insert into dt_pay_log (payment_id, user_id, sku, target, result, source) values (p_payment, p_user, p_sku, p_target, v, p_source);
  return v;
end $$;

-- 지금 1년 이용권이 살아 있는 방(이미 결제한 방): 한 번만 통화 시간을 넣어 드림
update public.dt_rooms r set voice_left = 600, video_left = 60
 where r.voice_left = 0 and r.video_left = 0 and r.low_alert_at is null and r.status = 'active' and r.until > now()
   and exists (select 1 from public.dt_pay_log l where l.target = r.id::text and l.sku = 'dantok_room_1y');

-- ⑨ 권한 --------------------------------------------------------------
do $$ declare f text; begin
  foreach f in array array['dt_call_check(uuid, uuid, boolean)', 'dt_call_start(uuid, uuid, boolean)', 'dt_call_ring()', 'dt_call_set(uuid, text)', 'dt_call_state(uuid)',
                           'dt_phonebook(uuid)', 'dt_call_log(uuid)', 'dt_call_log_seen(uuid)', 'dt_call_prefs(uuid, boolean, boolean)', 'dt_member_card(uuid, uuid)',
                           'dt_dm_send(uuid, uuid, text)', 'dt_dm_reply(bigint, text)', 'dt_dm_answer(bigint, boolean)', 'dt_dm_list()', 'dt_dm_msgs(bigint)', 'dt_dm_unread()'] loop
    execute format('revoke all on function public.%s from public, anon', f); execute format('grant execute on function public.%s to authenticated', f); end loop;
  foreach f in array array['_dt_call_end(uuid, text)', 'dt_call_notify_targets(uuid, uuid)', 'dt_dm_notify_targets(bigint, uuid)', '_dt_me(uuid)', '_dt_blocked(uuid, uuid)',
                           'dt_can_pay(uuid, text, text)', 'dt_grant_paid(uuid, text, text, uuid, text)'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f); execute format('grant execute on function public.%s to service_role', f); end loop;
end $$;

select 'dantok calls ok' as result,
  (select count(*) from public.dt_members where ext is not null) as numbered,
  (select count(*) from public.dt_members where state = 'in' and ext is null) as no_number,
  (select count(*) from public.dt_rooms where voice_left > 0) as rooms_with_minutes;
