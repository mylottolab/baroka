// =====================================================================
// 위브앱 — interp-verify  (2026-11-29 신설 · AI 통역 시간 앱 결제 확인)
//   부름 서버 · 가림콜 서버에 같은 이름 · 같은 코드로 하나씩 둡니다.
//
//   앱에서 「AI 통역 30분 / 60분」 결제가 끝나면 앱 화면이 영수증을 여기로 보냅니다.
//     body: { productId, purchaseToken }
//       · 안드로이드: purchaseToken = 구글 구매 토큰
//       · 아이폰:     purchaseToken = 'apple:<거래번호>'
//   이 함수가 스토어에 직접 물어보고, 진짜일 때만 통역 시간을 넣습니다(interp_credit).
//   같은 결제는 한 번만 들어갑니다(ref = google:<주문번호> / apple:<거래번호>).
//
//   상품 번호: <앱>_interp30 · <앱>_interp60
//     앱 = wafa · burum · baronu · aliascall · baroka · dantok · dangol
//   넣는 시간은 interp_products 표(interp30 = 1800초, interp60 = 3600초)에서 읽습니다.
//
//   ⚠ Verify JWT 켜 둡니다(로그인한 손님이 부릅니다).
//   비밀값: 새로 넣을 것 없음 — 이미 있는 GOOGLE_PLAY_SERVICE_ACCOUNT ·
//          APPLE_IAP_KEY_ID · APPLE_IAP_ISSUER_ID · APPLE_IAP_KEY_P8 를 씁니다.
// =====================================================================
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);

/* 앱별 안드로이드 패키지 · 아이폰 번들 */
const APPS: Record<string, { android: string; ios: string }> = {
  wafa:      { android: 'com.weaveapp.wafa',      ios: 'com.weaveapp.wafa' },
  burum:     { android: 'com.weaveapp.alias',     ios: 'com.weaveapp.alias' },
  baronu:    { android: 'com.weaveapp.baronu',    ios: 'com.weaveapp.baronu' },
  aliascall: { android: 'com.weaveapp.aliascall', ios: 'com.weaveapp.aliascall' },
  baroka:    { android: 'com.weaveapp.baroka',    ios: 'com.weaveapp.baroka' },
  dantok:    { android: 'com.weaveapp.dantok',    ios: 'com.weaveapp.dantok' },
  dangol:    { android: 'com.weaveapp.dangol',    ios: 'com.weaveapp.dangol' },
  up:        { android: 'com.weaveapp.usedphone', ios: 'com.weaveapp.usedphone' },   // 🌱 2026-12-26 중고폰 부활 (up_interp30)
};

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
function json(o: unknown, status = 200) {
  return new Response(JSON.stringify(o), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });
}

function b64url(bytes: Uint8Array): string {
  let s = '';
  for (let i = 0; i < bytes.length; i++) s += String.fromCharCode(bytes[i]);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}
function b64urlDecode(part: string): Uint8Array {
  const b = part.replace(/-/g, '+').replace(/_/g, '/') + '==='.slice((part.length + 3) % 4);
  return Uint8Array.from(atob(b), (c) => c.charCodeAt(0));
}
/* JWS 가운데 부분만 읽기 — 읽은 내용은 "어느 거래인지" 찾는 데만 쓰고, 진짜 내용은 다시 물어봅니다 */
function jwsPayload(jws: string): any {
  const part = String(jws || '').split('.')[1] || '';
  return JSON.parse(new TextDecoder().decode(b64urlDecode(part)));
}

