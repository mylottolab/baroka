-- =====================================================================
-- 71 · 🏠 단골방 웹 결제 · 방 이용권 선물 (2026-12-24)
--   가림 서버(qmwaraittiurkynszjts) · SQL Editor 에서 한 번 실행
--   · 웹(dangolbang.kr)에서 카드로 이용권 · 보충권 · 공중전화기를 삽니다 — 함수 aliascall-web-pay
--     적용은 앱과 똑같이 dgb_pass_grant (store = 'web')
--   · 방 이용권 3종(기본 · 실용 · 프리미엄)은 선물로도 삽니다 — 받는 분이 「어느 방에」를 고름
-- =====================================================================

-- ① 선물로 살 수 있는 상품 (70 + 단골방 3종) ---------------------------
create or replace function public._gift_skus()
returns text[] language sql immutable as $$
  select array['dantok_room_1y', 'dantok_room_10g', 'dantok_voice_300', 'dantok_video_100', 'dantok_gal_5g', 'dantok_gal_15g',
               'ac_plan_emergency_12m',
               'ac_plan_basic_3m', 'ac_plan_basic_6m', 'ac_plan_basic_12m',
               'ac_plan_premium_3m', 'ac_plan_premium_6m', 'ac_plan_premium_12m',
               'baroka_reg', 'baroka_g20', 'baroka_g60',
               'dangol_1y', 'dangol_plus_1y', 'dangol_premium_1y',
               'dangolbang_room_1y', 'dangolbang_plus_1y', 'dangolbang_premium_1y']
$$;

-- ② 결제 전 확인: 방이 있는지 · 보충권 · 공중전화기는 사장님 · 단골이고(보충권은 이용권 기간 안) ----
create or replace function public.dgb_web_can_pay(p_user uuid, p_room text, p_sku text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare rid uuid; r dgb_rooms; s dgb_shops; pl dgb_plans;
begin
  begin rid := p_room::uuid; exception when others then return jsonb_build_object('ok', false, 'error', 'not_found'); end;
  select * into pl from dgb_plans where sku = p_sku; if pl.sku is null then return jsonb_build_object('ok', false, 'error', 'sku'); end if;
  select * into r from dgb_rooms where id = rid; if r.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  select * into s from dgb_shops where id = r.shop_id;
  if pl.addon then
    if s.owner_id is distinct from p_user and not exists (select 1 from dgb_members where room_id = rid and user_id = p_user and state = 'in') then
      return jsonb_build_object('ok', false, 'error', 'not_member');
    end if;
    if p_sku <> 'dangolbang_payphone' and not coalesce(r.plan_until > now(), false) then
      return jsonb_build_object('ok', false, 'error', 'no_plan');
    end if;
  end if;
  return jsonb_build_object('ok', true, 'name', s.name);
end $$;

-- ③ 선물 받을 때 방 고르기: 방 주소(…room.html?r=번호)로 가게 이름 확인 — 로그인 전에도 -----------
create or replace function public.dgb_gift_room(p_room text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare rid uuid; r dgb_rooms; s dgb_shops;
begin
  begin rid := p_room::uuid; exception when others then return jsonb_build_object('ok', false, 'error', 'not_found'); end;
  select * into r from dgb_rooms where id = rid; if r.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  select * into s from dgb_shops where id = r.shop_id;
  return jsonb_build_object('ok', true, 'room', r.id, 'name', s.name, 'area', s.area, 'state', _dgb_state(r),
    'plan', case when _dgb_state(r) = 'live' then r.plan end, 'plan_until', r.plan_until);
end $$;

revoke all on function public.dgb_web_can_pay(uuid, text, text) from public, anon, authenticated;
grant execute on function public.dgb_web_can_pay(uuid, text, text) to service_role;
revoke all on function public.dgb_gift_room(text) from public;
grant execute on function public.dgb_gift_room(text) to anon, authenticated, service_role;

select 'dangolbang web gift ok' as result, array_length(public._gift_skus(), 1) as gift_skus;
