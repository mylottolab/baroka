-- =====================================================================
-- 🏠 단골방 알림 (2026-12-09) — 37_dangolbang.sql 다음에 실행
--   · 새 주문 → 사장님께 · 주문 응답(준비 완료 등) → 주문한 손님께
--   · 새 특가 · 사장님 글 → 「사장님 글 · 특가 알림」 켠 단골께(기본 켬)
--   · 일반 대화 → 「일반 대화 알림」 켠 사람께만(기본 끔 — 300명 방이 시끄럽지 않게)
--   · 보낸 사람 · 보낸 사람을 차단한 사람은 빼고. 보내는 일은 Edge Function dangolbang-notify 가 합니다.
--   가림 프로젝트 SQL 편집기에서 한 번 실행하세요. 여러 번 실행해도 됩니다.
-- =====================================================================

create table if not exists public.dgb_push (
  user_id    uuid primary key,
  token      text not null,
  platform   text,
  updated_at timestamptz not null default now()
);
alter table public.dgb_push enable row level security;
grant all on table public.dgb_push to service_role;

alter table public.dgb_members add column if not exists notify_owner boolean not null default true;   -- 사장님 글 · 특가 알림

-- 휴대폰 알림 번호 넣기 · 끄기(빈 값)
create or replace function public.dgb_push_set(p_token text, p_platform text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'login'); end if;
  if p_token is null or length(p_token) < 20 then delete from dgb_push where user_id = auth.uid(); return jsonb_build_object('ok', true, 'on', false); end if;
  delete from dgb_push where token = p_token and user_id <> auth.uid();
  insert into dgb_push (user_id, token, platform) values (auth.uid(), left(p_token, 400), left(p_platform, 20))
  on conflict (user_id) do update set token = excluded.token, platform = excluded.platform, updated_at = now();
  return jsonb_build_object('ok', true, 'on', true);
end $$;