/* ── 구글 출입증 ── */
let gToken: string | null = null;
let gUntil = 0;
async function googleToken(): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  if (gToken && now < gUntil) return gToken;
  const raw = Deno.env.get('GOOGLE_PLAY_SERVICE_ACCOUNT');
  if (!raw) throw new Error('GOOGLE_PLAY_SERVICE_ACCOUNT 비밀값이 없습니다');
  const sa = JSON.parse(raw);
  const enc = new TextEncoder();
  const unsigned = b64url(enc.encode(JSON.stringify({ alg: 'RS256', typ: 'JWT' }))) + '.' +
    b64url(enc.encode(JSON.stringify({
      iss: sa.client_email, scope: 'https://www.googleapis.com/auth/androidpublisher',
      aud: 'https://oauth2.googleapis.com/token', iat: now, exp: now + 3600,
    })));
  const body = String(sa.private_key).replace(/-----[A-Z ]+-----/g, '').replace(/\s+/g, '');
  const der = Uint8Array.from(atob(body), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey('pkcs8', der.buffer, { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['sign']);
  const sig = await crypto.subtle.sign('RSASSA-PKCS1-v1_5', key, enc.encode(unsigned));
  const res = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion: unsigned + '.' + b64url(new Uint8Array(sig)) }),
  });
  const out = await res.json();
  if (!out.access_token) throw new Error('구글 출입증 실패: ' + JSON.stringify(out).slice(0, 200));
  gToken = out.access_token;
  gUntil = now + 3300;
  return gToken!;
}
const GAPI = 'https://androidpublisher.googleapis.com/androidpublisher/v3/applications/';

