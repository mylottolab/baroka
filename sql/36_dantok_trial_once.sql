-- =====================================================================
-- 💬 단톡방 · 야자타임 · BOSS — 무료 7일은 한 사람당 한 번만 (2026-12-08) — 가림 서버 SQL Editor 에서 Run
--   가림 서버(qmwaraittiurkynszjts). 32_yaja_boss.sql · garim_ppo_03_limits.sql 다음. 여러 번 돌려도 안전합니다.
--
--   ① 처음 만드는 방 하나에만 7일 무료. 두 번째 방부터는 만들자마자 「기간 끝」 →
--      방장이나 방 사람 누구나 이용권(1년)을 사면 열립니다.
--      단톡방 · 야자타임 · BOSS 는 따로 셉니다(각 앱 처음 방 하나씩).
--      지금까지 방을 만든 적 있는 분은 「이미 썼음」으로 칩니다(지금 방장 기준).
--   ② 폰플러스원 요금제로 만드는 모임방은 이 규칙과 관계없이 그대로입니다.
--   ③ 폰플러스원 모임방: 요금제가 살아 있는 동안은 7일이 지나도 계속 열려 있게 합니다.
--      (지금은 폰플러스원 모임방도 7일이 지나면 「기간 끝」이 되는데,
--       폰플러스원 안에서는 단톡방 이용권을 살 수 없어 다시 열 방법이 없었습니다)
--   맨 아래 'dantok trial once ok' 가 나오면 끝.
-- =====================================================================

-- 0) 무료 7일을 쓴 기록 (사람 · 앱 종류마다 한 줄)
create table if not exists public.dt_trial_used (
  user_id  uuid not null,
  kind     text not null default 'dantok',
  room_id  uuid,
  used_at  timestamptz not null default now(),
  primary key (user_id, kind)
);
alter table public.dt_trial_used enable row level security;   -- 앱에서 직접 읽고 쓰지 않음(함수로만)
grant all on table public.dt_trial_used to service_role;

-- 지금까지 방을 만든 분은 「이미 썼음」 (폰플러스원 요금제 계정은 빼고)
insert into public.dt_trial_used (user_id, kind, room_id, used_at)
select distinct on (r.owner_id, r.kind) r.owner_id, r.kind, r.id, r.created_at
  from public.dt_rooms r
 where r.owner_id is not null
   and not exists (select 1 from public.ppo_garim_ent e where e.garim_user = r.owner_id)
 order by r.owner_id, r.kind, r.created_at
on conflict do nothing;

-- ① 방 만들기 — garim_ppo_03_limits.sql 의 dt_create 그대로 + 무료 7일 한 번
create or replace function public.dt_create(p_name text, p_nick text, p_ends_on date default null, p_away_days int default 60)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_id uuid; v_code text; v_nick text := _dt_nick(p_nick); e ppo_garim_ent; v_lim int := 5;
        v_trial boolean := true;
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
  -- 무료 7일: 폰플러스원 요금제 계정이 아니고, 단톡방에서 아직 쓴 적이 없을 때만
  if e.garim_user is null then
    v_trial := not exists (select 1 from dt_trial_used where user_id = v_uid and kind = 'dantok');
  end if;
  v_code := _dt_code();
  insert into dt_rooms (code, name, owner_id, ends_on, away_days, until)
  values (v_code, left(btrim(p_name), 30), v_uid, p_ends_on, coalesce(p_away_days, 60),
          case when v_trial then now() + interval '7 days' else now() end)
  returning id into v_id;
  if e.garim_user is null and v_trial then
    insert into dt_trial_used (user_id, kind, room_id) values (v_uid, 'dantok', v_id) on conflict do nothing;
  end if;
  insert into dt_members (room_id, user_id, nick, color, role) values (v_id, v_uid, v_nick, floor(random() * 8)::int, 'owner');
  perform _dt_sys(v_id, v_nick || '님이 방을 만들었어요. (방장이 ' || coalesce(p_away_days, 60) || '일 동안 자리를 비우면 다른 분이 방장을 맡을 수 있어요)');
  if not v_trial then
    perform _dt_sys(v_id, '무료 7일은 처음 만든 방 하나에만 있어요. ☰ 메뉴에서 이용권(1년)을 사면 이 방을 바로 쓸 수 있어요. 방 사람 누구나 살 수 있어요.');
  end if;
  return jsonb_build_object('ok', true, 'id', v_id, 'code', v_code, 'trial', v_trial);
