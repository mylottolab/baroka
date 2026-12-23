-- =====================================================================
-- 69 · 단톡방 이용권 선물 (2026-12-24) — 가림 서버(qmwaraittiurkynszjts)에서 실행
--
--   웹(dantok.kr/gift.html)에서 단톡방 상품을 「선물로」 사면, 산 사람에게 붙이지 않고 선물 번호(12자)를 만듭니다.
--   받는 분이 링크를 열어 「내 단톡방에 붙이기」를 누르면, 그분 계정으로 dt_grant_paid 가 그대로 돕니다.
--     · 방 이용 1년  → 받는 분이 고른 방을 1년 연장, 또는 「다음에 만드는 방」용 미리 산 이용권 1장(68)
--     · 방 +10GB · 음성 +300분 · 영상 +100분 → 받는 분이 들어가 있는 방 하나에
--     · 내 갤러리 5GB · 15GB → 받는 분의 갤러리에
--   번호 한 개는 한 번만 받을 수 있고, 받기와 넣기는 한 번에(둘 중 하나가 실패하면 둘 다 없던 일) 처리됩니다.
--
--   ① dt_gifts            선물 (산 결제 1건 = 선물 1개)
--   ② dt_gift_issue       결제가 끝나면 선물 번호 만들기 (aliascall-web-pay 가 부름 · service_role)
--   ③ dt_gift_peek        번호로 선물 내용 보기 (누구나 · 산 사람 계정은 보이지 않음)
--   ④ dt_gift_redeem      내 단톡방에 붙이기 (로그인한 받는 분)
--   ⑤ dt_my_gifts         내가 보낸 선물 목록 (다시 보내기용)
--   ⑥ 🛠 발송 · 장착 서비스 — 받는 분이 직접 받기 어려울 때
--      dt_gift_install      산 분(또는 운영자)이 받는 분의 「방 초대 코드」나 「단톡방 아이디」로 바로 붙여 줌
--      dt_gift_request      산 분이 「대신 붙여 주세요」를 운영자에게 맡김 (방 코드 · 아이디 · 메모)
--      admin_dt_gifts       운영자 화면: 맡긴 선물 목록
--   다시 돌려도 안전합니다. 맨 아래 'dantok gift ok' 가 나오면 끝.
-- =====================================================================

-- ① 선물 ---------------------------------------------------------------
create table if not exists public.dt_gifts (
  code         text primary key,                    -- 12자 (보일 때 4-4-4) · 헷갈리는 글자(0 O 1 I L) 없음
  payment_id   uuid not null unique,
  sku          text not null,
  buyer        uuid not null,
  sender_name  text,
  message      text,
  status       text not null default 'paid' check (status in ('paid', 'redeemed', 'canceled')),
  redeemed_by  uuid,
  redeemed_at  timestamptz,
  result       jsonb,
  created_at   timestamptz not null default now()
);
-- 🛠 발송 · 장착 서비스 (맡긴 내용 · 누가 붙였는지)
alter table public.dt_gifts add column if not exists req_room_code text;
alter table public.dt_gifts add column if not exists req_user_id   text;
alter table public.dt_gifts add column if not exists req_memo      text;
alter table public.dt_gifts add column if not exists req_at        timestamptz;
alter table public.dt_gifts add column if not exists installed_by  text;   -- 'self'(받는 분) · 'buyer'(산 분) · 'staff'(운영자)
create index if not exists dt_gifts_buyer_idx on public.dt_gifts (buyer, created_at desc);
alter table public.dt_gifts enable row level security;   -- 화면에서 직접 읽고 쓰지 않음(함수만)
revoke all on public.dt_gifts from anon, authenticated;
grant all on public.dt_gifts to service_role;

-- 번호 만들기 (32자: 헷갈리는 0 O 1 I L 뺌) -----------------------------
create or replace function public._dt_gift_code()
returns text language plpgsql volatile set search_path = public as $$
declare a text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'; c text; i int;
begin
  loop
    c := '';
    for i in 1..12 loop c := c || substr(a, 1 + floor(random() * length(a))::int, 1); end loop;
    exit when not exists (select 1 from dt_gifts where code = c);
  end loop;
  return c;
end $$;

