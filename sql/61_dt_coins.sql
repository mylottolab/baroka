-- =====================================================================
-- 🪙 공중전화 동전 (가상 · 실제 돈 아님) — 단톡방 · 야자타임 · BOSS공화국 (와파 · 폰플러스원 모임방도 같은 서버)
--   2026-12-22 · 가림 서버(qmwaraittiurkynszjts) SQL Editor 에서 Run. 60 다음. 여러 번 돌려도 안전합니다.
--   맨 아래 'dt coins ok' 가 나오면 끝.
--
--   · 사람마다 동전 지갑 하나. 처음 20개(= 1,000원어치 · 동전 하나 50원으로 셈)
--   · ☎ 구내 공중전화로 건 전화가 「받아서 연결」되면 건 사람 동전 1개. 3분이 지날 때마다 1개 더(끝날 때 셈)
--     안 받거나 거절되면 동전은 그대로(돌려받음)
--   · 동전이 0개면 걸 수 없고 「동전 더 받기」(다 썼을 때 하루 한 번 20개) · 방 사람에게 받기 · 부탁하기
--   · 동전 주기: 같은 방 사람끼리 1~100개
--   · 방 저금통: 방 사람 누구나 넣을 수 있음(방 유지비 · 회비처럼). 꺼내기 · 나눠 주기는 방장만
--   · 매달 1일 오전 10시: 지난달 「공중전화 요금 고지서」 알림(dantok-notify 1분 cron 이 함께 보냄)
--   · 🏆 이달의 수다왕: 방마다 지난달 공중전화(연결된 통화)를 가장 많이 건 분을 1일 10시에 방에 발표 · 상으로 동전 10개
--     (같은 수면 먼저 그 수에 닿은 분 · 3통 이상일 때만)
--   실제 결제 · 청구는 전혀 없습니다. 모두 재미용 가상 동전입니다.
-- =====================================================================

create table if not exists public.dt_coin_wallet (
  user_id     uuid primary key,
  coins       int not null default 20 check (coins >= 0),
  refill_at   timestamptz,                     -- 마지막 「동전 더 받기」
  ask_at      timestamptz,                     -- 마지막 「동전 부탁하기」
  created_at  timestamptz not null default now()
);
create table if not exists public.dt_coin_bank (
  room_id  uuid primary key references public.dt_rooms(id) on delete cascade,
  coins    int not null default 0 check (coins >= 0)
);
create table if not exists public.dt_coin_log (
  id         bigserial primary key,
  user_id    uuid not null,
  room_id    uuid,
  kind       text not null check (kind in ('start', 'call', 'extend', 'give', 'got', 'bank_in', 'bank_out', 'bank_give', 'refill', 'king')),
  delta      int not null,
  other      uuid,
  call_id    uuid,
  created_at timestamptz not null default now()
);
alter table public.dt_coin_log drop constraint if exists dt_coin_log_kind_check;
alter table public.dt_coin_log add constraint dt_coin_log_kind_check check (kind in ('start', 'call', 'extend', 'give', 'got', 'bank_in', 'bank_out', 'bank_give', 'refill', 'king'));
create index if not exists dt_coin_log_user_idx on public.dt_coin_log (user_id, created_at desc);
create index if not exists dt_coin_log_room_idx on public.dt_coin_log (room_id, created_at desc);
create table if not exists public.dt_coin_bill_sent (
  user_id uuid not null,
  month   date not null,
  sent_at timestamptz not null default now(),
  primary key (user_id, month)
);
alter table public.dt_coin_wallet    enable row level security;
alter table public.dt_coin_bank      enable row level security;
alter table public.dt_coin_log       enable row level security;
alter table public.dt_coin_bill_sent enable row level security;
revoke all on public.dt_coin_wallet, public.dt_coin_bank, public.dt_coin_log, public.dt_coin_bill_sent from anon, authenticated;
grant all on public.dt_coin_wallet, public.dt_coin_bank, public.dt_coin_log, public.dt_coin_bill_sent to service_role;
grant usage, select on sequence public.dt_coin_log_id_seq to service_role;

