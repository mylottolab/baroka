-- 말투 타임 두 가지씩 (2026-12-05) — 가림 서버. 32_yaja_boss.sql 다음에 실행
--   야자타임공화국(기본 반말): 「평소 말투 타임」(free · 반말 · 존댓말 섞여도 OK) / 「존댓말 타임」(jon)
--   단톡방 · BOSS공화국       : 「야자타임」(ban · 모두 반말) / 「존댓말 타임」(jon · 모두 존댓말)
--   단톡방은 방장 · 부방장, 야자는 방장 · 부방장, BOSS는 보스만 정할 수 있어요.
--   단톡방 방도 말투 타임 동안에만 딱지가 붙어요 (평소엔 아무 일 없음).
--   맨 아래 'talk time ok' 가 나오면 끝.

-- 0) 말투 알아보기 보완: 문장 끝 낱말이 이름 · 호칭(「팀장님」)이면 바로 앞 낱말까지 봄 (끝에서 3낱말)
create or replace function public._yj_word1(w text) returns text language sql immutable as $$
  select case
    when w !~ '[가-힣]$' then null
    when w in ('네', '넵', '넹', '예', '아니요', '아뇨', '감사', '죄송') then 'jon'
    when w in ('응', '어', '엉', '웅', '그래', '아니', '야', '오케이', '고마워', '미안') then 'ban'
    when w ~ '^(불?필요|중요|주요|수요|소요|강요|민요|동요|요요|토요|일요|월요|화요|목요|금요)$' then null
    when char_length(w) >= 2 and w ~ '(요|니다|니까|세요|셔요|십시오|십쇼|시죠|죠|습니까)$' then 'jon'
    when char_length(w) >= 2 and w ~ '(어|아|야|여|지|냐|니|자|해|라|래|거든|잖아|군|구나|네|다|돼|게|걸|까|대|데|워|줘|봐|와|둬|져|쳐|겠어|했어|싶어|을걸)$' then 'ban'
  end
$$;
create or replace function public._yj_style(p text) returns text language plpgsql immutable set search_path = public as $$
declare s text; ws text[]; i int; c text; v_jon boolean := false; v_ban boolean := false;
begin
  if p is null then return null; end if;
  p := regexp_replace(p, 'https?://\S+', ' ', 'g');
  p := regexp_replace(p, '@\S+', ' ', 'g');
  foreach s in array regexp_split_to_array(p, '[.!?~,\n]+|[ㅋㅎㅠㅜ^]{2,}') loop
    s := btrim(regexp_replace(s, '[^가-힣a-zA-Z0-9 ]+', ' ', 'g'));
    if s = '' then continue; end if;
    ws := regexp_split_to_array(s, '\s+');
    for i in reverse array_length(ws, 1) .. greatest(1, array_length(ws, 1) - 2) loop
      -- 끝 낱말이 호칭(…님 · 씨) 이면 건너뛰고 앞 낱말을 봄
      if i = array_length(ws, 1) and i > 1 and ws[i] ~ '(님|씨|선배|후배|형|누나|언니|오빠)$' then continue; end if;
      c := _yj_word1(ws[i]);
      if c is not null or i = array_length(ws, 1) then exit; end if;
    end loop;
    if c = 'jon' then v_jon := true; elsif c = 'ban' then v_ban := true; end if;
    c := null;
  end loop;
  if v_jon and v_ban then return 'mix'; end if;
  if v_jon then return 'jon'; end if;
  if v_ban then return 'ban'; end if;
  return null;
end $$;

-- 1) 딱지: 이제 모든 방에서 (규칙이 자유면 아무 일 없음)
create or replace function public._yj_tag() returns trigger language plpgsql security definer set search_path = public as $$
declare v_rule text; v_st text;
begin
  if new.kind <> 'text' or new.user_id is null or new.body is null then return new; end if;
  v_rule := _yj_rule(new.room_id);
  if v_rule = 'free' then return new; end if;
  v_st := _yj_style(new.body);
  if v_rule = 'ban' and v_st in ('jon', 'mix') then new.meta := coalesce(new.meta, '{}'::jsonb) || '{"ddk":"jon"}';
  elsif v_rule = 'jon' and v_st in ('ban', 'mix') then new.meta := coalesce(new.meta, '{}'::jsonb) || '{"ddk":"ban"}';
  end if;
  return new;
end $$;

-- 2) 누가 정할 수 있나 · 어떤 말투를 고를 수 있나
create or replace function public._yj_can(r dt_rooms) returns boolean language sql stable security definer set search_path = public as $$
  select case when r.kind = 'boss' then r.owner_id = auth.uid() else coalesce(_dt_staff(r.id), false) end
