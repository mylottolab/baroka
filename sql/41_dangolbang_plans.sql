-- =====================================================================
-- 🏠 단골방 요금제 3단계 · 연간 통화 한도 · 보충권 · 손님끼리 통화 허용 (2026-12-10) — 40 다음에 실행. 여러 번 실행해도 됩니다.
--   단골창구 기준(22_dangol_plans.sql)과 같은 값 — 원가를 보고 나중에 dgb_plans 표만 고치면 됩니다.
--              값(1년)   글 · 쪽지 · 특가 · 주문   사진 보관   번호 숨김 음성   영상통화(4명)
--   기본형      9,900원   무제한                    –           –               –
--   실용형     19,800원   무제한                    3GB         연 3,600분      –
--   프리미엄형 33,000원   무제한                    6GB         연 7,200분      연 600분
--   보충권(사장님만): 음성 +300분 3,300원 · 영상 +100분 3,300원 · 보관 +1GB 1,100원 (이용권 기간 동안)
--   한도는 방 전체가 함께 씀. 사장님이 「손님끼리 통화 허용」을 끄면 손님끼리 통화는 막히고 사장님 ↔ 손님 통화만.
--   중간에 올리기: 남은 기간의 값(옛 가격 기준)을 새 가격 날짜로 바꿔 365일에 더함. 낮은 상품을 사면 그 값만큼 날짜만 더함.
--   상품: dangolbang_room_1y(기본) · dangolbang_plus_1y · dangolbang_premium_1y · dangolbang_voice_300 · dangolbang_video_100 · dangolbang_store_1g (애플은 끝에 _nr)
-- =====================================================================

create table if not exists public.dgb_plans (
  sku        text primary key,
  plan       text,              -- basic · plus · premium (보충권은 null)
  price      int not null,
  voice_min  int not null default 0,
  video_min  int not null default 0,
  store_gb   int not null default 0,
  addon      boolean not null default false
);
insert into public.dgb_plans (sku, plan, price, voice_min, video_min, store_gb, addon) values
  ('dangolbang_room_1y',    'basic',    9900,    0,   0, 0, false),
  ('dangolbang_plus_1y',    'plus',    19800, 3600,   0, 3, false),
  ('dangolbang_premium_1y', 'premium', 33000, 7200, 600, 6, false),
  ('dangolbang_voice_300',  null,       3300,  300,   0, 0, true),
  ('dangolbang_video_100',  null,       3300,    0, 100, 0, true),
  ('dangolbang_store_1g',   null,       1100,    0,   0, 1, true)
on conflict (sku) do nothing;
alter table public.dgb_plans enable row level security;
grant all on table public.dgb_plans to service_role;

alter table public.dgb_rooms add column if not exists plan text not null default 'basic';
alter table public.dgb_rooms add column if not exists voice_left int not null default 0;     -- 남은 음성 분
alter table public.dgb_rooms add column if not exists video_left int not null default 0;     -- 남은 영상 분
alter table public.dgb_rooms add column if not exists store_gb int not null default 0;       -- 사진 보관 GB
alter table public.dgb_rooms add column if not exists guest_calls boolean not null default true;   -- 손님끼리 통화 허용
alter table public.dgb_rooms add column if not exists low_alert_at timestamptz;              -- 10% 남음 알림 보낸 때
alter table public.dgb_passes add column if not exists sku text;
do $$ begin
  alter table public.dgb_rooms add constraint dgb_rooms_plan_chk check (plan in ('basic', 'plus', 'premium'));
exception when duplicate_object then null; end $$;

create table if not exists public.dgb_calls (            -- 통화 기록(한도 계산 · 분쟁 확인). 번호는 남기지 않음
  id         bigserial primary key,
  room_id    uuid not null references public.dgb_rooms(id) on delete cascade,
  caller     uuid not null,
  callee     uuid not null,
  video      boolean not null default false,
  secs       int not null default 0,
  created_at timestamptz not null default now()
);
alter table public.dgb_calls enable row level security;
grant all on table public.dgb_calls to service_role;
grant usage, select on all sequences in schema public to service_role;

-- 이용권 · 보충권 넣기 (결제 확인 서버만). p_sku 없으면 기본형(예전 함수와 같게)
drop function if exists public.dgb_pass_grant(uuid, uuid, text, text, boolean);
create or replace function public.dgb_pass_grant(p_room uuid, p_user uuid, p_store text, p_tx text, p_as_owner boolean default false, p_sku text default 'dangolbang_room_1y')
returns jsonb language plpgsql security definer set search_path = public as $$
declare r dgb_rooms; s dgb_shops; pl dgb_plans; cur dgb_plans; live boolean; st timestamptz; en timestamptz; own boolean := false; newplan text; add_days numeric;
        rank_new int; rank_cur int;
