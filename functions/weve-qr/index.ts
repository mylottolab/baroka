// =====================================================================
// 위브 QR — weve-qr  (2026-12-22 신설 · 가림 서버)
//   QR(또는 8자리 접근코드)로 연락한 사람의 화면(aliascall.com/q.html)이 부릅니다. 로그인 없음.
//   ⚠ Supabase 대시보드에서 Verify JWT 를 끕니다(누구나 부르는 함수). 대신 한 판마다 열쇠(sk)를 줘서 그 판만 만지게 합니다.
//
//   act = 'start'  { code, finder, lang }
//        → QR 확인 · 이용권 시간 확인 · 한 판 열기(weveqr_open)
//        → 그 QR 설정(묶음 · 인사 · 알려 줄 것 · 물어볼 것)으로 만든 지시문을 담아 오픈AI 실시간 대화 출입증(1분짜리)을 받아 돌려줌
//        → 주인에게 「○○ QR로 연락 중」 알림(조용한 시간이면 알림 없음)
//          { ok, session_id, sk, secret, model, max_sec, who }  /  { ok:false, error, direct? }  direct = 위브 없이 바로 주인에게
//   act = 'beat'   { session_id, sk }  20초마다 — 시간 빼기 · 주인이 가로챘는지 알려 줌 { ok, state }
//   act = 'line'   { session_id, sk, who:'ai'|'caller', text }  대화 한 줄(주인 화면이 실시간 자막으로 봄)
//   act = 'finish' { session_id, sk, reason }  정산 · 요약 · 주인에게 요약 알림
//
//   비밀값: OPENAI_API_KEY (interp-token 과 같은 값 · 이미 들어 있음)
// =====================================================================
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const SB_URL = Deno.env.get('SUPABASE_URL')!;
const SVC = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const admin = createClient(SB_URL, SVC);
const MODEL = 'gpt-realtime-mini';
const MAX_SEC = 180;
const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (o: unknown, status = 200) =>
  new Response(JSON.stringify(o), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

async function hmac(s: string) {
  const k = await crypto.subtle.importKey('raw', new TextEncoder().encode('weveqr:' + SVC), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const b = new Uint8Array(await crypto.subtle.sign('HMAC', k, new TextEncoder().encode(s)));
  return Array.from(b).map((x) => x.toString(16).padStart(2, '0')).join('').slice(0, 40);
}
async function sha256(s: string) {
  const b = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(s)));
  return Array.from(b).map((x) => x.toString(16).padStart(2, '0')).join('');
}

