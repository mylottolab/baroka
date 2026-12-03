-- 단톡방 예약 메시지 · 일정 알림 — 1분마다 (2026-12-04) — 가림 서버 SQL Editor
--   ⚠ 아래 '여기에-비밀값' 을, 가림 Secrets 에 넣은 DT_CRON_SECRET 과 똑같이 바꾼 뒤 Run (채팅에 적지 않기)
select cron.unschedule(jobid) from cron.job where jobname = 'dantok-sched';
select cron.schedule('dantok-sched', '* * * * *', $job$
  select net.http_post(
    url := 'https://qmwaraittiurkynszjts.supabase.co/functions/v1/dantok-notify',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-dt-cron', '여기에-비밀값'),
    body := '{}'::jsonb,
    timeout_milliseconds := 10000);
$job$);
select jobname, schedule, active from cron.job where jobname = 'dantok-sched';