begin
  if exists (select 1 from dgb_passes where tx_id = p_tx) then return jsonb_build_object('ok', true, 'dup', true); end if;
  select * into pl from dgb_plans where sku = p_sku; if pl.sku is null then return jsonb_build_object('ok', false, 'error', 'sku'); end if;
  select * into r from dgb_rooms where id = p_room for update; if r.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  select * into s from dgb_shops where id = r.shop_id for update;
  live := coalesce(r.plan_until > now(), false);

  if pl.addon then   -- 보충권: 사장님만 · 이용권 기간 안에만
    if s.owner_id is distinct from p_user then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
    if not live then return jsonb_build_object('ok', false, 'error', 'no_plan'); end if;
    update dgb_rooms set voice_left = voice_left + pl.voice_min, video_left = video_left + pl.video_min, store_gb = store_gb + pl.store_gb, low_alert_at = null where id = p_room;
    insert into dgb_passes (room_id, user_id, store, tx_id, as_owner, starts_at, ends_at, sku) values (p_room, p_user, p_store, p_tx, true, now(), r.plan_until, p_sku);
    return jsonb_build_object('ok', true, 'addon', p_sku);
  end if;

  if p_as_owner and s.owner_id is null then
    update dgb_shops set owner_id = p_user, updated_at = now() where id = s.id; own := true; s.owner_id := p_user;
    insert into dgb_members (room_id, user_id, nick, role) values (p_room, p_user, left(s.name, 10) || ' 사장님', 'owner')
    on conflict (room_id, user_id) do update set role = 'owner', state = 'in';
    insert into dgb_msgs (room_id, kind, body) values (p_room, 'system', '사장님이 들어오셨어요! 이제 특가와 주문을 쓸 수 있어요.');
  end if;

  rank_new := case pl.plan when 'premium' then 3 when 'plus' then 2 else 1 end;
  rank_cur := case r.plan when 'premium' then 3 when 'plus' then 2 else 1 end;
  if not live then                                   -- 처음이거나 끝난 뒤: 새로 1년
    st := now(); en := now() + interval '1 year'; newplan := pl.plan;
    update dgb_rooms set plan = pl.plan, plan_until = en, voice_left = pl.voice_min, video_left = pl.video_min, store_gb = pl.store_gb, low_alert_at = null where id = p_room;
  elsif rank_new = rank_cur then                     -- 같은 상품: 1년 더 · 한도도 1년치 더
    st := r.plan_until; en := r.plan_until + interval '1 year'; newplan := r.plan;
    update dgb_rooms set plan_until = en, voice_left = voice_left + pl.voice_min, video_left = video_left + pl.video_min, store_gb = greatest(store_gb, pl.store_gb) where id = p_room;
  elsif rank_new > rank_cur then                     -- 올리기: 남은 기간 값 → 새 상품 날짜로
    select * into cur from dgb_plans d where d.plan = r.plan and not d.addon;
    add_days := cur.price * (extract(epoch from (r.plan_until - now())) / 86400.0) / 365.0 / pl.price * 365.0;
    st := now(); en := now() + interval '1 year' + make_interval(days => floor(add_days)::int); newplan := pl.plan;
    update dgb_rooms set plan = pl.plan, plan_until = en, voice_left = voice_left + pl.voice_min, video_left = video_left + pl.video_min,
           store_gb = greatest(store_gb, pl.store_gb), low_alert_at = null where id = p_room;
  else                                               -- 더 낮은 상품: 그 값만큼 지금 상품 날짜를 더함
    select * into cur from dgb_plans d where d.plan = r.plan and not d.addon;
    add_days := pl.price::numeric / cur.price * 365.0;
    st := r.plan_until; en := r.plan_until + make_interval(days => floor(add_days)::int); newplan := r.plan;
    update dgb_rooms set plan_until = en where id = p_room;
  end if;

  insert into dgb_passes (room_id, user_id, store, tx_id, as_owner, starts_at, ends_at, sku) values (p_room, p_user, p_store, p_tx, s.owner_id = p_user, st, en, p_sku);
  if not own and s.owner_id is distinct from p_user then
    insert into dgb_msgs (room_id, kind, body)
    select p_room, 'system', nick || '님이 이용권을 결제해 방을 열어 주셨어요 🏅' from dgb_members where room_id = p_room and user_id = p_user;
  end if;
  return jsonb_build_object('ok', true, 'plan_until', en, 'plan', newplan, 'owner', own);
end $$;

