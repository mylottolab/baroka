// 단톡방 글 번역 (2026-12-04) — 가림 서버
//   POST { room, msg, lang }  (단톡방 로그인 토큰) → { ok, text }
//   · 방 사람만 · 글자 글만 · 같은 글 · 같은 말은 한 번만 번역해 저장(dt_trans)
//   · 한 사람 하루 200번까지
//   비밀값: OPENAI_API_KEY (이미 있음 — 마주 보고 통역과 같은 것)
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
const CORS = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info', 'Access-Control-Allow-Methods': 'POST, OPTIONS' };
const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });
const LANGS: Record<string, string> = { ko: 'Korean', en: 'English', ja: 'Japanese', zh: 'Simplified Chinese', vi: 'Vietnamese', th: 'Thai', id: 'Indonesian',
  tl: 'Filipino', es: 'Spanish', fr: 'French', de: 'German', ru: 'Russian', mn: 'Mongolian', uz: 'Uzbek', ne: 'Nepali', km: 'Khmer', my: 'Burmese' };
const DAY_LIMIT = 200;

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  try {
    const jwt = (req.headers.get('authorization') || '').replace(/^Bearer\s+/i, '');
    const u = await admin.auth.getUser(jwt);
    const uid = u.data?.user?.id;
    if (!uid) return json({ ok: false, error: 'login' }, 401);
    const { room, msg, lang } = await req.json().catch(() => ({}));
    if (!room || !Number.isInteger(Number(msg)) || !LANGS[lang]) return json({ ok: false, error: 'bad_request' }, 400);

    const m = await admin.from('dt_members').select('state').eq('room_id', room).eq('user_id', uid).maybeSingle();
    if (m.data?.state !== 'in') return json({ ok: false, error: 'not_member' }, 403);
    const g = await admin.from('dt_msgs').select('id, room_id, kind, body, deleted, expires_at').eq('id', msg).maybeSingle();
    const row = g.data;
    if (!row || row.room_id !== room || row.deleted || !row.body || (row.expires_at && new Date(row.expires_at) < new Date())) return json({ ok: false, error: 'no_msg' }, 404);

    const c = await admin.from('dt_trans').select('text').eq('msg_id', msg).eq('lang', lang).maybeSingle();
    if (c.data?.text) return json({ ok: true, text: c.data.text, cached: true });

    const day = new Date(Date.now() + 9 * 3600e3).toISOString().slice(0, 10);
    const use = await admin.from('dt_trans_use').select('n').eq('user_id', uid).eq('day', day).maybeSingle();
    if ((use.data?.n || 0) >= DAY_LIMIT) return json({ ok: false, error: 'limit' }, 429);

    const key = Deno.env.get('OPENAI_API_KEY');
    if (!key) throw new Error('OPENAI_API_KEY 없음');
    const r = await fetch('https://api.openai.com/v1/chat/completions', {
      method: 'POST', headers: { Authorization: 'Bearer ' + key, 'Content-Type': 'application/json' },
      body: JSON.stringify({ model: 'gpt-4o-mini', temperature: 0.2, max_tokens: 900, messages: [
        { role: 'system', content: 'You translate chat messages. Translate the user message into ' + LANGS[lang] + '. Keep names, @mentions, emoji, numbers and URLs as they are. Reply with the translation only. If it is already in ' + LANGS[lang] + ', reply with it unchanged.' },
        { role: 'user', content: String(row.body).slice(0, 2000) }] }),
    });
    const out = await r.json().catch(() => ({}));
    const text = out?.choices?.[0]?.message?.content?.trim();
    if (!r.ok || !text) { console.error('[dantok-translate] 🔴 openai', r.status, JSON.stringify(out).slice(0, 300)); return json({ ok: false, error: 'server' }, 502); }

    await admin.from('dt_trans').upsert({ msg_id: msg, lang, text });
    await admin.from('dt_trans_use').upsert({ user_id: uid, day, n: (use.data?.n || 0) + 1 });
    return json({ ok: true, text });
  } catch (e) {
    console.error('[dantok-translate] 🔴', (e as Error).message);
    return json({ ok: false, error: 'server' }, 500);
  }
});
