// =====================================================
// Aliascall — hotline-goal-create Edge Function
// 2026-08-22 신설. 목표(D-DAY) 등록 — 개설자든 참가자든 누구나 만들 수 있음.
// mode: 'countdown'(목표일까지 D-day) / 'countup'(그날부터 며칠째 D+day)
// =====================================================

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const supabase = createClient(
  Deno.env.get('SUPABASE_URL')!,
  Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
);

// ── 🔴 2026-12-12 참가자 번호 가리기 ─────────────────────────────────────
//   로그인 없는 참가자는 폰에 저장된 번호(memberAnonId) 하나로 「나」를 증명합니다.
//   예전엔 그 번호를 방 사람 모두에게 그대로 내려줘서, 아는 사람이 남인 척 글을 쓸 수 있었습니다.
//   이제 바깥(화면 · 방송)으로 내보낼 때는 「가린 번호」(m-…)로 바꿉니다. 서버 비밀값으로 만든 것이라 거꾸로 못 풉니다.
//   · 폰은 자기 원래 번호로 계속 요청합니다(다시 가입할 필요 없음). 개설자 번호(owner-…)는 로그인으로 확인하므로 그대로.
//   ⚠ aliascall_hotline_messages · aliascall_hotline_message · aliascall-hotline-mark-read · goal-create 가 같은 방식이어야 합니다.
const PUB_SECRET = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
let _pubKey: CryptoKey | null = null;
async function pubId(hotlineId: string, raw: string | null | undefined): Promise<string | null> {
  if (!raw) return raw ?? null;
  if (raw.startsWith('owner-') || raw.startsWith('m-')) return raw;
  if (!_pubKey) _pubKey = await crypto.subtle.importKey('raw', new TextEncoder().encode(PUB_SECRET), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const s = new Uint8Array(await crypto.subtle.sign('HMAC', _pubKey, new TextEncoder().encode('hlpub1|' + hotlineId + '|' + raw)));
  return 'm-' + Array.from(s.slice(0, 12)).map((b) => b.toString(16).padStart(2, '0')).join('');
}

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

async function resolveOwnerUserId(req: Request): Promise<string | null> {
  const authHeader = req.headers.get('authorization');
  if (!authHeader) return null;
  const token = authHeader.replace('Bearer ', '');
  const { data, error } = await supabase.auth.getUser(token);
  if (error || !data.user) return null;
  return data.user.id;
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { headers: CORS });
  if (req.method !== 'POST') return new Response(JSON.stringify({ error: 'method not allowed' }), { status: 405, headers: CORS });

  try {
    const { hotlineId, title, targetDate, mode, memberAnonId } = await req.json();
    if (!hotlineId || !title || !targetDate || !['countdown', 'countup'].includes(mode)) {
      return new Response(JSON.stringify({ error: 'hotlineId, title, targetDate, mode(countdown/countup)가 필요합니다.' }), { status: 400, headers: CORS });
    }
    if (title.length > 30) return new Response(JSON.stringify({ error: '제목은 30자 이내로 입력해주세요.' }), { status: 400, headers: CORS });

    const ownerId = await resolveOwnerUserId(req);
    const mySenderAnonId = ownerId ? 'owner-' + ownerId : memberAnonId;

    // 참가자인지 확인(개설자가 아니면 hotline_members에 있는지 체크)
    if (!ownerId) {
      if (!memberAnonId) return new Response(JSON.stringify({ error: 'memberAnonId가 필요합니다.' }), { status: 400, headers: CORS });
      const { data: member } = await supabase.from('hotline_members').select('status').eq('hotline_id', hotlineId).eq('member_anon_id', memberAnonId).maybeSingle();
      if (!member || member.status !== 'approved') return new Response(JSON.stringify({ error: '이 핫라인의 참가자가 아닙니다.' }), { status: 403, headers: CORS });
    }

    const { data: goal, error } = await supabase.from('hotline_goals').insert({
      hotline_id: hotlineId, title, target_date: targetDate, mode, created_by_anon_id: mySenderAnonId,
    }).select('*').single();
    if (error) return new Response(JSON.stringify({ error: '등록 실패: ' + error.message }), { status: 500, headers: CORS });

    // 🔴 2026-12-12 방송 · 응답에는 만든 사람 번호를 가린 번호로
    const pubGoal = { ...goal, created_by_anon_id: await pubId(hotlineId, goal.created_by_anon_id) };
    // 실시간 방송 — 상대방 화면에도 바로 뜨게
    await new Promise<void>((resolve) => {
      const channel = supabase.channel('hotline-' + hotlineId);
      let settled = false;
      const finish = () => { if (settled) return; settled = true; try { supabase.removeChannel(channel); } catch (_e) {} resolve(); };
      channel.subscribe((status) => {
        if (status === 'SUBSCRIBED') {
          channel.send({ type: 'broadcast', event: 'goal-created', payload: pubGoal }).then(finish).catch(finish);
        } else if (status === 'CHANNEL_ERROR' || status === 'TIMED_OUT' || status === 'CLOSED') { finish(); }
      });
      setTimeout(finish, 3000);
    });

    return new Response(JSON.stringify({ ok: true, goal: pubGoal }), { headers: { ...CORS, 'Content-Type': 'application/json' } });
  } catch (err) {
    return new Response(JSON.stringify({ error: String((err as Error).message ?? err) }), { status: 500, headers: CORS });
  }
});