-- 통화해도 되는지(앱이 걸기 전에 물어봄). 한도 · 요금제 · 손님끼리 허용 · 통화 받기 · 차단
create or replace function public.dgb_call_check(p_room uuid, p_mid bigint, p_video boolean default false)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r dgb_rooms; me dgb_members := _dgb_member(p_room); t dgb_members; owner uuid;
begin
  if me.room_id is null or me.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  select * into r from dgb_rooms where id = p_room; select owner_id into owner from dgb_shops where id = r.shop_id;
  select * into t from dgb_members where room_id = p_room and mid = p_mid;
  if t.room_id is null or t.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if t.user_id = auth.uid() then return jsonb_build_object('ok', false, 'error', 'self'); end if;
  if _dgb_state(r) <> 'live' then return jsonb_build_object('ok', false, 'error', 'call_plan'); end if;
  if (p_video and r.plan <> 'premium') or (not p_video and r.plan = 'basic') then return jsonb_build_object('ok', false, 'error', 'call_plan'); end if;
  if (p_video and r.video_left <= 0) or (not p_video and r.voice_left <= 0) then return jsonb_build_object('ok', false, 'error', 'call_used_up'); end if;
  if not r.guest_calls and owner not in (auth.uid(), t.user_id) then return jsonb_build_object('ok', false, 'error', 'guest_calls_off'); end if;
  if not t.call_ok then return jsonb_build_object('ok', false, 'error', 'call_off'); end if;
  if _dgb_blocked(auth.uid(), t.user_id) then return jsonb_build_object('ok', false, 'error', 'dm_blocked'); end if;
  return jsonb_build_object('ok', true, 'left', case when p_video then r.video_left else r.voice_left end);
end $$;

-- 통화가 끝나면 통화 서버(service_role)가 씀 → 분 깎기(올림) · 10% 남으면 알릴 대상 돌려줌
create or replace function public.dgb_call_charge(p_room uuid, p_caller uuid, p_callee uuid, p_video boolean, p_secs int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r dgb_rooms; pl dgb_plans; mins int := greatest(1, ceil(greatest(p_secs, 0) / 60.0)::int); low boolean := false; base int;
begin
  insert into dgb_calls (room_id, caller, callee, video, secs) values (p_room, p_caller, p_callee, p_video, greatest(p_secs, 0));
  update dgb_rooms set voice_left = case when p_video then voice_left else greatest(0, voice_left - mins) end,
                       video_left = case when p_video then greatest(0, video_left - mins) else video_left end
  where id = p_room returning * into r;
  select * into pl from dgb_plans d where d.plan = r.plan and not d.addon;
  base := case when p_video then pl.video_min else pl.voice_min end;
  if base > 0 and r.low_alert_at is null and (case when p_video then r.video_left else r.voice_left end) <= base / 10 then
    update dgb_rooms set low_alert_at = now() where id = p_room; low := true;
  end if;
  return jsonb_build_object('ok', true, 'voice_left', r.voice_left, 'video_left', r.video_left, 'low', low,
    'owner', (select owner_id from dgb_shops where id = r.shop_id));
end $$;

create or replace function public.dgb_room(p_room uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r dgb_rooms; s dgb_shops; me dgb_members; owner_on boolean;
begin
  select * into r from dgb_rooms where id = p_room; if r.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  select * into s from dgb_shops where id = r.shop_id; me := _dgb_member(p_room); owner_on := s.owner_id is not null;
  return jsonb_build_object('ok', true, 'room', r.id, 'state', _dgb_state(r), 'mode', r.mode,
    'trial_until', r.trial_until, 'plan_until', r.plan_until,
    'plan', case when _dgb_state(r) = 'live' then r.plan else null end, 'plan_name', case r.plan when 'premium' then '프리미엄형' when 'plus' then '실용형' else '기본형' end,
    'voice_left', r.voice_left, 'video_left', r.video_left, 'store_gb', r.store_gb, 'guest_calls', r.guest_calls,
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
    'me', case when me.room_id is null then null else jsonb_build_object('mid', me.mid, 'nick', me.nick, 'role', me.role, 'state', me.state, 'photo', me.photo,
             'call_ok', me.call_ok, 'dm_ok', me.dm_ok, 'notify_all', me.notify_all, 'notify_owner', me.notify_owner, 'is_owner', s.owner_id = auth.uid()) end);
end $$;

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
  if p ? 'guest_calls' then update dgb_rooms set guest_calls = coalesce((p->>'guest_calls')::boolean, guest_calls) where id = p_room; end if;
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

-- 요금제 목록(화면에 보여 줄 값 · 한도)
create or replace function public.dgb_plan_list()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('sku', sku, 'plan', plan, 'price', price, 'voice_min', voice_min, 'video_min', video_min, 'store_gb', store_gb, 'addon', addon) order by addon, price), '[]') from dgb_plans $$;

do $$ declare f text; begin
  foreach f in array array['dgb_room(uuid)', 'dgb_plan_list()'] loop
    execute format('revoke all on function public.%s from public', f); execute format('grant execute on function public.%s to anon, authenticated', f); end loop;
  foreach f in array array['dgb_room_set(uuid, jsonb)', 'dgb_call_check(uuid, bigint, boolean)'] loop
    execute format('revoke all on function public.%s from public', f); execute format('grant execute on function public.%s to authenticated', f); end loop;
  foreach f in array array['dgb_pass_grant(uuid, uuid, text, text, boolean, text)', 'dgb_call_charge(uuid, uuid, uuid, boolean, integer)'] loop
    execute format('revoke all on function public.%s from public', f); execute format('grant execute on function public.%s to service_role', f); end loop;
end $$;

-- 이미 열린(이용권 있는) 방은 기본형으로 둡니다.
select 'dangolbang plans ok' as result, (select count(*) from public.dgb_plans) as products;
