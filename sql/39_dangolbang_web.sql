-- 🏠 단골방 웹(dangolbang.kr)용 작은 보완 (2026-12-10) — 38 다음에 실행. 여러 번 실행해도 됩니다.
--   · 방 정보(dgb_room)의 「내 설정」에 「사장님 글 · 특가 알림」 켜짐 여부를 같이 돌려줌
create or replace function public.dgb_room(p_room uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r dgb_rooms; s dgb_shops; me dgb_members; owner_on boolean;
begin
  select * into r from dgb_rooms where id = p_room; if r.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  select * into s from dgb_shops where id = r.shop_id; me := _dgb_member(p_room); owner_on := s.owner_id is not null;
  return jsonb_build_object('ok', true, 'room', r.id, 'state', _dgb_state(r), 'mode', r.mode,
    'trial_until', r.trial_until, 'plan_until', r.plan_until,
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
    'me', case when me.room_id is null then null else jsonb_build_object('nick', me.nick, 'role', me.role, 'state', me.state, 'photo', me.photo,
             'call_ok', me.call_ok, 'notify_all', me.notify_all, 'notify_owner', me.notify_owner, 'is_owner', s.owner_id = auth.uid()) end);
end $$;

revoke all on function public.dgb_room(uuid) from public;
grant execute on function public.dgb_room(uuid) to anon, authenticated;

select 'dangolbang web ok' as result;
