// 단톡방 링크 미리보기 (2026-12-04) — 가림 서버
//   POST { url }  (단톡방 로그인 토큰) → { ok, title, descr, image, site }
//   · 공개 인터넷 주소(https/http)만 · 내부망 · 숫자 IP · localhost 는 거절
//   · 한 번 읽은 주소는 7일 동안 저장(dt_links)해서 다시 읽지 않음
//   비밀값: 없음
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
const CORS = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info', 'Access-Control-Allow-Methods': 'POST, OPTIONS' };
const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

function safeUrl(s: string): URL | null {
  try {
    const u = new URL(s);
    if (!/^https?:$/.test(u.protocol) || u.username || u.password) return null;
    const h = u.hostname.toLowerCase();
    if (!h.includes('.') || h === 'localhost' || h.endsWith('.local') || h.endsWith('.internal') || /^[\d.]+$/.test(h) || h.includes(':') || h.endsWith('supabase.co')) return null;
    if (u.port && !['80', '443'].includes(u.port)) return null;
    return u;
  } catch { return null; }
}
function pick(html: string, re: RegExp): string | null {
  const m = html.match(re); if (!m) return null;
  return m[1].replace(/&amp;/g, '&').replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/\s+/g, ' ').trim().slice(0, 200) || null;
}
function meta(html: string, name: string): string | null {
  return pick(html, new RegExp('<meta[^>]+(?:property|name)=["\']' + name + '["\'][^>]*content=["\']([^"\']*)["\']', 'i'))
      || pick(html, new RegExp('<meta[^>]+content=["\']([^"\']*)["\'][^>]*(?:property|name)=["\']' + name + '["\']', 'i'));
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  try {
    const jwt = (req.headers.get('authorization') || '').replace(/^Bearer\s+/i, '');
    const u = await admin.auth.getUser(jwt);
    if (!u.data?.user) return json({ ok: false, error: 'login' }, 401);
    const { url } = await req.json().catch(() => ({}));
    const target = safeUrl(String(url || '').slice(0, 500));
    if (!target) return json({ ok: false, error: 'bad_url' }, 400);
    const key = target.toString();

    const c = await admin.from('dt_links').select('*').eq('url', key).maybeSingle();
    if (c.data && Date.now() - new Date(c.data.at).getTime() < 7 * 864e5) return json({ ok: c.data.ok, title: c.data.title, descr: c.data.descr, image: c.data.image, site: c.data.site });

    let res: Response | null = null, cur = target, hops = 0;
    while (hops++ < 4) {
      res = await fetch(cur, { redirect: 'manual', signal: AbortSignal.timeout(4000), headers: { 'User-Agent': 'Mozilla/5.0 (compatible; DanTokBang-LinkPreview/1.0)', Accept: 'text/html' } });
      if (res.status >= 300 && res.status < 400 && res.headers.get('location')) {
        const next = safeUrl(new URL(res.headers.get('location')!, cur).toString()); await res.body?.cancel();
        if (!next) { res = null; break; } cur = next; continue;
      }
      break;
    }
    let row = { url: key, ok: false, title: null as string | null, descr: null as string | null, image: null as string | null, site: target.hostname.replace(/^www\./, ''), at: new Date().toISOString() };
    if (res && res.ok && (res.headers.get('content-type') || '').includes('text/html')) {
      const reader = res.body!.getReader(); let html = '', n = 0;
      while (n < 300000) { const { done, value } = await reader.read(); if (done) break; n += value.length; html += new TextDecoder().decode(value); if (/<\/head>/i.test(html)) break; }
      try { await reader.cancel(); } catch { /* */ }
      const img = meta(html, 'og:image') || meta(html, 'twitter:image');
      row = { ...row, ok: true,
        title: meta(html, 'og:title') || meta(html, 'twitter:title') || pick(html, /<title[^>]*>([^<]*)<\/title>/i),
        descr: meta(html, 'og:description') || meta(html, 'description'),
        image: img && /^https:\/\//.test(new URL(img, cur).toString()) ? new URL(img, cur).toString().slice(0, 500) : null,
        site: meta(html, 'og:site_name') || row.site };
      if (!row.title) row.ok = false;
    } else if (res) { try { await res.body?.cancel(); } catch { /* */ } }
    await admin.from('dt_links').upsert(row);
    return json({ ok: row.ok, title: row.title, descr: row.descr, image: row.image, site: row.site });
  } catch (e) {
    console.error('[dantok-link] 🔴', (e as Error).message);
    return json({ ok: false, error: 'server' }, 500);
  }
});
