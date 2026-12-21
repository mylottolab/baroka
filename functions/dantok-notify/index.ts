// 📞 2026-12-11 { call } · { dm } 추가 — 울리는 전화 · 쪽지 알림 (53_dantok_calls.sql)
// =====================================================================
// 💬 단톡방 — dantok-notify Edge Function (가림 서버 · 2026-11-17)
//   방에 글을 보내면 보낸 사람 화면이 부릅니다 → 같은 방 사람들 휴대폰에 알림.
//     POST /functions/v1/dantok-notify   { msg: <글 번호> }   (단톡방 익명 로그인 토큰으로)
//   ✅ Verify JWT 는 켠 채로 배포합니다(단톡방 사람은 모두 익명 로그인 토큰이 있음).
//   dt_notify_targets() 가 「보낸 사람 본인의 글인지 · 방금(2분 안) 쓴 글인지」를 검사하고,
//   알림 끈 사람 · 보낸 사람을 차단한 사람은 뺍니다. 같은 방 알림은 휴대폰에서 한 줄로 겹칩니다(tag).
//   비밀값: FCM_SERVICE_ACCOUNT (이미 있음 — 가림 · 단골창구 알림과 같은 것)
// =====================================================================

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const SUPABASE_URL = Deno.env.get('SUPABASE_URL')!;
const SERVICE = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

let cachedToken: string | null = null;
let cachedUntil = 0;

function b64url(bytes: Uint8Array): string {
  let s = '';
  for (let i = 0; i < bytes.length; i++) s += String.fromCharCode(bytes[i]);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

async function importPrivateKey(pem: string): Promise<CryptoKey> {
  const body = pem
    .replace('-----BEGIN PRIVATE KEY-----', '')
    .replace('-----END PRIVATE KEY-----', '')
    .replace(/\s+/g, '');
  const raw = Uint8Array.from(atob(body), (c) => c.charCodeAt(0));
  return await crypto.subtle.importKey(
    'pkcs8', raw.buffer,
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false, ['sign'],
  );
}

async function getGoogleToken(sa: any): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  if (cachedToken && now < cachedUntil) return cachedToken;

  const enc = new TextEncoder();
  const header = { alg: 'RS256', typ: 'JWT' };
  const claim = {
    iss: sa.client_email,
    scope: 'https://www.googleapis.com/auth/firebase.messaging',
    aud: 'https://oauth2.googleapis.com/token',
    iat: now,
    exp: now + 3600,
  };
  const unsigned =
    b64url(enc.encode(JSON.stringify(header))) + '.' +
    b64url(enc.encode(JSON.stringify(claim)));

  const key = await importPrivateKey(sa.private_key);
  const sig = await crypto.subtle.sign('RSASSA-PKCS1-v1_5', key, enc.encode(unsigned));
  const jwt = unsigned + '.' + b64url(new Uint8Array(sig));

  const res = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion: jwt,
    }),
  });
  const out = await res.json();
  if (!out.access_token) {
    /* 🔴 2026-09-15 — 열쇠가 잘못됐을 때 여기서 걸립니다.
       구글이 준 이유를 그대로 남깁니다. */
    console.error('[push] 🔴 구글 출입증 실패:', JSON.stringify(out));
    throw new Error('구글 출입증을 못 받았습니다: ' + JSON.stringify(out));
  }
  console.log('[push] 구글 출입증 받았습니다');
  cachedToken = out.access_token;
  cachedUntil = now + 3300;   // 55분
  return cachedToken!;
}

