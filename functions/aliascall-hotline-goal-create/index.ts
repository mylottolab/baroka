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

    // 실시간 방송 — 상대방 화면에도 바로 뜨게
    await new Promise<void>((resolve) => {
      const channel = supabase.channel('hotline-' + hotlineId);
      let settled = false;
      const finish = () => { if (settled) return; settled = true; try { supabase.removeChannel(channel); } catch (_e) {} resolve(); };
      channel.subscribe((status) => {
        if (status === 'SUBSCRIBED') {
          channel.send({ type: 'broadcast', event: 'goal-created', payload: goal }).then(finish).catch(finish);
        } else if (status === 'CHANNEL_ERROR' || status === 'TIMED_OUT' || status === 'CLOSED') { finish(); }
      });
      setTimeout(finish, 3000);
    });

    return new Response(JSON.stringify({ ok: true, goal }), { headers: { ...CORS, 'Content-Type': 'application/json' } });
  } catch (err) {
    return new Response(JSON.stringify({ error: String((err as Error).message ?? err) }), { status: 500, headers: CORS });
  }
});
