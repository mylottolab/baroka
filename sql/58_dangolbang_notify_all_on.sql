-- =====================================================================
-- 단골방 — 일반 대화 알림을 처음부터 켜기 (2026-12-12) · 가림 Supabase SQL Editor 에서 Run
--   예전: 손님끼리 대화 알림은 처음에 꺼짐(사장님 글 · 특가 · 쪽지 · 주문 · 전화만 알림)
--   이제: 새로 들어오는 분은 켜짐 + 지금 방에 있는 분도 한 번 켜 드림(시끄러우면 ⋯ → 내 설정에서 방마다 끔)
--   같은 방 알림은 휴대폰에서 한 줄로 겹칩니다(쌓이지 않음). 나간 분 · 탈퇴한 분은 건드리지 않습니다.
--   다시 돌려도 안전합니다(다시 돌리면 그사이 끈 분도 다시 켜지니 한 번만). 맨 아래 'dangolbang notify all on ok'
-- =====================================================================
alter table public.dgb_members alter column notify_all set default true;

with u as (
  update public.dgb_members set notify_all = true
   where state = 'in' and notify_all = false
  returning 1
)
select 'dangolbang notify all on ok' as result, (select count(*) from u) as turned_on;