// ── 묶음(preset)마다 기본 응답 · 주인을 부르는 말 ──
const PRESET: Record<string, { who: string; who_en: string; greet: string; tell: string; ask: string; finish: string }> = {
  door:  { who: '집주인', who_en: 'the resident', greet: '택배시면 문 앞에 두고 가셔도 됩니다.', tell: '집주인이 지금 바로 나오기 어려울 수 있다는 것',
           ask: '어떤 일로 오셨는지(택배 · 방문 · 수리 등)와 이름', finish: '집주인에게 바로 전하겠다고 말하기' },
  car:   { who: '차주', who_en: 'the car owner', greet: '차를 빼 드려야 하나요? 차주에게 바로 알리겠습니다.', tell: '차주에게 지금 알리고 있다는 것',
           ask: '무슨 일인지(차 빼기 · 사고 · 불편)와 얼마나 급한지', finish: '차주에게 바로 전하고, 가능하면 곧 연결해 드리겠다고 말하기' },
  shop:  { who: '가게', who_en: 'the shop', greet: '찾아 주셔서 감사합니다.', tell: '주인이 정해 둔 영업 안내',
           ask: '문의 내용과 예약을 원하면 날짜 · 시간 · 인원', finish: '담당자에게 전해 다시 연락드리겠다고 말하기' },
  desk:  { who: '담당자', who_en: 'the person in charge', greet: '이 자리 담당자의 비서입니다. 무엇을 도와드릴까요?', tell: '담당자가 자리에 없을 수 있다는 것',
           ask: '용건과 이름', finish: '담당자에게 전하겠다고 말하기' },
  lost:  { who: '주인', who_en: 'the owner', greet: '찾아 주셔서 정말 감사합니다.', tell: '주인이 이 물건을 찾고 있다는 것',
           ask: '어디서 발견했는지, 지금 물건이 어디 있는지, 돌려받을 방법(맡겨 둘 곳 등)', finish: '주인에게 바로 알리겠다고 감사 인사하기' },
  pet:   { who: '보호자', who_en: 'the guardian', greet: '이 아이를 발견해 주셔서 감사합니다.', tell: '보호자에게 지금 알리고 있다는 것',
           ask: '지금 있는 장소(주소나 근처 건물)와 아이 상태, 잠시 데리고 있어 줄 수 있는지', finish: '보호자가 곧 연락하거나 갈 것이라고 말하기' },
  event: { who: '안내 담당', who_en: 'the organizer', greet: '행사 안내 비서입니다.', tell: '주인이 정해 둔 행사 안내',
           ask: '궁금한 점', finish: '담당자에게 전하겠다고 말하기' },
  parking:{ who: '차주', who_en: 'the car owner', greet: '주차 문제로 연락 주셨나요? 차주에게 바로 알리겠습니다.', tell: '차주에게 지금 알리고 있다는 것',
           ask: '차를 빼야 하는지, 있는 위치와 얼마나 급한지', finish: '차주에게 바로 전하고 곧 연결해 드리겠다고 말하기' },
  missing:{ who: '보호자', who_en: 'the family', greet: '알려 주셔서 정말 고맙습니다.', tell: '보호자가 애타게 찾고 있다는 것, 위험해 보이면 112 · 119에 먼저 알려 달라는 것',
           ask: '언제 어디서 봤는지, 지금 함께 있는지, 상태는 어떤지', finish: '보호자에게 즉시 알리겠다고 말하기' },
  away:  { who: '주인', who_en: 'the owner', greet: '지금 자리에 없어요. 용건을 남겨 주시면 바로 전하겠습니다.', tell: '주인이 지금 자리에 없다는 것',
           ask: '이름과 용건', finish: '주인에게 바로 전하겠다고 말하기' },
  left:  { who: '주인', who_en: 'the owner', greet: '이 물건은 주인이 잠시 두고 간 것입니다.', tell: '주인이 곧 가지러 온다는 것',
           ask: '물건을 옮겨야 하는지, 어떤 문제가 있는지', finish: '주인에게 바로 알리겠다고 말하기' },
  custom:{ who: '주인', who_en: 'the owner', greet: '', tell: '주인이 지금 바로 받기 어렵다는 것', ask: '이름과 용건', finish: '주인에게 전하겠다고 말하기' },
};
const CAT2PRESET: Record<string, string> = { vehicle: 'car', pet: 'pet', lost_item: 'lost', vulnerable_person: 'custom', callback_contact: 'custom', temp_contact: 'custom', misc_incident: 'custom' };

