-- =====================================================================
-- 🏠 단골방: 닉네임 누르기 · 답글 · 단골끼리 쪽지 (2026-12-10) — 39 다음에 실행. 여러 번 실행해도 됩니다.
--   · 방마다 「단골 번호(mid)」를 둡니다. 화면에는 계정 번호 대신 이 번호만 보내서, 다른 방의 같은 사람과 이어 볼 수 없게.
--   · 닉네임 누르기: 그 사람의 표시(사장님 · 훈장 · 방을 연 단골) + 통화하기 · 쪽지 · 차단 · 신고를 한곳에.
--   · 답글: 방 대화의 글에 답하면 원래 글(닉네임 · 앞부분)이 함께 보입니다(대화 · 사진 글에만).
--   · 쪽지(단골끼리 둘만): 받는 사람이 「쪽지 받기」를 켰을 때만, 첫 쪽지는 상대가 「수락」해야 대화가 열림,
--     계좌 · 입금 말에 주의 표시, 신고 · 차단. 하루 보내는 수 제한은 두지 않습니다.
-- =====================================================================

-- ① 표 ---------------------------------------------------------------
alter table public.dgb_members add column if not exists mid bigserial;
create unique index if not exists dgb_members_mid_uq on public.dgb_members (mid);
alter table public.dgb_members add column if not exists dm_ok boolean not null default true;   -- 쪽지 받기
alter table public.dgb_msgs add column if not exists reply_to bigint references public.dgb_msgs(id) on delete set null;

create table if not exists public.dgb_dm_threads (
  id          bigserial primary key,
  room_id     uuid not null references public.dgb_rooms(id) on delete cascade,
  u1          uuid not null,                   -- 두 사람(작은 번호가 u1)
  u2          uuid not null,
  starter     uuid not null,                   -- 먼저 보낸 사람
  state       text not null default 'pending', -- pending(수락 기다림) · open · declined
  u1_read     bigint not null default 0,
  u2_read     bigint not null default 0,
  last_at     timestamptz not null default now(),
  created_at  timestamptz not null default now(),
  unique (room_id, u1, u2)
);
create table if not exists public.dgb_dm_msgs (
  id          bigserial primary key,
  thread_id   bigint not null references public.dgb_dm_threads(id) on delete cascade,
  user_id     uuid not null,
  body        text not null,
  warn        boolean not null default false,
  hidden      boolean not null default false,
  created_at  timestamptz not null default now()
);
create index if not exists dgb_dm_msgs_thread_idx on public.dgb_dm_msgs (thread_id, id desc);
alter table public.dgb_dm_threads enable row level security;
alter table public.dgb_dm_msgs enable row level security;
grant all on table public.dgb_dm_threads, public.dgb_dm_msgs to service_role;
grant usage, select on all sequences in schema public to service_role;

-- ② 도움 -------------------------------------------------------------
create or replace function public._dgb_mid_user(p_room uuid, p_mid bigint) returns uuid language sql stable security definer set search_path = public as $$
  select user_id from dgb_members where room_id = p_room and mid = p_mid $$;

create or replace function public._dgb_blocked(a uuid, b uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from dgb_blocks where (user_id = a and blocked_id = b) or (user_id = b and blocked_id = a)) $$;

-- ③ 방 정보 · 내 설정 (쪽지 받기 추가) --------------------------------
create or replace function public.dgb_room(p_room uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r dgb_rooms; s dgb_shops; me dgb_members; owner_on boolean;
begin
  select * into r from dgb_rooms where id = p_room; if r.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  select * into s from dgb_shops where id = r.shop_id; me := _dgb_member(p_room); owner_on := s.owner_id is not null;
  return jsonb_build_object('ok', true, 'room', r.id, 'state', _dgb_state(r), 'mode', r.mode,
    'trial_until', r.trial_until, 'plan_until', r.plan_until,
    'shop', jsonb_build_object('name', s.name, 'category', s.category, 'area', s.area, 'addr', s.addr, 'intro', s.intro, 'hours', s.hours,
             'photos', s.photos, 'owner', owner_on, 'status', s.status,
             'phone', case when owner_on and s.phone_show then s.phone end),
    'members', (select count(*) from dgb_members m where m.room_id = r.id and m.state = 'in'), 'max_members', r.max_members,
    'medals', (select count(distinct p.user_id) from dgb_passes p where p.room_id = r.id and not p.as_owner and p.ends_at > now()),
    'deals', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'title', d.title, 'descr', d.descr, 'photos', d.photos,
               'price_list', d.price_list, 'price_deal', d.price_deal,
               'off', case when d.price_list > 0 then round(100.0 * (d.price_list - d.price_deal) / d.price_list) end,
               'until', d.until, 'how', d.how) order by d.sort, d.created_at)
             from dgb_deals d where d.room_id = r.id and d.active and d.until >= current_date), '[]'),
    'me', case when me.room_id is null then null else jsonb_build_object('mid', me.mid, 'nick', me.nick, 'role', me.role, 'state', me.state, 'photo', me.photo,
             'call_ok', me.call_ok, 'dm_ok', me.dm_ok, 'notify_all', me.notify_all, 'notify_owner', me.notify_owner, 'is_owner', s.owner_id = auth.uid()) end);