-- 지갑 (없으면 20개로 만들고 「처음 받은 동전」 기록)
create or replace function public._dt_coin_w(p_user uuid) returns public.dt_coin_wallet
language plpgsql security definer set search_path = public as $$
declare w dt_coin_wallet;
begin
  select * into w from dt_coin_wallet where user_id = p_user;
  if w.user_id is null then
    insert into dt_coin_wallet (user_id) values (p_user) on conflict do nothing;
    if found then insert into dt_coin_log (user_id, kind, delta) values (p_user, 'start', 20); end if;
    select * into w from dt_coin_wallet where user_id = p_user;
  end if;
  return w;
end $$;
revoke all on function public._dt_coin_w(uuid) from public, anon, authenticated;

create or replace function public._dt_in(p_room uuid, p_user uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from dt_members where room_id = p_room and user_id = p_user and state = 'in') $$;
revoke all on function public._dt_in(uuid, uuid) from public, anon, authenticated;

-- ☎ 전화: 걸 때 동전 확인 · 연결되면 1개 · 3분마다 1개 더(끝날 때)
create or replace function public._dt_coin_call_ins() returns trigger language plpgsql security definer set search_path = public as $$
declare w dt_coin_wallet;
begin
  w := _dt_coin_w(new.caller);
  if w.coins < 1 then raise exception 'no_coin' using hint = '동전이 모자라요'; end if;
  return new;
end $$;
drop trigger if exists dt_coin_call_ins on public.dt_call_sess;
create trigger dt_coin_call_ins before insert on public.dt_call_sess for each row execute function public._dt_coin_call_ins();

create or replace function public._dt_coin_call_upd() returns trigger language plpgsql security definer set search_path = public as $$
declare n int; have int;
begin
  -- 받아서 연결됨 → 1개
  if old.state = 'ring' and new.state = 'live' then
    update dt_coin_wallet set coins = greatest(0, coins - 1) where user_id = new.caller;
    insert into dt_coin_log (user_id, room_id, kind, delta, other, call_id) values (new.caller, new.room_id, 'call', -1, new.callee, new.id);
  end if;
  -- 끝남 → 3분이 지날 때마다 1개 더 (가진 만큼만)
  if old.state = 'live' and new.state = 'done' and coalesce(new.secs, 0) > 180 then
    n := ceil(new.secs / 180.0)::int - 1;
    select coins into have from dt_coin_wallet where user_id = new.caller for update;
    n := least(n, coalesce(have, 0));
    if n > 0 then
      update dt_coin_wallet set coins = coins - n where user_id = new.caller;
      insert into dt_coin_log (user_id, room_id, kind, delta, other, call_id) values (new.caller, new.room_id, 'extend', -n, new.callee, new.id);
    end if;
  end if;
  return null;
end $$;
drop trigger if exists dt_coin_call_upd on public.dt_call_sess;
create trigger dt_coin_call_upd after update of state on public.dt_call_sess for each row execute function public._dt_coin_call_upd();

-- 🪙 내 동전 · 이 방 저금통 · 이번 달
create or replace function public.dt_coin_me(p_room uuid default null)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare u uuid := auth.uid(); w dt_coin_wallet; m0 timestamptz := date_trunc('month', now() at time zone 'Asia/Seoul') at time zone 'Asia/Seoul';
begin
  if u is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  w := _dt_coin_w(u);
  return jsonb_build_object('ok', true, 'coins', w.coins,
    'bank', case when p_room is not null and _dt_in(p_room, u) then coalesce((select coins from dt_coin_bank where room_id = p_room), 0) end,
    'owner', case when p_room is not null then exists (select 1 from dt_rooms where id = p_room and owner_id = u) end,
    'month_calls', (select count(*) from dt_coin_log where user_id = u and kind = 'call' and created_at >= m0),
    'month_used', (select coalesce(-sum(delta), 0) from dt_coin_log where user_id = u and kind in ('call', 'extend') and created_at >= m0),
    'can_refill', w.coins = 0 and (w.refill_at is null or w.refill_at < now() - interval '20 hours'),
    'refill_after', case when w.coins = 0 and w.refill_at >= now() - interval '20 hours' then w.refill_at + interval '20 hours' end);
