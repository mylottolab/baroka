// =====================================================================
// 📞 2026-12-10 { call } 추가 — 울리는 전화 알림 (44_dangolbang_calls_photos.sql)
// 🏠 단골방 — dangolbang-notify Edge Function (가림 서버 · 2026-12-09)
//   글 · 주문 · 주문 응답 · 새 특가를 보낸 사람 화면이 부릅니다 → 받을 사람 휴대폰에 알림.
//     POST /functions/v1/dangolbang-notify   { msg: <글 번호> } 또는 { dm: <쪽지 번호> }   (로그인 토큰으로)
//   ✅ Verify JWT 는 켠 채로 배포합니다.
//   누구에게 보낼지는 dgb_notify_targets() 가 정합니다(38_dangolbang_notify.sql):
//     새 주문 → 사장님 · 주문 응답 → 주문한 손님 · 새 특가 · 사장님 글 → 「사장님 글 · 특가 알림」 켠 단골
//     · 일반 대화 → 「일반 대화 알림」 켠 사람. 「보낸 사람 본인의 글 · 방금(2분 안) 쓴 글」만, 차단한 사람 빼고.
//   비밀값: FCM_SERVICE_ACCOUNT (이미 있음 — 가림 · 단골창구 · 단톡방 알림과 같은 것)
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


/* 알림 모양: 같은 방 알림은 한 줄로 겹치고(tag), 주문 · 주문 응답은 따로 남깁니다 */
function payload(r: any): any {
  const url = 'room.html?r=' + r.room_id;
  /* 📞 2026-12-10 울리는 전화: 눌러서 그 방을 열면 받기 화면이 뜹니다(45초) */
  if (r.kind === 'call') return {
    notification: { title: r.title, body: r.body },
    data: { kind: 'dangolbang', what: 'call', room: String(r.room_id), url, title: r.title, body: r.body },
    android: { priority: 'HIGH', ttl: '45s', notification: { channel_id: 'dangolbang_call', sound: 'default', tag: 'dgbc-' + r.room_id } },
    apns: { headers: { 'apns-priority': '10', 'apns-push-type': 'alert', 'apns-expiration': String(Math.floor(Date.now() / 1000) + 45) },
            payload: { aps: { sound: 'default' } } },
  };
  const tag = (r.kind === 'order' || r.kind === 'order_reply' ? 'dgbo-' : r.kind === 'dm' ? 'dgbd-' : 'dgb-') + r.room_id;
  if (r.kind === 'dm') return {
    notification: { title: r.title, body: r.body },
    data: { kind: 'dangolbang', what: 'dm', room: String(r.room_id), url: 'dm.html', title: r.title, body: r.body },
    android: { priority: 'HIGH', notification: { channel_id: 'dangolbang_dm', sound: 'default', tag } },
    apns: { headers: { 'apns-priority': '10', 'apns-push-type': 'alert', 'apns-collapse-id': tag }, payload: { aps: { sound: 'default', 'thread-id': tag } } },
  };
  return {
    notification: { title: r.title, body: r.body },
    data: { kind: 'dangolbang', what: String(r.kind), room: String(r.room_id), url, title: r.title, body: r.body },
    android: { priority: 'HIGH', notification: { channel_id: r.kind === 'order' || r.kind === 'order_reply' ? 'dangolbang_order' : 'dangolbang_msg', sound: 'default', tag } },
    apns: { headers: { 'apns-priority': '10', 'apns-push-type': 'alert', 'apns-collapse-id': tag },
            payload: { aps: { sound: 'default', 'thread-id': 'dgb-' + r.room_id } } },
  };
}

/* ── 🔴 2026-12-12 알림에서 바로 [답장] · [읽음] (단골방 새 글 · 쪽지) ─────────────────
   받는 사람마다 1회용 열쇠(사람 · 방 또는 쪽지 번호 · 7일)를 서명해 싣습니다. 답장은 dantok-quick-reply 가 받습니다.
   · 알림 답장되는 안드로이드 앱(dgb_push.platform 에 qr1) → data 만 → 앱이 위에 뜨는 알림 + [읽음] [답장]
   · 아이폰 → category 'QR' · 옛 앱은 예전 그대로. 주문 · 전화 알림에는 붙이지 않습니다. */
