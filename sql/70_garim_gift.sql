-- =====================================================================
-- 70 · 가림콜 · 바로카 · 단골창구 이용권 선물 (2026-12-24) — 가림 서버(qmwaraittiurkynszjts)에서 실행 (69 다음)
--
--   69 의 단톡방 선물 장치(dt_gifts)를 가림콜 · 바로카 · 단골창구 상품에도 씁니다.
--   단톡방 상품은 69 그대로(dt_gift_redeem · dt_gift_install).
--   나머지 상품은 받을 때 aliascall-web-pay 함수가 「산 것과 똑같이」 받는 분 계정에 넣습니다
--   (긴급 이용권 연장 · 새 회선 만들기 · 바로카 권 · 단골창구 기간). 그래서 받는 순서가 셋입니다:
--     gift_claim  → (함수가 넣기) → gift_finish     실패하면 gift_unclaim 으로 되돌림
--
--   ① dt_gifts 에 「받는 중(claiming)」 상태 · claimed_at
--   ② dt_gift_issue        선물로 살 수 있는 상품 늘림
--   ③ gift_claim / gift_finish / gift_unclaim   함수 전용(service_role)
--   ④ gift_user_by_login   아이디 · 닉네임으로 계정 찾기 (대신 붙여 주기 · 함수 전용)
--   ⑤ dt_gift_redeem · dt_gift_install    단톡방 외 상품은 「use_web」 으로 돌려보냄(함수가 맡음)
--   다시 돌려도 안전합니다. 맨 아래 'garim gift ok' 가 나오면 끝.
-- =====================================================================

-- ① 받는 중 상태 --------------------------------------------------------
alter table public.dt_gifts add column if not exists claimed_at timestamptz;
alter table public.dt_gifts drop constraint if exists dt_gifts_status_check;
alter table public.dt_gifts add constraint dt_gifts_status_check check (status in ('paid', 'claiming', 'redeemed', 'canceled'));

create or replace function public._gift_skus()
returns text[] language sql immutable as $$
  select array['dantok_room_1y', 'dantok_room_10g', 'dantok_voice_300', 'dantok_video_100', 'dantok_gal_5g', 'dantok_gal_15g',
               'ac_plan_emergency_12m',
               'ac_plan_basic_3m', 'ac_plan_basic_6m', 'ac_plan_basic_12m',
               'ac_plan_premium_3m', 'ac_plan_premium_6m', 'ac_plan_premium_12m',
               'baroka_reg', 'baroka_g20', 'baroka_g60',
               'dangol_1y', 'dangol_plus_1y', 'dangol_premium_1y']
$$;