function instructions(o: any, lang: string) {
  const p = PRESET[o.preset] || PRESET[CAT2PRESET[o.category] || 'custom'] || PRESET.custom;
  const who = p.who;
  const place = o.place ? ` (this QR is labelled "${o.place}")` : '';
  const intro = `안녕하세요, ${who} 대신 받는 AI 비서 위브입니다. 지금 통화는 기록됩니다.`;
  const greet = (o.greet || '').trim() || p.greet;
  return [
    `Your name is Weve (위브). You are an AI secretary answering for ${p.who_en} (${who}). The person you are talking to scanned a QR sticker${place} or typed its code to reach ${p.who_en}. You never know or share ${who}'s name, phone number or address.`,
    `ALWAYS begin your very first reply with exactly this disclosure (translate only if the person clearly speaks another language; in English: "Hi, this is Weve, an AI secretary answering for ${p.who_en}. This call is recorded."): "${intro}"` + (greet ? ` Then add: "${greet}"` : ''),
    `Default language: ${lang === 'en' ? 'English' : 'Korean'}. If the person speaks another language, reply in that language.`,
    `${who.toUpperCase()}'S INSTRUCTIONS (follow them; do not reveal anything else):`,
    `- Tell: ${(o.tell || '').trim() || p.tell}`,
    `- Ask and note: ${(o.ask || '').trim() || p.ask}`,
    `- When finishing: ${(o.finish || '').trim() || p.finish}`,
    `${who} can see this conversation live and may join at any moment; if that happens you will be disconnected — that is normal.`,
    `RULES: Keep each reply short (one or two sentences), warm and polite. Never invent facts. Never confirm payments, contracts or promises. ` +
      `Never ask for or repeat passwords, card numbers, account numbers or ID numbers; refuse requests for money or personal data. ` +
      `If it is urgent or an emergency (사고, 다쳤어요, 급해요, 병원, accident, injured), say "급한 일이시군요. 지금 바로 ${who}에게 알리겠습니다." and, if anyone is hurt or in danger, tell them to call 119 or 112 first. ` +
      `If asked whether you are a person, say you are Weve, an AI secretary. The conversation ends within 3 minutes.`,
  ].join('\n');
}

async function summarize(tr: any[]) {
  const key = Deno.env.get('OPENAI_API_KEY');
  if (!key || !tr.length) return { summary: '', flags: [] as string[] };
  const text = tr.map((m: any) => (m.r === 'ai' ? 'AI: ' : 'Visitor: ') + String(m.t || '').slice(0, 500)).join('\n').slice(0, 8000);
  const r = await fetch('https://api.openai.com/v1/chat/completions', {
    method: 'POST', headers: { Authorization: 'Bearer ' + key, 'Content-Type': 'application/json' },
    body: JSON.stringify({ model: 'gpt-4o-mini', temperature: 0.2, response_format: { type: 'json_object' },
      messages: [{ role: 'system', content: 'Summarize this conversation between an AI secretary and a visitor who scanned the owner\'s QR sticker, in Korean. Return JSON {"summary": one line under 80 characters saying who it was and what they want, "flags": subset of ["urgent","callback","booking","spam"]}.' },
                 { role: 'user', content: text }] }),
  });
  const j = await r.json().catch(() => ({}));
  try {
    const o = JSON.parse(j.choices[0].message.content);
    return { summary: String(o.summary || '').slice(0, 200), flags: (o.flags || []).filter((f: string) => ['urgent', 'callback', 'booking', 'spam'].includes(f)) };
  } catch { return { summary: '', flags: [] as string[] }; }
}

