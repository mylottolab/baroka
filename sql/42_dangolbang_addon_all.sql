-- 🏠 단골방: 보충권을 단골 누구나 살 수 있게 + 보충한 단골에게 훈장 (2026-12-10) — 41 다음에 실행. 여러 번 실행해도 됩니다.
--   · 보충권(음성 +300분 · 영상 +100분 · 사진 +1GB)은 사장님과 방에 들어온 단골 누구나. 이용권 기간 안에만.
--   · 단골이 사면 훈장(이용권 끝나는 날까지) + 방에 「○○님이 통화 300분을 보충해 주셨어요 🏅」.
--   · 한도 10% 남음 알림은 그대로 사장님께만.
--   · 쓸 수 없는 보충은 받지 않음: 기본형 방은 보충권 없음, 영상 보충은 프리미엄형 방만.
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
    if r.plan = 'basic' or (pl.video_min > 0 and r.plan <> 'premium') then return jsonb_build_object('ok', false, 'error', 'addon_plan'); end if;   -- 쓸 수 없는 보충은 받지 않음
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

revoke all on function public.dgb_pass_grant(uuid, uuid, text, text, boolean, text) from public;
grant execute on function public.dgb_pass_grant(uuid, uuid, text, text, boolean, text) to service_role;

select 'dangolbang addon for all ok' as result;