-- ② 선물 번호 만들기 (결제 1건에 한 번 · 다시 불러도 같은 번호) ---------
create or replace function public.dt_gift_issue(p_payment uuid, p_buyer uuid, p_sku text, p_sender text, p_message text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare g dt_gifts;
begin
  if p_sku not in ('dantok_room_1y', 'dantok_room_10g', 'dantok_voice_300', 'dantok_video_100', 'dantok_gal_5g', 'dantok_gal_15g') then
    return jsonb_build_object('ok', false, 'error', 'not_giftable'); end if;
  select * into g from dt_gifts where payment_id = p_payment;
  if g.code is null then
    insert into dt_gifts (code, payment_id, sku, buyer, sender_name, message)
    values (_dt_gift_code(), p_payment, p_sku, p_buyer, nullif(left(btrim(coalesce(p_sender, '')), 20), ''), nullif(left(btrim(coalesce(p_message, '')), 200), ''))
    on conflict (payment_id) do nothing;
    select * into g from dt_gifts where payment_id = p_payment;
  end if;
  return jsonb_build_object('ok', true, 'kind', 'dantok', 'gift', true, 'code', g.code, 'sku', g.sku);
end $$;

-- 받는 분이 적은 번호 다듬기 (빈칸 · 줄표 빼고 대문자) ---------------------
create or replace function public._dt_gift_norm(p text)
returns text language sql immutable as $$ select upper(regexp_replace(coalesce(p, ''), '[^0-9A-Za-z]', '', 'g')) $$;

-- ③ 번호로 선물 보기 ----------------------------------------------------
create or replace function public.dt_gift_peek(p_code text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare g dt_gifts;
begin
  select * into g from dt_gifts where code = _dt_gift_norm(p_code);
  if g.code is null then return jsonb_build_object('ok', false, 'error', 'no_gift'); end if;
  return jsonb_build_object('ok', true, 'sku', g.sku, 'sender', g.sender_name, 'message', g.message, 'status', g.status,
                            'created_at', g.created_at, 'redeemed_at', g.redeemed_at,
                            'mine', coalesce(g.buyer = auth.uid(), false), 'got', coalesce(g.redeemed_by = auth.uid(), false));
end $$;

-- ④ 내 단톡방에 붙이기 ---------------------------------------------------
--   p_target: 방 번호(uuid) · 'new'(방 이용 1년을 다음에 만드는 방용으로) · 비움(갤러리)
create or replace function public.dt_gift_redeem(p_code text, p_target text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); g dt_gifts; v jsonb; v_target text := nullif(btrim(coalesce(p_target, '')), '');
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  select * into g from dt_gifts where code = _dt_gift_norm(p_code) for update;
  if g.code is null then return jsonb_build_object('ok', false, 'error', 'no_gift'); end if;
  if g.status = 'redeemed' then return jsonb_build_object('ok', false, 'error', 'used', 'got', g.redeemed_by = v_uid); end if;
  if g.status <> 'paid' then return jsonb_build_object('ok', false, 'error', 'canceled'); end if;
  if g.sku in ('dantok_gal_5g', 'dantok_gal_15g') then v_target := null;
  elsif g.sku = 'dantok_room_1y' and coalesce(v_target, 'new') = 'new' then v_target := 'new';
  elsif v_target is null then return jsonb_build_object('ok', false, 'error', 'pick_room'); end if;
  v := dt_grant_paid(v_uid, g.sku, v_target, g.payment_id, 'gift');
  if v is null or coalesce((v ->> 'ok')::boolean, false) = false then
    return coalesce(v, '{}'::jsonb) || jsonb_build_object('ok', false, 'error', coalesce(v ->> 'error', 'no_target')); end if;
  update dt_gifts set status = 'redeemed', redeemed_by = v_uid, redeemed_at = now(), result = v, installed_by = 'self' where code = g.code;
  return v || jsonb_build_object('ok', true, 'gift', true, 'sku', g.sku);
end $$;

-- ⑥ 🛠 대신 붙여 주기 — 산 분(자기 선물만) 또는 운영자
--   방 상품: p_room_code(방 초대 코드 6자) 로 그 방에 · 방 이용 1년은 아이디만 있으면 그분의 「미리 산 이용권」으로도
--   갤러리: p_user_id(단톡방 아이디 — 「휴대폰 바꿀 때」로 정한 것)
create or replace function public.dt_gift_install(p_code text, p_room_code text default null, p_user_id text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); g dt_gifts; v_admin boolean := coalesce(public.is_global_admin(), false);
        rm dt_rooms; v_user uuid; v_target text; v jsonb; v_rc text := upper(btrim(coalesce(p_room_code, ''))); v_id text := lower(btrim(coalesce(p_user_id, '')));
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  select * into g from dt_gifts where code = _dt_gift_norm(p_code) for update;
  if g.code is null then return jsonb_build_object('ok', false, 'error', 'no_gift'); end if;
  if not v_admin and g.buyer <> v_uid then return jsonb_build_object('ok', false, 'error', 'not_mine'); end if;
  if g.status = 'redeemed' then return jsonb_build_object('ok', false, 'error', 'used'); end if;
  if g.status <> 'paid' then return jsonb_build_object('ok', false, 'error', 'canceled'); end if;
  if v_id <> '' then
    select id into v_user from auth.users where lower(email) = v_id || '@dantok.guest.aliascall.internal';
    if v_user is null then return jsonb_build_object('ok', false, 'error', 'no_user'); end if;
  end if;
  if g.sku in ('dantok_gal_5g', 'dantok_gal_15g') then
    if v_user is null then return jsonb_build_object('ok', false, 'error', 'need_user'); end if;
    v_target := null;
  elsif v_rc <> '' then
    select * into rm from dt_rooms where code = v_rc and status = 'active';
    if rm.id is null then return jsonb_build_object('ok', false, 'error', 'no_room'); end if;
    if v_user is not null and not exists (select 1 from dt_members where room_id = rm.id and user_id = v_user and state = 'in') then
      return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
    v_user := coalesce(v_user, rm.owner_id);   -- 방 상품은 방 전체가 함께 쓰므로, 아이디가 없으면 방장 이름으로 넣습니다
    v_target := rm.id::text;
  elsif g.sku = 'dantok_room_1y' and v_user is not null then
    v_target := 'new';                          -- 아이디만: 그분의 「미리 산 이용권」 1장 (다음에 만드는 방에)
  else
    return jsonb_build_object('ok', false, 'error', 'need_room');
  end if;
  v := dt_grant_paid(v_user, g.sku, v_target, g.payment_id, case when v_admin and g.buyer <> v_uid then 'gift_staff' else 'gift_buyer' end);
  if v is null or coalesce((v ->> 'ok')::boolean, false) = false then
    return coalesce(v, '{}'::jsonb) || jsonb_build_object('ok', false, 'error', coalesce(v ->> 'error', 'no_target')); end if;
  update dt_gifts set status = 'redeemed', redeemed_by = v_user, redeemed_at = now(), result = v,
                      installed_by = case when v_admin and g.buyer <> v_uid then 'staff' else 'buyer' end where code = g.code;
  return v || jsonb_build_object('ok', true, 'gift', true, 'sku', g.sku, 'room', rm.name);
end $$;

-- 🛠 운영자에게 맡기기 (산 분만 · 받기 전에만 · 다시 맡기면 고쳐 씀)
create or replace function public.dt_gift_request(p_code text, p_room_code text, p_user_id text, p_memo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); g dt_gifts;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  select * into g from dt_gifts where code = _dt_gift_norm(p_code) for update;
  if g.code is null or g.buyer <> v_uid then return jsonb_build_object('ok', false, 'error', 'not_mine'); end if;
  if g.status <> 'paid' then return jsonb_build_object('ok', false, 'error', 'used'); end if;
  if btrim(coalesce(p_room_code, '') || coalesce(p_user_id, '') || coalesce(p_memo, '')) = '' then return jsonb_build_object('ok', false, 'error', 'empty'); end if;
  update dt_gifts set req_room_code = nullif(upper(btrim(coalesce(p_room_code, ''))), ''), req_user_id = nullif(lower(btrim(coalesce(p_user_id, ''))), ''),
                      req_memo = nullif(left(btrim(coalesce(p_memo, '')), 300), ''), req_at = now() where code = g.code;
  return jsonb_build_object('ok', true);
end $$;

-- 🛠 운영자 화면: 맡긴 선물 (받기 전 · 최근 순)
create or replace function public.admin_dt_gifts()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not coalesce(public.is_global_admin(), false) then raise exception 'not_admin'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('code', code, 'sku', sku, 'sender', sender_name, 'message', message, 'status', status,
           'room_code', req_room_code, 'user_id', req_user_id, 'memo', req_memo, 'req_at', req_at, 'created_at', created_at,
           'installed_by', installed_by, 'redeemed_at', redeemed_at) order by req_at desc)
    from dt_gifts where req_at is not null and req_at > now() - interval '90 days'), '[]'::jsonb);
