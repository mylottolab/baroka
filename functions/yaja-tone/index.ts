// 야자타임공화국 · BOSS공화국 — 말투 바꿔 보내기 (2026-12-04) — 가림 서버
//   POST { room, text, to: 'ban' | 'jon' }  (단톡방 로그인 토큰) → { ok, text }
//   · 방 사람만 · 글 500자까지 · 번역과 합쳐 한 사람 하루 200번까지(dt_trans_use)
//   비밀값: OPENAI_API_KEY (이미 있음 — 단톡방 번역과 같은 것)
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
const CORS = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info', 'Access-Control-Allow-Methods': 'POST, OPTIONS' };
const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });
const DAY_LIMIT = 200;
const SYS: Record<string, string> = {
  ban: '너는 한국어 말투 변환기야. 사용자가 보낸 채팅 글을 친구끼리 쓰는 자연스러운 반말(해체)로 바꿔. 뜻 · 이름 · @멘션 · 이모지 · 숫자 · 링크는 그대로 두고, 존칭(님 · 께서 · -시-)도 반말에 맞게 바꿔. 욕설이나 무례한 말은 넣지 마. 바꾼 글만 답해.',
  jon: '너는 한국어 말투 변환기야. 사용자가 보낸 채팅 글을 자연스럽고 공손한 존댓말(해요체)로 바꿔. 뜻 · 이름 · @멘션 · 이모지 · 숫자 · 링크는 그대로 둬. 바꾼 글만 답해.',
};

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  try {
    const jwt = (req.headers.get('authorization') || '').replace(/^Bearer\s+/i, '');
    const u = await admin.auth.getUser(jwt);
    const uid = u.data?.user?.id;
    if (!uid) return json({ ok: false, error: 'login' }, 401);
    const { room, text, to } = await req.json().catch(() => ({}));
    const t = String(text || '').trim().slice(0, 500);
    if (!room || !t || !SYS[to]) return json({ ok: false, error: 'bad_request' }, 400);

    const m = await admin.from('dt_members').select('state').eq('room_id', room).eq('user_id', uid).maybeSingle();
    if (m.data?.state !== 'in') return json({ ok: false, error: 'not_member' }, 403);
    const r0 = await admin.from('dt_rooms').select('kind').eq('id', room).maybeSingle();
    if (!['yaja', 'boss'].includes(r0.data?.kind)) return json({ ok: false, error: 'kind' }, 403);

    const day = new Date(Date.now() + 9 * 3600e3).toISOString().slice(0, 10);
    const use = await admin.from('dt_trans_use').select('n').eq('user_id', uid).eq('day', day).maybeSingle();
    if ((use.data?.n || 0) >= DAY_LIMIT) return json({ ok: false, error: 'limit' }, 429);

    const key = Deno.env.get('OPENAI_API_KEY');
    if (!key) throw new Error('OPENAI_API_KEY 없음');
    const r = await fetch('https://api.openai.com/v1/chat/completions', {
      method: 'POST', headers: { Authorization: 'Bearer ' + key, 'Content-Type': 'application/json' },
      body: JSON.stringify({ model: 'gpt-4o-mini', temperature: 0.3, max_tokens: 600, messages: [{ role: 'system', content: SYS[to] }, { role: 'user', content: t }] }),
    });
    const out = await r.json().catch(() => ({}));
    const res = out?.choices?.[0]?.message?.content?.trim();
    if (!r.ok || !res) { console.error('[yaja-tone] 🔴 openai', r.status, JSON.stringify(out).slice(0, 300)); return json({ ok: false, error: 'server' }, 502); }

    await admin.from('dt_trans_use').upsert({ user_id: uid, day, n: (use.data?.n || 0) + 1 });
    return json({ ok: true, text: res.slice(0, 2000) });
  } catch (e) {
    console.error('[yaja-tone] 🔴', (e as Error).message);
    return json({ ok: false, error: 'server' }, 500);
  }
});
