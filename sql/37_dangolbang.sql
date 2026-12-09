-- =====================================================================
-- 🏠 단골방 (dangolbang.kr · 새 앱) — 1단계 서버 (2026-12-09)
--   한 가게를 가운데 두고 사장님과 단골들이 모이는 방. 기획서 「단골방 기획서」 그대로.
--   · 가게 하나에 방 하나(가게 전화번호로 구별). 이름이 같아도 소재지로 구별해 보여 줍니다.
--   · 손님이 열면 2주 무료(한 사람 한 번 · 한 가게 한 번), 사장님이 열면 이용권 결제 뒤 열림.
--   · 이용권 1년 9,900원 — 누구나 결제, 결제한 손님에게 훈장. 결제 확인은 서버(Edge Function)가 dgb_pass_grant 로.
--   · 무료 · 이용권이 끝나면 지우지 않고 읽기만 되는 잠긴 방.
--   · 방마다 닉네임, 같은 방 중복 금지, 사장 · 관리자 · 가게 이름 금지, 하루 1번 바꾸기.
--   · 입장 방식: 열린 방(기본) / 승인 후 입장 — 사장님이 있는 방에서만 승인 가능.
--   · 특가 1~5개(기간 지나면 자동으로 내려감). 주문 · 주문 응답(공개 / 비공개 — 비공개는 남에게 ??? 로).
--   · 돈 · 계좌 말이 나오면 주의 표시(막지는 않음). 신고 · 차단 · 노쇼 3번이면 주문 잠시 막기.
--   · 만 14세 이상만. 「내 주변」 위치 검색은 위치기반서비스사업 신고 수리 뒤 dgb_config.loc_enabled 를 켜야 동작,
--     위치는 저장하지 않고 이용 사실만 dgb_loc_logs 에 남깁니다(위치정보법 확인자료).
--   에일리어스콜(가림) 프로젝트 SQL 편집기에서 한 번 실행하세요. 여러 번 실행해도 됩니다.
-- =====================================================================

-- ① 표 ---------------------------------------------------------------
create table if not exists public.dgb_config (key text primary key, value text not null);
insert into public.dgb_config (key, value) values ('loc_enabled', 'false'), ('max_members', '300'),
  ('trial_days', '14'), ('max_deals', '5'), ('orders_per_day', '5'), ('noshow_limit', '3')
on conflict (key) do nothing;

create table if not exists public.dgb_users (          -- 단골방 이용자: 만 14세 확인 · 위치 약관
  user_id     uuid primary key,
  age14_at    timestamptz,                             -- 만 14세 이상 확인한 때
  loc_agree_at timestamptz,                            -- 위치정보 이용약관 동의한 때(철회하면 null)
  trial_used  boolean not null default false,          -- 무료 방을 이미 열었는지
  created_at  timestamptz not null default now()
);

