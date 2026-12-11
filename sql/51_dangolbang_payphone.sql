-- =====================================================================
-- ☎ 단골방 공중전화기 · 구내번호 (2026-12-11) — 50 다음에 가림 서버(qmwaraittiurkynszjts) SQL Editor 에서 Run.
--   여러 번 실행해도 됩니다. 맨 아래 'dangolbang payphone ok'
--   · 방마다 구내번호: 사장님 100, 단골은 들어온 순서대로 101, 102 … (999까지)
--   · 「공중전화기 설치」 5,500원 (dangolbang_payphone · 애플 dangolbang_payphone_nr) — 한 번 설치하면 이 방에 끝까지
--   · 전화는 지금까지의 「번호 없는 통화」 규칙 그대로(이용권 · 통화 시간 · 받기 설정 · 차단 · 단골끼리 통화 설정)
-- =====================================================================

alter table public.dgb_members add column if not exists ext smallint;
create unique index if not exists dgb_members_ext_uq on public.dgb_members (room_id, ext) where ext is not null;
alter table public.dgb_rooms add column if not exists phone_at timestamptz;
alter table public.dgb_rooms add column if not exists phone_by uuid;

insert into public.dgb_plans (sku, plan, price, voice_min, video_min, store_gb, addon)
values ('dangolbang_payphone', null, 5500, 0, 0, 0, true)
on conflict (sku) do update set price = excluded.price, addon = true;

-- 구내번호 매기기: 사장님 100 · 나머지는 빈 번호 중 다음
create or replace function public._dgb_ext_set() returns trigger language plpgsql security definer set search_path = public as $$
declare own uuid;
begin
  perform pg_advisory_xact_lock(hashtext('dgb_ext:' || new.room_id::text));
  select s.owner_id into own from dgb_rooms r join dgb_shops s on s.id = r.shop_id where r.id = new.room_id;
  if new.role = 'owner' or new.user_id = own then
    if new.ext is distinct from 100 then
      update dgb_members set ext = null where room_id = new.room_id and ext = 100 and user_id <> new.user_id;
      new.ext := 100;
    end if;
  elsif new.ext is null or new.ext = 100 then
    new.ext := (select coalesce(max(ext), 100) + 1 from dgb_members where room_id = new.room_id and ext between 101 and 999 and user_id <> new.user_id);
    if new.ext > 999 then new.ext := null; end if;
  end if;
  return new;
end $$;

-- 지금 있는 방들: 사장님 100, 단골은 들어온 순서대로
update public.dgb_members m set ext = 100
from public.dgb_rooms r join public.dgb_shops s on s.id = r.shop_id
where r.id = m.room_id and (m.role = 'owner' or m.user_id = s.owner_id) and m.ext is null;
update public.dgb_members m set ext = x.n
from (select room_id, user_id, 100 + row_number() over (partition by room_id order by mid) as n
      from public.dgb_members mm
      where ext is null and not exists (select 1 from public.dgb_rooms r join public.dgb_shops s on s.id = r.shop_id where r.id = mm.room_id and (mm.role = 'owner' or mm.user_id = s.owner_id))) x
where m.room_id = x.room_id and m.user_id = x.user_id and x.n <= 999;

drop trigger if exists dgb_members_ext on public.dgb_members;
create trigger dgb_members_ext before insert or update of role, ext on public.dgb_members
  for each row execute function public._dgb_ext_set();

