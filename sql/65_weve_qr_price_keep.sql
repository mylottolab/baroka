-- =====================================================================
-- 65 · 위브 QR — 가격 · 상품 이름 · 대화 기록 30일 보관 (가림 서버)  2026-12-22
--   · 위브 긴급응대 이용권 30분 5,500원 · 60분 9,900원
--   · 대화 기록(자막 · 한 줄 요약)은 30일 지나면 지웁니다
--     (새 연락이 올 때 · 주인이 위브 QR 화면을 열 때 함께 정리. 결제 · 사용 시간 기록(weveqr_ledger)은 전자상거래법 보관 대상이라 남김)
--   · 처음 쓰는 분에게 주는 시험 시간은 없습니다(그대로).
--   ⚠ 64 를 먼저 돌린 뒤 실행. 여러 번 돌려도 안전합니다.
-- =====================================================================
alter table public.weveqr_products add column if not exists name_ko text;
alter table public.weveqr_products add column if not exists name_en text;
update public.weveqr_products set price_krw = 5500, name_ko = '위브 긴급응대 이용권 30분', name_en = 'Weve Emergency Answering Pass 30 min' where code = 'weveqr30';
update public.weveqr_products set price_krw = 9900, name_ko = '위브 긴급응대 이용권 60분', name_en = 'Weve Emergency Answering Pass 60 min' where code = 'weveqr60';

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
  -- 🔴 65: 대화 기록(자막 · 요약)은 30일만 보관 — 새 연락이 올 때마다 30일 지난 기록을 지웁니다
  delete from weveqr_sessions where started_at < now() - interval '30 days';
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

-- 주인이 위브 QR 화면을 열 때도 30일 지난 내 기록을 정리
create or replace function public.weveqr_purge_mine() returns int
language sql security definer set search_path = public as $$
  with d as (delete from weveqr_sessions where user_id = auth.uid() and started_at < now() - interval '30 days' returning 1)
  select count(*)::int from d;
$$;
grant execute on function public.weveqr_purge_mine() to authenticated;

-- 지금 남아 있는 30일 지난 기록도 한 번 정리
delete from public.weveqr_sessions where started_at < now() - interval '30 days';

select 'weve qr 65 ok' as result,
       (select string_agg(code || ' ' || price_krw || '원 ' || name_ko, ' · ' order by seconds) from public.weveqr_products) as products,
       position('30 days' in pg_get_functiondef('public.weveqr_open(text, text)'::regprocedure)) > 0 as purge_on;
