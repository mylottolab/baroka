// =====================================================
// Aliascall — hotline-goal-delete Edge Function
// 2026-08-22 신설. 만든 사람 본인이거나, 개설자면 삭제 가능(악용 방지 안전장치).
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
    const { goalId, memberAnonId } = await req.json();
    if (!goalId) return new Response(JSON.stringify({ error: 'goalId가 필요합니다.' }), { status: 400, headers: CORS });

    const { data: goal } = await supabase.from('hotline_goals').select('id, hotline_id, created_by_anon_id, hotlines!inner(owner_user_id)').eq('id', goalId).maybeSingle();
    if (!goal) return new Response(JSON.stringify({ ok: true })); // 이미 없으면 성공으로 처리(멱등)

    const ownerId = await resolveOwnerUserId(req);
    const hotlineOwnerId = (goal.hotlines as unknown as { owner_user_id: string }).owner_user_id;
    const mySenderAnonId = ownerId ? 'owner-' + ownerId : memberAnonId;
    const isCreator = mySenderAnonId === goal.created_by_anon_id;
    const isHotlineOwner = ownerId && ownerId === hotlineOwnerId;
    if (!isCreator && !isHotlineOwner) {
      return new Response(JSON.stringify({ error: '만든 사람 또는 개설자만 삭제할 수 있습니다.' }), { status: 403, headers: CORS });
    }

    await supabase.from('hotline_goals').delete().eq('id', goalId);

    await new Promise<void>((resolve) => {
      const channel = supabase.channel('hotline-' + goal.hotline_id);
      let settled = false;
      const finish = () => { if (settled) return; settled = true; try { supabase.removeChannel(channel); } catch (_e) {} resolve(); };
      channel.subscribe((status) => {
        if (status === 'SUBSCRIBED') {
          channel.send({ type: 'broadcast', event: 'goal-deleted', payload: { id: goalId } }).then(finish).catch(finish);
        } else if (status === 'CHANNEL_ERROR' || status === 'TIMED_OUT' || status === 'CLOSED') { finish(); }
      });
      setTimeout(finish, 3000);
    });

    return new Response(JSON.stringify({ ok: true }), { headers: { ...CORS, 'Content-Type': 'application/json' } });
  } catch (err) {
    return new Response(JSON.stringify({ error: String((err as Error).message ?? err) }), { status: 500, headers: CORS });
  }
});
