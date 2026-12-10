-- ═══════════════════════════════════════════════════════════════════════
-- 🏷 2026-12-11 단골창구 「특가 · 오늘의 요리」 — 46 다음에 가림 서버 SQL 편집기에서 Run. 여러 번 실행해도 됩니다.
--   사장님이 특가 상품이나 오늘의 요리를 사진과 함께 짧게 올리면, 손님 화면 맨 위에 꼬리표처럼 주렁주렁 매달려 보여요.
--   · 한 가게에 한 번에 5개까지(모든 요금제) · 끝나는 날을 정하면 그날이 지나면 저절로 내려가요(오늘의 요리는 기본 오늘까지).
--   · 사진 파일은 가게 사진과 같은 공개 보관함 'dangol' 의 사장님 폴더(<사장님 번호>/s-…).
--   · 값은 선택(오늘의 요리는 값 없이도 됨). 결제 · 주문은 없고, 손님은 보고 문의 · 통화로 이어집니다.
--   맨 아래 'dangol specials ok'
-- ═══════════════════════════════════════════════════════════════════════

create table if not exists public.dg_specials (
  id          bigserial primary key,
  desk_id     uuid not null references public.dg_desks(id) on delete cascade,
  kind        text not null default 'deal' check (kind in ('deal', 'today')),
  title       text not null,
  descr       text,
  price_list  int,
  price_deal  int,
  path        text,
  until       date,
  pos         int not null default 0,
  created_at  timestamptz not null default now()
);
create index if not exists dg_specials_desk_idx on public.dg_specials (desk_id, pos, id desc);
alter table public.dg_specials enable row level security;
revoke all on public.dg_specials from anon, authenticated;
grant all on public.dg_specials to service_role;

create or replace function public._dg_kst_today() returns date language sql stable as $$ select (now() at time zone 'Asia/Seoul')::date $$;

create or replace function public._dg_specials_json(p_desk uuid, p_all boolean default false) returns jsonb language sql stable as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'kind', s.kind, 'title', s.title, 'descr', s.descr, 'list', s.price_list, 'deal', s.price_deal,
           'off', case when s.price_list > 0 and s.price_deal > 0 and s.price_deal < s.price_list then round(100 - s.price_deal * 100.0 / s.price_list)::int end,
           'p', s.path, 'until', s.until, 'live', s.until is null or s.until >= _dg_kst_today(), 't', s.created_at) order by s.pos, s.id desc), '[]'::jsonb)
    from dg_specials s where s.desk_id = p_desk and (p_all or s.until is null or s.until >= _dg_kst_today())
$$;

-- 손님: 지금 걸린 특가 · 오늘의 요리 (운영 중인 가게만)
create or replace function public.dg_specials(p_code text)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce((select _dg_specials_json(d.id) from dg_desks d where d.code = upper(btrim(coalesce(p_code, ''))) and _dg_live(d)), '[]'::jsonb)
$$;

