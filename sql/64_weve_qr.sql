-- =====================================================================
-- 64 · 위브 QR (가림 서버)  2026-12-22
--   장소 · 자리 · 물건에 붙인 QR(또는 8자리 접근코드)로 누가 연락하면
--   위브(AI 비서)가 그 QR에 맞춘 응답으로 먼저 받고, 주인은 실시간 자막을 보다가 「내가 받기」로 가로챕니다.
--   · QR 값 = https://aliascall.com/q.html?c=<접근코드 8자리>  → 스티커에 같은 코드를 숫자로 함께 인쇄
--   · 비용 = 「위브 QR 이용권」(초 단위 지갑). 다 쓰면 위브 없이 예전처럼 주인에게 바로 연결
--   · 서버 함수 weve-qr 이 열기 · 시간 빼기 · 닫기를 부릅니다(service_role 전용 함수들)
--   ⚠ 여러 번 돌려도 안전합니다.
-- =====================================================================

-- ── 상품 (값은 이 표 한 곳에서 바꿉니다 · 스토어 상품 번호 = aliascall_<code>) ──
create table if not exists public.weveqr_products (
  code      text primary key,
  seconds   int  not null,
  price_krw int  not null,
  active    boolean not null default true
);
insert into public.weveqr_products(code, seconds, price_krw) values
  ('weveqr30', 1800, 6600),
  ('weveqr60', 3600, 12100)
on conflict (code) do nothing;
alter table public.weveqr_products enable row level security;
drop policy if exists weveqr_products_read on public.weveqr_products;
create policy weveqr_products_read on public.weveqr_products for select using (active);
grant select on public.weveqr_products to anon, authenticated;

-- ── 지갑 · 기록 ──
create table if not exists public.weveqr_wallet (
  user_id      uuid primary key,
  seconds_left int  not null default 0,
  updated_at   timestamptz not null default now()
);
alter table public.weveqr_wallet enable row level security;
revoke all on public.weveqr_wallet from anon, authenticated;

create table if not exists public.weveqr_ledger (
  id        bigserial primary key,
  user_id   uuid not null,
  delta_sec int  not null,
  kind      text not null check (kind in ('buy', 'use', 'gift', 'refund', 'fix')),
  ref       text unique,
  note      text,
  at        timestamptz not null default now()
);
create index if not exists weveqr_ledger_user on public.weveqr_ledger(user_id, at desc);
alter table public.weveqr_ledger enable row level security;
revoke all on public.weveqr_ledger from anon, authenticated;

