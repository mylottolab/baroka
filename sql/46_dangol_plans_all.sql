-- ═══════════════════════════════════════════════════════════════════════
-- 🏪 2026-12-11 단골창구: 세 요금제 모두 통화 · 영상 · 사진 · 동영상 + 추가 구입 — 22 다음에 가림 서버 SQL 편집기에서 Run.
--   여러 번 실행해도 됩니다. 맨 아래 'dangol plans for all ok'
--   대표님 결정(2026-12-11): 기본형도 적은 양이지만 모두, 추가 구입도 모든 요금제에서(요금제 기간 안).
--   한 달 기본 사용량 (매달 1일 새로 시작, 남은 분은 넘어가지 않음)
--              음성 통화   영상 통화   사진·동영상 보관
--     기본형     월  60분    월  10분       1GB
--     실용형     월 600분    월  50분       3GB
--     프리미엄형 월 600분    월 100분       6GB
--   되나 안 되나는 이제 「요금제 기간 안인가 + 남은 한도」로만 정합니다(요금제 종류로 막지 않음).
-- ═══════════════════════════════════════════════════════════════════════

create or replace function public._dg_quota(d dg_desks) returns jsonb language sql stable security definer set search_path = public as $$
  with u as (select coalesce(sum(voice_secs), 0) vs, coalesce(sum(video_secs), 0) ws, coalesce(sum(voice_extra), 0) ve, coalesce(sum(video_extra), 0) we
               from dg_usage where desk_id = d.id and ym = _dg_ym()),
       r as (select _dg_rank(_dg_plan(d)) k)
  select jsonb_build_object(
    'voice_lim', case when r.k >= 2 then 600 when d.until > now() then 60 else 0 end + case when d.until > now() then u.ve else 0 end,
    'voice_used', ceil(u.vs / 60.0)::int,
    'video_lim', case when r.k >= 3 then 100 when r.k = 2 then 50 when d.until > now() then 10 else 0 end + case when d.until > now() then u.we else 0 end,
    'video_used', ceil(u.ws / 60.0)::int,
    'bytes_quota', case when r.k >= 3 then 6442450944 when r.k = 2 then 3221225472 when d.until > now() then 1073741824 else 0 end
                   + coalesce((select sum(bytes) from dg_store_packs p where p.desk_id = d.id and p.until > now()), 0),
    'bytes_used', coalesce((select sum(coalesce((o.metadata->>'size')::bigint, 0)) from storage.objects o
                              where o.bucket_id = 'dangol_chat' and o.name like d.id::text || '/%'), 0))
  from u, r
$$;

create or replace function public._dg_desk_json(d dg_desks) returns jsonb language sql stable as $$
  select jsonb_build_object('code', d.code, 'name', d.name, 'category', d.category, 'intro', d.intro, 'hours', d.hours,
    'region', d.region, 'photo', d.photo_path, 'greeting', d.greeting, 'items', d.items, 'verified', d.verified,
    'address', d.address, 'address_detail', d.address_detail,
    'notice', d.notice, 'busy', d.busy, 'busy_msg', d.busy_msg,
    'hours_on', d.hours_on, 'open_time', to_char(d.open_time, 'HH24:MI'), 'close_time', to_char(d.close_time, 'HH24:MI'),
    'off_days', to_jsonb(d.off_days), 'off_msg', d.off_msg, 'away', _dg_away(d),
    'plan', _dg_plan(d), 'call_on', d.call_on,
    'media', coalesce(d.until > now(), false),
    'call',  coalesce(d.until > now(), false) and d.call_on and not _dg_away(d) and _dg_left(d, false),
    'vcall', coalesce(d.until > now(), false) and d.call_on and not _dg_away(d) and _dg_left(d, true))
$$;

