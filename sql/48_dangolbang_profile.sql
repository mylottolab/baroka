-- =====================================================================
-- 🏠 단골방: 결제 오류 고침 (2026-12-11) — 가림 서버(qmwaraittiurkynszjts) SQL Editor 에서 Run. 여러 번 실행해도 됩니다.
--   증상: 단골방 앱에서 결제하면 「결제 기록을 남기지 못했습니다 … payments_user_id_fkey」
--   까닭: 결제 기록(payments.user_id)은 가림 프로필(profiles)이 있는 사람만 받는데, 단골방은 프로필 없이 쓰는 계정입니다.
--   고침: 단골방을 쓰기 시작하면(dgb_users · dgb_members 에 처음 들어올 때) 가림 프로필을 자동으로 만들어 둡니다.
--         이미 쓰고 있는 단골방 사용자도 아래 ③에서 한꺼번에 만듭니다.
--   ※ 결제가 이미 된 영수증은 앱을 다시 열면 앱이 다시 확인을 보내 이용권이 켜집니다(구글은 3일 안이면 됨).
-- =====================================================================

-- ① 프로필 만들기(없을 때만). 닉네임은 겹치지 않게 '단골방' + 번호 일부
create or replace function public._dgb_profile(p_user uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_user is null or exists (select 1 from profiles where id = p_user) then return; end if;
  begin
    insert into profiles (id, nickname, country_code, preferred_lang, is_guest)
    values (p_user, '단골방' || substr(replace(p_user::text, '-', ''), 1, 8), 'KR', 'ko', true)
    on conflict (id) do nothing;
  exception when unique_violation then
    insert into profiles (id, nickname, country_code, preferred_lang, is_guest)
    values (p_user, '단골방' || substr(replace(p_user::text, '-', ''), 1, 12), 'KR', 'ko', true)
    on conflict (id) do nothing;
  end;
exception when others then
  raise warning '[dgb] profile % : %', p_user, sqlerrm;   -- 프로필을 못 만들어도 단골방 쓰기는 막지 않음
end $$;

create or replace function public._dgb_profile_trg() returns trigger language plpgsql security definer set search_path = public as $$
begin perform _dgb_profile(new.user_id); return new; end $$;

-- ② 단골방을 쓰기 시작할 때 자동으로
drop trigger if exists dgb_profile on public.dgb_users;
create trigger dgb_profile after insert on public.dgb_users for each row execute function public._dgb_profile_trg();
drop trigger if exists dgb_profile on public.dgb_members;
create trigger dgb_profile after insert on public.dgb_members for each row execute function public._dgb_profile_trg();

-- ③ 이미 쓰고 있는 단골방 사용자
do $$ declare u uuid; begin
  for u in select user_id from dgb_users union select user_id from dgb_members loop perform _dgb_profile(u); end loop;
end $$;

revoke all on function public._dgb_profile(uuid) from public, anon, authenticated;
revoke all on function public._dgb_profile_trg() from public, anon, authenticated;
grant execute on function public._dgb_profile(uuid) to service_role;

select 'dangolbang profile ok' as result,
  (select count(*) from (select user_id from dgb_users union select user_id from dgb_members) x where not exists (select 1 from profiles p where p.id = x.user_id)) as missing;
