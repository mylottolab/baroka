-- =====================================================================
-- 🪙 공중전화 동전 2 (2026-12-22) — 61 다음 · 가림 서버(qmwaraittiurkynszjts) SQL Editor 에서 Run. 여러 번 돌려도 안전합니다.
--   「동전 더 받기」: 동전이 남아 있어도 언제든 20개 (두 번 잘못 누름만 막으려고 1분에 한 번)
--   수다왕은 그대로 「연결된 통화 수」로만 뽑습니다(받은 동전 · 선물과 관계없음).
--   맨 아래 'dt coins refill ok'
-- =====================================================================
create or replace function public.dt_coin_refill()
returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid(); w dt_coin_wallet;
begin
  if u is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  w := _dt_coin_w(u);
  if w.refill_at >= now() - interval '1 minute' then return jsonb_build_object('ok', false, 'error', 'wait'); end if;
  update dt_coin_wallet set coins = coins + 20, refill_at = now() where user_id = u returning * into w;
  insert into dt_coin_log (user_id, kind, delta) values (u, 'refill', 20);
  return jsonb_build_object('ok', true, 'coins', w.coins);
end $$;
grant execute on function public.dt_coin_refill() to authenticated;

select 'dt coins refill ok' as result;