end $$;

create or replace function public.dgb_me_room(p_room uuid, p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me dgb_members := _dgb_member(p_room); e text;
begin
  if me.room_id is null or me.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  if p ? 'nick' and lower(btrim(p->>'nick')) <> lower(me.nick) then
    if me.nick_at > now() - interval '1 day' then return jsonb_build_object('ok', false, 'error', 'nick_daily'); end if;
    e := _dgb_nick_err(p_room, p->>'nick', auth.uid()); if e is not null then return jsonb_build_object('ok', false, 'error', e); end if;
    update dgb_members set nick = btrim(p->>'nick'), nick_at = now() where room_id = p_room and user_id = auth.uid();
  end if;
  update dgb_members set photo = case when p ? 'photo' then left(nullif(p->>'photo', ''), 300) else photo end,
                         call_ok = coalesce((p->>'call_ok')::boolean, call_ok),
                         dm_ok = coalesce((p->>'dm_ok')::boolean, dm_ok),
                         notify_all = coalesce((p->>'notify_all')::boolean, notify_all),
                         notify_owner = coalesce((p->>'notify_owner')::boolean, notify_owner),
                         state = case when (p->>'leave')::boolean then 'left' else state end
  where room_id = p_room and user_id = auth.uid();
  return jsonb_build_object('ok', true);
end $$;

-- ④ 답글이 되는 대화 보내기 · 읽기 ------------------------------------
drop function if exists public.dgb_send(uuid, text, text);
create or replace function public.dgb_send(p_room uuid, p_body text, p_file text default null, p_reply_to bigint default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r dgb_rooms; me dgb_members := _dgb_member(p_room); st text; nid bigint; b text := left(btrim(coalesce(p_body, '')), 2000); rt bigint;
begin
  if me.room_id is null or me.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  select * into r from dgb_rooms where id = p_room; st := _dgb_state(r);
  if st not in ('live', 'trial') then return jsonb_build_object('ok', false, 'error', 'read_only', 'state', st); end if;
  if b = '' and p_file is null then return jsonb_build_object('ok', false, 'error', 'empty'); end if;
  select id into rt from dgb_msgs where id = p_reply_to and room_id = p_room and kind in ('text', 'photo');   -- 답글은 대화 · 사진 글에만
  insert into dgb_msgs (room_id, user_id, kind, body, file_path, warn, reply_to)
  values (p_room, auth.uid(), case when p_file is null then 'text' else 'photo' end, nullif(b, ''), left(p_file, 300), _dgb_money(b), rt)
  returning id into nid;
  update dgb_rooms set last_msg_at = now() where id = p_room;
  return jsonb_build_object('ok', true, 'id', nid, 'warn', _dgb_money(b));
end $$;

create or replace function public.dgb_msgs(p_room uuid, p_before bigint default null, p_limit int default 50)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me dgb_members := _dgb_member(p_room); owner uuid; out jsonb;
begin
  if me.room_id is null or me.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  select s.owner_id into owner from dgb_rooms r join dgb_shops s on s.id = r.shop_id where r.id = p_room;
  select coalesce(jsonb_agg(x order by (x->>'id')::bigint), '[]') into out from (
    select jsonb_build_object('id', m.id, 'kind', m.kind, 'at', m.created_at, 'warn', m.warn, 'hidden', m.hidden,
      'mine', m.user_id = auth.uid(), 'mid', mb.mid,
      'nick', mb.nick, 'photo', mb.photo, 'is_owner', m.user_id is not null and m.user_id = owner, 'founder', mb.role = 'founder',
      'medal_until', (select max(p.ends_at) from dgb_passes p where p.room_id = p_room and p.user_id = m.user_id and not p.as_owner and p.ends_at > now()),
      'body', case when m.hidden then null
                   when m.kind in ('order', 'order_reply') and not o.is_public and auth.uid() <> o.user_id and auth.uid() is distinct from owner then '???'
                   else m.body end,
      'file', case when m.hidden then null else m.file_path end,
      'reply', case when q.id is null then null else jsonb_build_object('id', q.id, 'nick', qm.nick,
                 'body', case when q.hidden then '가려진 글이에요' when q.kind = 'photo' then '사진' else left(q.body, 60) end) end,
      'order', case when o.id is null then null
                    when o.is_public or auth.uid() = o.user_id or auth.uid() = owner
                      then jsonb_build_object('id', o.id, 'masked', false, 'public', o.is_public, 'status', o.status, 'items', o.items, 'extra', o.extra,
                             'pickup', o.pickup, 'want_at', o.want_at, 'note', o.note, 'owner_note', o.owner_note,
                             'by', (select nick from dgb_members where room_id = p_room and user_id = o.user_id))
                    else jsonb_build_object('id', o.id, 'masked', true, 'public', false, 'status', o.status,
                             'by', (select nick from dgb_members where room_id = p_room and user_id = o.user_id)) end) x
    from dgb_msgs m
    left join dgb_members mb on mb.room_id = m.room_id and mb.user_id = m.user_id
    left join dgb_orders o on o.id = m.order_id
    left join dgb_msgs q on q.id = m.reply_to
    left join dgb_members qm on qm.room_id = q.room_id and qm.user_id = q.user_id
    where m.room_id = p_room and (p_before is null or m.id < p_before)
      and (m.user_id is null or not exists (select 1 from dgb_blocks b where b.user_id = auth.uid() and b.blocked_id = m.user_id))
    order by m.id desc limit greatest(1, least(p_limit, 100))) q;
  update dgb_members set last_read = greatest(last_read, coalesce((select max(id) from dgb_msgs where room_id = p_room), 0)) where room_id = p_room and user_id = auth.uid();
  return jsonb_build_object('ok', true, 'msgs', out);
end $$;

-- ⑤ 닉네임 누르기 · 차단 · 신고 ---------------------------------------
create or replace function public.dgb_member_card(p_room uuid, p_mid bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me dgb_members := _dgb_member(p_room); t dgb_members; owner uuid; th dgb_dm_threads; a uuid; b uuid;
begin
  if me.room_id is null or me.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  select * into t from dgb_members where room_id = p_room and mid = p_mid;
  if t.room_id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  select s.owner_id into owner from dgb_rooms r join dgb_shops s on s.id = r.shop_id where r.id = p_room;
  a := least(me.user_id, t.user_id); b := greatest(me.user_id, t.user_id);
  select * into th from dgb_dm_threads where room_id = p_room and u1 = a and u2 = b;
  return jsonb_build_object('ok', true, 'mid', t.mid, 'nick', t.nick, 'photo', t.photo, 'is_me', t.user_id = auth.uid(),
    'is_owner', t.user_id = owner, 'founder', t.role = 'founder', 'in_room', t.state = 'in', 'joined_at', t.joined_at,
    'medal_until', (select max(p.ends_at) from dgb_passes p where p.room_id = p_room and p.user_id = t.user_id and not p.as_owner and p.ends_at > now()),
    'call_ok', t.call_ok and t.state = 'in', 'dm_ok', t.dm_ok and t.state = 'in',
    'blocked', exists (select 1 from dgb_blocks where user_id = auth.uid() and blocked_id = t.user_id),
    'thread', case when th.id is null then null else jsonb_build_object('id', th.id, 'state', th.state, 'starter_me', th.starter = auth.uid()) end);
end $$;

create or replace function public.dgb_block_mid(p_room uuid, p_mid bigint, p_on boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := _dgb_mid_user(p_room, p_mid);
begin
  if auth.uid() is null or u is null or u = auth.uid() then return jsonb_build_object('ok', false, 'error', 'self'); end if;
  if p_on then insert into dgb_blocks (user_id, blocked_id) values (auth.uid(), u) on conflict do nothing;
  else delete from dgb_blocks where user_id = auth.uid() and blocked_id = u; end if;
  return jsonb_build_object('ok', true, 'blocked', p_on);
end $$;

-- 사장님 내보내기도 단골 번호로
create or replace function public.dgb_kick_mid(p_room uuid, p_mid bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := _dgb_mid_user(p_room, p_mid);
begin
  if not _dgb_is_owner(p_room) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if u is null or u = auth.uid() then return jsonb_build_object('ok', false, 'error', 'self'); end if;
  update dgb_members set state = 'kicked' where room_id = p_room and user_id = u;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.dgb_report(p_room uuid, p_target text, p_target_id text, p_reason text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  if p_target not in ('msg', 'user', 'nick', 'photo', 'owner', 'shop', 'dm') then return jsonb_build_object('ok', false, 'error', 'target'); end if;
  if (select count(*) from dgb_reports where reporter = auth.uid() and created_at > now() - interval '1 day') >= 30 then return jsonb_build_object('ok', false, 'error', 'too_many'); end if;
  insert into dgb_reports (room_id, reporter, target, target_id, reason) values (p_room, auth.uid(), p_target, left(p_target_id, 80), left(p_reason, 500));
  return jsonb_build_object('ok', true);
end $$;

-- ⑥ 쪽지 -------------------------------------------------------------
-- 쪽지 보내기: 처음이면 대화를 만들고(수락 기다림), 열린 대화면 이어서. 수락 전에는 먼저 보낸 사람이 한 통만.
create or replace function public.dgb_dm_send(p_room uuid, p_mid bigint, p_body text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me dgb_members := _dgb_member(p_room); t dgb_members; th dgb_dm_threads; a uuid; b uuid; bd text := left(btrim(coalesce(p_body, '')), 1000); nid bigint; st text;
begin
  if me.room_id is null or me.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  select * into t from dgb_members where room_id = p_room and mid = p_mid;
  if t.room_id is null or t.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if t.user_id = auth.uid() then return jsonb_build_object('ok', false, 'error', 'self'); end if;
  if bd = '' then return jsonb_build_object('ok', false, 'error', 'empty'); end if;
  if _dgb_blocked(auth.uid(), t.user_id) then return jsonb_build_object('ok', false, 'error', 'dm_blocked'); end if;
  select _dgb_state(r) into st from dgb_rooms r where r.id = p_room;
  if st = 'closed' then return jsonb_build_object('ok', false, 'error', 'closed'); end if;
  a := least(me.user_id, t.user_id); b := greatest(me.user_id, t.user_id);
  select * into th from dgb_dm_threads where room_id = p_room and u1 = a and u2 = b for update;
  if th.id is null then
    if not t.dm_ok then return jsonb_build_object('ok', false, 'error', 'dm_off'); end if;
    insert into dgb_dm_threads (room_id, u1, u2, starter) values (p_room, a, b, auth.uid()) returning * into th;
  elsif th.state = 'declined' then
    return jsonb_build_object('ok', false, 'error', 'dm_declined');
  elsif th.state = 'pending' then
    if th.starter <> auth.uid() then return jsonb_build_object('ok', false, 'error', 'dm_answer_first'); end if;
    return jsonb_build_object('ok', false, 'error', 'dm_pending');
  end if;
  insert into dgb_dm_msgs (thread_id, user_id, body, warn) values (th.id, auth.uid(), bd, _dgb_money(bd)) returning id into nid;
  update dgb_dm_threads set last_at = now(),
    u1_read = case when u1 = auth.uid() then nid else u1_read end, u2_read = case when u2 = auth.uid() then nid else u2_read end
  where id = th.id;
  return jsonb_build_object('ok', true, 'thread', th.id, 'id', nid, 'state', th.state, 'warn', _dgb_money(bd));
end $$;

-- 열린 대화에서 이어 보내기(쪽지 화면)
create or replace function public.dgb_dm_reply(p_thread bigint, p_body text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare th dgb_dm_threads; other uuid; m bigint;
begin
  select * into th from dgb_dm_threads where id = p_thread and auth.uid() in (u1, u2);
  if th.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  other := case when th.u1 = auth.uid() then th.u2 else th.u1 end;
  select mid into m from dgb_members where room_id = th.room_id and user_id = other;
  return dgb_dm_send(th.room_id, m, p_body);
end $$;

-- 수락 · 거절(받은 사람)
create or replace function public.dgb_dm_answer(p_thread bigint, p_accept boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare th dgb_dm_threads;
begin
  select * into th from dgb_dm_threads where id = p_thread and auth.uid() in (u1, u2) for update;
  if th.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if th.starter = auth.uid() or th.state <> 'pending' then return jsonb_build_object('ok', false, 'error', 'not_allowed'); end if;
  update dgb_dm_threads set state = case when p_accept then 'open' else 'declined' end where id = p_thread;
  return jsonb_build_object('ok', true, 'state', case when p_accept then 'open' else 'declined' end);
end $$;

-- 내 쪽지함
create or replace function public.dgb_dm_list()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x->>'last_at' desc), '[]') from (
    select jsonb_build_object('id', th.id, 'room', th.room_id, 'shop', s.name, 'area', s.area, 'state', th.state,
      'starter_me', th.starter = auth.uid(), 'last_at', th.last_at,
      'nick', om.nick, 'mid', om.mid, 'is_owner', om.user_id = s.owner_id,
      'last', (select case when hidden then '가려진 쪽지' else left(body, 60) end from dgb_dm_msgs where thread_id = th.id order by id desc limit 1),
      'unread', (select count(*) from dgb_dm_msgs d where d.thread_id = th.id and d.user_id <> auth.uid()
                  and d.id > case when th.u1 = auth.uid() then th.u1_read else th.u2_read end)) x
    from dgb_dm_threads th
    join dgb_rooms r on r.id = th.room_id join dgb_shops s on s.id = r.shop_id
    join dgb_members om on om.room_id = th.room_id and om.user_id = case when th.u1 = auth.uid() then th.u2 else th.u1 end
    where auth.uid() in (th.u1, th.u2) and not (th.state = 'declined' and th.starter <> auth.uid())
      and not exists (select 1 from dgb_blocks bl where bl.user_id = auth.uid() and bl.blocked_id = om.user_id)) q $$;

-- 쪽지 읽기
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
    'starter_me', th.starter = auth.uid(), 'nick', other.nick, 'mid', other.mid, 'is_owner', other.user_id = s.owner_id,
    'blocked', exists (select 1 from dgb_blocks where user_id = auth.uid() and blocked_id = other.user_id), 'msgs', out);
end $$;

-- 쪽지 알림 받을 휴대폰(상대 한 명). dangolbang-notify(service_role)가 부릅니다.
create or replace function public.dgb_dm_notify_targets(p_dm bigint, p_user uuid)
returns table (token text, title text, body text, room_id uuid, kind text) language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare d dgb_dm_msgs; th dgb_dm_threads; other uuid; sender text; sname text;
begin
  select * into d from dgb_dm_msgs where id = p_dm;
  if d.id is null or d.user_id is distinct from p_user or d.created_at < now() - interval '2 minutes' then return; end if;
  select * into th from dgb_dm_threads where id = d.thread_id;
  other := case when th.u1 = p_user then th.u2 else th.u1 end;
  if _dgb_blocked(p_user, other) then return; end if;
  select nick into sender from dgb_members where room_id = th.room_id and user_id = p_user;
  select s.name into sname from dgb_rooms r join dgb_shops s on s.id = r.shop_id where r.id = th.room_id;
  return query select p.token,
    case when th.state = 'pending' then '✉️ 새 쪽지 (수락 기다림) · ' || sname else '✉️ ' || coalesce(sender, '') || ' · ' || sname end,
    case when th.state = 'pending' then coalesce(sender, '') || '님이 쪽지를 보냈어요. 열어서 수락하거나 거절해 주세요.' else left(d.body, 80) end,
    th.room_id, 'dm'
  from dgb_push p where p.user_id = other;
end $$;

-- ⑦ 권한 ------------------------------------------------------------
do $$ declare f text; begin
  foreach f in array array['dgb_room(uuid)'] loop
    execute format('revoke all on function public.%s from public', f); execute format('grant execute on function public.%s to anon, authenticated', f); end loop;
  foreach f in array array['dgb_me_room(uuid, jsonb)', 'dgb_send(uuid, text, text, bigint)', 'dgb_msgs(uuid, bigint, integer)', 'dgb_member_card(uuid, bigint)',
                           'dgb_block_mid(uuid, bigint, boolean)', 'dgb_kick_mid(uuid, bigint)', 'dgb_report(uuid, text, text, text)', 'dgb_dm_send(uuid, bigint, text)',
                           'dgb_dm_reply(bigint, text)', 'dgb_dm_answer(bigint, boolean)', 'dgb_dm_list()', 'dgb_dm_msgs(bigint)'] loop
    execute format('revoke all on function public.%s from public', f); execute format('grant execute on function public.%s to authenticated', f); end loop;
  foreach f in array array['_dgb_mid_user(uuid, bigint)', '_dgb_blocked(uuid, uuid)', 'dgb_dm_notify_targets(bigint, uuid)'] loop
    execute format('revoke all on function public.%s from public', f); execute format('grant execute on function public.%s to service_role', f); end loop;
end $$;

select 'dangolbang dm ok' as result, (select count(*) from public.dgb_dm_threads) as threads;
