-- 야자타임공화국 · BOSS공화국 (2026-12-04) — 가림 서버 (단톡방과 같은 서버)
--   두 앱 모두 단톡방 방 위에서 돌아갑니다. 방마다 kind 가 붙습니다: dantok(보통) · yaja · boss
--   ① 말투 규칙: 방 기본 말투(talk) + 방장이 정하는 「말투 타임」(yj_windows) → 지금 규칙(rule)
--      야자: 기본 반말(ban), 존댓말 타임에만 존댓말(jon). 보스: 기본 자유(free), 보스 맘대로.
--   ② 딱지: 규칙과 다른 말투로 쓴 글에 meta.ddk = 'jon'(존댓말 딱지) / 'ban'(반말 딱지). 글은 막지 않음.
--   ③ BOSS공화국: 나라 세우기 · 임명 · 포고령 · 탄핵 (boss_01 초안 그대로 합침)
--   먼저 30_dantok_plus.sql 이 실행되어 있어야 합니다. 맨 아래 'yaja boss ok' 가 나오면 끝.

-- 1) 방 종류 · 기본 말투 -----------------------------------------------------------
alter table public.dt_rooms add column if not exists kind text not null default 'dantok';
alter table public.dt_rooms add column if not exists talk text not null default 'free';
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'dt_rooms_kind_chk') then
    alter table public.dt_rooms add constraint dt_rooms_kind_chk check (kind in ('dantok', 'yaja', 'boss'));
    alter table public.dt_rooms add constraint dt_rooms_talk_chk check (talk in ('free', 'ban', 'jon'));
  end if;
end $$;

-- 2) 말투 타임 (방장이 정한 시간 동안 규칙이 바뀜)
create table if not exists public.yj_windows (
  id         bigserial primary key,
  room_id    uuid not null references public.dt_rooms(id) on delete cascade,
  talk       text not null check (talk in ('free', 'ban', 'jon')),
  starts_at  timestamptz not null,
  ends_at    timestamptz not null,
  by_user    uuid not null,
  created_at timestamptz not null default now(),
  check (ends_at > starts_at)
);
create index if not exists yj_windows_room_idx on public.yj_windows (room_id, ends_at desc);
alter table public.yj_windows enable row level security;
revoke all on public.yj_windows from anon, authenticated;
grant all on public.yj_windows to service_role;
grant usage, select on sequence public.yj_windows_id_seq to service_role;
create index if not exists dt_msgs_ddk_idx on public.dt_msgs (room_id, created_at) where meta ? 'ddk';

-- 3) 말투 알아보기 (규칙 기반 · 애매하면 null = 딱지 없음)
--    문장마다 끝 낱말을 보고: 요 · 니다 · 니까 · 세요 · 죠 … → 존댓말 / 어 · 아 · 야 · 지 · 냐 … → 반말
create or replace function public._yj_style(p text) returns text language plpgsql immutable set search_path = public as $$
declare s text; w text; v_jon boolean := false; v_ban boolean := false;
begin
  if p is null then return null; end if;
  p := regexp_replace(p, 'https?://\S+', ' ', 'g');
  p := regexp_replace(p, '@\S+', ' ', 'g');
  foreach s in array regexp_split_to_array(p, '[.!?~\n]+|[ㅋㅎㅠㅜ^]{2,}') loop
    s := btrim(regexp_replace(s, '[^가-힣a-zA-Z0-9 ]+', ' ', 'g'));
    if s = '' then continue; end if;
    w := regexp_replace(s, '^.* ', '');               -- 끝 낱말
    if w !~ '[가-힣]$' then continue; end if;
    if w in ('네', '넵', '넹', '예', '아니요', '아뇨', '감사', '죄송') then v_jon := true; continue; end if;
    if w in ('응', '어', '엉', '웅', '그래', '아니', '야', '오케이', '고마워', '미안') then v_ban := true; continue; end if;
    if w ~ '^(불?필요|중요|주요|수요|소요|강요|민요|동요|요요|토요|일요|월요|화요|목요|금요)$' then continue; end if;   -- 「요」로 끝나는 낱말
    if w ~ '(요|니다|니까|세요|셔요|십시오|십쇼|시죠|죠|습니까|용|여)$' and char_length(w) >= 2 then v_jon := true; continue; end if;
    if char_length(w) >= 2 and w ~ '(어|아|야|지|냐|니|자|해|라|래|거든|잖아|군|구나|네|다|돼|게|걸|까|대|데|워|줘|봐|와|둬|져|쳐|겠어|했어|싶어|을걸|ㄹ게)$' then v_ban := true; continue; end if;
  end loop;
  if v_jon and v_ban then return 'mix'; end if;
  if v_jon then return 'jon'; end if;
  if v_ban then return 'ban'; end if;
  return null;