/* ── 알림 한 대 쏘기 ───────────────────────────────────────────── */
async function sendOne(projectId: string, accessToken: string, token: string, payload: any) {
  const res = await fetch(
    'https://fcm.googleapis.com/v1/projects/' + projectId + '/messages:send',
    {
      method: 'POST',
      headers: {
        'Authorization': 'Bearer ' + accessToken,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ message: Object.assign({ token: token }, payload) }),
    },
  );
  const out = await res.json().catch(() => ({}));

  /* 🔴 2026-09-15 — 답을 반드시 남깁니다.
     기기 번호는 앞 12자만 남깁니다. 통째로 남기면 로그가 지저분하고,
     그 자체가 남의 폰을 가리키는 값이라 굳이 다 적을 필요가 없습니다. */
  const head = String(token).slice(0, 12) + '…';
  if (res.ok) {
    console.log('[push] ✓ 보냈습니다 (' + head + ')');
  } else {
    console.error('[push] 🔴 거절당했습니다 (' + head + ') 코드 ' + res.status +
      ' — ' + JSON.stringify(out).slice(0, 400));
  }
  return { ok: res.ok, status: res.status, out: out };
}


/* ── 🔴 2026-11-22 알림에서 바로 [답장] · [읽음] ─────────────────────────
   받는 사람마다 1회용 답장 열쇠(사람 · 방 · 7일)를 서명해 알림에 싣습니다(서명 열쇠 = 서버 비밀값, 새 비밀값 없음).
   · 새 안드로이드 앱(dt_push.platform 에 qr1) → data 만 → 앱이 위에 뜨는 알림 + [읽음] [답장]
   · 아이폰 → category 'QR' (새 앱이면 [답장] 칸, 옛 앱은 무시) · 옛 안드로이드 → 예전 그대로
   답장은 dantok-quick-reply 가 받습니다. */