create or replace function public.dg_media_ticket(p_code text, p_token text, p_thread uuid, p_owner uuid, p_kind text, p_path text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare d dg_desks; h text;
begin
  if p_kind not in ('photo', 'video') then return jsonb_build_object('ok', false, 'error', 'bad_kind'); end if;
  if p_owner is not null then
    select d0.* into d from dg_threads t join dg_desks d0 on d0.id = t.desk_id where t.id = p_thread and d0.owner_user_id = p_owner;
    if d.id is null then return jsonb_build_object('ok', false, 'error', 'not_mine'); end if;
  else
    h := _dg_hash(p_token);
    if h is null then return jsonb_build_object('ok', false, 'error', 'token'); end if;
    select * into d from dg_desks where code = upper(btrim(coalesce(p_code, '')));
    if d.id is null or not _dg_live(d) then return jsonb_build_object('ok', false, 'error', 'closed'); end if;
    if (select count(*) from dg_media_tickets where guest_hash = h and created_at > now() - interval '1 hour') >= 20 then
      return jsonb_build_object('ok', false, 'error', 'too_many'); end if;
  end if;
  if not coalesce(d.until > now(), false) then return jsonb_build_object('ok', false, 'error', 'plan'); end if;
  if (select (q->>'bytes_used')::bigint >= (q->>'bytes_quota')::bigint from (select _dg_quota(d) q) x) then
    return jsonb_build_object('ok', false, 'error', 'full'); end if;
  insert into dg_media_tickets (path, desk_id, guest_hash, kind) values (d.id || '/' || p_path, d.id, h, p_kind);
  return jsonb_build_object('ok', true, 'path', d.id || '/' || p_path);
end $$;

create or replace function public.dg_guest_media(p_code text, p_token text, p_path text, p_secs int default null, p_name text default null, p_thread uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare d dg_desks; h text := _dg_hash(p_token); k dg_media_tickets; v_t uuid;
begin
  if h is null then return jsonb_build_object('ok', false, 'error', 'token'); end if;
  select * into d from dg_desks where code = upper(btrim(coalesce(p_code, '')));
  if d.id is null or not _dg_live(d) then return jsonb_build_object('ok', false, 'error', 'closed'); end if;
  if not coalesce(d.until > now(), false) then return jsonb_build_object('ok', false, 'error', 'plan'); end if;
  select * into k from dg_media_tickets where path = p_path and desk_id = d.id and guest_hash = h and not used for update;
  if k.path is null then return jsonb_build_object('ok', false, 'error', 'ticket'); end if;
  update dg_media_tickets set used = true where path = k.path;
  v_t := _dg_guest_thread(d, h, p_thread, p_name);
  insert into dg_msgs (thread_id, from_owner, body, kind, media, secs)
  values (v_t, false, case k.kind when 'video' then '🎬 동영상' else '📷 사진' end, k.kind, k.path, least(greatest(coalesce(p_secs, 0), 0), 60));
  update dg_threads set status = 'open', owner_unread = owner_unread + 1, updated_at = now() where id = v_t;
  return jsonb_build_object('ok', true, 'thread', v_t);
end $$;

create or replace function public.dg_call_start(p_code text, p_token text, p_video boolean, p_name text default null, p_thread uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare d dg_desks; h text := _dg_hash(p_token); v_t uuid; c uuid;
begin
  if h is null then return jsonb_build_object('ok', false, 'error', 'token'); end if;
  select * into d from dg_desks where code = upper(btrim(coalesce(p_code, '')));
  if d.id is null or not _dg_live(d) then return jsonb_build_object('ok', false, 'error', 'closed'); end if;
  if not coalesce(d.until > now(), false) then return jsonb_build_object('ok', false, 'error', 'plan'); end if;
  if not d.call_on then return jsonb_build_object('ok', false, 'error', 'call_off'); end if;
  if _dg_away(d) then return jsonb_build_object('ok', false, 'error', 'away'); end if;
  if not _dg_left(d, coalesce(p_video, false)) then return jsonb_build_object('ok', false, 'error', 'quota'); end if;
  if (select count(*) from dg_calls c0 join dg_threads t on t.id = c0.thread_id where t.guest_hash = h and c0.created_at > now() - interval '1 hour') >= 6 then
    return jsonb_build_object('ok', false, 'error', 'too_many'); end if;
  -- 사장님이 이미 다른 통화 중이면
  if exists (select 1 from dg_calls where desk_id = d.id and (state = 'live' and ended_at is null and answered_at > now() - interval '2 hours'
                                                               or state = 'ring' and created_at > now() - interval '45 seconds')) then
    return jsonb_build_object('ok', false, 'error', 'line_busy'); end if;
  v_t := _dg_guest_thread(d, h, p_thread, p_name);
  insert into dg_calls (thread_id, desk_id, video) values (v_t, d.id, coalesce(p_video, false)) returning id into c;
  update dg_threads set updated_at = now() where id = v_t;
  return jsonb_build_object('ok', true, 'call', c, 'thread', v_t);
end $$;

create or replace function public.dg_addon_ok(p_user uuid, p_desk uuid, p_addon text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from dg_desks d where d.id = p_desk and d.owner_user_id = p_user and d.status = 'active' and d.until > now()
                   and p_addon in ('voice300', 'video100', 'store1g'))
$$;

select 'dangol plans for all ok' as result;
