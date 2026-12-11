-- =====================================================================
-- 🔗 단골창구 ↔ 단골방 서로 보여 주기 (2026-12-12 · 1단계: 연결만, 할인 · 통합 없음) — 55 다음에
--   가림 서버(qmwaraittiurkynszjts) SQL Editor 에서 Run. 여러 번 실행해도 됩니다. 맨 아래 'dangol bang link ok'
--   · 단골창구 사장님 화면에서 「연결 코드 받기」 → 6자리 숫자(30분)
--   · 단골방 사장님이 방 설정 → 「단골창구 연결」에 그 숫자를 넣으면 두 곳이 이어짐 (같은 사장님인지 확인하는 장치)
--   · 이어지면: 단골창구 손님 화면에 「이 가게 단골방도 있어요」, 단골방에 「사장님께 1:1 문의(단골창구)」
--   · 한 단골창구 ↔ 한 단골방. 어느 쪽 사장님이든 언제든 끊을 수 있음
-- =====================================================================

create table if not exists public.dg_bang_links (
  desk_id    uuid primary key references public.dg_desks(id) on delete cascade,
  room_id    uuid not null unique references public.dgb_rooms(id) on delete cascade,
  created_at timestamptz not null default now()
);
create table if not exists public.dg_bang_codes (
  code       text primary key,
  desk_id    uuid not null references public.dg_desks(id) on delete cascade,
  expires_at timestamptz not null,
  tries      int not null default 0
);
alter table public.dg_bang_links enable row level security;
alter table public.dg_bang_codes enable row level security;
revoke all on public.dg_bang_links, public.dg_bang_codes from anon, authenticated;
grant all on public.dg_bang_links, public.dg_bang_codes to service_role;

-- 단골창구 사장님: 내 창구의 연결 상태
create or replace function public.dg_bang_status(p_desk uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare d dg_desks; l dg_bang_links; nm text;
begin
  select * into d from dg_desks where id = p_desk and owner_user_id = auth.uid();
  if d.id is null then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  select * into l from dg_bang_links where desk_id = d.id;
  if l.room_id is null then return jsonb_build_object('ok', true, 'linked', false); end if;
  select s.name into nm from dgb_rooms r join dgb_shops s on s.id = r.shop_id where r.id = l.room_id;
  return jsonb_build_object('ok', true, 'linked', true, 'room', l.room_id, 'name', nm, 'since', l.created_at);
end $$;

-- 단골창구 사장님: 6자리 연결 코드(30분 · 새로 받으면 예전 것은 지워짐)
create or replace function public.dg_bang_code(p_desk uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare d dg_desks; c text; n int := 0;
begin
  select * into d from dg_desks where id = p_desk and owner_user_id = auth.uid();
  if d.id is null then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  delete from dg_bang_codes where desk_id = d.id or expires_at < now();
  loop
    c := lpad((floor(random() * 1000000))::int::text, 6, '0'); n := n + 1;
    exit when not exists (select 1 from dg_bang_codes where code = c) or n > 20;
  end loop;
  insert into dg_bang_codes (code, desk_id, expires_at) values (c, d.id, now() + interval '30 minutes');
  return jsonb_build_object('ok', true, 'code', c, 'expires_at', now() + interval '30 minutes');
end $$;

create or replace function public.dg_bang_unlink(p_desk uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from dg_desks where id = p_desk and owner_user_id = auth.uid()) then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  delete from dg_bang_links where desk_id = p_desk;
  return jsonb_build_object('ok', true);
end $$;

-- 단골방 사장님: 코드 넣어 잇기
create or replace function public.dgb_link_dangol(p_room uuid, p_code text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare own uuid; k dg_bang_codes; d dg_desks; c text := regexp_replace(coalesce(p_code, ''), '\D', '', 'g');
begin
  select s.owner_id into own from dgb_rooms r join dgb_shops s on s.id = r.shop_id where r.id = p_room;
  if own is null or own <> auth.uid() then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  if (select count(*) from dg_bang_codes where tries >= 5 and expires_at > now()) > 50 then return jsonb_build_object('ok', false, 'error', 'too_many'); end if;
  select * into k from dg_bang_codes where code = c and expires_at > now();
  if k.code is null then
    update dg_bang_codes set tries = tries + 1 where expires_at > now() and code like left(c, 3) || '%';
    return jsonb_build_object('ok', false, 'error', 'link_code_bad');
  end if;
  select * into d from dg_desks where id = k.desk_id;
  delete from dg_bang_links where desk_id = d.id or room_id = p_room;
  insert into dg_bang_links (desk_id, room_id) values (d.id, p_room);
  delete from dg_bang_codes where desk_id = d.id;
  return jsonb_build_object('ok', true, 'name', d.name, 'code', d.code);
end $$;

create or replace function public.dgb_unlink_dangol(p_room uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare own uuid;
begin
  select s.owner_id into own from dgb_rooms r join dgb_shops s on s.id = r.shop_id where r.id = p_room;
  if own is null or own <> auth.uid() then return jsonb_build_object('ok', false, 'error', 'not_owner'); end if;
  delete from dg_bang_links where room_id = p_room;
  return jsonb_build_object('ok', true);
end $$;

-- 손님 화면용(누구나): 단골창구 → 이 가게 단골방 / 단골방 → 이 가게 단골창구
create or replace function public.dg_bang_of(p_code text)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce((select jsonb_build_object('room', l.room_id, 'name', s.name)
    from dg_desks d join dg_bang_links l on l.desk_id = d.id join dgb_rooms r on r.id = l.room_id join dgb_shops s on s.id = r.shop_id
    where d.code = upper(btrim(coalesce(p_code, ''))) and d.status = 'active' and not coalesce(r.blocked, false)), 'null'::jsonb) $$;

create or replace function public.dgb_dangol_of(p_room uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce((select jsonb_build_object('code', d.code, 'name', d.name, 'live', d.until > now())
    from dg_bang_links l join dg_desks d on d.id = l.desk_id
    where l.room_id = p_room and d.status = 'active'), 'null'::jsonb) $$;

do $$ declare f text; begin
  foreach f in array array['dg_bang_status(uuid)', 'dg_bang_code(uuid)', 'dg_bang_unlink(uuid)', 'dgb_link_dangol(uuid, text)', 'dgb_unlink_dangol(uuid)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon'; execute 'grant execute on function public.' || f || ' to authenticated'; end loop;
  foreach f in array array['dg_bang_of(text)', 'dgb_dangol_of(uuid)'] loop
    execute 'revoke all on function public.' || f || ' from public'; execute 'grant execute on function public.' || f || ' to anon, authenticated'; end loop;
end $$;

select 'dangol bang link ok' as result, (select count(*) from public.dg_bang_links) as links;