function b64urlS(s: string) { return b64url(new TextEncoder().encode(s)); }
async function qrToken(user: string, room: string, dom = 'dtqr1'): Promise<string> {   // 🔴 2026-12-12 dom: dtqr1(단체방) · dtdm1(쪽지 — room 자리에 쪽지 번호)
  const body = b64urlS(user + '|' + room + '|' + String(Math.floor(Date.now() / 1000) + 7 * 86400));
  const k = await crypto.subtle.importKey('raw', new TextEncoder().encode(SERVICE), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return body + '.' + b64url(new Uint8Array(await crypto.subtle.sign('HMAC', k, new TextEncoder().encode(dom + '|' + body))));
}
async function pushInfo(admin: any, tokens: string[]): Promise<Record<string, any>> {
  const m: Record<string, any> = {};
  try { const r = await admin.from('dt_push').select('user_id, token, platform').in('token', tokens); for (const x of r.data || []) m[x.token] = x; } catch (_e) {}
  return m;
}
async function dtPayload(r: any, info: any): Promise<any> {
  const title = '💬 ' + r.room_name;
  const text = (r.nick || '') + ': ' + String(r.preview || '').replace(/\s+/g, ' ');
  const url = 'room.html?r=' + r.room_id;
  const base: any = {
    notification: { title, body: text },
    data: { kind: 'dantok', room: String(r.room_id), url: url, title, body: text },
    android: { priority: 'HIGH', notification: { channel_id: 'dantok_msg', sound: 'default', tag: 'dt-' + r.room_id } },
    apns: { headers: { 'apns-priority': '10', 'apns-push-type': 'alert', 'apns-collapse-id': 'dt-' + r.room_id },
            payload: { aps: { sound: 'default', 'thread-id': 'dt-' + r.room_id } } },
  };
  if (!info || !info.user_id) return base;
  const qr = await qrToken(String(info.user_id), String(r.room_id));
  const qrUrl = SUPABASE_URL + '/functions/v1/dantok-quick-reply';
  if (String(info.platform || '').indexOf('qr1') >= 0) {
    return { data: { kind: 'message', link_id: String(r.room_id), url: url, title, body: text, qr, qr_url: qrUrl }, android: { priority: 'HIGH' } };
  }
  base.data.qr = qr; base.data.qr_url = qrUrl; base.apns.payload.aps.category = 'QR';
  return base;
}

/* 🔴 2026-12-04 글 하나의 알림을 보내는 부분을 따로 뺌 — 예약 메시지 · 일정 알림(cron)도 같이 씀 */
let GT: { at: string; sa: any; exp: number } | null = null;
async function sendForMsg(admin: any, msg: number, user: string): Promise<{ sent: number; dropped: number }> {
  const tg = await admin.rpc('dt_notify_targets', { p_msg: msg, p_user: user });
  if (tg.error) { console.error('[dantok] 🔴 targets', JSON.stringify(tg.error)); throw new Error('targets'); }
  const rows = (tg.data || []).filter((r: any) => r.token);
  if (!rows.length) return { sent: 0, dropped: 0 };
  if (!GT || GT.exp < Date.now()) {
    const raw = Deno.env.get('FCM_SERVICE_ACCOUNT') || Deno.env.get('FIREBASE_SERVICE_ACCOUNT');
    if (!raw) throw new Error('FCM_SERVICE_ACCOUNT 가 없습니다');
    const sa = JSON.parse(raw);
    GT = { sa, at: await getGoogleToken(sa), exp: Date.now() + 40 * 60000 };
  }
  let sent = 0;
  const dead: string[] = [];
  const INFO = await pushInfo(admin, rows.map((r: any) => r.token));   // 🔴 2026-11-22 답장 열쇠용
  // 300명 방도 있으니 20대씩 나눠 한꺼번에 보냅니다
  for (let i = 0; i < rows.length; i += 20) {
    const part = rows.slice(i, i + 20);
    const outs = await Promise.all(part.map(async (r: any) => sendOne(GT!.sa.project_id, GT!.at, r.token, await dtPayload(r, INFO[r.token]))));
    outs.forEach((o: any, k: number) => {
      if (o.ok) sent++;
      else if (o.status === 404 || /UNREGISTERED|registration-token-not-registered/i.test(JSON.stringify(o.out))) dead.push(part[k].token);
    });
  }
  // 앱을 지운 휴대폰의 알림 주소는 지웁니다
  if (dead.length) await admin.from('dt_push').delete().in('token', dead);
  return { sent, dropped: dead.length };
}

/* 📞 2026-12-11 울리는 전화 · ✉️ 쪽지: 받는 사람 한 명에게 */
async function sendCallOrDm(admin: any, id: string | number, user: string, call: boolean): Promise<{ sent: number; dropped: number }> {
  const tg = call ? await admin.rpc('dt_call_notify_targets', { p_call: id, p_caller: user })
                  : await admin.rpc('dt_dm_notify_targets', { p_dm: id, p_user: user });
  if (tg.error) { console.error('[dantok] 🔴 targets', JSON.stringify(tg.error)); throw new Error('targets'); }
  const rows = (tg.data || []).map((r: any) => ({ token: r.push_token || r.token, title: r.title, body: r.body, room_id: r.room_id })).filter((r: any) => r.token);
  if (!rows.length) return { sent: 0, dropped: 0 };
  if (!GT || GT.exp < Date.now()) {
    const raw = Deno.env.get('FCM_SERVICE_ACCOUNT') || Deno.env.get('FIREBASE_SERVICE_ACCOUNT');
    if (!raw) throw new Error('FCM_SERVICE_ACCOUNT 가 없습니다');
    const sa = JSON.parse(raw);
    GT = { sa, at: await getGoogleToken(sa), exp: Date.now() + 40 * 60000 };
  }
  let sent = 0; const dead: string[] = [];
  const INFO = call ? {} : await pushInfo(admin, rows.map((r: any) => r.token));   // 🔴 2026-12-12 쪽지에도 [답장] [읽음]
  for (const r of rows) {
    const url = call ? 'room.html?r=' + r.room_id : 'dm.html';
    const tag = (call ? 'dtc-' : 'dtdm-') + r.room_id;
    const payload = call ? {
      notification: { title: r.title, body: r.body },
      data: { kind: 'dantok', what: 'call', room: String(r.room_id), url, title: r.title, body: r.body },
      android: { priority: 'HIGH', ttl: '45s', notification: { channel_id: 'dantok_call', sound: 'default', tag } },
      apns: { headers: { 'apns-priority': '10', 'apns-push-type': 'alert', 'apns-expiration': String(Math.floor(Date.now() / 1000) + 45) },
              payload: { aps: { sound: 'default', 'interruption-level': 'time-sensitive' } } },
    } : {
      notification: { title: r.title, body: r.body },
      data: { kind: 'dantok', what: 'dm', room: String(r.room_id), url, title: r.title, body: r.body },
      android: { priority: 'HIGH', notification: { channel_id: 'dantok_msg', sound: 'default', tag } },
      apns: { headers: { 'apns-priority': '10', 'apns-push-type': 'alert', 'apns-collapse-id': tag }, payload: { aps: { sound: 'default', 'thread-id': tag } } },
    };
    const info = (INFO as any)[r.token];
    if (!call && info && info.user_id) {
      const qr = await qrToken(String(info.user_id), String(id), 'dtdm1');
      const qrUrl = SUPABASE_URL + '/functions/v1/dantok-quick-reply';
      if (String(info.platform || '').indexOf('qr1') >= 0) {
        Object.keys(payload).forEach((k) => delete (payload as any)[k]);
        Object.assign(payload, { data: { kind: 'message', link_id: tag, url, title: r.title, body: r.body, qr, qr_url: qrUrl }, android: { priority: 'HIGH' } });
      } else {
        (payload as any).data.qr = qr; (payload as any).data.qr_url = qrUrl; (payload as any).apns.payload.aps.category = 'QR';
      }
    }
    const o: any = await sendOne(GT!.sa.project_id, GT!.at, r.token, payload);
    if (o.ok) sent++; else if (o.status === 404 || /UNREGISTERED|registration-token-not-registered/i.test(JSON.stringify(o.out))) dead.push(r.token);
  }
  if (dead.length) await admin.from('dt_push').delete().in('token', dead);
  return { sent, dropped: dead.length };
}

/* 🪙 2026-12-22 공중전화 요금 고지서 알림 (dt_coin_bill_targets 가 1일 10시 뒤에만 · 한 번만 돌려줌) */
async function sendCoinBills(admin: any): Promise<number> {
  const tg = await admin.rpc('dt_coin_bill_targets');
  if (tg.error) { console.error('[dantok] 🔴 bill targets', JSON.stringify(tg.error)); return 0; }
  const rows = (tg.data || []).filter((r: any) => r.token);
  if (!rows.length) return 0;
  if (!GT || GT.exp < Date.now()) {
    const raw = Deno.env.get('FCM_SERVICE_ACCOUNT') || Deno.env.get('FIREBASE_SERVICE_ACCOUNT');
    if (!raw) throw new Error('FCM_SERVICE_ACCOUNT 가 없습니다');
    const sa = JSON.parse(raw);
    GT = { sa, at: await getGoogleToken(sa), exp: Date.now() + 40 * 60000 };
  }
  let sent = 0; const dead: string[] = [];
  for (let i = 0; i < rows.length; i += 20) {
    const part = rows.slice(i, i + 20);
    const outs = await Promise.all(part.map((r: any) => sendOne(GT!.sa.project_id, GT!.at, r.token, {
      notification: { title: r.title, body: r.body },
      data: { kind: 'dantok', what: 'coinbill', url: 'coin_bill.html', title: r.title, body: r.body },
      android: { priority: 'NORMAL', notification: { channel_id: 'dantok_msg', sound: 'default', tag: 'dtbill' } },
      apns: { headers: { 'apns-priority': '5', 'apns-push-type': 'alert', 'apns-collapse-id': 'dtbill' }, payload: { aps: { sound: 'default' } } },
    })));
    outs.forEach((o: any, k: number) => {
      if (o.ok) sent++;
      else if (o.status === 404 || /UNREGISTERED|registration-token-not-registered/i.test(JSON.stringify(o.out))) dead.push(part[k].token);
    });
  }
  if (dead.length) await admin.from('dt_push').delete().in('token', dead);
  return sent;
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { headers: CORS });
  if (req.method !== 'POST') return json({ error: 'method not allowed' }, 405);
  try {
    const admin = createClient(SUPABASE_URL, SERVICE);
    /* 🔴 2026-12-04 1분마다(cron): 때가 된 예약 메시지 · 일정 알림을 글로 올리고 알림까지
       머리글 x-dt-cron: <DT_CRON_SECRET> 이 맞을 때만 */
    const cron = req.headers.get('x-dt-cron') || '';
    if (cron) {
      const sec = Deno.env.get('DT_CRON_SECRET') || '';
      if (!sec || cron !== sec) return json({ error: 'auth' }, 401);
      const due = await admin.rpc('dt_sched_run');
      if (due.error) { console.error('[dantok] 🔴 sched', JSON.stringify(due.error)); return json({ error: 'sched' }, 500); }
      let sent = 0;
      for (const d of (due.data || []) as { msg: number; user: string }[]) {
        try { sent += (await sendForMsg(admin, d.msg, d.user)).sent; } catch (e) { console.error('[dantok] 🔴 sched push', d.msg, e); }
      }
      /* 🪙 2026-12-22 매달 1일 10시 뒤: 지난달 「공중전화 요금 고지서」 (재미용 가상 동전 · 한 사람 한 달 한 번) */
      let bills = 0;
      try { bills = await sendCoinBills(admin); } catch (e) { console.error('[dantok] 🔴 coin bill', e); }
      try { await admin.rpc('dt_coin_king_post'); } catch (e) { console.error('[dantok] 🔴 coin king', e); }   // 🏆 이달의 수다왕 (방에 발표)
      return json({ ok: true, posted: (due.data || []).length, sent, bills });
    }
    const body = await req.json().catch(() => ({}));
    const jwt = (req.headers.get('authorization') || '').replace(/^Bearer\s+/i, '');
    const isCall = typeof body.call === 'string' && /^[0-9a-f-]{36}$/.test(body.call);   // 📞 { call: '<통화 번호>' }
    const isDm = !isCall && body.dm != null && Number.isInteger(Number(body.dm)) && Number(body.dm) > 0;   // ✉️ { dm: <쪽지 번호> }
    /* 🔴 2026-12-12 알림에서 답장(dantok-quick-reply)이 서버끼리 부를 때: 열쇠 = 서버 비밀값, { dm, as: 보낸 사람 } */
    const inner = !!jwt && jwt === SERVICE && typeof body.as === 'string' && /^[0-9a-f-]{36}$/.test(body.as);
    if (isCall || isDm) {
      if (!jwt) return json({ error: 'bad_request' }, 400);
      if (inner && isDm) return json({ ok: true, ...(await sendCallOrDm(admin, Number(body.dm), body.as, false)) });
      const u0 = await admin.auth.getUser(jwt);
      if (u0.error || !u0.data?.user) return json({ error: 'login' }, 401);
      return json({ ok: true, ...(await sendCallOrDm(admin, isCall ? body.call : Number(body.dm), u0.data.user.id, isCall)) });
    }
    const msg = Number(body.msg);
    if (!Number.isInteger(msg) || msg <= 0 || !jwt) return json({ error: 'bad_request' }, 400);
    const u = await admin.auth.getUser(jwt);
    if (u.error || !u.data?.user) return json({ error: 'login' }, 401);
    const r = await sendForMsg(admin, msg, u.data.user.id);
    return json({ ok: true, ...r });
  } catch (err) {
    console.error('[dantok-notify] 🔴', err);
    return json({ error: String((err as Error).message ?? err) }, 500);
  }
});