end $$;

-- 지금 이 방의 말투 규칙과 진행 중 · 다음 말투 타임
create or replace function public._yj_win(p_room uuid) returns yj_windows language sql stable security definer set search_path = public as $$
  select * from yj_windows where room_id = p_room and ends_at > now() order by starts_at limit 1
$$;
create or replace function public._yj_rule(p_room uuid) returns text language sql stable security definer set search_path = public as $$
  select coalesce((select w.talk from yj_windows w where w.room_id = p_room and w.starts_at <= now() and w.ends_at > now() order by w.starts_at desc limit 1),
                  (select r.talk from dt_rooms r where r.id = p_room and r.kind in ('yaja', 'boss')), 'free')
$$;

-- 4) 딱지 붙이기: 글자 글이 들어올 때 (글은 그대로 보냄)
create or replace function public._yj_tag() returns trigger language plpgsql security definer set search_path = public as $$
declare v_rule text; v_st text;
begin
  if new.kind <> 'text' or new.user_id is null or new.body is null then return new; end if;
  if not exists (select 1 from dt_rooms where id = new.room_id and kind in ('yaja', 'boss')) then return new; end if;
  v_rule := _yj_rule(new.room_id);
  if v_rule = 'free' then return new; end if;
  v_st := _yj_style(new.body);
  if v_rule = 'ban' and v_st in ('jon', 'mix') then new.meta := coalesce(new.meta, '{}'::jsonb) || '{"ddk":"jon"}';
  elsif v_rule = 'jon' and v_st in ('ban', 'mix') then new.meta := coalesce(new.meta, '{}'::jsonb) || '{"ddk":"ban"}';
  end if;
  return new;
end $$;
drop trigger if exists dt_msgs_yj_tag on public.dt_msgs;
create trigger dt_msgs_yj_tag before insert on public.dt_msgs for each row execute function public._yj_tag();

