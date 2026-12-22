-- =====================================================================
-- 🪙 공중전화 동전 새 소식 — 방마다 한 번 알림 글 (2026-12-22) · 선택 사항
--   가림 서버(qmwaraittiurkynszjts) SQL Editor 에서 Run. 62 다음.
--   지금 열려 있는 단톡방 · 야자타임 · BOSS 방 모두에 안내 글을 한 번 올립니다(같은 방에 두 번 올라가지 않음).
--   ⚠ 방 사람들 모두가 보게 되는 글입니다. 올리고 싶을 때만 돌리세요. 맨 아래 'dt coins notice ok' 와 올린 방 수.
-- =====================================================================
create table if not exists public.dt_notice_sent (room_id uuid not null, key text not null, sent_at timestamptz not null default now(), primary key (room_id, key));
alter table public.dt_notice_sent enable row level security;
revoke all on public.dt_notice_sent from anon, authenticated;
grant all on public.dt_notice_sent to service_role;

do $$
declare r record;
begin
  for r in select id from public.dt_rooms where status = 'active' loop
    insert into public.dt_notice_sent (room_id, key) values (r.id, 'coins_2612') on conflict do nothing;
    if found then
      perform public._dt_sys(r.id,
        '☎ 새 소식! 공중전화에 🪙 동전이 생겼어요. 동전 넣는 곳을 톡 눌러 넣고 걸어 보세요(짤랑!). ' ||
        '처음 20개 · 언제든 20개 더 받기 · 동전 주기 · 🐷 방 저금통 · 매달 1일 📮 요금 고지서 · 🏆 이달의 수다왕(상: 동전 10개). ' ||
        '모두 재미용 가상 동전이라 실제로 돈이 나가지 않아요. ' ||
        '💡 회비 팁: 고지서 금액만큼 회비로 내기로 방에서 정해 두면 방 이용권 비용을 함께 마련할 수 있어요.');
    end if;
  end loop;
end $$;

select 'dt coins notice ok' as result, count(*) as rooms_posted from public.dt_notice_sent where key = 'coins_2612';