end $$;

-- ⑤ 내가 보낸 선물 (최근 50개) -------------------------------------------
create or replace function public.dt_my_gifts()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('code', code, 'sku', sku, 'status', status, 'created_at', created_at, 'redeemed_at', redeemed_at,
                                              'req_at', req_at, 'installed_by', installed_by)
                            order by created_at desc), '[]'::jsonb)
    from (select * from dt_gifts where buyer = auth.uid() order by created_at desc limit 50) x
$$;

-- 권한 -----------------------------------------------------------------
revoke all on function public._dt_gift_code() from public, anon, authenticated;
revoke all on function public.dt_gift_issue(uuid, uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.dt_gift_issue(uuid, uuid, text, text, text) to service_role;
grant execute on function public.dt_gift_peek(text) to anon, authenticated;
revoke all on function public.dt_gift_redeem(text, text) from public, anon;
grant execute on function public.dt_gift_redeem(text, text) to authenticated;
revoke all on function public.dt_my_gifts() from public, anon;
grant execute on function public.dt_my_gifts() to authenticated;

revoke all on function public.dt_gift_install(text, text, text) from public, anon;
grant execute on function public.dt_gift_install(text, text, text) to authenticated;
revoke all on function public.dt_gift_request(text, text, text, text) from public, anon;
grant execute on function public.dt_gift_request(text, text, text, text) to authenticated;
revoke all on function public.admin_dt_gifts() from public, anon;
grant execute on function public.admin_dt_gifts() to authenticated;

select 'dantok gift ok' as result,
       (select count(*) from public.dt_gifts) as gifts,
       public.dt_can_pay(null, 'dantok_gal_5g', null) as no_user_blocked;
