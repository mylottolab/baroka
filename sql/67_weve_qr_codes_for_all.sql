-- =====================================================================
-- 67 · 가림콜 등록물 QR 스티커도 위브 QR 양식으로 (가림 서버)  2026-12-23
--   · 차량 · 반려동물 · 분실물 · 보호 대상 · 연락 요청 … 모든 등록물 스티커에 8자리 접근코드를 함께 인쇄합니다.
--   · 스티커를 처음 만들 때 그 등록물의 접근코드를 하나 발급합니다(weveqr_cards · 위브는 꺼 둔 채).
--     QR 값 = https://aliascall.com/q.html?c=<코드>  — 위브가 꺼져 있으면 q.html 이 곧바로 예전 연결 화면으로 보냅니다.
--   · 위브를 켜고 싶으면 「🤖 위브 QR」 화면에서 켜면 같은 스티커 그대로 위브가 먼저 받습니다.
--   · 예전에 뽑은 스티커(aliascall_connect.html?t=…)는 그대로 계속 연결됩니다.
--   ⚠ 64 를 먼저 돌린 뒤 실행. 여러 번 돌려도 안전합니다.
-- =====================================================================
create or replace function public.weveqr_ensure(p_reg uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid(); r registrations; c weveqr_cards; v_pre text;
begin
  if u is null then return jsonb_build_object('ok', false, 'error', 'not_logged_in'); end if;
  select * into r from registrations where id = p_reg and user_id = u and status = 'active';
  if not found then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  select * into c from weveqr_cards where registration_id = p_reg;
  if not found then
    v_pre := case r.category when 'vehicle' then 'car' when 'pet' then 'pet' when 'lost_item' then 'lost' when 'vulnerable_person' then 'missing' else 'custom' end;
    insert into weveqr_cards(registration_id, user_id, code, ai_on, preset)
    values (p_reg, u, _weveqr_newcode(), false, v_pre)
    on conflict (registration_id) do nothing;
    select * into c from weveqr_cards where registration_id = p_reg;
  end if;
  return jsonb_build_object('ok', true, 'code', c.code, 'preset', c.preset, 'place', c.place, 'ai_on', c.ai_on, 'category', r.category);
end $$;
grant execute on function public.weveqr_ensure(uuid) to authenticated;

select 'weve qr 67 ok' as result;