-- 내 설정에 「사장님 글 · 특가 알림」 추가 (나머지는 37 과 같음)
create or replace function public.dgb_me_room(p_room uuid, p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me dgb_members := _dgb_member(p_room); e text;
begin
  if me.room_id is null or me.state <> 'in' then return jsonb_build_object('ok', false, 'error', 'not_member'); end if;
  if p ? 'nick' and lower(btrim(p->>'nick')) <> lower(me.nick) then
    if me.nick_at > now() - interval '1 day' then return jsonb_build_object('ok', false, 'error', 'nick_daily'); end if;
    e := _dgb_nick_err(p_room, p->>'nick', auth.uid()); if e is not null then return jsonb_build_object('ok', false, 'error', e); end if;
    update dgb_members set nick = btrim(p->>'nick'), nick_at = now() where room_id = p_room and user_id = auth.uid();
  end if;
  update dgb_members set photo = case when p ? 'photo' then left(nullif(p->>'photo', ''), 300) else photo end,
                         call_ok = coalesce((p->>'call_ok')::boolean, call_ok),
                         notify_all = coalesce((p->>'notify_all')::boolean, notify_all),
                         notify_owner = coalesce((p->>'notify_owner')::boolean, notify_owner),
                         state = case when (p->>'leave')::boolean then 'left' else state end
  where room_id = p_room and user_id = auth.uid();
  return jsonb_build_object('ok', true);
end $$;

-- 새 특가를 올리면 방에 「새 특가」 글이 올라가고(알림도 이 글로) — 고치기는 글 없이
create or replace function public.dgb_deal_save(p_room uuid, p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare did uuid := nullif(p->>'id', '')::uuid; pl int := (p->>'price_list')::int; pd int := (p->>'price_deal')::int; un date := (p->>'until')::date;
        isnew boolean := did is null; mid bigint;
begin
  if not _dgb_is_owner(p_room) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if char_length(btrim(coalesce(p->>'title', ''))) < 1 then return jsonb_build_object('ok', false, 'error', 'title'); end if;
  if pl is null or pd is null or pl <= 0 or pd <= 0 or pd >= pl then return jsonb_build_object('ok', false, 'error', 'price'); end if;
  if un is null or un < current_date or un > current_date + 90 then return jsonb_build_object('ok', false, 'error', 'until'); end if;
  if isnew and (select count(*) from dgb_deals where room_id = p_room and active and until >= current_date) >= _dgb_cfg('max_deals')::int then
    return jsonb_build_object('ok', false, 'error', 'max_deals');
  end if;
  if isnew then
    insert into dgb_deals (room_id, title, descr, photos, price_list, price_deal, until, how, sort)
    values (p_room, left(btrim(p->>'title'), 40), left(nullif(btrim(p->>'descr'), ''), 200),
            coalesce(array(select left(x, 300) from jsonb_array_elements_text(coalesce(p->'photos', '[]')) x limit 3), '{}'),
            pl, pd, un, left(coalesce(nullif(btrim(p->>'how'), ''), '가게 방문'), 40), coalesce((p->>'sort')::int, 0))
    returning id into did;
    insert into dgb_msgs (room_id, user_id, kind, body)
    values (p_room, auth.uid(), 'deal', '새 특가: ' || left(btrim(p->>'title'), 40) || ' ' || to_char(pd, 'FM999,999,999') || '원 (' || round(100.0 * (pl - pd) / pl) || '% 할인)')
    returning id into mid;
    update dgb_rooms set last_msg_at = now() where id = p_room;
  else
    update dgb_deals set title = left(btrim(p->>'title'), 40), descr = left(nullif(btrim(p->>'descr'), ''), 200),
      photos = coalesce(array(select left(x, 300) from jsonb_array_elements_text(coalesce(p->'photos', '[]')) x limit 3), '{}'),
      price_list = pl, price_deal = pd, until = un, how = left(coalesce(nullif(btrim(p->>'how'), ''), '가게 방문'), 40),
      sort = coalesce((p->>'sort')::int, sort), active = true
    where id = did and room_id = p_room;
    if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  end if;
  return jsonb_build_object('ok', true, 'id', did, 'off', round(100.0 * (pl - pd) / pl), 'msg', mid);
end $$;

-- 방금 쓴 글(주문 · 응답 · 특가 · 대화)을 받을 휴대폰들. dangolbang-notify(service_role)가 부릅니다.
create or replace function public.dgb_notify_targets(p_msg bigint, p_user uuid)
returns table (token text, title text, body text, room_id uuid, kind text) language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare g dgb_msgs; s dgb_shops; o dgb_orders; sender text; is_owner boolean; prev text;
begin
  select * into g from dgb_msgs where id = p_msg;
  if g.id is null or g.user_id is distinct from p_user or g.created_at < now() - interval '2 minutes' or g.hidden then return; end if;
  select sh.* into s from dgb_rooms r join dgb_shops sh on sh.id = r.shop_id where r.id = g.room_id;
  select nick into sender from dgb_members where room_id = g.room_id and user_id = g.user_id;
  is_owner := s.owner_id = g.user_id;
  if g.kind = 'order' then            -- 사장님 한 분께
    select * into o from dgb_orders where id = g.order_id;
    return query select p.token, '🧾 새 주문 · ' || s.name,
      coalesce(sender, '단골') || ': ' || coalesce((o.items->0->>'name'), o.extra, '주문')
        || case when jsonb_array_length(o.items) > 1 then ' 외 ' || (jsonb_array_length(o.items) - 1) || '개' else '' end
        || coalesce(' · ' || o.want_at, ''),
      g.room_id, 'order'
    from dgb_push p where p.user_id = s.owner_id;
  elsif g.kind = 'order_reply' then   -- 주문한 손님 한 분께
    select * into o from dgb_orders where id = g.order_id;
    return query select p.token, '🧾 ' || s.name || ' 주문 응답', left(coalesce(g.body, ''), 100), g.room_id, 'order_reply'
    from dgb_push p where p.user_id = o.user_id
      and not exists (select 1 from dgb_blocks b where b.user_id = o.user_id and b.blocked_id = g.user_id);
  elsif g.kind in ('text', 'photo', 'deal') then
    prev := case g.kind when 'photo' then '📷 사진' else left(coalesce(g.body, ''), 80) end;
    return query select p.token,
      case when g.kind = 'deal' then '🔥 ' || s.name || ' 새 특가' when is_owner then '🏠 ' || s.name || ' 사장님' else '🏠 ' || s.name end,
      case when is_owner then prev else coalesce(sender, '') || ': ' || prev end,
      g.room_id, g.kind
    from dgb_members m join dgb_push p on p.user_id = m.user_id
    where m.room_id = g.room_id and m.state = 'in' and m.user_id <> g.user_id
      and (case when is_owner or g.kind = 'deal' then m.notify_owner else m.notify_all end)
      and not exists (select 1 from dgb_blocks b where b.user_id = m.user_id and b.blocked_id = g.user_id);
  end if;
end $$;

-- 대화 읽기 · 보내기가 새 글 종류('deal')를 알도록: dgb_msgs 는 kind 를 그대로 돌려주므로 바꿀 것 없음.

revoke all on function public.dgb_push_set(text, text), public.dgb_me_room(uuid, jsonb), public.dgb_deal_save(uuid, jsonb),
                       public.dgb_notify_targets(bigint, uuid) from public;
grant execute on function public.dgb_push_set(text, text), public.dgb_me_room(uuid, jsonb), public.dgb_deal_save(uuid, jsonb) to authenticated;
grant execute on function public.dgb_notify_targets(bigint, uuid) to service_role;

select 'dangolbang notify ok' as result, (select count(*) from public.dgb_push) as phones;