create table if not exists public.dgb_shops (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  category    text not null,
  addr        text not null,                           -- 주소 검색으로 고른 도로명 주소
  area        text not null,                           -- 목록에 보일 소재지(예: 수원시 권선구 수성로)
  lat         double precision,
  lng         double precision,
  phone       text not null,                           -- 가게 대표번호(숫자만)
  phone_show  boolean not null default false,          -- 방에 보이기(사장님이 정함)
  intro       text,
  hours       text,
  photos      text[] not null default '{}',            -- 저장소 경로, 첫 장이 대표 사진(최대 6장)
  owner_id    uuid,                                    -- 사장님(이용권을 사장님으로 결제한 사람)
  created_by  uuid not null,
  trial_used  boolean not null default false,          -- 이 가게는 무료 기간을 이미 썼는지
  status      text not null default 'open',            -- open · closed(폐업)
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create unique index if not exists dgb_shops_phone_uq on public.dgb_shops (phone);
create index if not exists dgb_shops_name_idx on public.dgb_shops (lower(name));

create table if not exists public.dgb_rooms (
  id          uuid primary key default gen_random_uuid(),
  shop_id     uuid not null unique references public.dgb_shops(id) on delete cascade,
  mode        text not null default 'open',            -- open(열린 방) · approval(승인 후 입장)
  trial_until timestamptz,                             -- 손님이 연 방의 무료 기간 끝
  plan_until  timestamptz,                             -- 이용권 끝
  founder_id  uuid not null,                           -- 방을 연 사람
  wants_owner boolean not null default false,          -- 사장님이 직접 열었음(결제 기다림)
  max_members int not null default 300,
  last_msg_at timestamptz,
  created_at  timestamptz not null default now()
);

create table if not exists public.dgb_members (
  room_id     uuid not null references public.dgb_rooms(id) on delete cascade,
  user_id     uuid not null,
  nick        text not null,
  nick_at     timestamptz not null default now(),      -- 닉네임 정한 때(하루 1번)
  photo       text,
  role        text not null default 'member',          -- owner · founder · member
  state       text not null default 'in',              -- in · pending(승인 기다림) · left · kicked
  call_ok     boolean not null default true,           -- 이 방 사람에게서 통화 받기
  notify_all  boolean not null default false,          -- 일반 대화 알림(기본 끔)
  last_read   bigint not null default 0,
  joined_at   timestamptz not null default now(),
  primary key (room_id, user_id)
);
create unique index if not exists dgb_members_nick_uq on public.dgb_members (room_id, lower(nick)) where state in ('in', 'pending');
create index if not exists dgb_members_user_idx on public.dgb_members (user_id) where state = 'in';

create table if not exists public.dgb_passes (           -- 이용권 결제 = 훈장
  id          bigserial primary key,
  room_id     uuid not null references public.dgb_rooms(id) on delete cascade,
  user_id     uuid not null,
  store       text not null,                           -- apple · google · web
  tx_id       text not null unique,
  as_owner    boolean not null default false,
  starts_at   timestamptz not null,
  ends_at     timestamptz not null,
  created_at  timestamptz not null default now()
);

create table if not exists public.dgb_deals (
  id          uuid primary key default gen_random_uuid(),
  room_id     uuid not null references public.dgb_rooms(id) on delete cascade,
  title       text not null,
  descr       text,
  photos      text[] not null default '{}',            -- 최대 3장
  price_list  int not null,                            -- 시중가
  price_deal  int not null,                            -- 단골 특판가
  until       date not null,
  how         text not null default '가게 방문',
  sort        int not null default 0,
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);
create index if not exists dgb_deals_room_idx on public.dgb_deals (room_id) where active;

create table if not exists public.dgb_orders (
  id          bigserial primary key,
  room_id     uuid not null references public.dgb_rooms(id) on delete cascade,
  user_id     uuid not null,
  items       jsonb not null,                          -- [{deal_id?, name, qty, price?}]
  extra       text,                                    -- 다른 메뉴 직접 쓰기
  pickup      text not null default 'takeout',         -- takeout(포장) · dinein(매장)
  want_at     text,                                    -- 받을 시간(예: 오늘 18:30)
  note        text,                                    -- 부탁사항
  is_public   boolean not null default false,          -- 공개 주문
  status      text not null default 'sent',            -- sent · accepted · preparing · ready · declined · noshow · done
  owner_note  text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index if not exists dgb_orders_room_idx on public.dgb_orders (room_id, created_at desc);

create table if not exists public.dgb_msgs (
  id          bigserial primary key,
  room_id     uuid not null references public.dgb_rooms(id) on delete cascade,
  user_id     uuid,                                    -- null = 알림 글
  kind        text not null default 'text',            -- text · photo · order · order_reply · system
  body        text,
  file_path   text,
  order_id    bigint references public.dgb_orders(id) on delete set null,
  warn        boolean not null default false,          -- 돈 · 계좌 말 → 주의 표시
  hidden      boolean not null default false,          -- 신고로 가림
  created_at  timestamptz not null default now()
);
create index if not exists dgb_msgs_room_idx on public.dgb_msgs (room_id, id desc);

create table if not exists public.dgb_reports (
  id          bigserial primary key,
  room_id     uuid references public.dgb_rooms(id) on delete cascade,
  reporter    uuid not null,
  target      text not null,                           -- msg · user · nick · photo · owner(가짜 사장님) · shop
  target_id   text not null,
  reason      text,
  handled_at  timestamptz,
  created_at  timestamptz not null default now()
);

create table if not exists public.dgb_blocks (
  user_id     uuid not null,
  blocked_id  uuid not null,
  created_at  timestamptz not null default now(),
  primary key (user_id, blocked_id)
);

create table if not exists public.dgb_loc_logs (         -- 위치정보 이용 · 제공 사실 확인자료(좌표는 남기지 않음)
  id          bigserial primary key,
  user_id     uuid,
  purpose     text not null,                           -- nearby_search
  at          timestamptz not null default now()
);

do $$ declare t text; begin
  foreach t in array array['dgb_config','dgb_users','dgb_shops','dgb_rooms','dgb_members','dgb_passes','dgb_deals','dgb_orders','dgb_msgs','dgb_reports','dgb_blocks','dgb_loc_logs'] loop
    execute format('alter table public.%I enable row level security', t);      -- 화면에서 바로 못 읽게(함수로만)
    execute format('grant all on table public.%I to service_role', t);
  end loop;
end $$;
grant usage, select on all sequences in schema public to service_role;

-- ② 도움 함수 ---------------------------------------------------------
create or replace function public._dgb_cfg(k text) returns text language sql stable security definer set search_path = public as $$
  select value from dgb_config where key = k $$;

-- 방 상태: closed(폐업) · live(이용권) · trial(무료) · wait_pay(사장님 결제 전) · locked(읽기만)
create or replace function public._dgb_state(r dgb_rooms) returns text language sql stable security definer set search_path = public as $$
  select case when (select status from dgb_shops where id = r.shop_id) = 'closed' then 'closed'
              when r.plan_until > now() then 'live'
              when r.trial_until > now() then 'trial'
              when r.wants_owner and r.plan_until is null then 'wait_pay'
              else 'locked' end $$;

create or replace function public._dgb_digits(s text) returns text language sql immutable as $$
  select regexp_replace(coalesce(s, ''), '[^0-9]', '', 'g') $$;

-- 돈 · 계좌 말
create or replace function public._dgb_money(s text) returns boolean language sql immutable as $$
  select coalesce(s, '') ~* '(입금|송금|선입금|이체|계좌|무통장|농협|국민은행|신한|우리은행|하나은행|카카오뱅크|케이뱅크|토스뱅크|[0-9]{2,6}-[0-9]{2,6}-[0-9]{2,8})' $$;

-- 닉네임 검사: 빈 문자열이면 통과
create or replace function public._dgb_nick_err(p_room uuid, p_nick text, p_user uuid) returns text language plpgsql stable security definer set search_path = public as $$
declare n text := btrim(coalesce(p_nick, '')); sname text;
begin
  if char_length(n) < 2 or char_length(n) > 12 then return 'nick_len'; end if;
  if n ~* '(사장|관리자|운영자|운영팀|admin|대표님)' then return 'nick_reserved'; end if;
  if n ~* '(시발|씨발|병신|개새|좆|섹스|카톡|오픈채팅|http|www\.|\.com|010[-\s]?[0-9])' then return 'nick_bad'; end if;
  select s.name into sname from dgb_rooms r join dgb_shops s on s.id = r.shop_id where r.id = p_room;
  if sname is not null and char_length(sname) >= 2 and position(lower(sname) in lower(n)) > 0 then return 'nick_shop'; end if;
  if exists (select 1 from dgb_members where room_id = p_room and lower(nick) = lower(n) and state in ('in', 'pending') and user_id <> coalesce(p_user, '00000000-0000-0000-0000-000000000000'::uuid)) then return 'nick_taken'; end if;
  return null;
end $$;

create or replace function public._dgb_member(p_room uuid) returns dgb_members language sql stable security definer set search_path = public as $$
  select * from dgb_members where room_id = p_room and user_id = auth.uid() $$;

create or replace function public._dgb_is_owner(p_room uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from dgb_rooms r join dgb_shops s on s.id = r.shop_id where r.id = p_room and s.owner_id = auth.uid()) $$;

-- ③ 이용자 · 검색 · 방 만들기 ----------------------------------------
create or replace function public.dgb_me_set(p_age14 boolean default null, p_loc_agree boolean default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid();
begin
  if u is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  insert into dgb_users (user_id) values (u) on conflict do nothing;
  if p_age14 is true then update dgb_users set age14_at = coalesce(age14_at, now()) where user_id = u; end if;
  if p_loc_agree is not null then update dgb_users set loc_agree_at = case when p_loc_agree then now() end where user_id = u; end if;
  return (select jsonb_build_object('ok', true, 'age14', age14_at is not null, 'loc_agree', loc_agree_at is not null,
          'trial_used', trial_used, 'loc_enabled', _dgb_cfg('loc_enabled') = 'true') from dgb_users where user_id = u);
end $$;

-- 찾기: 이름 · 동네 · 업종 낱말(띄어 쓴 낱말은 모두 맞아야). p_lat · p_lng 가 오면 가까운 순(위치 신고 수리 뒤에만).
create or replace function public.dgb_search(p_q text default '', p_category text default null, p_lat double precision default null, p_lng double precision default null, p_limit int default 30)
returns jsonb language plpgsql security definer set search_path = public as $$
declare use_loc boolean := p_lat is not null and p_lng is not null and _dgb_cfg('loc_enabled') = 'true'
          and exists (select 1 from dgb_users where user_id = auth.uid() and loc_agree_at is not null);
        terms text[] := array(select t from unnest(regexp_split_to_array(btrim(coalesce(p_q, '')), '\s+')) t where t <> '');
begin
  if use_loc then insert into dgb_loc_logs (user_id, purpose) values (auth.uid(), 'nearby_search'); end if;
  return coalesce((select jsonb_agg(x order by x->>'rank') from (
    select jsonb_build_object('room', r.id, 'name', s.name, 'category', s.category, 'area', s.area, 'photo', s.photos[1],
             'owner', s.owner_id is not null, 'members', (select count(*) from dgb_members m where m.room_id = r.id and m.state = 'in'),
             'medals', (select count(distinct p.user_id) from dgb_passes p where p.room_id = r.id and not p.as_owner and p.ends_at > now()),
             'deals', (select count(*) from dgb_deals d where d.room_id = r.id and d.active and d.until >= current_date),
             'state', _dgb_state(r), 'mode', r.mode,
             'km', case when use_loc and s.lat is not null then round((6371 * acos(least(1, cos(radians(p_lat)) * cos(radians(s.lat)) * cos(radians(s.lng) - radians(p_lng)) + sin(radians(p_lat)) * sin(radians(s.lat)))))::numeric, 1) end,
             'rank', case when use_loc and s.lat is not null
                          then lpad(((6371 * acos(least(1, cos(radians(p_lat)) * cos(radians(s.lat)) * cos(radians(s.lng) - radians(p_lng)) + sin(radians(p_lat)) * sin(radians(s.lat))))) * 1000)::bigint::text, 12, '0')
                          else (case when s.owner_id is not null then '0' else '1' end) || lpad((99999 - (select count(*) from dgb_members m where m.room_id = r.id and m.state = 'in'))::text, 5, '0') end) x
    from dgb_rooms r join dgb_shops s on s.id = r.shop_id
    where s.status = 'open'
      and (p_category is null or s.category = p_category)
      and not exists (select 1 from unnest(terms) t where (s.name || ' ' || s.category || ' ' || s.area || ' ' || s.addr) not ilike '%' || t || '%')
    limit greatest(1, least(p_limit, 100))) q), '[]');
end $$;

-- 방 만들기 전 "혹시 이 방인가요?": 같은 전화번호, 또는 같은 시 · 구에 이름이 비슷한 가게
create or replace function public.dgb_dupes(p_name text, p_addr text, p_phone text default null)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('room', r.id, 'name', s.name, 'area', s.area, 'owner', s.owner_id is not null,
           'same_phone', s.phone = _dgb_digits(p_phone),
           'members', (select count(*) from dgb_members m where m.room_id = r.id and m.state = 'in'))), '[]')
  from dgb_rooms r join dgb_shops s on s.id = r.shop_id
  where s.status = 'open' and (
        (char_length(_dgb_digits(p_phone)) >= 8 and s.phone = _dgb_digits(p_phone))
     or (lower(replace(s.name, ' ', '')) = lower(replace(btrim(coalesce(p_name, '')), ' ', ''))
         and split_part(s.addr, ' ', 1) = split_part(btrim(coalesce(p_addr, '')), ' ', 1)
         and split_part(s.addr, ' ', 2) = split_part(btrim(coalesce(p_addr, '')), ' ', 2)))
$$;

-- 방 만들기: p = {name, category, addr, area, lat?, lng?, phone, photo?, nick, as_owner?}
create or replace function public.dgb_room_create(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid(); ph text := _dgb_digits(p->>'phone'); own boolean := coalesce((p->>'as_owner')::boolean, false);
        us dgb_users; sid uuid; rid uuid; e text; ex uuid;
begin
  if u is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  select * into us from dgb_users where user_id = u;
  if us.age14_at is null then return jsonb_build_object('ok', false, 'error', 'age14'); end if;
  if char_length(btrim(coalesce(p->>'name', ''))) < 1 then return jsonb_build_object('ok', false, 'error', 'name'); end if;
  if char_length(btrim(coalesce(p->>'category', ''))) < 1 then return jsonb_build_object('ok', false, 'error', 'category'); end if;
  if char_length(btrim(coalesce(p->>'addr', ''))) < 5 then return jsonb_build_object('ok', false, 'error', 'addr'); end if;
  if char_length(ph) < 8 or char_length(ph) > 12 then return jsonb_build_object('ok', false, 'error', 'phone'); end if;
  select r.id into ex from dgb_shops s join dgb_rooms r on r.shop_id = s.id where s.phone = ph;
  if ex is not null then return jsonb_build_object('ok', false, 'error', 'exists', 'room', ex); end if;
  if not own and us.trial_used then return jsonb_build_object('ok', false, 'error', 'trial_used'); end if;
  insert into dgb_shops (name, category, addr, area, lat, lng, phone, photos, created_by, trial_used)
  values (left(btrim(p->>'name'), 40), left(btrim(p->>'category'), 20), left(btrim(p->>'addr'), 120),
          left(coalesce(nullif(btrim(p->>'area'), ''), btrim(p->>'addr')), 60),
          nullif(p->>'lat', '')::double precision, nullif(p->>'lng', '')::double precision, ph,
          case when nullif(p->>'photo', '') is null then '{}' else array[left(p->>'photo', 300)] end, u, not own)
  returning id into sid;
  insert into dgb_rooms (shop_id, founder_id, wants_owner, trial_until, max_members)
  values (sid, u, own, case when own then null else now() + make_interval(days => _dgb_cfg('trial_days')::int) end, _dgb_cfg('max_members')::int)
  returning id into rid;
  e := _dgb_nick_err(rid, p->>'nick', u);
  if e is not null then raise exception '%', e using errcode = 'P0001'; end if;   -- 위 insert 도 함께 취소
  insert into dgb_members (room_id, user_id, nick, role) values (rid, u, btrim(p->>'nick'), 'founder');
  if not own then update dgb_users set trial_used = true where user_id = u; end if;
  insert into dgb_msgs (room_id, kind, body) values (rid, 'system',
    case when own then '사장님이 단골방을 만들었어요. 이용권을 결제하면 열립니다.' else btrim(p->>'nick') || '님이 단골방을 열었어요. 2주 무료 · 사장님께 꼭 알려 주세요!' end);
  return jsonb_build_object('ok', true, 'room', rid, 'state', case when own then 'wait_pay' else 'trial' end);
exception when sqlstate 'P0001' then
  return jsonb_build_object('ok', false, 'error', sqlerrm);
end $$;

-- ④ 방 보기 · 들어가기 · 내 설정 -------------------------------------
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
    'me', case when me.room_id is null then null else jsonb_build_object('nick', me.nick, 'role', me.role, 'state', me.state, 'photo', me.photo,
             'call_ok', me.call_ok, 'notify_all', me.notify_all, 'is_owner', s.owner_id = auth.uid()) end);
end $$;

create or replace function public.dgb_nick_check(p_room uuid, p_nick text)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('ok', _dgb_nick_err(p_room, p_nick, auth.uid()) is null, 'error', _dgb_nick_err(p_room, p_nick, auth.uid())) $$;

-- 들어가기: 유의사항 확인(p_agree) + 닉네임. 승인 후 입장 방이면 기다림.
create or replace function public.dgb_join(p_room uuid, p_nick text, p_agree boolean, p_call_ok boolean default true, p_photo text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid(); r dgb_rooms; s dgb_shops; me dgb_members; e text; st text;
begin
  if u is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  if not exists (select 1 from dgb_users where user_id = u and age14_at is not null) then return jsonb_build_object('ok', false, 'error', 'age14'); end if;
  if p_agree is not true then return jsonb_build_object('ok', false, 'error', 'agree'); end if;
  select * into r from dgb_rooms where id = p_room for update; if r.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  select * into s from dgb_shops where id = r.shop_id;
  if s.status = 'closed' then return jsonb_build_object('ok', false, 'error', 'closed'); end if;
  me := _dgb_member(p_room);
  if me.state = 'kicked' then return jsonb_build_object('ok', false, 'error', 'kicked'); end if;
  if me.state in ('in', 'pending') then return jsonb_build_object('ok', true, 'state', me.state); end if;
  if (select count(*) from dgb_members where room_id = p_room and state = 'in') >= r.max_members then return jsonb_build_object('ok', false, 'error', 'full'); end if;
  e := _dgb_nick_err(p_room, p_nick, u); if e is not null then return jsonb_build_object('ok', false, 'error', e); end if;
  st := case when r.mode = 'approval' and s.owner_id is not null then 'pending' else 'in' end;
  insert into dgb_members (room_id, user_id, nick, state, call_ok, photo) values (p_room, u, btrim(p_nick), st, coalesce(p_call_ok, true), left(p_photo, 300))
  on conflict (room_id, user_id) do update set nick = excluded.nick, nick_at = now(), state = excluded.state, call_ok = excluded.call_ok, photo = excluded.photo, role = 'member', joined_at = now();
  if st = 'in' then insert into dgb_msgs (room_id, kind, body) values (p_room, 'system', btrim(p_nick) || '님이 들어왔어요'); end if;
  return jsonb_build_object('ok', true, 'state', st);
end $$;

-- 내 설정: 닉네임(하루 1번) · 사진 · 통화 받기 · 일반 대화 알림 · 나가기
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
                         notify_all = coalesce((p->>'notify_all')::boolean, notify_all),
                         state = case when (p->>'leave')::boolean then 'left' else state end
  where room_id = p_room and user_id = auth.uid();
  return jsonb_build_object('ok', true);
end $$;

-- ⑤ 대화 · 주문 -------------------------------------------------------
create or replace function public.dgb_send(p_room uuid, p_body text, p_file text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r dgb_rooms; me dgb_members := _dgb_member(p_room); st text; nid bigint; b text := left(btrim(coalesce(p_body, '')), 2000);
begin
  if me.room_id is null or me.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  select * into r from dgb_rooms where id = p_room; st := _dgb_state(r);
  if st not in ('live', 'trial') then return jsonb_build_object('ok', false, 'error', 'read_only', 'state', st); end if;
  if b = '' and p_file is null then return jsonb_build_object('ok', false, 'error', 'empty'); end if;
  insert into dgb_msgs (room_id, user_id, kind, body, file_path, warn)
  values (p_room, auth.uid(), case when p_file is null then 'text' else 'photo' end, nullif(b, ''), left(p_file, 300), _dgb_money(b))
  returning id into nid;
  update dgb_rooms set last_msg_at = now() where id = p_room;
  return jsonb_build_object('ok', true, 'id', nid, 'warn', _dgb_money(b));
end $$;

-- 대화 읽기: 비공개 주문 · 응답은 주문한 손님과 사장님 말고는 내용을 ??? 로(누가 주문했는지와 상태는 보임)
create or replace function public.dgb_msgs(p_room uuid, p_before bigint default null, p_limit int default 50)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me dgb_members := _dgb_member(p_room); owner uuid; out jsonb;
begin
  if me.room_id is null or me.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  select s.owner_id into owner from dgb_rooms r join dgb_shops s on s.id = r.shop_id where r.id = p_room;
  select coalesce(jsonb_agg(x order by (x->>'id')::bigint), '[]') into out from (
    select jsonb_build_object('id', m.id, 'kind', m.kind, 'at', m.created_at, 'warn', m.warn, 'hidden', m.hidden,
      'mine', m.user_id = auth.uid(),
      'nick', mb.nick, 'photo', mb.photo, 'is_owner', m.user_id is not null and m.user_id = owner, 'founder', mb.role = 'founder',
      'medal_until', (select max(p.ends_at) from dgb_passes p where p.room_id = p_room and p.user_id = m.user_id and not p.as_owner and p.ends_at > now()),
      'body', case when m.hidden then null
                   when m.kind in ('order', 'order_reply') and not o.is_public and auth.uid() <> o.user_id and auth.uid() is distinct from owner then '???'
                   else m.body end,
      'file', case when m.hidden then null else m.file_path end,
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
    where m.room_id = p_room and (p_before is null or m.id < p_before)
      and (m.user_id is null or not exists (select 1 from dgb_blocks b where b.user_id = auth.uid() and b.blocked_id = m.user_id))
    order by m.id desc limit greatest(1, least(p_limit, 100))) q;
  update dgb_members set last_read = greatest(last_read, coalesce((select max(id) from dgb_msgs where room_id = p_room), 0)) where room_id = p_room and user_id = auth.uid();
  return jsonb_build_object('ok', true, 'msgs', out);
end $$;

-- 주문: p = {items:[{deal_id?, name, qty}], extra?, pickup, want_at?, note?, public?}
create or replace function public.dgb_order(p_room uuid, p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r dgb_rooms; me dgb_members := _dgb_member(p_room); owner uuid; oid bigint; items jsonb; n int; pub boolean := coalesce((p->>'public')::boolean, false);
begin
  if me.room_id is null or me.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  select * into r from dgb_rooms where id = p_room; select owner_id into owner from dgb_shops where id = r.shop_id;
  if _dgb_state(r) not in ('live', 'trial') then return jsonb_build_object('ok', false, 'error', 'read_only'); end if;
  if owner is null then return jsonb_build_object('ok', false, 'error', 'no_owner'); end if;
  if owner = auth.uid() then return jsonb_build_object('ok', false, 'error', 'owner_self'); end if;
  -- 「안 오심」이 90일에 3번 쌓이면, 마지막 「안 오심」 뒤 14일 동안 이 방에서 주문을 막음
  if (select count(*) from dgb_orders where room_id = p_room and user_id = auth.uid() and status = 'noshow' and created_at > now() - interval '90 days') >= _dgb_cfg('noshow_limit')::int
     and exists (select 1 from dgb_orders where room_id = p_room and user_id = auth.uid() and status = 'noshow' and updated_at > now() - interval '14 days') then
    return jsonb_build_object('ok', false, 'error', 'noshow_block');
  end if;
  if (select count(*) from dgb_orders where room_id = p_room and user_id = auth.uid() and created_at > now() - interval '1 day') >= _dgb_cfg('orders_per_day')::int then
    return jsonb_build_object('ok', false, 'error', 'too_many');
  end if;
  -- 항목 정리: 특가는 지금 게시 중인 것의 이름 · 값을 서버가 채움
  select coalesce(jsonb_agg(case when d.id is not null
            then jsonb_build_object('deal_id', d.id, 'name', d.title, 'qty', least(greatest(coalesce((it->>'qty')::int, 1), 1), 20), 'price', d.price_deal)
            else jsonb_build_object('name', left(btrim(it->>'name'), 40), 'qty', least(greatest(coalesce((it->>'qty')::int, 1), 1), 20)) end), '[]')
    into items
  from jsonb_array_elements(coalesce(p->'items', '[]')) it
  left join dgb_deals d on d.id::text = it->>'deal_id' and d.room_id = p_room and d.active and d.until >= current_date
  where d.id is not null or char_length(btrim(coalesce(it->>'name', ''))) > 0;
  n := jsonb_array_length(items);
  if n = 0 and char_length(btrim(coalesce(p->>'extra', ''))) = 0 then return jsonb_build_object('ok', false, 'error', 'empty'); end if;
  insert into dgb_orders (room_id, user_id, items, extra, pickup, want_at, note, is_public)
  values (p_room, auth.uid(), items, left(nullif(btrim(p->>'extra'), ''), 200), case when p->>'pickup' = 'dinein' then 'dinein' else 'takeout' end,
          left(nullif(btrim(p->>'want_at'), ''), 40), left(nullif(btrim(p->>'note'), ''), 500), pub)
  returning id into oid;
  insert into dgb_msgs (room_id, user_id, kind, body, order_id) values (p_room, auth.uid(), 'order', '주문', oid);
  update dgb_rooms set last_msg_at = now() where id = p_room;
  return jsonb_build_object('ok', true, 'order', oid);
end $$;

-- 주문 응답(사장님): accepted · preparing · ready · declined · noshow · done, 한마디 · 바뀐 시간
create or replace function public.dgb_order_reply(p_order bigint, p_status text, p_note text default null, p_want_at text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare o dgb_orders;
begin
  select * into o from dgb_orders where id = p_order for update;
  if o.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if not _dgb_is_owner(o.room_id) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if p_status not in ('accepted', 'preparing', 'ready', 'declined', 'noshow', 'done') then return jsonb_build_object('ok', false, 'error', 'status'); end if;
  update dgb_orders set status = p_status, owner_note = coalesce(left(nullif(btrim(p_note), ''), 500), owner_note),
                        want_at = coalesce(left(nullif(btrim(p_want_at), ''), 40), want_at), updated_at = now() where id = p_order;
  if p_status <> 'noshow' then   -- 「안 오심」 표시는 방에 올리지 않음
    insert into dgb_msgs (room_id, user_id, kind, body, order_id) values (o.room_id, auth.uid(), 'order_reply',
      coalesce(left(nullif(btrim(p_note), ''), 500), case p_status when 'accepted' then '주문 받았어요' when 'preparing' then '준비하고 있어요'
        when 'ready' then '준비 완료! 오셔서 받아 가세요' when 'declined' then '이번 주문은 어려워요' else '주문 완료' end), p_order);
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- ⑥ 사장님: 특가 · 방 설정 · 승인 · 내보내기 · 가게 프로필 ------------
-- 특가 저장: p = {id?, title, descr?, photos?[], price_list, price_deal, until, how?, sort?}  (동시에 최대 5개)
create or replace function public.dgb_deal_save(p_room uuid, p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare did uuid := nullif(p->>'id', '')::uuid; pl int := (p->>'price_list')::int; pd int := (p->>'price_deal')::int; un date := (p->>'until')::date;
begin
  if not _dgb_is_owner(p_room) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if char_length(btrim(coalesce(p->>'title', ''))) < 1 then return jsonb_build_object('ok', false, 'error', 'title'); end if;
  if pl is null or pd is null or pl <= 0 or pd <= 0 or pd >= pl then return jsonb_build_object('ok', false, 'error', 'price'); end if;
  if un is null or un < current_date or un > current_date + 90 then return jsonb_build_object('ok', false, 'error', 'until'); end if;
  if did is null and (select count(*) from dgb_deals where room_id = p_room and active and until >= current_date) >= _dgb_cfg('max_deals')::int then
    return jsonb_build_object('ok', false, 'error', 'max_deals');
  end if;
  if did is null then
    insert into dgb_deals (room_id, title, descr, photos, price_list, price_deal, until, how, sort)
    values (p_room, left(btrim(p->>'title'), 40), left(nullif(btrim(p->>'descr'), ''), 200),
            coalesce(array(select left(x, 300) from jsonb_array_elements_text(coalesce(p->'photos', '[]')) x limit 3), '{}'),
            pl, pd, un, left(coalesce(nullif(btrim(p->>'how'), ''), '가게 방문'), 40), coalesce((p->>'sort')::int, 0))
    returning id into did;
  else
    update dgb_deals set title = left(btrim(p->>'title'), 40), descr = left(nullif(btrim(p->>'descr'), ''), 200),
      photos = coalesce(array(select left(x, 300) from jsonb_array_elements_text(coalesce(p->'photos', '[]')) x limit 3), '{}'),
      price_list = pl, price_deal = pd, until = un, how = left(coalesce(nullif(btrim(p->>'how'), ''), '가게 방문'), 40),
      sort = coalesce((p->>'sort')::int, sort), active = true
    where id = did and room_id = p_room;
    if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  end if;
  return jsonb_build_object('ok', true, 'id', did, 'off', round(100.0 * (pl - pd) / pl));
end $$;

create or replace function public.dgb_deal_off(p_deal uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare rid uuid;
begin
  select room_id into rid from dgb_deals where id = p_deal;
  if rid is null or not _dgb_is_owner(rid) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  update dgb_deals set active = false where id = p_deal;
  return jsonb_build_object('ok', true, 'left', (select count(*) from dgb_deals where room_id = rid and active and until >= current_date));
end $$;

-- 방 설정: p = {mode?, phone_show?, intro?, hours?, photos?[], name?, category?, addr?, area?, lat?, lng?}
create or replace function public.dgb_room_set(p_room uuid, p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare sid uuid;
begin
  if not _dgb_is_owner(p_room) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  select shop_id into sid from dgb_rooms where id = p_room;
  if p ? 'mode' then
    if p->>'mode' not in ('open', 'approval') then return jsonb_build_object('ok', false, 'error', 'mode'); end if;
    update dgb_rooms set mode = p->>'mode' where id = p_room;
  end if;
  update dgb_shops set
    phone_show = coalesce((p->>'phone_show')::boolean, phone_show),
    intro = case when p ? 'intro' then left(nullif(btrim(p->>'intro'), ''), 300) else intro end,
    hours = case when p ? 'hours' then left(nullif(btrim(p->>'hours'), ''), 100) else hours end,
    photos = case when p ? 'photos' then coalesce(array(select left(x, 300) from jsonb_array_elements_text(p->'photos') x limit 6), '{}') else photos end,
    name = coalesce(left(nullif(btrim(p->>'name'), ''), 40), name),
    category = coalesce(left(nullif(btrim(p->>'category'), ''), 20), category),
    addr = coalesce(left(nullif(btrim(p->>'addr'), ''), 120), addr),
    area = coalesce(left(nullif(btrim(p->>'area'), ''), 60), area),
    lat = case when p ? 'lat' then nullif(p->>'lat', '')::double precision else lat end,
    lng = case when p ? 'lng' then nullif(p->>'lng', '')::double precision else lng end,
    updated_at = now()
  where id = sid;
  return jsonb_build_object('ok', true);
end $$;

-- 승인 후 입장: 기다리는 사람 목록 · 수락/거절
create or replace function public.dgb_pending(p_room uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select case when not _dgb_is_owner(p_room) then jsonb_build_object('ok', false, 'error', 'not_owner')
    else jsonb_build_object('ok', true, 'list', coalesce((select jsonb_agg(jsonb_build_object('user', user_id, 'nick', nick, 'at', joined_at) order by joined_at)
         from dgb_members where room_id = p_room and state = 'pending'), '[]')) end $$;

create or replace function public.dgb_member_decide(p_room uuid, p_user uuid, p_accept boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n text;
begin
  if not _dgb_is_owner(p_room) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  update dgb_members set state = case when p_accept then 'in' else 'left' end, joined_at = now()
  where room_id = p_room and user_id = p_user and state = 'pending' returning nick into n;
  if n is null then return jsonb_build_object('ok', false, 'error', 'not_pending'); end if;
  if p_accept then insert into dgb_msgs (room_id, kind, body) values (p_room, 'system', n || '님이 들어왔어요'); end if;
  return jsonb_build_object('ok', true);
end $$;

-- 내보내기(사장님) · 글 가리기(사장님, 또는 사장님 없는 방에서 신고된 글을 방 연 단골이)
create or replace function public.dgb_kick(p_room uuid, p_user uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not _dgb_is_owner(p_room) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if p_user = auth.uid() then return jsonb_build_object('ok', false, 'error', 'self'); end if;
  update dgb_members set state = 'kicked' where room_id = p_room and user_id = p_user;
  return jsonb_build_object('ok', found);
end $$;

create or replace function public.dgb_msg_hide(p_msg bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare m dgb_msgs; r dgb_rooms; owner uuid;
begin
  select * into m from dgb_msgs where id = p_msg; if m.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  select * into r from dgb_rooms where id = m.room_id; select owner_id into owner from dgb_shops where id = r.shop_id;
  if not (owner = auth.uid()
          or (owner is null and r.founder_id = auth.uid()
              and exists (select 1 from dgb_reports where target = 'msg' and target_id = p_msg::text))
          or m.user_id = auth.uid()) then
    return jsonb_build_object('ok', false, 'error', 'not_allowed');
  end if;
  update dgb_msgs set hidden = true where id = p_msg;
  return jsonb_build_object('ok', true);
end $$;

-- ⑦ 신고 · 차단 ------------------------------------------------------
create or replace function public.dgb_report(p_room uuid, p_target text, p_target_id text, p_reason text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  if p_target not in ('msg', 'user', 'nick', 'photo', 'owner', 'shop') then return jsonb_build_object('ok', false, 'error', 'target'); end if;
  if (select count(*) from dgb_reports where reporter = auth.uid() and created_at > now() - interval '1 day') >= 30 then return jsonb_build_object('ok', false, 'error', 'too_many'); end if;
  insert into dgb_reports (room_id, reporter, target, target_id, reason) values (p_room, auth.uid(), p_target, left(p_target_id, 80), left(p_reason, 500));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.dgb_block(p_user uuid, p_on boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or p_user = auth.uid() then return jsonb_build_object('ok', false, 'error', 'self'); end if;
  if p_on then insert into dgb_blocks (user_id, blocked_id) values (auth.uid(), p_user) on conflict do nothing;
  else delete from dgb_blocks where user_id = auth.uid() and blocked_id = p_user; end if;
  return jsonb_build_object('ok', true);
end $$;

-- ⑧ 이용권(결제 확인 서버만 부름) · 내 방 목록 ------------------------
-- 애플 · 구글 결제를 서버(Edge Function)가 확인한 뒤 service_role 로 부릅니다. 같은 거래번호는 한 번만.
create or replace function public.dgb_pass_grant(p_room uuid, p_user uuid, p_store text, p_tx text, p_as_owner boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r dgb_rooms; s dgb_shops; st timestamptz; en timestamptz; own boolean := false;
begin
  if exists (select 1 from dgb_passes where tx_id = p_tx) then return jsonb_build_object('ok', true, 'dup', true); end if;
  select * into r from dgb_rooms where id = p_room for update; if r.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  select * into s from dgb_shops where id = r.shop_id for update;
  st := greatest(now(), coalesce(r.plan_until, now())); en := st + interval '1 year';
  if p_as_owner and s.owner_id is null then
    update dgb_shops set owner_id = p_user, updated_at = now() where id = s.id; own := true;
    insert into dgb_members (room_id, user_id, nick, role) values (p_room, p_user, left(s.name, 10) || ' 사장님', 'owner')
    on conflict (room_id, user_id) do update set role = 'owner', state = 'in';
    insert into dgb_msgs (room_id, kind, body) values (p_room, 'system', '사장님이 들어오셨어요! 이제 특가와 주문을 쓸 수 있어요.');
  end if;
  insert into dgb_passes (room_id, user_id, store, tx_id, as_owner, starts_at, ends_at) values (p_room, p_user, p_store, p_tx, own or (p_as_owner and s.owner_id = p_user), st, en);
  update dgb_rooms set plan_until = en where id = p_room;
  if not own and not (s.owner_id is not distinct from p_user) then
    insert into dgb_msgs (room_id, kind, body)
    select p_room, 'system', nick || '님이 이용권을 결제해 방을 열어 주셨어요 🏅' from dgb_members where room_id = p_room and user_id = p_user;
  end if;
  return jsonb_build_object('ok', true, 'plan_until', en, 'owner', own);
end $$;

create or replace function public.dgb_my_rooms()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('room', r.id, 'name', s.name, 'area', s.area, 'photo', s.photos[1], 'state', _dgb_state(r),
           'role', m.role, 'unread', (select count(*) from dgb_msgs x where x.room_id = r.id and x.id > m.last_read),
           'deals', (select count(*) from dgb_deals d where d.room_id = r.id and d.active and d.until >= current_date))
         order by r.last_msg_at desc nulls last), '[]')
  from dgb_members m join dgb_rooms r on r.id = m.room_id join dgb_shops s on s.id = r.shop_id
  where m.user_id = auth.uid() and m.state = 'in' $$;

-- ⑨ 권한 ------------------------------------------------------------
do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and (p.proname like 'dgb\_%' or p.proname like '\_dgb\_%') loop
    execute format('revoke all on function %s from public', f.sig);
    if f.proname like '\_dgb\_%' or f.proname = 'dgb_pass_grant' then
      execute format('grant execute on function %s to service_role', f.sig);
    elsif f.proname in ('dgb_search', 'dgb_dupes', 'dgb_room') then
      execute format('grant execute on function %s to anon, authenticated', f.sig);   -- 로그인 전에도 찾아보기 · 방 미리 보기
    else
      execute format('grant execute on function %s to authenticated', f.sig);
    end if;
  end loop;
end $$;

select 'dangolbang ok' as result, (select count(*) from public.dgb_rooms) as rooms;