end $$;
grant execute on function public.dt_coin_me(uuid) to authenticated;

-- 동전 더 받기: 다 썼을 때 · 하루 한 번 20개
create or replace function public.dt_coin_refill()
returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid(); w dt_coin_wallet;
begin
  if u is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  w := _dt_coin_w(u);
  if w.coins > 0 then return jsonb_build_object('ok', false, 'error', 'still_have', 'coins', w.coins); end if;
  if w.refill_at >= now() - interval '20 hours' then return jsonb_build_object('ok', false, 'error', 'wait', 'after', w.refill_at + interval '20 hours'); end if;
  update dt_coin_wallet set coins = coins + 20, refill_at = now() where user_id = u;
  insert into dt_coin_log (user_id, kind, delta) values (u, 'refill', 20);
  return jsonb_build_object('ok', true, 'coins', 20);
end $$;
grant execute on function public.dt_coin_refill() to authenticated;

-- 동전 주기 (같은 방 사람에게)
create or replace function public.dt_coin_give(p_room uuid, p_to uuid, p_n int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid(); w dt_coin_wallet; a text; b text;
begin
  if u is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  if p_n is null or p_n < 1 or p_n > 100 then return jsonb_build_object('ok', false, 'error', 'bad_n'); end if;
  if p_to = u or not _dt_in(p_room, u) or not _dt_in(p_room, p_to) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  perform _dt_coin_w(p_to);
  select * into w from dt_coin_wallet where user_id = u for update;
  if w.user_id is null then w := _dt_coin_w(u); end if;
  if w.coins < p_n then return jsonb_build_object('ok', false, 'error', 'short', 'coins', w.coins); end if;
  update dt_coin_wallet set coins = coins - p_n where user_id = u;
  update dt_coin_wallet set coins = coins + p_n where user_id = p_to;
  insert into dt_coin_log (user_id, room_id, kind, delta, other) values (u, p_room, 'give', -p_n, p_to), (p_to, p_room, 'got', p_n, u);
  select nick into a from dt_members where room_id = p_room and user_id = u;
  select nick into b from dt_members where room_id = p_room and user_id = p_to;
  perform _dt_sys(p_room, '🪙 ' || a || '님이 ' || b || '님께 공중전화 동전 ' || p_n || '개를 줬어요. 짤랑!');
  return jsonb_build_object('ok', true, 'coins', w.coins - p_n);
end $$;
grant execute on function public.dt_coin_give(uuid, uuid, int) to authenticated;

-- 방 저금통에 넣기 (방 사람 누구나)
create or replace function public.dt_coin_bank_put(p_room uuid, p_n int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid(); w dt_coin_wallet; a text; t int;
begin
  if u is null or not _dt_in(p_room, u) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  if p_n is null or p_n < 1 or p_n > 100 then return jsonb_build_object('ok', false, 'error', 'bad_n'); end if;
  perform _dt_coin_w(u);
  select * into w from dt_coin_wallet where user_id = u for update;
  if w.coins < p_n then return jsonb_build_object('ok', false, 'error', 'short', 'coins', w.coins); end if;
  update dt_coin_wallet set coins = coins - p_n where user_id = u;
  insert into dt_coin_bank (room_id, coins) values (p_room, p_n) on conflict (room_id) do update set coins = dt_coin_bank.coins + p_n returning coins into t;
  insert into dt_coin_log (user_id, room_id, kind, delta) values (u, p_room, 'bank_in', -p_n);
  select nick into a from dt_members where room_id = p_room and user_id = u;
  perform _dt_sys(p_room, '🐷 ' || a || '님이 방 저금통에 동전 ' || p_n || '개를 넣었어요. (저금통 ' || t || '개)');
  return jsonb_build_object('ok', true, 'coins', w.coins - p_n, 'bank', t);
end $$;
grant execute on function public.dt_coin_bank_put(uuid, int) to authenticated;

-- 방 저금통에서 꺼내기 · 나눠 주기 (방장만 · p_to 가 비면 방장 본인)
create or replace function public.dt_coin_bank_take(p_room uuid, p_n int, p_to uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid(); t uuid := coalesce(p_to, auth.uid()); have int; a text; b text;
begin
  if u is null or not exists (select 1 from dt_rooms where id = p_room and owner_id = u) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if p_n is null or p_n < 1 or p_n > 1000 then return jsonb_build_object('ok', false, 'error', 'bad_n'); end if;
  if not _dt_in(p_room, t) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  select coins into have from dt_coin_bank where room_id = p_room for update;
  if coalesce(have, 0) < p_n then return jsonb_build_object('ok', false, 'error', 'bank_short', 'bank', coalesce(have, 0)); end if;
  perform _dt_coin_w(t);
  update dt_coin_bank set coins = coins - p_n where room_id = p_room;
  update dt_coin_wallet set coins = coins + p_n where user_id = t;
  insert into dt_coin_log (user_id, room_id, kind, delta, other) values (t, p_room, case when t = u then 'bank_out' else 'bank_give' end, p_n, u);
  select nick into a from dt_members where room_id = p_room and user_id = u;
  select nick into b from dt_members where room_id = p_room and user_id = t;
  perform _dt_sys(p_room, case when t = u then '🐷 방장 ' || a || '님이 저금통에서 동전 ' || p_n || '개를 꺼냈어요. (방 유지비로 써요)'
                               else '🐷 방장 ' || a || '님이 저금통에서 ' || b || '님께 동전 ' || p_n || '개를 나눠 줬어요.' end
                          || ' 남은 저금통 ' || (have - p_n) || '개');
  return jsonb_build_object('ok', true, 'bank', have - p_n);
end $$;
grant execute on function public.dt_coin_bank_take(uuid, int, uuid) to authenticated;

-- 동전 부탁하기 (동전이 0개일 때 · 한 시간에 한 번 · 방에 글로)
create or replace function public.dt_coin_ask(p_room uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid(); w dt_coin_wallet; a text;
begin
  if u is null or not _dt_in(p_room, u) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  w := _dt_coin_w(u);
  if w.coins > 2 then return jsonb_build_object('ok', false, 'error', 'still_have', 'coins', w.coins); end if;
  if w.ask_at > now() - interval '1 hour' then return jsonb_build_object('ok', false, 'error', 'wait'); end if;
  update dt_coin_wallet set ask_at = now() where user_id = u;
  select nick into a from dt_members where room_id = p_room and user_id = u;
  perform _dt_sys(p_room, '🪙 ' || a || '님의 공중전화 동전이 다 떨어졌어요. 동전 좀 빌려주실 분? (☎ 공중전화 → 🪙 동전 → 주기)');
  return jsonb_build_object('ok', true);
end $$;
grant execute on function public.dt_coin_ask(uuid) to authenticated;

-- 방 사람 목록 (동전 주기 고르기용)
create or replace function public.dt_coin_people(p_room uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select case when not _dt_in(p_room, auth.uid()) then '[]'::jsonb else
    coalesce((select jsonb_agg(jsonb_build_object('uid', m.user_id, 'nick', m.nick, 'ext', m.ext, 'owner', m.role = 'owner') order by m.ext nulls last, m.nick)
                from dt_members m where m.room_id = p_room and m.state = 'in' and m.user_id <> auth.uid()), '[]'::jsonb) end $$;
grant execute on function public.dt_coin_people(uuid) to authenticated;

-- 📮 고지서 (p_month: 그달 아무 날 · 비우면 지난달)
create or replace function public.dt_coin_bill(p_month date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare u uuid := auth.uid(); m date; a timestamptz; b timestamptz;
begin
  if u is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  m := date_trunc('month', coalesce(p_month, ((now() at time zone 'Asia/Seoul') - interval '1 month')::date))::date;
  a := m::timestamp at time zone 'Asia/Seoul'; b := (m + interval '1 month')::timestamp at time zone 'Asia/Seoul';
  return jsonb_build_object('ok', true, 'month', m,
    'calls', (select count(*) from dt_coin_log where user_id = u and kind = 'call' and created_at >= a and created_at < b),
    'used', (select coalesce(-sum(delta), 0) from dt_coin_log where user_id = u and kind in ('call', 'extend') and created_at >= a and created_at < b),
    'given', (select coalesce(-sum(delta), 0) from dt_coin_log where user_id = u and kind in ('give', 'bank_in') and created_at >= a and created_at < b),
    'got', (select coalesce(sum(delta), 0) from dt_coin_log where user_id = u and kind in ('got', 'bank_out', 'bank_give', 'refill', 'start', 'king') and created_at >= a and created_at < b),
    'coins', (select coins from dt_coin_wallet where user_id = u),
    'rows', coalesce((select jsonb_agg(x order by x.at) from (
        select l.created_at as at, l.kind, l.delta, r.name as room, (select nick from dt_members where room_id = l.room_id and user_id = l.other) as who
          from dt_coin_log l left join dt_rooms r on r.id = l.room_id
         where l.user_id = u and l.created_at >= a and l.created_at < b and l.kind <> 'start'
         order by l.created_at limit 300) x), '[]'::jsonb),
    'kings', coalesce((select jsonb_agg(jsonb_build_object('room', rr.name, 'calls', k.calls)) from dt_coin_king_sent k join dt_rooms rr on rr.id = k.room_id
                        where k.king = u and k.month = m), '[]'::jsonb),
    'top', (select jsonb_build_object('room', r.name, 'calls', count(*)) from dt_coin_log l join dt_rooms r on r.id = l.room_id
             where l.user_id = u and l.kind = 'call' and l.created_at >= a and l.created_at < b group by r.name order by count(*) desc limit 1));
end $$;
grant execute on function public.dt_coin_bill(date) to authenticated;

-- 매달 1일 10시(서울) 뒤 첫 cron: 지난달 공중전화를 쓴 분들께 고지서 알림 대상 (한 사람 한 달 한 번)
create or replace function public.dt_coin_bill_targets()
returns table (user_id uuid, token text, title text, body text)
language plpgsql security definer set search_path = public as $$
declare m date := date_trunc('month', ((now() at time zone 'Asia/Seoul') - interval '1 month')::date)::date;
        a timestamptz; b timestamptz;
begin
  if extract(day from now() at time zone 'Asia/Seoul') <> 1 or extract(hour from now() at time zone 'Asia/Seoul') < 10 then return; end if;
  a := m::timestamp at time zone 'Asia/Seoul'; b := (m + interval '1 month')::timestamp at time zone 'Asia/Seoul';
  return query
  with s as (
    select l.user_id, count(*) filter (where l.kind = 'call') as calls, coalesce(-sum(l.delta) filter (where l.kind in ('call', 'extend')), 0) as used
      from dt_coin_log l
     where l.created_at >= a and l.created_at < b and l.kind in ('call', 'extend')
       and not exists (select 1 from dt_coin_bill_sent x where x.user_id = l.user_id and x.month = m)
     group by l.user_id limit 500),
  ins as (insert into dt_coin_bill_sent (user_id, month) select s.user_id, m from s on conflict do nothing returning dt_coin_bill_sent.user_id)
  select s.user_id, p.token,
         '📮 ' || extract(month from m)::int || '월 공중전화 요금 고지서',
         s.calls || '통화 · ' || to_char(s.used * 50, 'FM999,999,990') || '원 (동전 ' || s.used || '개로 이미 냈어요) · 눌러서 내역 보기'
    from s join ins on ins.user_id = s.user_id left join dt_push p on p.user_id = s.user_id;
end $$;
revoke all on function public.dt_coin_bill_targets() from public, anon, authenticated;
grant execute on function public.dt_coin_bill_targets() to service_role;


-- 🏆 이달의 수다왕 — 방 순위 (p_month 비우면 이번 달 · 지금까지)
create table if not exists public.dt_coin_king_sent (
  room_id uuid not null,
  month   date not null,
  king    uuid,
  calls   int,
  sent_at timestamptz not null default now(),
  primary key (room_id, month)
);
alter table public.dt_coin_king_sent enable row level security;
revoke all on public.dt_coin_king_sent from anon, authenticated;
grant all on public.dt_coin_king_sent to service_role;

create or replace function public.dt_coin_rank(p_room uuid, p_month date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare m date := date_trunc('month', coalesce(p_month, (now() at time zone 'Asia/Seoul')::date))::date; a timestamptz; b timestamptz;
begin
  if not _dt_in(p_room, auth.uid()) then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  a := m::timestamp at time zone 'Asia/Seoul'; b := (m + interval '1 month')::timestamp at time zone 'Asia/Seoul';
  return jsonb_build_object('ok', true, 'month', m,
    'top', coalesce((select jsonb_agg(jsonb_build_object('nick', x.nick, 'calls', x.n, 'me', x.user_id = auth.uid()) order by x.n desc, x.last_at)
       from (select l.user_id, mm.nick, count(*) as n, max(l.created_at) as last_at
               from dt_coin_log l join dt_members mm on mm.room_id = l.room_id and mm.user_id = l.user_id
              where l.room_id = p_room and l.kind = 'call' and l.created_at >= a and l.created_at < b
              group by l.user_id, mm.nick order by count(*) desc, max(l.created_at) limit 3) x), '[]'::jsonb),
    'last', (select jsonb_build_object('nick', (select nick from dt_members where room_id = p_room and user_id = k.king), 'calls', k.calls, 'month', k.month)
               from dt_coin_king_sent k where k.room_id = p_room and k.king is not null order by k.month desc limit 1));
end $$;
grant execute on function public.dt_coin_rank(uuid, date) to authenticated;

-- 1일 10시 뒤 첫 cron: 방마다 지난달 수다왕 발표 + 동전 10개 (방 · 달마다 한 번)
create or replace function public.dt_coin_king_post()
returns int language plpgsql security definer set search_path = public as $$
declare m date := date_trunc('month', ((now() at time zone 'Asia/Seoul') - interval '1 month')::date)::date;
        a timestamptz; b timestamptz; r record; n int := 0;
begin
  if extract(day from now() at time zone 'Asia/Seoul') <> 1 or extract(hour from now() at time zone 'Asia/Seoul') < 10 then return 0; end if;
  a := m::timestamp at time zone 'Asia/Seoul'; b := (m + interval '1 month')::timestamp at time zone 'Asia/Seoul';
  for r in
    select distinct on (x.room_id) x.room_id, x.user_id, x.calls
      from (select l.room_id, l.user_id, count(*) as calls, max(l.created_at) as last_at
              from dt_coin_log l
             where l.kind = 'call' and l.room_id is not null and l.created_at >= a and l.created_at < b
             group by l.room_id, l.user_id) x
      join dt_rooms rr on rr.id = x.room_id and rr.status = 'active'
     where x.calls >= 3
       and not exists (select 1 from dt_coin_king_sent k where k.room_id = x.room_id and k.month = m)
     order by x.room_id, x.calls desc, x.last_at
     limit 300
  loop
    insert into dt_coin_king_sent (room_id, month, king, calls) values (r.room_id, m, r.user_id, r.calls) on conflict do nothing;
    if not found then continue; end if;
    if _dt_in(r.room_id, r.user_id) then
      perform _dt_coin_w(r.user_id);
      update dt_coin_wallet set coins = coins + 10 where user_id = r.user_id;
      insert into dt_coin_log (user_id, room_id, kind, delta) values (r.user_id, r.room_id, 'king', 10);
    end if;
    perform _dt_sys(r.room_id, '🏆 ' || extract(month from m)::int || '월 이달의 수다왕: ' ||
      coalesce((select nick from dt_members where room_id = r.room_id and user_id = r.user_id), '누군가') ||
      '님! 공중전화 ' || r.calls || '통 · 상으로 동전 10개를 드렸어요. 짤랑짤랑! 👏');
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function public.dt_coin_king_post() from public, anon, authenticated;
grant execute on function public.dt_coin_king_post() to service_role;

select 'dt coins ok' as result,
       to_regclass('public.dt_coin_wallet') is not null as wallet_ok,
       (select count(*) from pg_trigger where tgname in ('dt_coin_call_ins', 'dt_coin_call_upd')) as triggers;
