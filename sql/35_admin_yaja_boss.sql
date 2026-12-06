-- =====================================================================
-- 🗣👑 야자타임공화국 · BOSS공화국 — 관리 · 매출 나눠 보기 (2026-12-06) — 가림 서버 SQL Editor 에서 Run
--   32_yaja_boss.sql 다음 아무 때나. 표는 바꾸지 않고 함수 두 개만 고칩니다. 여러 번 돌려도 안전합니다.
--   ① weave_sales: 상품 번호 yaja_ → 야자타임공화국 · boss_ → BOSS공화국 으로 따로 셉니다
--      (지금까지는 둘 다 단톡방 매출에 섞여 있었습니다)
--   ② admin_dt_report: 방마다 종류(단톡방 · 야자 · BOSS)와 종류별 방 수를 함께 돌려줍니다
--      → 단톡방 관리 화면에서 「야자타임」 · 「BOSS」 로 골라 볼 수 있습니다
--   맨 아래 'yaja boss admin ok'
-- =====================================================================

create or replace function public.weave_sales(p_from date, p_to date, p_usd_krw numeric default 1400)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_to   date := coalesce(p_to, (now() at time zone 'Asia/Seoul')::date);
  v_from date := coalesce(p_from, v_to - 29);
  v_rows jsonb;
begin
  if not coalesce(is_global_admin(), false) then raise exception 'not_admin'; end if;
  if v_from > v_to then raise exception 'bad_range'; end if;
  if v_to - v_from > 800 then v_from := v_to - 800; end if;

  with p as (
    select (coalesce(x.completed_at, x.created_at) at time zone 'Asia/Seoul')::date as day,
           x.status::text as st,
           lower(coalesce(x.google_product_id, '')) as pid,
           lower(coalesce(x.google_action, '')) as act,
           lower(coalesce(x.method::text, '')) as m,
           upper(trim(coalesce(x.currency_code::text, 'KRW'))) as cur,
           coalesce(x.amount_minor_units, 0)::numeric as amt,
           coalesce(x.purpose, '') as purpose,
           coalesce(x.hotline_tier, '') as tier,
           x.hotline_duration_months as months
      from payments x
     where x.status::text in ('completed', 'refunded')
       and (coalesce(x.completed_at, x.created_at) at time zone 'Asia/Seoul')::date between v_from and v_to
  ), q as (
    select day, st,
           case when pid like 'baroka%' or act like 'baroka%' then 'baroka'
                when pid like 'dangol%' or act = 'dangol' then 'dangol'
                when pid like 'yaja%' then 'yaja'
                when pid like 'boss%' then 'boss'
                when pid like 'dantok%' or act = 'dantok' then 'dantok'
                else 'garim' end as app,
           case when m like '%google%' then 'google'
                when m like '%app_store%' or m like '%apple%' then 'apple'
                when m like '%bank%' then 'bank'
                else 'pg' end as channel,
           coalesce(nullif(regexp_replace(pid, '_nr$', ''), ''),
                    nullif(purpose || case when tier <> '' then ' · ' || tier else '' end
                                    || case when months is not null then ' · ' || months || '개월' else '' end, ''),
                    '기타') as product,
           round(case when cur = 'USD' then amt / 100.0 * coalesce(p_usd_krw, 1400) else amt end) as krw
      from p
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'day', day, 'app', app, 'product', product, 'channel', channel,
           'orders', n, 'gross', g, 'refunds', rn, 'refund', r) order by day, app, product), '[]'::jsonb)
    into v_rows
    from (select day, app, product, channel, count(*) n, sum(krw) g,
                 count(*) filter (where st = 'refunded') rn, coalesce(sum(krw) filter (where st = 'refunded'), 0) r
            from q group by 1, 2, 3, 4) t;

  return jsonb_build_object('server', 'garim', 'from', v_from, 'to', v_to, 'rows', v_rows);
end $$;
revoke all on function public.weave_sales(date, date, numeric) from public, anon;
grant execute on function public.weave_sales(date, date, numeric) to authenticated;


create or replace function public.admin_dt_report()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if not coalesce(public.is_global_admin(), false) then raise exception 'not_admin'; end if;
  select jsonb_build_object(
    'totals', jsonb_build_object(
      'rooms', (select count(*) from dt_rooms),
      'active', (select count(*) from dt_rooms where status = 'active' and until > now()),
      'new7', (select count(*) from dt_rooms where created_at > now() - interval '7 days'),
      'people', (select count(distinct user_id) from dt_members where state = 'in'),
      'msgs7', (select count(*) from dt_msgs where created_at > now() - interval '7 days' and user_id is not null),
      'reports', (select count(*) from dt_reports where status = 'open'),
      'paid', (select count(*) from dt_pay_log),
      'by_kind', (select coalesce(jsonb_object_agg(kind, jsonb_build_object('rooms', n, 'active', a, 'new7', w)), '{}')
                    from (select kind, count(*) n, count(*) filter (where status = 'active' and until > now()) a,
                                 count(*) filter (where created_at > now() - interval '7 days') w from dt_rooms group by kind) k)),
    'by_sku', (select coalesce(jsonb_object_agg(sku, n), '{}') from (select sku, count(*) n from dt_pay_log group by sku) x),
    'rooms', (select coalesce(jsonb_agg(row_to_json(z)::jsonb order by z.reports desc, z.last_msg_at desc nulls last), '[]') from (
       select r.id, r.code, r.name, r.kind, r.plan, r.status, r.until, r.ends_on, r.used_bytes, r.quota_bytes, r.last_msg_at, r.created_at,
              (select email from auth.users u where u.id = r.owner_id) as owner_login,
              (select nick from dt_members m where m.room_id = r.id and m.user_id = r.owner_id) as owner_nick,
              (select count(*) from dt_members m where m.room_id = r.id and m.state = 'in') as people,
              (select count(*) from dt_msgs m where m.room_id = r.id and m.user_id is not null) as msgs,
              (select count(*) from dt_reports p where p.room_id = r.id and p.status = 'open') as reports,
              (select coalesce(jsonb_agg(jsonb_build_object('reason', p.reason, 'at', p.created_at,
                        'body', (select left(coalesce(m.body, m.file_name, m.kind), 120) from dt_msgs m where m.id = p.msg_id),
                        'nick', (select nick from dt_members m where m.room_id = p.room_id and m.user_id = p.target)) order by p.created_at desc), '[]')
                 from dt_reports p where p.room_id = r.id and p.status = 'open') as report_list
         from dt_rooms r order by r.created_at desc limit 1000) z)
  ) into r;
  return r;
end $$;
revoke all on function public.admin_dt_report() from public, anon;
grant execute on function public.admin_dt_report() to authenticated;

select 'yaja boss admin ok' as result;