-- 사장님: 내 목록(끝난 것도 함께 보여 다시 걸 수 있게)
create or replace function public.dg_owner_specials(p_desk uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not exists (select 1 from dg_desks where id = p_desk and owner_user_id = auth.uid()) then return jsonb_build_object('ok', false, 'error', 'not_mine'); end if;
  return jsonb_build_object('ok', true, 'max', 5, 'list', _dg_specials_json(p_desk, true));
end $$;

-- 사장님: 올리기 · 고치기 (p.id 가 있으면 고치기)
--   p: { id?, kind: deal|today, title, descr?, list?, deal?, path?, until? (YYYY-MM-DD) }
create or replace function public.dg_special_save(p_desk uuid, p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare d dg_desks; sid bigint := nullif(p->>'id', '')::bigint; t text := left(nullif(btrim(coalesce(p->>'title', '')), ''), 30);
        k text := case when p->>'kind' = 'today' then 'today' else 'deal' end; ul date; pl int; pd int; ph text := nullif(p->>'path', ''); n int;
begin
  select * into d from dg_desks where id = p_desk and owner_user_id = auth.uid() for update;
  if d.id is null then return jsonb_build_object('ok', false, 'error', 'not_mine'); end if;
  if not _dg_live(d) then return jsonb_build_object('ok', false, 'error', 'plan'); end if;
  if t is null then return jsonb_build_object('ok', false, 'error', 'title'); end if;
  if ph is not null and ph not like auth.uid()::text || '/%' then return jsonb_build_object('ok', false, 'error', 'photo'); end if;
  begin ul := nullif(p->>'until', '')::date; exception when others then ul := null; end;
  if ul is null and k = 'today' then ul := _dg_kst_today(); end if;
  if ul is not null and (ul < _dg_kst_today() or ul > _dg_kst_today() + 90) then return jsonb_build_object('ok', false, 'error', 'until'); end if;
  pl := nullif(regexp_replace(coalesce(p->>'list', ''), '\D', '', 'g'), '')::int;
  pd := nullif(regexp_replace(coalesce(p->>'deal', ''), '\D', '', 'g'), '')::int;
  if pl is not null and pl > 100000000 or pd is not null and pd > 100000000 then return jsonb_build_object('ok', false, 'error', 'price'); end if;
  if sid is null then
    select count(*) into n from dg_specials where desk_id = d.id and (until is null or until >= _dg_kst_today());
    if n >= 5 then return jsonb_build_object('ok', false, 'error', 'special_full'); end if;
    insert into dg_specials (desk_id, kind, title, descr, price_list, price_deal, path, until, pos)
    values (d.id, k, t, left(nullif(btrim(coalesce(p->>'descr', '')), ''), 200), pl, pd, ph, ul,
            coalesce((select min(pos) from dg_specials where desk_id = d.id), 0) - 1)
    returning id into sid;
  else
    if not exists (select 1 from dg_specials where id = sid and desk_id = d.id) then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
    -- 끝난 것을 다시 걸 때도 5개 제한
    if exists (select 1 from dg_specials where id = sid and until < _dg_kst_today()) and (ul is null or ul >= _dg_kst_today())
       and (select count(*) from dg_specials where desk_id = d.id and (until is null or until >= _dg_kst_today())) >= 5 then
      return jsonb_build_object('ok', false, 'error', 'special_full'); end if;
    update dg_specials set kind = k, title = t, descr = left(nullif(btrim(coalesce(p->>'descr', '')), ''), 200), price_list = pl, price_deal = pd,
           path = coalesce(ph, path), until = ul where id = sid;
  end if;
  return jsonb_build_object('ok', true, 'id', sid);
end $$;

-- 사장님: 내리기(지우기) — 사진 파일 주소를 돌려줘 화면이 보관함에서 지움
create or replace function public.dg_special_del(p_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s dg_specials;
begin
  select sp.* into s from dg_specials sp join dg_desks d on d.id = sp.desk_id where sp.id = p_id and d.owner_user_id = auth.uid();
  if s.id is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  delete from dg_specials where id = p_id;
  return jsonb_build_object('ok', true, 'path', case when s.path is not null and not exists (select 1 from dg_shots where path = s.path) then s.path end);
end $$;

-- 권한
do $$ declare f text; begin
  foreach f in array array['_dg_kst_today()', '_dg_specials_json(uuid, boolean)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
    execute 'grant execute on function public.' || f || ' to service_role';
  end loop;
  execute 'revoke all on function public.dg_specials(text) from public';
  execute 'grant execute on function public.dg_specials(text) to anon, authenticated';
  foreach f in array array['dg_owner_specials(uuid)', 'dg_special_save(uuid, jsonb)', 'dg_special_del(bigint)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
end $$;

select 'dangol specials ok' as result, (select count(*) from public.dg_specials) as specials;