end $$;

-- 야자타임 · BOSS: 방을 만든 바로 뒤 종류를 정할 때 그 앱 기준으로 다시 셉니다
create or replace function public.dt_set_kind(p_room uuid, p_kind text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r dt_rooms; e ppo_garim_ent; v_trial boolean;
begin
  select * into r from dt_rooms where id = p_room;
  if r.id is null or r.owner_id is distinct from auth.uid() then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if p_kind not in ('dantok', 'yaja', 'boss') then return jsonb_build_object('ok', false, 'error', 'kind'); end if;
  if r.kind = p_kind then return jsonb_build_object('ok', true); end if;
  update dt_rooms set kind = p_kind, talk = case p_kind when 'yaja' then 'ban' else 'free' end where id = p_room;
  if p_kind = 'yaja' then
    perform _dt_sys(p_room, '🗣 야자타임공화국 입국을 환영해! 여기선 나이 · 직급 없이 모두 반말이야. 존댓말은 「존댓말 타임」에만.');
  elsif p_kind = 'boss' then
    perform _dt_sys(p_room, '👑 BOSS공화국 — 이 방은 보스 맘대로! 단, 나가기 · 신고 · 차단은 누구나 언제든 할 수 있어요.');
  end if;
  -- 막 만든 방(30분 안 · 아직 연장 안 함)이면 무료 7일을 새 종류 기준으로 다시 정합니다
  e := _ppo_ent(auth.uid());
  if e.garim_user is null and r.created_at > now() - interval '30 minutes' and r.until <= r.created_at + interval '7 days 5 minutes' then
    delete from dt_trial_used where room_id = p_room and kind = r.kind;          -- 단톡방 기준으로 잡혔던 것은 돌려 드림
    v_trial := not exists (select 1 from dt_trial_used where user_id = auth.uid() and kind = p_kind);
    if v_trial then
      insert into dt_trial_used (user_id, kind, room_id) values (auth.uid(), p_kind, p_room) on conflict do nothing;
      update dt_rooms set until = greatest(until, r.created_at + interval '7 days') where id = p_room;
    else
      update dt_rooms set until = least(until, now()) where id = p_room;
      perform _dt_sys(p_room, '무료 7일은 처음 만든 방 하나에만 있어요. ☰ 메뉴에서 이용권(1년)을 사면 이 방을 바로 쓸 수 있어요. 방 사람 누구나 살 수 있어요.');
    end if;
    return jsonb_build_object('ok', true, 'trial', v_trial);
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- ③ 글을 쓸 수 있는 방인가 — 방장의 폰플러스원 요금제가 살아 있으면 이용 기간이 지나도 열림
create or replace function public._dt_live(r dt_rooms) returns boolean language sql stable security definer set search_path = public as $$
  select r.status = 'active'
     and (r.until > now()
          or exists (select 1 from ppo_garim_ent e where e.garim_user = r.owner_id and e.plan is not null and e.until > now()))
     and (r.ends_on is null or r.ends_on >= (now() at time zone 'Asia/Seoul')::date)
$$;

select 'dantok trial once ok' as result,
       (select count(*) from public.dt_trial_used) as trial_used_rows,
       (select count(*) from public.dt_rooms r where exists (select 1 from ppo_garim_ent e where e.garim_user = r.owner_id and e.plan is not null and e.until > now())) as ppo_rooms_kept_open;
