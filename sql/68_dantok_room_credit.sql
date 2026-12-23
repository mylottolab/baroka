-- =====================================================================
-- 68 · 단톡방 「방 이용권 먼저 사기」 (2026-12-24) — 가림 서버(qmwaraittiurkynszjts)에서 실행
--
--   방을 만들기 전에 「방 이용 1년」을 먼저 살 수 있습니다(방을 고르지 않고 사면 「미리 산 이용권」 1장).
--   그 사람이 다음에 방을 만들면 그 방에 바로 붙고, 1년은 「방을 만든 날」부터 셉니다.
--   (무료 7일 체험은 쓰지 않고 남겨 둡니다 — 이용권이 붙은 방은 체험이 필요 없으므로)
--
--   ① dt_room_credits      미리 산 이용권 (쓰면 room_id · used_at 이 채워짐)
--   ② dt_can_pay           dantok_room_1y 는 방이 없어도(target 비움 · 'new') 살 수 있게
--   ③ dt_grant_paid        방 없이 산 1년 이용권 → 미리 산 이용권 1장 (53 의 나머지는 그대로)
--   ④ dt_create            방을 만들 때 미리 산 이용권이 있으면 바로 붙임 (36 의 나머지는 그대로)
--   ⑤ dt_my_credits()      내 미리 산 이용권 장수 (화면 표시용)
-- =====================================================================

-- ① 미리 산 이용권 -------------------------------------------------------
create table if not exists public.dt_room_credits (
  id          bigserial primary key,
  user_id     uuid not null,
  payment_id  uuid unique,
  created_at  timestamptz not null default now(),
  room_id     uuid references public.dt_rooms(id) on delete set null,
  used_at     timestamptz
);
create index if not exists dt_room_credits_user_idx on public.dt_room_credits (user_id) where used_at is null;
alter table public.dt_room_credits enable row level security;   -- 화면에서 직접 읽고 쓰지 않음(함수만)
revoke all on public.dt_room_credits from anon, authenticated;
grant all on public.dt_room_credits to service_role;
grant usage, select on sequence public.dt_room_credits_id_seq to service_role;

-- ② 살 수 있나 ---------------------------------------------------------
create or replace function public.dt_can_pay(p_user uuid, p_sku text, p_target text)
returns boolean language plpgsql stable security definer set search_path = public as $$
begin
  if p_user is null then return false; end if;
  -- 68: 방을 고르지 않고 사는 1년 이용권 = 미리 산 이용권
  if p_sku = 'dantok_room_1y' and coalesce(p_target, '') in ('', 'new') then return true; end if;
  if p_sku in ('dantok_room_1y', 'dantok_room_10g', 'dantok_voice_300', 'dantok_video_100') then
    return p_target ~ '^[0-9a-f-]{36}$' and exists (select 1 from dt_rooms r join dt_members m on m.room_id = r.id
             where r.id = p_target::uuid and r.status = 'active' and m.user_id = p_user and m.state = 'in'
               and (p_sku not in ('dantok_voice_300', 'dantok_video_100') or _dt_live(r)));
  end if;
  return p_sku in ('dantok_gal_5g', 'dantok_gal_15g');
end $$;