-- 5) 방 종류 정하기 (방장 · 방 만든 직후에 앱이 부름)
create or replace function public.dt_set_kind(p_room uuid, p_kind text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r dt_rooms;
begin
  select * into r from dt_rooms where id = p_room;
  if r.id is null or r.owner_id is distinct from auth.uid() then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if p_kind not in ('dantok', 'yaja', 'boss') then return jsonb_build_object('ok', false, 'error', 'kind'); end if;
  if r.kind = p_kind then return jsonb_build_object('ok', true); end if;
  update dt_rooms set kind = p_kind, talk = case p_kind when 'yaja' then 'ban' else 'free' end where id = p_room;
  if p_kind = 'yaja' then
    perform _dt_sys(p_room, '🗣 야자타임공화국 입국을 환영해! 여기선 나이 · 직급 없이 모두 반말이야. 존댓말은 「존댓말 타임」에만.');
  elsif p_kind = 'boss' then
    perform _dt_sys(p_room, '👑 BOSS공화국 — 이 방은 보스 맘대로! 단, 나가기 · 신고 · 차단은 누구나 언제든 할 수 있어요.');
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- 6) 기본 말투 바꾸기: 보스 방만 (야자는 늘 반말)
create or replace function public.yj_set_talk(p_room uuid, p_talk text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r dt_rooms;
begin
  select * into r from dt_rooms where id = p_room;
  if r.id is null or r.owner_id is distinct from auth.uid() then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if r.kind <> 'boss' then return jsonb_build_object('ok', false, 'error', 'kind'); end if;
  if p_talk not in ('free', 'ban', 'jon') then return jsonb_build_object('ok', false, 'error', 'talk'); end if;
  update dt_rooms set talk = p_talk where id = p_room;
  perform _dt_sys(p_room, '👑 보스 명령 — 이 방 말투는 이제 「' || case p_talk when 'ban' then '반말' when 'jon' then '존댓말' else '자유' end || '」입니다.');
  return jsonb_build_object('ok', true);
end $$;

-- 7) 말투 타임 시작 · 예약 · 끝내기
--    야자: 방장 · 부방장, 늘 존댓말 타임. 보스: 보스만, 반말 · 존댓말 골라서.
create or replace function public.yj_window_add(p_room uuid, p_minutes int, p_starts timestamptz default null, p_talk text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r dt_rooms; v_s timestamptz := coalesce(p_starts, now()); v_e timestamptz; v_t text; v_id bigint;
begin
  select * into r from dt_rooms where id = p_room;
  if r.id is null or r.kind not in ('yaja', 'boss') then return jsonb_build_object('ok', false, 'error', 'kind'); end if;
  if (r.kind = 'yaja' and not _dt_staff(p_room)) or (r.kind = 'boss' and r.owner_id is distinct from auth.uid()) then
    return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if coalesce(p_minutes, 0) not between 5 and 240 then return jsonb_build_object('ok', false, 'error', 'minutes'); end if;
  if v_s < now() - interval '1 minute' or v_s > now() + interval '14 days' then return jsonb_build_object('ok', false, 'error', 'bad_time'); end if;
  if v_s < now() then v_s := now(); end if;
  v_e := v_s + make_interval(mins => p_minutes);
  v_t := case when r.kind = 'yaja' then 'jon' else coalesce(p_talk, 'jon') end;
  if v_t not in ('ban', 'jon') then return jsonb_build_object('ok', false, 'error', 'talk'); end if;
  if exists (select 1 from yj_windows where room_id = p_room and starts_at < v_e and ends_at > v_s) then
    return jsonb_build_object('ok', false, 'error', 'overlap'); end if;
  if (select count(*) from yj_windows where room_id = p_room and ends_at > now()) >= 10 then return jsonb_build_object('ok', false, 'error', 'too_many'); end if;
  insert into yj_windows (room_id, talk, starts_at, ends_at, by_user) values (p_room, v_t, v_s, v_e, auth.uid()) returning id into v_id;
  perform _dt_sys(p_room, case when v_t = 'jon' then '🎩 존댓말 타임' else '🗣 반말 타임' end
    || case when v_s <= now() + interval '30 seconds' then ' 시작! 지금부터 ' || p_minutes || '분 동안 '
            else ' 예약 — ' || to_char(v_s at time zone 'Asia/Seoul', 'MM/DD HH24:MI') || '부터 ' || p_minutes || '분 동안 ' end
    || case when v_t = 'jon' then '존댓말로 해 주세요.' else '반말로 해.' end);
  return jsonb_build_object('ok', true, 'id', v_id, 'starts_at', v_s, 'ends_at', v_e);
end $$;

create or replace function public.yj_window_stop(p_room uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r dt_rooms; w yj_windows;
begin
  select * into r from dt_rooms where id = p_room;
  if r.id is null or (r.kind = 'yaja' and not _dt_staff(p_room)) or (r.kind = 'boss' and r.owner_id is distinct from auth.uid()) or r.kind = 'dantok' then
    return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  w := _yj_win(p_room);
  if w.id is null then return jsonb_build_object('ok', false, 'error', 'none'); end if;
  if w.starts_at > now() then
    delete from yj_windows where id = w.id;
    perform _dt_sys(p_room, '🗓 예약했던 ' || case when w.talk = 'jon' then '존댓말' else '반말' end || ' 타임을 취소했어요.');
  else
    update yj_windows set ends_at = now() where id = w.id;
    perform _dt_sys(p_room, case when r.kind = 'yaja' then '🗣 존댓말 타임 끝! 다시 반말로 가자.'
                                 else '👑 말투 타임 끝 — 다시 「' || case r.talk when 'ban' then '반말' when 'jon' then '존댓말' else '자유' end || '」입니다.' end);
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- 8) 오늘의 적발판 (한국 날짜 기준)
create or replace function public.yj_board(p_room uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_day timestamptz := date_trunc('day', now() at time zone 'Asia/Seoul') at time zone 'Asia/Seoul';
begin
  if not dt_is_member(p_room) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  return jsonb_build_object('ok', true, 'rows', coalesce((
    select jsonb_agg(jsonb_build_object('uid', x.user_id, 'nick', m.nick, 'color', m.color, 'avatar', m.avatar, 'jon', x.jon, 'ban', x.ban, 'me', x.user_id = auth.uid())
                     order by x.jon + x.ban desc, m.nick)
      from (select g.user_id, count(*) filter (where g.meta->>'ddk' = 'jon') jon, count(*) filter (where g.meta->>'ddk' = 'ban') ban
              from dt_msgs g where g.room_id = p_room and g.created_at >= v_day and g.meta ? 'ddk' and not g.deleted
             group by g.user_id order by count(*) desc limit 20) x
      join dt_members m on m.room_id = p_room and m.user_id = x.user_id), '[]'::jsonb));
end $$;

-- 9) 방 정보 · 방 목록에 종류 · 말투 넣기
create or replace function public._dt_room_json(r dt_rooms, p_me uuid) returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', r.id, 'code', r.code, 'name', r.name, 'notice', r.notice, 'plan', r.plan,
    'until', r.until, 'ends_on', r.ends_on, 'status', r.status, 'live', _dt_live(r),
    'max_members', r.max_members, 'quota_bytes', r.quota_bytes, 'used_bytes', r.used_bytes,
    'owner', r.owner_id = p_me, 'yt', r.yt, 'music', r.music, 'me_id', p_me,
    'kind', r.kind, 'talk', r.talk, 'rule', _yj_rule(r.id),
    'win', (select jsonb_build_object('talk', w.talk, 'starts_at', w.starts_at, 'ends_at', w.ends_at, 'now', w.starts_at <= now()) from yj_windows w
             where w.room_id = r.id and w.ends_at > now() order by w.starts_at limit 1),
    'me', (select jsonb_build_object('nick', m.nick, 'color', m.color, 'role', m.role, 'muted', m.muted, 'last_read', m.last_read, 'avatar', m.avatar)
             from dt_members m where m.room_id = r.id and m.user_id = p_me),
    'members', (select coalesce(jsonb_agg(jsonb_build_object('uid', m.user_id, 'nick', m.nick, 'color', m.color, 'role', m.role, 'avatar', m.avatar,
                                  'me', m.user_id = p_me, 'blocked', exists (select 1 from dt_blocks b where b.user_id = p_me and b.blocked = m.user_id))
                                  order by (m.role = 'owner') desc, m.joined_at), '[]'::jsonb)
                  from dt_members m where m.room_id = r.id and m.state = 'in'))
