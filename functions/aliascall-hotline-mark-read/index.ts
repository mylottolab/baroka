// =====================================================
// Aliascall — hotline-mark-read Edge Function
// 2026-08-22 신설. "내가 지금까지의 메시지를 다 읽었다"고 기록하고, 방에 있는 다른 사람들
// 에게 알려줌 — 그러면 그들이 보낸 메시지에 "읽음" 표시가 붙음.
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
    const { hotlineId, memberAnonId } = await req.json();
    if (!hotlineId) return new Response(JSON.stringify({ error: 'hotlineId가 필요합니다.' }), { status: 400, headers: CORS });

    const ownerId = await resolveOwnerUserId(req);
    const mySenderAnonId = ownerId ? 'owner-' + ownerId : memberAnonId;
    if (!mySenderAnonId) return new Response(JSON.stringify({ error: '로그인 또는 memberAnonId가 필요합니다.' }), { status: 400, headers: CORS });

    const readAt = new Date().toISOString();
    await supabase.from('hotline_members').update({ last_read_at: readAt }).eq('hotline_id', hotlineId).eq('member_anon_id', mySenderAnonId);

    // 방송 — 구독 완료를 기다린 후 발송(유실 방지). 짧은 시그널이라 3초까지 안 기다리고
    // 조금 더 짧게 처리해도 되지만, 다른 함수들과 일관성 있게 동일 패턴 유지함.
    await new Promise<void>((resolve) => {
      const channel = supabase.channel('hotline-' + hotlineId);
      let settled = false;
      const finish = () => { if (settled) return; settled = true; try { supabase.removeChannel(channel); } catch (_e) {} resolve(); };
      channel.subscribe((status) => {
        if (status === 'SUBSCRIBED') {
          channel.send({ type: 'broadcast', event: 'read-receipt', payload: { anonId: mySenderAnonId, readAt } }).then(finish).catch(finish);
        } else if (status === 'CHANNEL_ERROR' || status === 'TIMED_OUT' || status === 'CLOSED') { finish(); }
      });
      setTimeout(finish, 2000);
    });

    return new Response(JSON.stringify({ ok: true, readAt }), { headers: { ...CORS, 'Content-Type': 'application/json' } });
  } catch (err) {
    return new Response(JSON.stringify({ error: String((err as Error).message ?? err) }), { status: 500, headers: CORS });
  }
});