$$;
create or replace function public._yj_talks(p_kind text) returns text[] language sql immutable as $$
  select case when p_kind = 'yaja' then array['free', 'jon'] else array['ban', 'jon'] end
$$;
create or replace function public._yj_word(p_kind text, p_talk text) returns text language sql immutable as $$
  select case when p_talk = 'jon' then '🎩 존댓말 타임' when p_talk = 'free' then '🙂 평소 말투 타임' else '🗣 야자타임' end
$$;
create or replace function public._yj_how(p_talk text) returns text language sql immutable as $$
  select case when p_talk = 'jon' then '모두 존댓말로 해 주세요.' when p_talk = 'free' then '평소처럼 반말 · 존댓말 편하게 써요.' else '나이 · 직급 없이 모두 반말!' end
$$;

-- 3) 말투 타임 시작 · 예약
create or replace function public.yj_window_add(p_room uuid, p_minutes int, p_starts timestamptz default null, p_talk text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r dt_rooms; v_s timestamptz := coalesce(p_starts, now()); v_e timestamptz; v_t text; v_id bigint;
begin
  select * into r from dt_rooms where id = p_room;
  if r.id is null then return jsonb_build_object('ok', false, 'error', 'kind'); end if;
  if not _yj_can(r) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if coalesce(p_minutes, 0) not between 5 and 240 then return jsonb_build_object('ok', false, 'error', 'minutes'); end if;
  if v_s < now() - interval '1 minute' or v_s > now() + interval '14 days' then return jsonb_build_object('ok', false, 'error', 'bad_time'); end if;
  if v_s < now() then v_s := now(); end if;
  v_e := v_s + make_interval(mins => p_minutes);
  v_t := coalesce(p_talk, 'jon');
  if not (v_t = any(_yj_talks(r.kind))) then return jsonb_build_object('ok', false, 'error', 'talk'); end if;
  if exists (select 1 from yj_windows where room_id = p_room and starts_at < v_e and ends_at > v_s) then
    return jsonb_build_object('ok', false, 'error', 'overlap'); end if;
  if (select count(*) from yj_windows where room_id = p_room and ends_at > now()) >= 10 then return jsonb_build_object('ok', false, 'error', 'too_many'); end if;
  insert into yj_windows (room_id, talk, starts_at, ends_at, by_user) values (p_room, v_t, v_s, v_e, auth.uid()) returning id into v_id;
  perform _dt_sys(p_room, _yj_word(r.kind, v_t)
    || case when v_s <= now() + interval '30 seconds' then ' 시작! 지금부터 ' || p_minutes || '분 동안 '
            else ' 예약 — ' || to_char(v_s at time zone 'Asia/Seoul', 'MM/DD HH24:MI') || '부터 ' || p_minutes || '분 동안 ' end
    || _yj_how(v_t));
  return jsonb_build_object('ok', true, 'id', v_id, 'starts_at', v_s, 'ends_at', v_e);
end $$;

-- 4) 끝내기 · 예약 취소
create or replace function public.yj_window_stop(p_room uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r dt_rooms; w yj_windows;
begin
  select * into r from dt_rooms where id = p_room;
  if r.id is null or not _yj_can(r) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  w := _yj_win(p_room);
  if w.id is null then return jsonb_build_object('ok', false, 'error', 'none'); end if;
  if w.starts_at > now() then
    delete from yj_windows where id = w.id;
    perform _dt_sys(p_room, '🗓 예약했던 ' || _yj_word(r.kind, w.talk) || '을 취소했어요.');
  else
    update yj_windows set ends_at = now() where id = w.id;
    perform _dt_sys(p_room, _yj_word(r.kind, w.talk) || ' 끝! ' ||
      case r.kind when 'yaja' then '다시 반말로 가자.'
                  when 'boss' then '다시 보스 명령 말투(' || case r.talk when 'ban' then '반말' when 'jon' then '존댓말' else '자유' end || ')로.'
                  else '다시 평소처럼 이야기해요.' end);
  end if;
  return jsonb_build_object('ok', true);
end $$;

do $$ declare f text; begin
  foreach f in array array['_yj_word1(text)', '_yj_can(dt_rooms)', '_yj_talks(text)', '_yj_word(text,text)', '_yj_how(text)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
  end loop;
  execute 'revoke all on function public.yj_window_add(uuid,int,timestamptz,text) from public, anon';
  execute 'grant execute on function public.yj_window_add(uuid,int,timestamptz,text) to authenticated';
  execute 'revoke all on function public.yj_window_stop(uuid) from public, anon';
  execute 'grant execute on function public.yj_window_stop(uuid) to authenticated';
end $$;

select 'talk time ok' as result;