$$;

create or replace function public.dt_my()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by (x->>'sort') desc), '[]'::jsonb) from (
    select jsonb_build_object('id', r.id, 'name', r.name, 'code', r.code, 'owner', r.owner_id = auth.uid(), 'live', _dt_live(r),
      'until', r.until, 'muted', m.muted, 'kind', r.kind,
      'count', (select count(*) from dt_members x where x.room_id = r.id and x.state = 'in'),
      'unread', (select count(*) from dt_msgs g where g.room_id = r.id and g.id > m.last_read and g.user_id is distinct from auth.uid() and g.kind <> 'system' and not g.deleted),
      'last', (select jsonb_build_object('kind', g.kind, 'body', case when g.deleted then null else left(g.body, 60) end, 't', g.created_at,
                 'nick', (select n.nick from dt_members n where n.room_id = r.id and n.user_id = g.user_id))
                 from dt_msgs g where g.room_id = r.id order by g.id desc limit 1),
      'sort', coalesce(r.last_msg_at, r.created_at)) as x
    from dt_members m join dt_rooms r on r.id = m.room_id
    where m.user_id = auth.uid() and m.state = 'in' and r.status <> 'closed') s
$$;

-- 초대 코드로 미리 볼 때도 방 종류를 알려 줌 (다른 앱 방이면 안내)
create or replace function public.dt_kind_of(p_code text) returns text language sql stable security definer set search_path = public as $$
  select kind from dt_rooms where code = upper(btrim(p_code))
