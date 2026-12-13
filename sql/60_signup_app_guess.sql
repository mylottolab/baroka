-- =====================================================================
-- 60 · 가림 서버 — 관리자 「앱별 신규 가입」 바로잡기 (2026-12-13)
--   예전: 가입 없이 시작한 사람(이름 없는 계정)을 모두 「가림」으로 셌습니다.
--   이제:
--     1) 계정에 앱 이름이 적혀 있으면 그대로(확정)
--        — 단톡방 · 야자타임 · BOSS · 단골방도 오늘부터 앱 이름을 적어 둡니다.
--     2) 없으면 흔적으로 추정
--        바로카 차 · 권 → 바로카
--        단톡방 방에 들어간 적 → 그 방 종류(단톡방 · 야자타임공화국 · BOSS공화국)
--        단골방 이용 기록 → 단골방
--        흔적 없는 「가입 없이 시작」 → 둘러보기만(앱을 열거나 홈페이지만 본 사람)
--        흔적 없는 아이디 가입 → 가림
--   가림 서버 SQL Editor 에서 통째로 한 번 Run. 다시 돌려도 안전합니다.
-- =====================================================================
create or replace function public.admin_guess_app(p_uid uuid, p_meta jsonb, p_anon boolean)
returns jsonb
language plpgsql
stable security definer
set search_path to 'public'
as $$
declare k text;
begin
  if nullif(p_meta ->> 'app', '') is not null then
    return jsonb_build_object('app', p_meta ->> 'app', 'sure', true, 'why', '가입한 앱 기록');
  end if;
  if exists (select 1 from baroka_cars c where c.user_id = p_uid) then
    return jsonb_build_object('app', 'baroka', 'sure', false, 'why', '바로카에 차 등록');
  end if;
  if exists (select 1 from baroka_credits c where c.user_id = p_uid) then
    return jsonb_build_object('app', 'baroka', 'sure', false, 'why', '바로카 권 있음');
  end if;
  select r.kind into k from dt_members m join dt_rooms r on r.id = m.room_id
   where m.user_id = p_uid order by m.joined_at limit 1;
  if k is null then select r.kind into k from dt_rooms r where r.owner_id = p_uid order by r.created_at limit 1; end if;
  if k is not null then
    return jsonb_build_object('app', k, 'sure', false, 'why', case k when 'yaja' then '야자타임 방에 들어감' when 'boss' then 'BOSS 방에 들어감' else '단톡방 방에 들어감' end);
  end if;
  if exists (select 1 from dgb_users u where u.user_id = p_uid)
     or exists (select 1 from dgb_members m where m.user_id = p_uid)
     or exists (select 1 from dgb_rooms r where r.founder_id = p_uid) then
    return jsonb_build_object('app', 'dangolbang', 'sure', false, 'why', '단골방 이용 기록');
  end if;
  if p_anon then
    return jsonb_build_object('app', 'browse', 'sure', false, 'why', '흔적 없음 → 둘러보기만');
  end if;
  return jsonb_build_object('app', 'garim', 'sure', false, 'why', '다른 앱 흔적 없음 → 가림');
end $$;
revoke execute on function public.admin_guess_app(uuid, jsonb, boolean) from public, anon, authenticated;

create or replace function public.admin_signup_apps(p_from date default null, p_to date default null)
returns jsonb
language plpgsql
stable security definer
set search_path to 'public'
as $$
declare
  v_to   date := coalesce(p_to,   (now() at time zone 'Asia/Seoul')::date);
  v_from date := coalesce(p_from, v_to - 29);
  v_out jsonb;
begin
  if not coalesce(is_global_admin(), false) then raise exception 'not_admin'; end if;
  if v_to - v_from > 366 then v_from := v_to - 366; end if;
  with u as (
    select (x.created_at at time zone 'Asia/Seoul')::date as day,
           coalesce((to_jsonb(x) ->> 'is_anonymous')::boolean, false) as anon,
           x.id, x.raw_user_meta_data as meta
      from auth.users x
     where (x.created_at at time zone 'Asia/Seoul')::date between v_from and v_to
  ), g as (
    select day, anon, admin_guess_app(id, meta, anon) ->> 'app' as app from u
  )
  select coalesce(jsonb_agg(jsonb_build_object('day', day, 'app', app, 'accounts', a, 'guests', gg) order by day desc, app), '[]'::jsonb)
    into v_out
    from (select day, app, count(*) filter (where not anon) a, count(*) filter (where anon) gg from g group by 1, 2) t;
  return v_out;
end $$;
revoke execute on function public.admin_signup_apps(date, date) from public, anon;
grant execute on function public.admin_signup_apps(date, date) to authenticated;

create or replace function public.admin_signup_list(p_from date default null, p_to date default null)
returns jsonb
language plpgsql
stable security definer
set search_path to 'public'
as $$
declare
  v_to   date := coalesce(p_to,   (now() at time zone 'Asia/Seoul')::date);
  v_from date := coalesce(p_from, v_to - 29);
  v_out jsonb;
begin
  if not coalesce(is_global_admin(), false) then raise exception 'not_admin'; end if;
  if v_to - v_from > 366 then v_from := v_to - 366; end if;
  select coalesce(jsonb_agg(r order by r ->> 'at' desc), '[]'::jsonb) into v_out
    from (
      select jsonb_build_object(
               'at', to_char(x.created_at at time zone 'Asia/Seoul', 'YYYY-MM-DD HH24:MI'),
               'nick', coalesce(nullif(x.raw_user_meta_data ->> 'nickname', ''), split_part(coalesce(x.email, ''), '@', 1)),
               'anon', coalesce((to_jsonb(x) ->> 'is_anonymous')::boolean, false)
             ) || admin_guess_app(x.id, x.raw_user_meta_data, coalesce((to_jsonb(x) ->> 'is_anonymous')::boolean, false)) as r
        from auth.users x
       where (x.created_at at time zone 'Asia/Seoul')::date between v_from and v_to
       order by x.created_at desc
       limit 300
    ) t;
  return v_out;
end $$;
revoke execute on function public.admin_signup_list(date, date) from public, anon;
grant execute on function public.admin_signup_list(date, date) to authenticated;
