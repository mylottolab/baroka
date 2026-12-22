-- =====================================================================
-- 66 · 위브 QR 시간 = AI 시간(통역과 같은 지갑) (가림 서버)  2026-12-23
--   · 위브 긴급응대도 「AI 통역 30분 / 60분」으로 산 AI 시간(interp_wallet)에서 빠집니다.
--     → 스토어에 새 상품(aliascall_weveqr30 · 60)을 등록할 필요가 없습니다.
--   · 그동안 위브 QR 지갑(weveqr_wallet)에 들어 있던 시간은 AI 시간으로 옮깁니다(한 번만).
--   · weveqr_products 는 끕니다. weveqr_credit 은 AI 시간에 넣도록 바꿉니다.
--   ⚠ 64 · 65 를 먼저 돌린 뒤 실행. 여러 번 돌려도 안전합니다.
-- =====================================================================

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
    insert into interp_wallet(account_id, seconds_left) values (s.user_id, 0) on conflict (account_id) do nothing;
    update interp_wallet set seconds_left = greatest(seconds_left - v_sec, 0), updated_at = now() where account_id = s.user_id
      returning seconds_left into v_left;
    insert into interp_ledger(account_id, delta_sec, kind, ref, note) values (s.user_id, -v_sec, 'use', null, 'weveqr ' || p_sid);
  else
    select seconds_left into v_left from interp_wallet where account_id = s.user_id;
  end if;
  update weveqr_sessions set used_sec = used_sec + v_sec, last_beat = now(),
         ended_at = case when p_close then now() else ended_at end,
         end_reason = case when p_close then p_reason else end_reason end,
         state = case when p_close then 'done' else state end
   where id = p_sid;
  return coalesce(v_left, 0);
end $$;
revoke all on function public._weveqr_charge(uuid, boolean, text) from public, anon, authenticated;

-- ── 주인: 내 QR 목록 · 남은 시간 · 상품 ──
create or replace function public.weveqr_mine() returns jsonb
language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid();
begin
  if u is null then return jsonb_build_object('ok', false, 'error', 'not_logged_in'); end if;
  return jsonb_build_object('ok', true,
    'seconds_left', coalesce((select seconds_left from interp_wallet where account_id = u), 0),
    'products', coalesce((select jsonb_agg(jsonb_build_object('code', code, 'seconds', seconds, 'price_krw', price_krw) order by seconds) from interp_products where active), '[]'::jsonb),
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
    'ai', (c.ai_on and not c.paused and coalesce((select seconds_left from interp_wallet where account_id = c.user_id), 0) >= 20));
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
  select seconds_left into v_left from interp_wallet where account_id = c.user_id;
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

-- 결제 · 선물로 시간 넣기 → 이제 AI 시간에 넣음
create or replace function public.weveqr_credit(p_user uuid, p_seconds int, p_kind text, p_ref text, p_note text default null)
returns jsonb language sql security definer set search_path = public as $$
  select interp_credit(p_user, p_seconds, case when p_kind = 'use' then 'fix' else p_kind end, p_ref, p_note);
$$;
revoke all on function public.weveqr_credit(uuid, int, text, text, text) from public, anon, authenticated;

-- 위브 QR 지갑에 남은 시간 → AI 시간으로 옮기기(한 번만 · ref 로 겹침 방지)
do $$ declare r record; begin
  for r in select user_id, seconds_left from weveqr_wallet where seconds_left > 0 loop
    perform interp_credit(r.user_id, r.seconds_left, 'gift', 'weveqr-move-' || r.user_id, '위브 QR 시간 → AI 시간');
    update weveqr_wallet set seconds_left = 0, updated_at = now() where user_id = r.user_id;
  end loop;
end $$;

update public.weveqr_products set active = false;

select 'weve qr 66 ok' as result,
       (select count(*) from weveqr_wallet where seconds_left > 0) as left_in_old_wallet,
       position('interp_wallet' in pg_get_functiondef('public._weveqr_charge(uuid, boolean, text)'::regprocedure)) > 0 as uses_ai_time;