$$;

-- 10) BOSS공화국: 나라 · 임명 · 포고령 · 탄핵 ------------------------------------------
create table if not exists public.br_nations (
  room_id      uuid primary key references public.dt_rooms(id) on delete cascade,
  name         text not null,
  flag         jsonb not null default '{"bg":"#C0392B","fg":"#F1C40F","emblem":"star"}',
  anthem       text,
  founded_on   date not null default (now() at time zone 'Asia/Seoul')::date,
  decree_seq   int not null default 0,
  created_at   timestamptz not null default now()
);
create table if not exists public.br_offices (
  room_id      uuid not null references public.br_nations(room_id) on delete cascade,
  user_id      uuid not null,
  title        text not null,
  appointed_at timestamptz not null default now(),
  primary key (room_id, user_id)
);
create table if not exists public.br_decrees (
  id           bigserial primary key,
  room_id      uuid not null references public.br_nations(room_id) on delete cascade,
  no           int not null,
  title        text not null,
  body         text,
  by_user      uuid not null,
  by_nick      text,
  created_at   timestamptz not null default now(),
  unique (room_id, no)
);
create table if not exists public.br_impeach (
  id           bigserial primary key,
  room_id      uuid not null references public.br_nations(room_id) on delete cascade,
  target       uuid not null,
  proposer     uuid not null,
  reason       text not null,
  status       text not null default 'open' check (status in ('open', 'passed', 'failed')),
  created_at   timestamptz not null default now(),
  closes_at    timestamptz not null default now() + interval '24 hours'
);
create unique index if not exists br_impeach_open1 on public.br_impeach (room_id) where status = 'open';
create table if not exists public.br_votes (
  impeach_id   bigint not null references public.br_impeach(id) on delete cascade,
  user_id      uuid not null,
  yes          boolean not null,
  voted_at     timestamptz not null default now(),
  primary key (impeach_id, user_id)
);
create table if not exists public.br_blocked_words (word text primary key, kind text not null);
do $$ declare t text; begin
  foreach t in array array['br_nations', 'br_offices', 'br_decrees', 'br_impeach', 'br_votes', 'br_blocked_words'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant all on public.%I to service_role', t);
  end loop;
  grant usage, select on sequence public.br_decrees_id_seq, public.br_impeach_id_seq to service_role;
end $$;
insert into public.br_blocked_words (word, kind) values
  ('대통령실', 'real'), ('국민의힘', 'real'), ('더불어민주당', 'real'), ('조국혁신당', 'real'), ('개혁신당', 'real'), ('정의당', 'real'),
  ('대한민국', 'real'), ('북한', 'real'), ('조선민주주의인민공화국', 'real'), ('미합중국', 'real'), ('중화인민공화국', 'real'),
  ('씨발', 'abuse'), ('시발', 'abuse'), ('병신', 'abuse'), ('개새끼', 'abuse'), ('좆', 'abuse'), ('지랄', 'abuse'), ('꺼져', 'abuse')
on conflict do nothing;

create or replace function public._br_clean(p text) returns text language sql stable security definer set search_path = public as $$
  select (select kind from br_blocked_words where position(word in replace(coalesce(p, ''), ' ', '')) > 0 limit 1)
$$;
create or replace function public._br_in(p_room uuid, p_user uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from dt_members where room_id = p_room and user_id = p_user and state = 'in')
$$;
create or replace function public._br_boss(p_room uuid) returns uuid language sql stable security definer set search_path = public as $$
  select owner_id from dt_rooms where id = p_room
$$;
create or replace function public._br_nick(p_room uuid, p_user uuid) returns text language sql stable security definer set search_path = public as $$
  select nick from dt_members where room_id = p_room and user_id = p_user
$$;
create or replace function public._br_err(p_kind text) returns jsonb language sql immutable as $$
  select jsonb_build_object('ok', false, 'error', case p_kind when 'real' then 'real_name' else 'bad_word' end)
$$;

create or replace function public.br_found(p_room uuid, p_name text, p_flag jsonb default null, p_anthem text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_k text; v_name text := left(btrim(coalesce(p_name, '')), 30); v_new boolean;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  if _br_boss(p_room) is distinct from v_uid then return jsonb_build_object('ok', false, 'error', 'not_boss'); end if;
  if (select kind from dt_rooms where id = p_room) <> 'boss' then return jsonb_build_object('ok', false, 'error', 'kind'); end if;
  if char_length(v_name) < 2 then return jsonb_build_object('ok', false, 'error', 'no_name'); end if;
  v_k := _br_clean(v_name); if v_k is not null then return _br_err(v_k); end if;
  v_new := not exists (select 1 from br_nations where room_id = p_room);
  insert into br_nations (room_id, name, flag, anthem) values (p_room, v_name, coalesce(p_flag, '{"bg":"#C0392B","fg":"#F1C40F","emblem":"star"}'), p_anthem)
  on conflict (room_id) do update set name = excluded.name, flag = excluded.flag, anthem = coalesce(excluded.anthem, br_nations.anthem);
  perform _dt_sys(p_room, case when v_new then '🏛 「' || v_name || '」 건국! 보스: ' || coalesce(_br_nick(p_room, v_uid), '보스')
                               else '🏛 국호 · 국기를 바꿨습니다 — 「' || v_name || '」' end);
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.br_appoint(p_room uuid, p_user uuid, p_title text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_k text; v_t text := left(btrim(coalesce(p_title, '')), 20);
begin
  if _br_boss(p_room) is distinct from v_uid then return jsonb_build_object('ok', false, 'error', 'not_boss'); end if;
  if not exists (select 1 from br_nations where room_id = p_room) then return jsonb_build_object('ok', false, 'error', 'no_nation'); end if;
  if not _br_in(p_room, p_user) or p_user = v_uid then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  if char_length(v_t) < 2 then return jsonb_build_object('ok', false, 'error', 'no_title'); end if;
  v_k := _br_clean(v_t); if v_k is not null then return _br_err(v_k); end if;
  insert into br_offices (room_id, user_id, title) values (p_room, p_user, v_t)
  on conflict (room_id, user_id) do update set title = excluded.title, appointed_at = now();
  perform _dt_sys(p_room, '🎖 임명장 — ' || coalesce(_br_nick(p_room, p_user), '국민') || '님을 「' || v_t || '」(으)로 임명합니다.');
  return jsonb_build_object('ok', true);
end $$;
create or replace function public.br_dismiss(p_room uuid, p_user uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if _br_boss(p_room) is distinct from auth.uid() then return jsonb_build_object('ok', false, 'error', 'not_boss'); end if;
  delete from br_offices where room_id = p_room and user_id = p_user;
  if found then perform _dt_sys(p_room, '📄 ' || coalesce(_br_nick(p_room, p_user), '국민') || '님이 직책에서 물러났습니다.'); end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.br_decree(p_room uuid, p_title text, p_body text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_no int; v_k text; v_t text := left(btrim(coalesce(p_title, '')), 60); v_b text := left(btrim(coalesce(p_body, '')), 500);
begin
  if _br_boss(p_room) is distinct from v_uid then return jsonb_build_object('ok', false, 'error', 'not_boss'); end if;
  if char_length(v_t) < 2 then return jsonb_build_object('ok', false, 'error', 'no_title'); end if;
  v_k := coalesce(_br_clean(v_t), _br_clean(v_b)); if v_k is not null then return _br_err(v_k); end if;
  update br_nations set decree_seq = decree_seq + 1 where room_id = p_room returning decree_seq into v_no;
  if v_no is null then return jsonb_build_object('ok', false, 'error', 'no_nation'); end if;
  insert into br_decrees (room_id, no, title, body, by_user, by_nick) values (p_room, v_no, v_t, nullif(v_b, ''), v_uid, _br_nick(p_room, v_uid));
  perform _dt_sys(p_room, '📜 포고령 제' || v_no || '호 — ' || v_t);
  return jsonb_build_object('ok', true, 'no', v_no);
end $$;

create or replace function public._br_settle(p_id bigint) returns text language plpgsql security definer set search_path = public as $$
declare i br_impeach; v_n int; v_yes int; v_no int;
begin
  select * into i from br_impeach where id = p_id for update;
  if i.status <> 'open' then return i.status; end if;
  select count(*) into v_n from dt_members where room_id = i.room_id and state = 'in' and user_id <> i.target;
  select count(*) filter (where yes), count(*) filter (where not yes) into v_yes, v_no
    from br_votes v where v.impeach_id = p_id and _br_in(i.room_id, v.user_id) and v.user_id <> i.target;
  if v_yes * 2 > v_n then
    update br_impeach set status = 'passed' where id = p_id;
    if _br_in(i.room_id, i.proposer) and _br_boss(i.room_id) = i.target then
      update dt_rooms set owner_id = i.proposer where id = i.room_id;
      update dt_members set role = case when user_id = i.proposer then 'owner' else 'member' end where room_id = i.room_id and user_id in (i.proposer, i.target);
      delete from br_offices where room_id = i.room_id and user_id = i.proposer;
    end if;
    perform _dt_sys(i.room_id, '⚖ 탄핵안 가결 (찬성 ' || v_yes || ' / 국민 ' || v_n || ') — 새 보스: ' || coalesce(_br_nick(i.room_id, i.proposer), '국민'));
    return 'passed';
  elsif v_no * 2 >= v_n or now() >= i.closes_at then
    update br_impeach set status = 'failed' where id = p_id;
    perform _dt_sys(i.room_id, '⚖ 탄핵안 부결 (찬성 ' || v_yes || ' · 반대 ' || v_no || ') — 보스 자리 유지');
    return 'failed';
  end if;
  return 'open';
end $$;
revoke all on function public._br_settle(bigint) from public, anon, authenticated;

create or replace function public.br_impeach_start(p_room uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_boss uuid := _br_boss(p_room); v_id bigint; v_k text; v_r text := left(btrim(coalesce(p_reason, '')), 200);
begin
  if v_uid is null or not _br_in(p_room, v_uid) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  if v_uid = v_boss then return jsonb_build_object('ok', false, 'error', 'is_boss'); end if;
  if not exists (select 1 from br_nations where room_id = p_room) then return jsonb_build_object('ok', false, 'error', 'no_nation'); end if;
  if char_length(v_r) < 2 then return jsonb_build_object('ok', false, 'error', 'no_reason'); end if;
  v_k := _br_clean(v_r); if v_k is not null then return _br_err(v_k); end if;
  perform _br_settle(id) from br_impeach where room_id = p_room and status = 'open';
  begin
    insert into br_impeach (room_id, target, proposer, reason) values (p_room, v_boss, v_uid, v_r) returning id into v_id;
  exception when unique_violation then return jsonb_build_object('ok', false, 'error', 'already_open'); end;
  insert into br_votes (impeach_id, user_id, yes) values (v_id, v_uid, true);
  perform _dt_sys(p_room, '⚖ 탄핵안 발의 — ' || coalesce(_br_nick(p_room, v_uid), '국민') || ': ' || v_r || ' (24시간 투표)');
  return jsonb_build_object('ok', true, 'id', v_id, 'status', _br_settle(v_id));
end $$;

create or replace function public.br_vote(p_id bigint, p_yes boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); i br_impeach;
begin
  select * into i from br_impeach where id = p_id;
  if i.id is null or v_uid is null or not _br_in(i.room_id, v_uid) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  if v_uid = i.target then return jsonb_build_object('ok', false, 'error', 'is_target'); end if;
  if i.status <> 'open' then return jsonb_build_object('ok', false, 'error', 'closed', 'status', i.status); end if;
  insert into br_votes (impeach_id, user_id, yes) values (p_id, v_uid, p_yes)
  on conflict (impeach_id, user_id) do update set yes = excluded.yes, voted_at = now();
  return jsonb_build_object('ok', true, 'status', _br_settle(p_id));
end $$;

create or replace function public.br_state(p_room uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); n br_nations; v_imp br_impeach;
begin
  if v_uid is null or not _br_in(p_room, v_uid) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  select * into n from br_nations where room_id = p_room;
  perform _br_settle(id) from br_impeach where room_id = p_room and status = 'open' and closes_at <= now();
  select * into v_imp from br_impeach where room_id = p_room and status = 'open';
  return jsonb_build_object('ok', true, 'me', v_uid, 'boss', _br_boss(p_room), 'am_boss', _br_boss(p_room) = v_uid,
    'boss_nick', _br_nick(p_room, _br_boss(p_room)),
    'nation', case when n.room_id is null then null else jsonb_build_object('name', n.name, 'flag', n.flag, 'anthem', n.anthem,
               'founded_on', n.founded_on, 'days', (now() at time zone 'Asia/Seoul')::date - n.founded_on + 1) end,
    'citizens', (select count(*) from dt_members where room_id = p_room and state = 'in'),
    'offices', coalesce((select jsonb_agg(jsonb_build_object('user', o.user_id, 'nick', _br_nick(p_room, o.user_id), 'title', o.title) order by o.appointed_at)
                           from br_offices o where o.room_id = p_room and _br_in(p_room, o.user_id)), '[]'::jsonb),
    'decrees', coalesce((select jsonb_agg(jsonb_build_object('no', d.no, 'title', d.title, 'body', d.body, 'by', d.by_nick, 'at', d.created_at) order by d.no desc)
                           from (select * from br_decrees where room_id = p_room order by no desc limit 50) d), '[]'::jsonb),
    'impeach', case when v_imp.id is null then null else jsonb_build_object('id', v_imp.id, 'reason', v_imp.reason,
               'proposer', _br_nick(p_room, v_imp.proposer), 'closes_at', v_imp.closes_at,
               'yes', (select count(*) from br_votes where impeach_id = v_imp.id and yes), 'no', (select count(*) from br_votes where impeach_id = v_imp.id and not yes),
               'need', (select count(*) from dt_members where room_id = p_room and state = 'in' and user_id <> v_imp.target) / 2 + 1,
               'my_vote', (select yes from br_votes where impeach_id = v_imp.id and user_id = v_uid),
               'am_target', v_imp.target = v_uid) end);
end $$;

-- 11) 권한 -------------------------------------------------------------------------
do $$ declare f text; begin
  foreach f in array array['dt_set_kind(uuid,text)', 'yj_set_talk(uuid,text)', 'yj_window_add(uuid,int,timestamptz,text)', 'yj_window_stop(uuid)', 'yj_board(uuid)',
                           'dt_kind_of(text)', 'dt_my()',
                           'br_found(uuid,text,jsonb,text)', 'br_appoint(uuid,uuid,text)', 'br_dismiss(uuid,uuid)', 'br_decree(uuid,text,text)',
                           'br_impeach_start(uuid,text)', 'br_vote(bigint,boolean)', 'br_state(uuid)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
  foreach f in array array['_yj_tag()', '_yj_win(uuid)', '_yj_rule(uuid)', '_dt_room_json(dt_rooms,uuid)', '_br_clean(text)', '_br_in(uuid,uuid)', '_br_boss(uuid)', '_br_nick(uuid,uuid)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
  end loop;
end $$;

select 'yaja boss ok' as result;
