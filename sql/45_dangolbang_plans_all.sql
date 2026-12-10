-- =====================================================================
-- 🏠 단골방: 세 이용권 모두 통화 · 영상 · 사진 (2026-12-11) — 44 다음에 가림 서버(qmwaraittiurkynszjts) SQL Editor 에서 Run.
--   여러 번 실행해도 됩니다. 맨 아래 'dangolbang plans for all ok'
--   대표님 결정(2026-12-11): 기본형도 적은 양이지만 음성 · 영상 · 사진 보관 모두, 보충권도 모든 이용권에서.
--     기본형   9,900원  음성   600분 · 영상  60분 · 사진 1GB
--     실용형  19,800원  음성 3,600분 · 영상 300분 · 사진 3GB
--     프리미엄 33,000원  음성 7,200분 · 영상 600분 · 사진 6GB
--   이제 「되나 안 되나」는 이용권 종류가 아니라 남은 한도로만 정합니다(한도가 0이면 call_used_up · photo_full).
--   이미 이용권이 켜진 방: 기본형은 위 한도를, 실용형은 영상 300분을 이번 한 번 더해 드립니다.
-- =====================================================================

-- ① 이미 켜진 방에 새 한도 더하기(이 파일을 처음 실행할 때 한 번만: 기본형 음성 한도가 아직 0일 때)
do $$ begin
  if (select voice_min from public.dgb_plans where sku = 'dangolbang_room_1y') = 0 then
    update public.dgb_rooms set voice_left = voice_left + 600, video_left = video_left + 60, store_gb = greatest(store_gb, 1)
     where plan = 'basic' and plan_until > now();
    update public.dgb_rooms set video_left = video_left + 300 where plan = 'plus' and plan_until > now();
  end if;
end $$;

-- ② 상품 한도
update public.dgb_plans set voice_min = 600,  video_min = 60,  store_gb = 1 where sku = 'dangolbang_room_1y';
update public.dgb_plans set voice_min = 3600, video_min = 300, store_gb = 3 where sku = 'dangolbang_plus_1y';
update public.dgb_plans set voice_min = 7200, video_min = 600, store_gb = 6 where sku = 'dangolbang_premium_1y';

-- ③ 통화: 이용권 종류 대신 남은 한도로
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
  if (p_video and r.video_left <= 0) or (not p_video and r.voice_left <= 0) then return jsonb_build_object('ok', false, 'error', 'call_used_up'); end if;
  if not r.guest_calls and owner not in (auth.uid(), t.user_id) then return jsonb_build_object('ok', false, 'error', 'guest_calls_off'); end if;
  if not t.call_ok then return jsonb_build_object('ok', false, 'error', 'call_off'); end if;
  if _dgb_blocked(auth.uid(), t.user_id) then return jsonb_build_object('ok', false, 'error', 'dm_blocked'); end if;
  return jsonb_build_object('ok', true, 'left', case when p_video then r.video_left else r.voice_left end);
end $$;

-- ④ 보충권: 모든 이용권 방에서(이용권 기간 안)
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

  if pl.addon then   -- 보충권: 사장님 · 방에 들어온 단골 누구나 · 이용권 기간 안에만. 단골이 사면 훈장(이용권 끝나는 날까지)
    if s.owner_id is distinct from p_user and not exists (select 1 from dgb_members where room_id = p_room and user_id = p_user and state = 'in') then
      return jsonb_build_object('ok', false, 'error', 'not_member');
    end if;
    if not live then return jsonb_build_object('ok', false, 'error', 'no_plan'); end if;
    update dgb_rooms set voice_left = voice_left + pl.voice_min, video_left = video_left + pl.video_min, store_gb = store_gb + pl.store_gb, low_alert_at = null where id = p_room;
    insert into dgb_passes (room_id, user_id, store, tx_id, as_owner, starts_at, ends_at, sku) values (p_room, p_user, p_store, p_tx, s.owner_id = p_user, now(), r.plan_until, p_sku);
    insert into dgb_msgs (room_id, kind, body)
    select p_room, 'system', case when s.owner_id = p_user then '사장님이 ' else m.nick || '님이 ' end
      || case when pl.voice_min > 0 then '통화 ' || pl.voice_min || '분' when pl.video_min > 0 then '영상통화 ' || pl.video_min || '분' else '사진 보관 ' || pl.store_gb || 'GB' end
      || '을 보충해 주셨어요' || case when s.owner_id = p_user then '!' else ' 🏅' end
    from dgb_members m where m.room_id = p_room and m.user_id = p_user;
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

-- ⑤ 사진: 모든 이용권 방에서(사진 한도 안)
create or replace function public._dgb_can_upload(p_name text)
returns boolean language plpgsql stable security definer set search_path = public, storage as $$
declare parts text[] := string_to_array(coalesce(p_name, ''), '/'); rid uuid; r dgb_rooms; own uuid; used bigint;
begin
  if auth.uid() is null or array_length(parts, 1) <> 3 or parts[3] !~ '^[A-Za-z0-9_-]{8,64}\.(jpg|jpeg|png|webp)$' then return false; end if;
  begin rid := parts[1]::uuid; exception when others then return false; end;
  select * into r from dgb_rooms where id = rid; if r.id is null then return false; end if;
  if exists (select 1 from dgb_users where user_id = auth.uid() and banned_until > now()) or r.blocked then return false; end if;
  select owner_id into own from dgb_shops where id = r.shop_id;
  if parts[2] in ('shop', 'deal') then
    return own = auth.uid() and (select count(*) from storage.objects o where o.bucket_id = 'dangolbang' and o.name like rid::text || '/' || parts[2] || '/%') < 200;
  elsif parts[2] = 'chat' then
    if _dgb_state(r) <> 'live' then return false; end if;
    if not exists (select 1 from dgb_members m where m.room_id = rid and m.user_id = auth.uid() and m.state = 'in') then return false; end if;
    select coalesce(sum((o.metadata->>'size')::bigint), 0) into used from storage.objects o where o.bucket_id = 'dangolbang' and o.name like rid::text || '/chat/%';
    return used < coalesce(r.store_gb, 0)::bigint * 1073741824;
  end if;
  return false;
end $$;

create or replace function public.dgb_photo_ok(p_room uuid, p_kind text)
returns jsonb language plpgsql stable security definer set search_path = public, storage as $$
declare r dgb_rooms; used bigint;
begin
  select * into r from dgb_rooms where id = p_room; if r.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if p_kind = 'chat' then
    if _dgb_state(r) <> 'live' then return jsonb_build_object('ok', false, 'error', 'photo_plan'); end if;
    select coalesce(sum((o.metadata->>'size')::bigint), 0) into used from storage.objects o where o.bucket_id = 'dangolbang' and o.name like p_room::text || '/chat/%';
    if used >= coalesce(r.store_gb, 0)::bigint * 1073741824 then return jsonb_build_object('ok', false, 'error', 'photo_full'); end if;
    return jsonb_build_object('ok', true, 'used_mb', round(used / 1048576.0), 'limit_gb', r.store_gb);
  end if;
  return jsonb_build_object('ok', _dgb_can_upload(p_room::text || '/' || p_kind || '/check0000.jpg'));
end $$;

select 'dangolbang plans for all ok' as result,
  (select string_agg(plan || ' ' || voice_min || '/' || video_min || '/' || store_gb || 'GB', ' · ' order by price) from public.dgb_plans where not addon) as plans;
