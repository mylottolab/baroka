-- =====================================================================
-- 가림콜 회선방 — 내 얼굴(그림 · 사진) + 참가자 자리비움 (2026-12-12) · 가림 Supabase SQL Editor 에서 Run
--   ① hotline_member_faces : 방마다 · 사람마다 얼굴 하나(그림 글자 또는 작게 줄인 사진).
--      화면은 이 표를 직접 못 읽습니다(잠금 · 규칙 없음). 서버 함수(aliascall-hotline-face · aliascall_hotline_messages)만.
--   ② hotline_away_presets.member_anon_id : 참가자도 자기 자리비움 문구를 둘 수 있게(비어 있으면 개설자 것 — 예전 그대로).
--   새 서버 함수 2개와 함께: aliascall-hotline-face (새로) · aliascall-hotline-member-away (새로 — 화면이 부르던 함수가 없었음)
--   다시 돌려도 안전합니다. 맨 아래 'hotline face away ok'
-- =====================================================================
create table if not exists public.hotline_member_faces (
  hotline_id     uuid not null references public.hotlines(id) on delete cascade,
  member_anon_id text not null,
  face           text not null check (char_length(face) between 1 and 60000),
  updated_at     timestamptz not null default now(),
  primary key (hotline_id, member_anon_id)
);
alter table public.hotline_member_faces enable row level security;
revoke all on table public.hotline_member_faces from anon, authenticated;
grant select, insert, update, delete on table public.hotline_member_faces to service_role;

alter table public.hotline_away_presets add column if not exists member_anon_id text;
create index if not exists hotline_away_presets_member_idx on public.hotline_away_presets (hotline_id, member_anon_id);

select 'hotline face away ok' as result,
  (select string_agg(column_name, ', ' order by ordinal_position) from information_schema.columns
    where table_schema = 'public' and table_name = 'hotline_away_presets') as presets_cols;