/* ── 애플 (앱마다 번들이 달라 출입증도 번들별로) ── */
const aJwt: Record<string, string> = {};
const aAt: Record<string, number> = {};
async function appleJwt(bid: string): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  if (aJwt[bid] && now - (aAt[bid] || 0) < 15 * 60) return aJwt[bid];
  const p8 = Deno.env.get('APPLE_IAP_KEY_P8') || '';
  const kid = (Deno.env.get('APPLE_IAP_KEY_ID') || '').replace(/[^A-Za-z0-9]/g, '');
  const iss = (Deno.env.get('APPLE_IAP_ISSUER_ID') || '').replace(/[^A-Za-z0-9-]/g, '');
  if (!p8 || !kid || !iss) throw new Error('APPLE_IAP 비밀값이 없습니다');
  const raw = Uint8Array.from(atob(p8.replace(/-----[A-Z ]+-----/g, '').replace(/[^A-Za-z0-9+/=]/g, '')), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey('pkcs8', raw.buffer, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign']);
  const enc = new TextEncoder();
  const unsigned = b64url(enc.encode(JSON.stringify({ alg: 'ES256', kid, typ: 'JWT' }))) + '.' +
    b64url(enc.encode(JSON.stringify({ iss, iat: now, exp: now + 1200, aud: 'appstoreconnect-v1', bid })));
  const sig = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, enc.encode(unsigned));
  aJwt[bid] = unsigned + '.' + b64url(new Uint8Array(sig)); aAt[bid] = now;
  return aJwt[bid];
}
async function appleTx(bid: string, transactionId: string) {
  const id = String(transactionId).replace(/[^0-9]/g, '');
  const jwt = await appleJwt(bid);
  let last = 0, text = '';
  for (const host of ['https://api.storekit.itunes.apple.com', 'https://api.storekit-sandbox.itunes.apple.com']) {
    const r = await fetch(host + '/inApps/v1/transactions/' + id, { headers: { Authorization: 'Bearer ' + jwt } });
    if (r.ok) {
      const tx = jwsPayload((await r.json()).signedTransactionInfo);
      if (tx.bundleId !== bid) return { ok: false, status: 400, error: '다른 앱의 결제입니다' };
      return { ok: true, status: 200, tx };
    }
    last = r.status; text = (await r.text()).slice(0, 200);
  }
  return { ok: false, status: last || 500, error: '애플 확인 실패 ' + last + ' ' + text };
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  try {
    const jwt = (req.headers.get('Authorization') || '').replace(/^Bearer\s+/i, '');
    const { data: u } = await admin.auth.getUser(jwt);
    const userId = u?.user?.id;
    if (!userId) return json({ ok: false, error: 'login' }, 401);

    const { productId, purchaseToken } = await req.json().catch(() => ({}));
    const m = /^([a-z]+)_(interp30|interp60)$/.exec(String(productId || ''));
    if (!m || !APPS[m[1]] || !purchaseToken) return json({ ok: false, error: 'bad_request' }, 400);
    const app = APPS[m[1]], code = m[2];

    const { data: prod } = await admin.from('interp_products').select('seconds').eq('code', code).maybeSingle();
    const unit = Number(prod?.seconds) || (code === 'interp30' ? 1800 : 3600);

    let qty = 1, ref = '', ackUrl = '', ackTok = '', store = '';
    if (String(purchaseToken).startsWith('apple:')) {
      store = 'apple';
      const a: any = await appleTx(app.ios, String(purchaseToken).slice(6));
      if (!a.ok) return json({ ok: false, error: a.error }, a.status);
      const tx = a.tx;
      if (tx.productId !== productId) return json({ ok: false, error: '상품 번호가 다릅니다' }, 400);
      if (tx.appAccountToken && String(tx.appAccountToken).toLowerCase() !== userId.toLowerCase())
        return json({ ok: false, error: '다른 계정으로 산 결제입니다' }, 403);
      if (tx.revocationDate) return json({ ok: false, consume: true, canceled: true, error: '취소되었거나 환불된 결제입니다' });
      qty = Math.max(1, Math.min(Number(tx.quantity) || 1, 10));
      ref = 'apple:' + tx.transactionId;
    } else {
      store = 'google';
      const t = await googleToken();
      const url = GAPI + app.android + '/purchases/products/' + encodeURIComponent(productId) + '/tokens/' + encodeURIComponent(purchaseToken);
      const r = await fetch(url, { headers: { Authorization: 'Bearer ' + t } });
      const info: any = r.ok ? await r.json() : { error: (await r.text()).slice(0, 300) };
      if (r.status === 410 || info.purchaseState === 1) return json({ ok: false, consume: true, canceled: true, error: '취소되었거나 환불된 결제입니다' });
      if (!r.ok) return json({ ok: false, error: '구글 확인 실패: ' + JSON.stringify(info).slice(0, 200) }, 502);
      if (info.purchaseState !== 0) return json({ ok: false, pending: true, error: '아직 결제가 끝나지 않았습니다' });
      qty = Math.max(1, Math.min(Math.floor(Number(info.quantity) || 1), 10));
      ref = 'google:' + (info.orderId || purchaseToken);
      if (!info.acknowledgementState) { ackUrl = url; ackTok = t; }
    }

    const { data, error } = await admin.rpc('interp_credit', {
      p_user: userId, p_seconds: unit * qty, p_kind: 'buy', p_ref: ref, p_note: productId + (qty > 1 ? ' x' + qty : '') + ' · ' + store,
    });
    if (error || !data?.ok) {
      console.error('[interp-verify] 시간 넣기 실패', error?.message || JSON.stringify(data));
      return json({ ok: false, error: '시간을 넣지 못했습니다. 잠시 뒤 다시 열어 주세요.' }, 500);   // 영수증은 살려 둠 → 다시 보냄
    }
    if (ackUrl) {
      const a = await fetch(ackUrl + ':acknowledge', { method: 'POST', headers: { Authorization: 'Bearer ' + ackTok, 'Content-Type': 'application/json' }, body: '{}' });
      if (!a.ok) console.error('[interp-verify] 🔴 잘 받았다고 알리기 실패', (await a.text()).slice(0, 200));
    }
    let left = data.seconds_left;
    if (data.dup) {
      const { data: w } = await admin.from('interp_wallet').select('seconds_left').eq('account_id', userId).maybeSingle();
      left = w?.seconds_left ?? null;
    }
    return json({ ok: true, consume: true, added: data.dup ? 0 : unit * qty, already: !!data.dup, seconds_left: left });
  } catch (e) {
    console.error('[interp-verify]', (e as Error).message);
    return json({ ok: false, error: 'server' }, 500);
  }
});