-- ── QR(등록물)마다 위브 설정 · 접근코드 ──
create table if not exists public.weveqr_cards (
  registration_id uuid primary key references public.registrations(id) on delete cascade,
  user_id    uuid not null,
  code       text not null unique check (code ~ '^[0-9]{8}$'),
  ai_on      boolean not null default true,
  preset     text not null default 'custom',
  place      text,             -- 주인이 붙인 이름(예: 현관, 101호 앞 자전거) · 연락하는 사람에게도 보임
  greet      text,             -- 위브 첫마디(고지 문구 뒤)
  tell       text,             -- 알려 줄 것
  ask        text,             -- 물어볼 것
  finish     text,             -- 마무리
  quiet_from smallint check (quiet_from between 0 and 23),   -- 이 시간대엔 알림 없이 위브만 응대(예: 22 ~ 7)
  quiet_to   smallint check (quiet_to between 0 and 23),
  paused     boolean not null default false,                  -- 잠시 멈춤(QR 찍어도 「지금은 연결되지 않아요」)
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists weveqr_cards_user on public.weveqr_cards(user_id);
alter table public.weveqr_cards enable row level security;
drop policy if exists weveqr_cards_own on public.weveqr_cards;
create policy weveqr_cards_own on public.weveqr_cards for select using (user_id = auth.uid());
grant select on public.weveqr_cards to authenticated;

-- ── 위브 응대 한 판 ──
create table if not exists public.weveqr_sessions (
  id              uuid primary key default gen_random_uuid(),
  registration_id uuid not null,
  user_id         uuid not null,
  finder          text,
  state           text not null default 'ai' check (state in ('ai', 'owner', 'done')),
  notify          boolean not null default true,
  started_at      timestamptz not null default now(),
  last_beat       timestamptz not null default now(),
  used_sec        int not null default 0,
  takeover_at     timestamptz,
  ended_at        timestamptz,
  end_reason      text,
  transcript      jsonb not null default '[]'::jsonb,
  summary         text,
  flags           text[] not null default '{}',
  seen_at         timestamptz
);
create index if not exists weveqr_sessions_user on public.weveqr_sessions(user_id, started_at desc);
create index if not exists weveqr_sessions_reg  on public.weveqr_sessions(registration_id, started_at desc);
alter table public.weveqr_sessions enable row level security;
drop policy if exists weveqr_sessions_own on public.weveqr_sessions;
create policy weveqr_sessions_own on public.weveqr_sessions for select using (user_id = auth.uid());
grant select on public.weveqr_sessions to authenticated;
do $$ begin
  alter publication supabase_realtime add table public.weveqr_sessions;
exception when duplicate_object then null; when undefined_object then null; end $$;

-- ── 내부: 시간 빼기 ──
create or replace function public._weveqr_charge(p_sid uuid, p_close boolean, p_reason text)
returns int language plpgsql security definer set search_path = public as $$
declare s weveqr_sessions; v_sec int; v_left int;
begin
  select * into s from weveqr_sessions where id = p_sid for update;
  if not found or s.ended_at is not null then return null; end if;
  -- 위브가 응대하는 동안만 셉니다(주인이 가로챈 뒤엔 일반 가림콜 통화)
  v_sec := case when s.state = 'ai' then least(greatest(ceil(extract(epoch from now() - s.last_beat))::int, 0), 30) else 0 end;
  if v_sec > 0 then
    insert into weveqr_wallet(user_id, seconds_left) values (s.user_id, 0) on conflict (user_id) do nothing;
    update weveqr_wallet set seconds_left = greatest(seconds_left - v_sec, 0), updated_at = now() where user_id = s.user_id
      returning seconds_left into v_left;
    insert into weveqr_ledger(user_id, delta_sec, kind, ref, note) values (s.user_id, -v_sec, 'use', null, 'session ' || p_sid);
  else
    select seconds_left into v_left from weveqr_wallet where user_id = s.user_id;
  end if;
  update weveqr_sessions set used_sec = used_sec + v_sec, last_beat = now(),
         ended_at = case when p_close then now() else ended_at end,
         end_reason = case when p_close then p_reason else end_reason end,
         state = case when p_close then 'done' else state end
   where id = p_sid;
  return coalesce(v_left, 0);
end $$;
revoke all on function public._weveqr_charge(uuid, boolean, text) from public, anon, authenticated;

-- ── 내부: 새 접근코드 ──
create or replace function public._weveqr_newcode() returns text language plpgsql as $$
declare c text; i int := 0;
begin
  loop
    c := lpad((floor(random() * 100000000))::bigint::text, 8, '0');
    exit when c !~ '^(\d)\1{7}$' and not exists (select 1 from weveqr_cards where code = c);
    i := i + 1; if i > 50 then raise exception 'code_gen'; end if;
  end loop;
  return c;
end $$;

-- ── 주인: 내 QR 목록 · 남은 시간 · 상품 ──
create or replace function public.weveqr_mine() returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid();
begin
  if u is null then return jsonb_build_object('ok', false, 'error', 'not_logged_in'); end if;
  return jsonb_build_object('ok', true,
    'seconds_left', coalesce((select seconds_left from weveqr_wallet where user_id = u), 0),
    'products', coalesce((select jsonb_agg(jsonb_build_object('code', code, 'seconds', seconds, 'price_krw', price_krw) order by seconds) from weveqr_products where active), '[]'::jsonb),
    'items', coalesce((select jsonb_agg(jsonb_build_object(
        'registration_id', r.id, 'category', r.category, 'title', r.title, 'search_key', r.search_key, 'token', r.qr_code_token,
        'card', case when c.registration_id is null then null else jsonb_build_object(
          'code', c.code, 'ai_on', c.ai_on, 'preset', c.preset, 'place', c.place, 'greet', c.greet, 'tell', c.tell,
          'ask', c.ask, 'finish', c.finish, 'quiet_from', c.quiet_from, 'quiet_to', c.quiet_to, 'paused', c.paused) end,
        'recent', (select count(*) from weveqr_sessions s where s.registration_id = r.id and s.started_at > now() - interval '30 days'))
        order by r.created_at desc)
      from registrations r left join weveqr_cards c on c.registration_id = r.id
      where r.user_id = u and r.status = 'active'), '[]'::jsonb));
end $$;
grant execute on function public.weveqr_mine() to authenticated;

-- ── 주인: 위브 설정 저장(처음이면 접근코드 발급) ──
create or replace function public.weveqr_save(p_reg uuid, p_ai_on boolean, p_preset text, p_place text,
  p_greet text, p_tell text, p_ask text, p_finish text, p_quiet_from int, p_quiet_to int, p_paused boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid(); v_code text;
begin
  if u is null then return jsonb_build_object('ok', false, 'error', 'not_logged_in'); end if;
  if not exists (select 1 from registrations where id = p_reg and user_id = u and status = 'active') then
    return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  insert into weveqr_cards(registration_id, user_id, code, ai_on, preset, place, greet, tell, ask, finish, quiet_from, quiet_to, paused)
  values (p_reg, u, _weveqr_newcode(), coalesce(p_ai_on, true), coalesce(nullif(p_preset, ''), 'custom'),
          left(p_place, 40), left(p_greet, 300), left(p_tell, 600), left(p_ask, 400), left(p_finish, 300),
          p_quiet_from, p_quiet_to, coalesce(p_paused, false))
  on conflict (registration_id) do update set
    ai_on = excluded.ai_on, preset = excluded.preset, place = excluded.place, greet = excluded.greet, tell = excluded.tell,
    ask = excluded.ask, finish = excluded.finish, quiet_from = excluded.quiet_from, quiet_to = excluded.quiet_to,
    paused = excluded.paused, updated_at = now()
  returning code into v_code;
  return jsonb_build_object('ok', true, 'code', v_code);
end $$;
grant execute on function public.weveqr_save(uuid, boolean, text, text, text, text, text, text, int, int, boolean) to authenticated;

-- ── 주인: 스티커를 잃어버렸을 때 새 코드(예전 코드는 바로 꺼짐) ──
create or replace function public.weveqr_newcode(p_reg uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid(); v_code text;
begin
  update weveqr_cards set code = _weveqr_newcode(), updated_at = now()
   where registration_id = p_reg and user_id = u returning code into v_code;
  if v_code is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  return jsonb_build_object('ok', true, 'code', v_code);
end $$;
grant execute on function public.weveqr_newcode(uuid) to authenticated;

-- ── 누구나: 접근코드 → 연락할 곳(잔액 등 주인 정보는 주지 않음) ──
create or replace function public.weveqr_resolve(p_code text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c weveqr_cards; r registrations; v_code text := regexp_replace(coalesce(p_code, ''), '\D', '', 'g');
begin
  if length(v_code) <> 8 then return jsonb_build_object('ok', false, 'error', 'bad_code'); end if;
  select * into c from weveqr_cards where code = v_code;
  if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  select * into r from registrations where id = c.registration_id and status = 'active';
  if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  return jsonb_build_object('ok', true, 'registration_id', r.id, 'token', r.qr_code_token, 'category', r.category,
    'place', c.place, 'preset', c.preset, 'paused', c.paused,
    'ai', (c.ai_on and not c.paused and coalesce((select seconds_left from weveqr_wallet where user_id = c.user_id), 0) >= 20));
end $$;
grant execute on function public.weveqr_resolve(text) to anon, authenticated;

-- ── 서버 함수 전용: 위브 응대 열기 ──
create or replace function public.weveqr_open(p_code text, p_finder text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c weveqr_cards; v_left int; v_sid uuid; v_hour int := extract(hour from now() at time zone 'Asia/Seoul');
        v_quiet boolean := false;
begin
  select * into c from weveqr_cards where code = regexp_replace(coalesce(p_code, ''), '\D', '', 'g');
  if not found or not exists (select 1 from registrations where id = c.registration_id and status = 'active') then
    return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if c.paused then return jsonb_build_object('ok', false, 'error', 'paused'); end if;
  if not c.ai_on then return jsonb_build_object('ok', false, 'error', 'ai_off'); end if;
  select seconds_left into v_left from weveqr_wallet where user_id = c.user_id;
  if coalesce(v_left, 0) < 20 then return jsonb_build_object('ok', false, 'error', 'no_balance'); end if;
  -- 장난 막기: 이 QR 1시간 12번 · 같은 사람 1시간 4번
  if (select count(*) from weveqr_sessions where registration_id = c.registration_id and started_at > now() - interval '1 hour') >= 12
     or (p_finder is not null and (select count(*) from weveqr_sessions where finder = p_finder and started_at > now() - interval '1 hour') >= 4) then
    return jsonb_build_object('ok', false, 'error', 'too_many'); end if;
  -- 멈춘 응대 정리
  update weveqr_sessions set state = 'done', ended_at = now(), end_reason = 'stale'
   where registration_id = c.registration_id and ended_at is null and last_beat < now() - interval '90 seconds';
  if c.quiet_from is not null and c.quiet_to is not null then
    v_quiet := case when c.quiet_from <= c.quiet_to then v_hour >= c.quiet_from and v_hour < c.quiet_to
                    else v_hour >= c.quiet_from or v_hour < c.quiet_to end;
  end if;
  insert into weveqr_sessions(registration_id, user_id, finder, notify) values (c.registration_id, c.user_id, left(p_finder, 64), not v_quiet)
  returning id into v_sid;
  return jsonb_build_object('ok', true, 'session_id', v_sid, 'user_id', c.user_id, 'registration_id', c.registration_id,
    'seconds_left', v_left, 'notify', not v_quiet,
    'category', (select category from registrations where id = c.registration_id),
    'place', c.place, 'preset', c.preset, 'greet', c.greet, 'tell', c.tell, 'ask', c.ask, 'finish', c.finish);
end $$;
revoke all on function public.weveqr_open(text, text) from public, anon, authenticated;

-- ── 서버 함수 전용: 20초마다 ──
create or replace function public.weveqr_beat(p_sid uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_left int; s weveqr_sessions;
begin
  v_left := _weveqr_charge(p_sid, false, null);
  select * into s from weveqr_sessions where id = p_sid;
  if v_left is null then return jsonb_build_object('ok', false, 'error', 'ended', 'state', s.state); end if;
  if v_left <= 0 and s.state = 'ai' then
    perform _weveqr_charge(p_sid, true, 'no_balance');
    return jsonb_build_object('ok', false, 'error', 'no_balance');
  end if;
  return jsonb_build_object('ok', true, 'state', s.state, 'seconds_left', v_left);
end $$;
revoke all on function public.weveqr_beat(uuid) from public, anon, authenticated;

-- ── 서버 함수 전용: 대화 한 줄 덧붙이기(주인 화면이 실시간으로 봄) ──
create or replace function public.weveqr_line(p_sid uuid, p_who text, p_text text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  update weveqr_sessions
     set transcript = case when jsonb_array_length(transcript) >= 200 then transcript
                           else transcript || jsonb_build_array(jsonb_build_object('r', case when p_who = 'ai' then 'ai' else 'caller' end,
                                                                                  't', left(p_text, 500), 'at', now())) end
   where id = p_sid and ended_at is null;
  return jsonb_build_object('ok', found);
end $$;
revoke all on function public.weveqr_line(uuid, text, text) from public, anon, authenticated;

-- ── 서버 함수 전용: 닫기(요약 · 표시 저장) ──
create or replace function public.weveqr_close(p_sid uuid, p_reason text, p_summary text, p_flags text[]) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_left int;
begin
  v_left := _weveqr_charge(p_sid, true, coalesce(p_reason, 'end'));
  update weveqr_sessions set summary = coalesce(left(p_summary, 300), summary), flags = coalesce(p_flags, flags),
         state = 'done', ended_at = coalesce(ended_at, now())
   where id = p_sid;
  return jsonb_build_object('ok', true, 'seconds_left', v_left);
end $$;
revoke all on function public.weveqr_close(uuid, text, text, text[]) from public, anon, authenticated;

-- ── 주인: 「내가 받기」 ──
create or replace function public.weveqr_takeover(p_sid uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s weveqr_sessions;
begin
  select * into s from weveqr_sessions where id = p_sid and user_id = auth.uid();
  if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if s.ended_at is not null then return jsonb_build_object('ok', false, 'error', 'ended'); end if;
  if s.state = 'ai' then perform _weveqr_charge(p_sid, false, null); end if;
  update weveqr_sessions set state = 'owner', takeover_at = coalesce(takeover_at, now()) where id = p_sid;
  return jsonb_build_object('ok', true, 'registration_id', s.registration_id);
end $$;
grant execute on function public.weveqr_takeover(uuid) to authenticated;

-- ── 주인: 읽음 표시 ──
create or replace function public.weveqr_seen(p_sid uuid) returns void
language sql security definer set search_path = public as $$
  update weveqr_sessions set seen_at = coalesce(seen_at, now()) where id = p_sid and user_id = auth.uid();
$$;
grant execute on function public.weveqr_seen(uuid) to authenticated;

-- ── 결제 · 선물로 시간 넣기(서버 함수 · 관리자 전용) ──
create or replace function public.weveqr_credit(p_user uuid, p_seconds int, p_kind text, p_ref text, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_left int;
begin
  if p_ref is not null and exists (select 1 from weveqr_ledger where ref = p_ref) then
    return jsonb_build_object('ok', true, 'dup', true); end if;
  insert into weveqr_ledger(user_id, delta_sec, kind, ref, note) values (p_user, p_seconds, p_kind, p_ref, p_note);
  insert into weveqr_wallet(user_id, seconds_left) values (p_user, greatest(p_seconds, 0))
  on conflict (user_id) do update set seconds_left = greatest(weveqr_wallet.seconds_left + p_seconds, 0), updated_at = now()
  returning seconds_left into v_left;
  return jsonb_build_object('ok', true, 'seconds_left', v_left);
end $$;
revoke all on function public.weveqr_credit(uuid, int, text, text, text) from public, anon, authenticated;

select 'weve qr ok' as result,
       (select count(*) from weveqr_products) as products,
       exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'weveqr_sessions') as realtime;