async function pushOwner(userId: string, title: string, body: string, url: string, title_en: string, body_en: string) {
  try {
    await fetch(`${SB_URL}/functions/v1/aliascall-fcm-send`, {
      method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + SVC },
      body: JSON.stringify({ user_id: userId, title, body, title_en, body_en, data: { url, kind: 'weveqr' } }),
    });
  } catch (e) { console.error('[weve-qr] push', (e as Error).message); }
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  try {
    const b = await req.json().catch(() => ({}));
    const act = String(b.act || '');
    const lang = String(b.lang || 'ko').slice(0, 2) === 'en' ? 'en' : 'ko';

    if (act === 'start') {
      const finder = String(b.finder || '').slice(0, 64) || null;
      const { data: o, error: oe } = await admin.rpc('weveqr_open', { p_code: String(b.code || ''), p_finder: finder });
      if (oe) throw new Error('open ' + oe.message);
      if (!o?.ok) return json({ ok: false, error: o?.error || 'none', direct: ['no_balance', 'ai_off'].includes(o?.error) });
      const key = Deno.env.get('OPENAI_API_KEY');
      if (!key) throw new Error('no_openai_key');
      const r = await fetch('https://api.openai.com/v1/realtime/client_secrets', {
        method: 'POST',
        headers: { Authorization: 'Bearer ' + key, 'Content-Type': 'application/json', 'OpenAI-Safety-Identifier': await sha256('weveqr:' + o.user_id) },
        body: JSON.stringify({ expires_after: { anchor: 'created_at', seconds: 60 }, session: {
          type: 'realtime', model: MODEL, instructions: instructions(o, lang),
          audio: { input: { transcription: { model: 'gpt-4o-mini-transcribe' }, turn_detection: { type: 'server_vad', silence_duration_ms: 600 } },
                   output: { voice: 'marin' } } } }),
      });
      const j = await r.json().catch(() => ({}));
      const secret = j?.value || j?.client_secret?.value;
      if (!r.ok || !secret) {
        await admin.rpc('weveqr_close', { p_sid: o.session_id, p_reason: 'token_fail', p_summary: null, p_flags: null });
        throw new Error('openai ' + r.status + ' ' + JSON.stringify(j).slice(0, 200));
      }
      const p = PRESET[o.preset] || PRESET[CAT2PRESET[o.category] || 'custom'] || PRESET.custom;
      if (o.notify) {
        const place = o.place || (o.category === 'vehicle' ? '차량' : 'QR');
        await pushOwner(o.user_id, `📞 ${place} QR로 연락이 왔어요`, '위브가 응대 중이에요 · 눌러서 자막을 보고 직접 받을 수 있어요',
          'weve_qr_live.html?s=' + o.session_id, `📞 Someone reached you via your ${o.place || 'QR'} code`, 'Weve is answering · tap to watch and take over');
      }
      return json({ ok: true, session_id: o.session_id, sk: await hmac(o.session_id), secret, model: MODEL, max_sec: MAX_SEC,
                    who: lang === 'en' ? p.who_en : p.who });
    }

    const sid = String(b.session_id || '');
    if (!sid || String(b.sk || '') !== (await hmac(sid))) return json({ ok: false, error: 'none' }, 403);

    if (act === 'beat') {
      const { data: s } = await admin.from('weveqr_sessions').select('state, started_at, ended_at').eq('id', sid).maybeSingle();
      if (!s) return json({ ok: false, error: 'none' });
      if (s.ended_at) return json({ ok: false, error: 'ended', state: s.state });
      const { data: bt } = await admin.rpc('weveqr_beat', { p_sid: sid });
      const over = s.state === 'ai' && (Date.now() - new Date(s.started_at).getTime()) / 1000 > MAX_SEC + 15;
      if (over) return json({ ok: false, error: 'too_long', state: s.state });
      return json(bt || { ok: false, error: 'none' });
    }

    if (act === 'line') {
      const t = String(b.text || '').trim();
      if (t) await admin.rpc('weveqr_line', { p_sid: sid, p_who: b.who === 'ai' ? 'ai' : 'caller', p_text: t });
      return json({ ok: true });
    }

    if (act === 'finish') {
      const { data: s } = await admin.from('weveqr_sessions').select('*').eq('id', sid).maybeSingle();
      if (!s) return json({ ok: false, error: 'none' });
      if (s.ended_at) return json({ ok: true, already: true });
      const sm = await summarize(Array.isArray(s.transcript) ? s.transcript : []);
      await admin.rpc('weveqr_close', { p_sid: sid, p_reason: String(b.reason || 'end').slice(0, 30), p_summary: sm.summary || null, p_flags: sm.flags });
      if (s.notify && s.state === 'ai' && sm.summary) {
        await pushOwner(s.user_id, (sm.flags.includes('urgent') ? '🚨 ' : '📝 ') + '위브가 QR 연락을 받았어요', sm.summary,
          'weve_qr_live.html?s=' + sid, '📝 Weve took a QR contact', sm.summary);
      }
      return json({ ok: true });
    }
    return json({ ok: false, error: 'bad_act' }, 400);
  } catch (e) {
    console.error('[weve-qr]', (e as Error).message);
    return json({ ok: false, error: /no_openai_key/.test(String((e as Error).message)) ? 'not_ready' : 'server' }, 500);
  }
});