-- ☎ 구내 전화번호부: 방에 들어온 사람만
create or replace function public.dgb_phonebook(p_room uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me dgb_members := _dgb_member(p_room); r dgb_rooms;
begin
  select * into r from dgb_rooms where id = p_room; if r.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if me.room_id is null or me.state <> 'in' then return jsonb_build_object('ok', true, 'installed', r.phone_at is not null, 'me', null, 'list', '[]'::jsonb); end if;
  return jsonb_build_object('ok', true, 'installed', r.phone_at is not null, 'me', me.ext,
    'list', coalesce((select jsonb_agg(jsonb_build_object('ext', m.ext, 'mid', m.mid, 'nick', m.nick,
              'is_owner', m.role = 'owner', 'call_ok', m.call_ok, 'me', m.user_id = auth.uid(),
              'blocked', _dgb_blocked(auth.uid(), m.user_id)) order by m.ext)
            from dgb_members m where m.room_id = p_room and m.state = 'in' and m.ext is not null), '[]'::jsonb));
end $$;
grant execute on function public.dgb_phonebook(uuid) to authenticated;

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

  if p_sku = 'dangolbang_payphone' then   -- 51: ☎ 공중전화기 설치 — 사장님 · 단골 누구나, 한 번 설치하면 이 방에 끝까지
    if s.owner_id is distinct from p_user and not exists (select 1 from dgb_members where room_id = p_room and user_id = p_user and state = 'in') then
      return jsonb_build_object('ok', false, 'error', 'not_member');
    end if;
    insert into dgb_passes (room_id, user_id, store, tx_id, as_owner, starts_at, ends_at, sku)
    values (p_room, p_user, p_store, p_tx, coalesce(s.owner_id = p_user, false), now(), greatest(coalesce(r.plan_until, now()), now()), p_sku);
    if r.phone_at is null then
      update dgb_rooms set phone_at = now(), phone_by = p_user where id = p_room;
      insert into dgb_msgs (room_id, kind, body)
      select p_room, 'system', '☎ ' || case when s.owner_id = p_user then '사장님이' else m.nick || '님이' end
        || ' 공중전화기를 설치했어요! 방 위의 ☎ 를 누르고 구내번호를 눌러 걸어 보세요.' || case when s.owner_id = p_user then '' else ' 🏅' end
      from dgb_members m where m.room_id = p_room and m.user_id = p_user;
    end if;
    return jsonb_build_object('ok', true, 'payphone', true);
  end if;

  if pl.addon then   -- 보충권: 사장님 · 방에 들어온 단골 누구나 · 이용권 기간 안에만. 단골이 사면 훈장(이용권 끝나는 날까지)
    if s.owner_id is distinct from p_user and not exists (select 1 from dgb_members where room_id = p_room and user_id = p_user and state = 'in') then
      return jsonb_build_object('ok', false, 'error', 'not_member');
    end if;
    if not live then return jsonb_build_object('ok', false, 'error', 'no_plan'); end if;
    update dgb_rooms set voice_left = voice_left + pl.voice_min, video_left = video_left + pl.video_min, store_gb = store_gb + pl.store_gb, low_alert_at = null where id = p_room;
    insert into dgb_passes (room_id, user_id, store, tx_id, as_owner, starts_at, ends_at, sku) values (p_room, p_user, p_store, p_tx, coalesce(s.owner_id = p_user, false), now(), r.plan_until, p_sku);
    insert into dgb_msgs (room_id, kind, body)
    select p_room, 'system', case when s.owner_id = p_user then '사장님이 ' else m.nick || '님이 ' end
      || case when pl.voice_min > 0 then '통화 ' || pl.voice_min || '분' when pl.video_min > 0 then '영상통화 ' || pl.video_min || '분' else '사진 보관 ' || pl.store_gb || 'GB' end
      || '을 보충해 주셨어요' || case when s.owner_id = p_user then '!' else ' 🏅' end
    from dgb_members m where m.room_id = p_room and m.user_id = p_user;
    return jsonb_build_object('ok', true, 'addon', p_sku);
  end if;

  if (p_as_owner or (r.wants_owner and r.founder_id = p_user)) and s.owner_id is null then   -- 50: 「사장님으로」 연 사람이 결제하면 늘 사장님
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

  insert into dgb_passes (room_id, user_id, store, tx_id, as_owner, starts_at, ends_at, sku) values (p_room, p_user, p_store, p_tx, coalesce(s.owner_id = p_user, false), st, en, p_sku);
  if not own and s.owner_id is distinct from p_user then
    insert into dgb_msgs (room_id, kind, body)
    select p_room, 'system', nick || '님이 이용권을 결제해 방을 열어 주셨어요 🏅' from dgb_members where room_id = p_room and user_id = p_user;
  end if;
  return jsonb_build_object('ok', true, 'plan_until', en, 'plan', newplan, 'owner', own);
end $$;

select 'dangolbang payphone ok' as result,
  (select count(*) from public.dgb_members where ext is not null) as numbered,
  (select count(*) from public.dgb_members where state = 'in' and ext is null) as no_number;