async function qrToken(user: string, id: string, dom: string): Promise<string> {
  const body = b64url(new TextEncoder().encode(user + '|' + id + '|' + String(Math.floor(Date.now() / 1000) + 7 * 86400)));
  const k = await crypto.subtle.importKey('raw', new TextEncoder().encode(SERVICE), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return body + '.' + b64url(new Uint8Array(await crypto.subtle.sign('HMAC', k, new TextEncoder().encode(dom + '|' + body))));
}
async function pushInfo(admin: any, tokens: string[]): Promise<Record<string, any>> {
  const m: Record<string, any> = {};
  try { const r = await admin.from('dgb_push').select('user_id, token, platform').in('token', tokens); for (const x of r.data || []) m[x.token] = x; } catch (_e) {}
  return m;
}
async function withQr(r: any, info: any, msg: number | string): Promise<any> {
  const p = payload(r);
  const ok = r.kind === 'dm' || r.kind === 'text' || r.kind === 'photo' || r.kind === 'deal';
  if (!ok || !info || !info.user_id) return p;
  const dm = r.kind === 'dm';
  const qr = await qrToken(String(info.user_id), dm ? String(msg) : String(r.room_id), dm ? 'dgbdm1' : 'dgbqr1');
  const qrUrl = SUPABASE_URL + '/functions/v1/dantok-quick-reply';
  if (String(info.platform || '').indexOf('qr1') >= 0) {
    return { data: { kind: 'message', link_id: (dm ? 'dgbd-' : 'dgb-') + r.room_id, url: p.data.url, title: r.title, body: r.body, qr, qr_url: qrUrl }, android: { priority: 'HIGH' } };
  }
  p.data.qr = qr; p.data.qr_url = qrUrl; p.apns.payload.aps.category = 'QR';
  return p;
}

let GT: { at: string; sa: any; exp: number } | null = null;
async function sendForMsg(admin: any, msg: number | string, user: string, dm = false, call = false): Promise<{ sent: number; dropped: number }> {
  const tg = call ? await admin.rpc('dgb_call_notify_targets', { p_call: msg, p_caller: user })
               : dm ? await admin.rpc('dgb_dm_notify_targets', { p_dm: msg, p_user: user })
               : await admin.rpc('dgb_notify_targets', { p_msg: msg, p_user: user });
  if (tg.error) { console.error('[dangolbang] 🔴 targets', JSON.stringify(tg.error)); throw new Error('targets'); }
  const rows = (tg.data || []).map((r: any) => call ? { token: r.push_token, title: r.title, body: r.body, room_id: r.room_id, kind: 'call' } : r).filter((r: any) => r.token);
  if (!rows.length) return { sent: 0, dropped: 0 };
  if (!GT || GT.exp < Date.now()) {
    const raw = Deno.env.get('FCM_SERVICE_ACCOUNT') || Deno.env.get('FIREBASE_SERVICE_ACCOUNT');
    if (!raw) throw new Error('FCM_SERVICE_ACCOUNT 가 없습니다');
    const sa = JSON.parse(raw);
    GT = { sa, at: await getGoogleToken(sa), exp: Date.now() + 40 * 60000 };
  }
  let sent = 0;
  const dead: string[] = [];
  const INFO = call ? {} as Record<string, any> : await pushInfo(admin, rows.map((r: any) => r.token));   // 🔴 2026-12-12 답장 열쇠용
  // 300명 방도 있으니 20대씩 나눠 한꺼번에 보냅니다
  for (let i = 0; i < rows.length; i += 20) {
    const part = rows.slice(i, i + 20);
    const outs = await Promise.all(part.map(async (r: any) => sendOne(GT!.sa.project_id, GT!.at, r.token, call ? payload(r) : await withQr(r, INFO[r.token], msg))));
    outs.forEach((o: any, k: number) => {
      if (o.ok) sent++;
      else if (o.status === 404 || /UNREGISTERED|registration-token-not-registered/i.test(JSON.stringify(o.out))) dead.push(part[k].token);
    });
  }
  // 앱을 지운 휴대폰의 알림 주소는 지웁니다
  if (dead.length) await admin.from('dgb_push').delete().in('token', dead);
  return { sent, dropped: dead.length };
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { headers: CORS });
  if (req.method !== 'POST') return json({ error: 'method not allowed' }, 405);
  try {
    const admin = createClient(SUPABASE_URL, SERVICE);
    const body = await req.json().catch(() => ({}));
    const isDm = body.dm != null;
    const isCall = typeof body.call === 'string' && /^[0-9a-f-]{36}$/.test(body.call);   // 📞 { call: '<통화 번호>' }
    const msg = isCall ? 0 : Number(isDm ? body.dm : body.msg);
    const jwt = (req.headers.get('authorization') || '').replace(/^Bearer\s+/i, '');
    if ((!isCall && (!Number.isInteger(msg) || msg <= 0)) || !jwt) return json({ error: 'bad_request' }, 400);
    /* 🔴 2026-12-12 알림에서 답장(dantok-quick-reply)이 서버끼리 부를 때: 열쇠 = 서버 비밀값, { msg | dm, as: 보낸 사람 } */
    if (!isCall && jwt === SERVICE && typeof body.as === 'string' && /^[0-9a-f-]{36}$/.test(body.as)) {
      return json({ ok: true, ...(await sendForMsg(admin, msg, body.as, isDm, false)) });
    }
    const u = await admin.auth.getUser(jwt);
    if (u.error || !u.data?.user) return json({ error: 'login' }, 401);
    const r = await sendForMsg(admin, isCall ? body.call : msg, u.data.user.id, isDm, isCall);
    return json({ ok: true, ...r });
  } catch (err) {
    console.error('[dangolbang-notify] 🔴', err);
    return json({ error: String((err as Error).message ?? err) }, 500);
  }
});