-- ③ 결제 반영 ----------------------------------------------------------
create or replace function public.dt_grant_paid(p_user uuid, p_sku text, p_target text, p_payment uuid, p_source text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare l dt_pay_log; r dt_rooms; v jsonb; v_until timestamptz; v_bytes bigint; v_nick text; v_n int;
begin
  select * into l from dt_pay_log where payment_id = p_payment;
  if l.payment_id is not null then return coalesce(l.result, '{}'::jsonb) || jsonb_build_object('already', true); end if;
  if not dt_can_pay(p_user, p_sku, p_target) then return jsonb_build_object('ok', false, 'error', 'no_target'); end if;

  -- 68: 방 없이 산 1년 이용권 → 미리 산 이용권 1장 (다음에 만드는 방에 바로 붙음)
  if p_sku = 'dantok_room_1y' and coalesce(p_target, '') in ('', 'new') then
    insert into dt_room_credits (user_id, payment_id) values (p_user, p_payment) on conflict (payment_id) do nothing;
    select count(*) into v_n from dt_room_credits where user_id = p_user and used_at is null;
    v := jsonb_build_object('ok', true, 'kind', 'dantok', 'what', 'room_credit', 'credits', v_n);
    insert into dt_pay_log (payment_id, user_id, sku, target, result, source) values (p_payment, p_user, p_sku, null, v, p_source);
    return v;
  end if;

  if p_sku in ('dantok_room_1y', 'dantok_room_10g', 'dantok_voice_300', 'dantok_video_100') then
    select nick into v_nick from dt_members where room_id = p_target::uuid and user_id = p_user;
  end if;
  if p_sku = 'dantok_room_1y' then   -- 53: 1년 연장마다 음성 600분 · 영상 60분
    update dt_rooms set until = greatest(until, now()) + interval '12 months', voice_left = voice_left + 600, video_left = video_left + 60,
                        low_alert_at = null, updated_at = now() where id = p_target::uuid returning * into r;
    perform _dt_sys(r.id, '🎉 ' || coalesce(v_nick, '') || '님이 이용 기간을 ' || to_char(r.until at time zone 'Asia/Seoul', 'YYYY.MM.DD') || '까지 늘렸어요. 통화 시간도 음성 600분 · 영상 60분 더해졌어요. 고마워요!');
    v := jsonb_build_object('ok', true, 'kind', 'dantok', 'what', 'room', 'until', r.until);
  elsif p_sku = 'dantok_room_10g' then
    insert into dt_room_packs (room_id, bytes, until, payment_id) values (p_target::uuid, 10737418240, now() + interval '12 months', p_payment);
    v := jsonb_build_object('ok', true, 'kind', 'dantok', 'what', 'room_storage', 'quota', _dt_requota(p_target::uuid));
    perform _dt_sys(p_target::uuid, '💾 ' || coalesce(v_nick, '') || '님이 방 저장 공간을 10GB 늘렸어요. 고마워요!');
  elsif p_sku in ('dantok_voice_300', 'dantok_video_100') then
    update dt_rooms set voice_left = voice_left + case when p_sku = 'dantok_voice_300' then 300 else 0 end,
                        video_left = video_left + case when p_sku = 'dantok_video_100' then 100 else 0 end,
                        low_alert_at = null, updated_at = now() where id = p_target::uuid returning * into r;
    perform _dt_sys(r.id, '📞 ' || coalesce(v_nick, '') || '님이 ' || case when p_sku = 'dantok_voice_300' then '음성 통화 300분' else '영상 통화 100분' end || '을 보충해 주셨어요. 고마워요!');
    v := jsonb_build_object('ok', true, 'kind', 'dantok', 'what', 'call', 'voice_left', r.voice_left, 'video_left', r.video_left);
  else
    v_bytes := case p_sku when 'dantok_gal_15g' then 16106127360 else 5368709120 end;
    insert into dt_user_plan (user_id, gal_bytes, until) values (p_user, v_bytes, now() + interval '12 months')
    on conflict (user_id) do update set
      gal_bytes = case when dt_user_plan.until > now() then greatest(dt_user_plan.gal_bytes, excluded.gal_bytes) else excluded.gal_bytes end,
      until = greatest(coalesce(dt_user_plan.until, now()), now()) + interval '12 months', updated_at = now()
    returning until, gal_bytes into v_until, v_bytes;
    v := jsonb_build_object('ok', true, 'kind', 'dantok', 'what', 'gallery', 'until', v_until, 'bytes', v_bytes);
  end if;
  insert into dt_pay_log (payment_id, user_id, sku, target, result, source) values (p_payment, p_user, p_sku, p_target, v, p_source);
  return v;
end $$;

-- ④ 방 만들기 ----------------------------------------------------------
create or replace function public.dt_create(p_name text, p_nick text, p_ends_on date default null, p_away_days int default 60)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_id uuid; v_code text; v_nick text := _dt_nick(p_nick); e ppo_garim_ent; v_lim int := 5;
        v_trial boolean := true; v_credit bigint; v_until timestamptz;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  if char_length(btrim(coalesce(p_name, ''))) < 1 then return jsonb_build_object('ok', false, 'error', 'no_name'); end if;
  if v_nick is null then return jsonb_build_object('ok', false, 'error', 'no_nick'); end if;
  if coalesce(p_away_days, 60) not between 7 and 365 then return jsonb_build_object('ok', false, 'error', 'away_days'); end if;
  e := _ppo_ent(v_uid);
  if e.garim_user is not null then v_lim := coalesce(e.rooms, 1000000); end if;
  if (select count(*) from dt_rooms where owner_id = v_uid and status = 'active') >= v_lim then
    return jsonb_build_object('ok', false, 'error', 'too_many_rooms', 'limit', v_lim, 'ppo', e.garim_user is not null); end if;
  if p_ends_on is not null and p_ends_on < (now() at time zone 'Asia/Seoul')::date then return jsonb_build_object('ok', false, 'error', 'bad_date'); end if;
  -- 68: 미리 산 이용권이 있으면 가장 오래된 것 한 장을 이 방에 씁니다 (1년은 오늘 = 방을 만든 날부터)
  select id into v_credit from dt_room_credits where user_id = v_uid and used_at is null order by id limit 1 for update skip locked;
  -- 무료 7일: 폰플러스원 요금제 계정이 아니고, 단톡방에서 아직 쓴 적이 없을 때만 (미리 산 이용권을 쓰면 체험은 남겨 둠)
  if v_credit is not null then
    v_trial := false;
  elsif e.garim_user is null then
    v_trial := not exists (select 1 from dt_trial_used where user_id = v_uid and kind = 'dantok');
  end if;
  v_code := _dt_code();
  insert into dt_rooms (code, name, owner_id, ends_on, away_days, until)
  values (v_code, left(btrim(p_name), 30), v_uid, p_ends_on, coalesce(p_away_days, 60),
          case when v_credit is not null then now() + interval '12 months' when v_trial then now() + interval '7 days' else now() end)
  returning id, until into v_id, v_until;
  if v_credit is not null then
    update dt_room_credits set room_id = v_id, used_at = now() where id = v_credit;
    update dt_rooms set voice_left = voice_left + 600, video_left = video_left + 60 where id = v_id;   -- 53: 1년마다 통화 시간
  elsif e.garim_user is null and v_trial then
    insert into dt_trial_used (user_id, kind, room_id) values (v_uid, 'dantok', v_id) on conflict do nothing;
  end if;
  insert into dt_members (room_id, user_id, nick, color, role) values (v_id, v_uid, v_nick, floor(random() * 8)::int, 'owner');
  perform _dt_sys(v_id, v_nick || '님이 방을 만들었어요. (방장이 ' || coalesce(p_away_days, 60) || '일 동안 자리를 비우면 다른 분이 방장을 맡을 수 있어요)');
  if v_credit is not null then
    perform _dt_sys(v_id, '🎫 미리 산 이용권을 이 방에 붙였어요. ' || to_char(v_until at time zone 'Asia/Seoul', 'YYYY.MM.DD') || '까지 쓸 수 있고, 통화 시간 음성 600분 · 영상 60분도 함께 생겼어요.');
  elsif not v_trial then
    perform _dt_sys(v_id, '무료 7일은 처음 만든 방 하나에만 있어요. ☰ 메뉴에서 이용권(1년)을 사면 이 방을 바로 쓸 수 있어요. 방 사람 누구나 살 수 있어요.');
  end if;
  return jsonb_build_object('ok', true, 'id', v_id, 'code', v_code, 'trial', v_trial, 'credit', v_credit is not null);
end $$;

-- ⑤ 내 미리 산 이용권 장수 ----------------------------------------------
create or replace function public.dt_my_credits()
returns int language sql stable security definer set search_path = public as $$
  select count(*)::int from dt_room_credits where user_id = auth.uid() and used_at is null
$$;

-- 권한 -----------------------------------------------------------------
revoke all on function public.dt_my_credits() from public, anon;
grant execute on function public.dt_my_credits() to authenticated;
revoke all on function public.dt_create(text, text, date, int) from public, anon;
grant execute on function public.dt_create(text, text, date, int) to authenticated;
revoke all on function public.dt_can_pay(uuid, text, text) from public, anon, authenticated;
grant execute on function public.dt_can_pay(uuid, text, text) to service_role;
revoke all on function public.dt_grant_paid(uuid, text, text, uuid, text) from public, anon, authenticated;
grant execute on function public.dt_grant_paid(uuid, text, text, uuid, text) to service_role;

select 'dantok room credit ok' as result,
  (select count(*) from public.dt_room_credits) as credits,
  has_function_privilege('authenticated', 'public.dt_create(text, text, date, integer)', 'execute') as can_create;