-- ② 선물 번호 만들기 (69 와 같고 상품만 늘림) -----------------------------
create or replace function public.dt_gift_issue(p_payment uuid, p_buyer uuid, p_sku text, p_sender text, p_message text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare g dt_gifts;
begin
  if not (p_sku = any(_gift_skus())) then return jsonb_build_object('ok', false, 'error', 'not_giftable'); end if;
  select * into g from dt_gifts where payment_id = p_payment;
  if g.code is null then
    insert into dt_gifts (code, payment_id, sku, buyer, sender_name, message)
    values (_dt_gift_code(), p_payment, p_sku, p_buyer, nullif(left(btrim(coalesce(p_sender, '')), 20), ''), nullif(left(btrim(coalesce(p_message, '')), 200), ''))
    on conflict (payment_id) do nothing;
    select * into g from dt_gifts where payment_id = p_payment;
  end if;
  return jsonb_build_object('ok', true, 'kind', case when p_sku like 'dantok_%' then 'dantok' else 'garim' end, 'gift', true, 'code', g.code, 'sku', g.sku);
end $$;

-- ③ 받기 (함수 전용) -----------------------------------------------------
--   p_by: 'self'(받는 분) · 'buyer'(산 분이 대신) · 'staff'(운영자가 대신)
create or replace function public.gift_claim(p_code text, p_user uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare g dt_gifts;
begin
  select * into g from dt_gifts where code = _dt_gift_norm(p_code) for update;
  if g.code is null then return jsonb_build_object('ok', false, 'error', 'no_gift'); end if;
  if g.sku like 'dantok_%' then return jsonb_build_object('ok', false, 'error', 'use_dantok'); end if;
  if g.status = 'redeemed' then return jsonb_build_object('ok', false, 'error', 'used'); end if;
  if g.status = 'canceled' then return jsonb_build_object('ok', false, 'error', 'canceled'); end if;
  if g.status = 'claiming' and g.claimed_at > now() - interval '10 minutes' then return jsonb_build_object('ok', false, 'error', 'busy'); end if;
  update dt_gifts set status = 'claiming', claimed_at = now(), redeemed_by = p_user where code = g.code;
  return jsonb_build_object('ok', true, 'code', g.code, 'sku', g.sku, 'payment_id', g.payment_id, 'buyer', g.buyer);
end $$;

create or replace function public.gift_finish(p_code text, p_user uuid, p_result jsonb, p_by text)
returns void language sql security definer set search_path = public as $$
  update dt_gifts set status = 'redeemed', redeemed_by = p_user, redeemed_at = now(), result = p_result,
                      installed_by = case when p_by in ('self', 'buyer', 'staff') then p_by else 'self' end
   where code = _dt_gift_norm(p_code) and status = 'claiming'
$$;

create or replace function public.gift_unclaim(p_code text)
returns void language sql security definer set search_path = public as $$
  update dt_gifts set status = 'paid', claimed_at = null, redeemed_by = null where code = _dt_gift_norm(p_code) and status = 'claiming'
$$;

-- ④ 아이디 · 닉네임으로 계정 찾기 (가림콜 · 바로카 · 단골창구 닉네임, 단톡방 아이디) ---
--   화면들이 닉네임을 encodeURIComponent(소문자 · 영문 · 숫자 · 한글만) + '@guest.aliascall.internal' 로 씁니다
create or replace function public._uri_enc(p text)
returns text language plpgsql immutable as $$
declare o text := ''; ch text; b bytea; i int;
begin
  foreach ch in array regexp_split_to_array(coalesce(p, ''), '') loop
    if ch ~ '^[A-Za-z0-9_.!~*''()-]$' then o := o || ch;
    else b := convert_to(ch, 'UTF8'); for i in 0..length(b) - 1 loop o := o || '%' || upper(lpad(to_hex(get_byte(b, i)), 2, '0')); end loop; end if;
  end loop;
  return o;
end $$;

create or replace function public.gift_user_by_login(p_login text)
returns uuid language plpgsql stable security definer set search_path = public, auth as $$
declare n text := lower(btrim(coalesce(p_login, ''))); v uuid;
begin
  if n = '' then return null; end if;
  if position('@' in n) > 0 then select id into v from auth.users where lower(email) = n; return v; end if;
  select id into v from auth.users where lower(email) = lower(_uri_enc(regexp_replace(n, '[^a-z0-9가-힣]', '', 'g'))) || '@guest.aliascall.internal' limit 1;
  if v is null then select id into v from auth.users where lower(email) = n || '@dantok.guest.aliascall.internal'; end if;
  return v;
end $$;

-- ⑤ 단톡방 외 상품은 함수(웹)로 받기 --------------------------------------
create or replace function public.dt_gift_redeem(p_code text, p_target text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); g dt_gifts; v jsonb; v_target text := nullif(btrim(coalesce(p_target, '')), '');
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  select * into g from dt_gifts where code = _dt_gift_norm(p_code) for update;
  if g.code is null then return jsonb_build_object('ok', false, 'error', 'no_gift'); end if;
  if g.sku not like 'dantok_%' then return jsonb_build_object('ok', false, 'error', 'use_web'); end if;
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

-- 단톡방 「대신 붙여 주기」도 단톡방 상품만 (나머지는 함수 gift_install)
do $$ begin
  if not exists (select 1 from pg_proc where proname = '_dt_gift_install69') then
    alter function public.dt_gift_install(text, text, text) rename to _dt_gift_install69;
  end if;
end $$;
create or replace function public.dt_gift_install(p_code text, p_room_code text default null, p_user_id text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from dt_gifts where code = _dt_gift_norm(p_code) and sku not like 'dantok_%') then
    return jsonb_build_object('ok', false, 'error', 'use_web'); end if;
  return _dt_gift_install69(p_code, p_room_code, p_user_id);
end $$;

-- 운영자 화면: 상품이 늘어난 것 외에는 69 와 같음 (맡긴 것 + 받는 중에 멈춘 것)
create or replace function public.admin_dt_gifts()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not coalesce(public.is_global_admin(), false) then raise exception 'not_admin'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('code', code, 'sku', sku, 'sender', sender_name, 'message', message, 'status', status,
           'room_code', req_room_code, 'user_id', req_user_id, 'memo', req_memo, 'req_at', coalesce(req_at, claimed_at), 'created_at', created_at,
           'installed_by', installed_by, 'redeemed_at', redeemed_at) order by coalesce(req_at, claimed_at) desc)
    from dt_gifts where (req_at is not null and req_at > now() - interval '90 days') or status = 'claiming'), '[]'::jsonb);
end $$;

-- 권한 -----------------------------------------------------------------
revoke all on function public.gift_claim(text, uuid) from public, anon, authenticated;
revoke all on function public.gift_finish(text, uuid, jsonb, text) from public, anon, authenticated;
revoke all on function public.gift_unclaim(text) from public, anon, authenticated;
revoke all on function public.gift_user_by_login(text) from public, anon, authenticated;
revoke all on function public._uri_enc(text) from public, anon, authenticated;
grant execute on function public.gift_claim(text, uuid), public.gift_finish(text, uuid, jsonb, text), public.gift_unclaim(text), public.gift_user_by_login(text) to service_role;
revoke all on function public._dt_gift_install69(text, text, text) from public, anon, authenticated;
revoke all on function public.dt_gift_install(text, text, text) from public, anon;
grant execute on function public.dt_gift_install(text, text, text) to authenticated;
revoke all on function public.dt_gift_redeem(text, text) from public, anon;
grant execute on function public.dt_gift_redeem(text, text) to authenticated;

select 'garim gift ok' as result, array_length(public._gift_skus(), 1) as giftable_items,
       (select count(*) from public.dt_gifts) as gifts;
