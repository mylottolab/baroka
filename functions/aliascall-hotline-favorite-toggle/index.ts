// =====================================================
// Aliascall — hotline-favorite-toggle Edge Function
// 2026-08-22 신설. 메시지 즐겨찾기 켜기/끄기 — 사람마다 개별로 관리됨(내가 즐겨찾기해도
// 상대방 화면엔 안 보임).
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
    const { messageId, hotlineId, memberAnonId } = await req.json();
    if (!messageId || !hotlineId) return new Response(JSON.stringify({ error: 'messageId, hotlineId가 필요합니다.' }), { status: 400, headers: CORS });

    const ownerId = await resolveOwnerUserId(req);
    const mySenderAnonId = ownerId ? 'owner-' + ownerId : memberAnonId;
    if (!mySenderAnonId) return new Response(JSON.stringify({ error: '로그인 또는 memberAnonId가 필요합니다.' }), { status: 400, headers: CORS });

    const { data: existing } = await supabase.from('hotline_message_favorites')
      .select('id').eq('message_id', messageId).eq('favorited_by_anon_id', mySenderAnonId).maybeSingle();

    if (existing) {
      await supabase.from('hotline_message_favorites').delete().eq('id', existing.id);
      return new Response(JSON.stringify({ ok: true, favorited: false }), { headers: { ...CORS, 'Content-Type': 'application/json' } });
    } else {
      const { error } = await supabase.from('hotline_message_favorites').insert({ message_id: messageId, hotline_id: hotlineId, favorited_by_anon_id: mySenderAnonId });
      if (error) return new Response(JSON.stringify({ error: '처리 실패: ' + error.message }), { status: 500, headers: CORS });
      return new Response(JSON.stringify({ ok: true, favorited: true }), { headers: { ...CORS, 'Content-Type': 'application/json' } });
    }
  } catch (err) {
    return new Response(JSON.stringify({ error: String((err as Error).message ?? err) }), { status: 500, headers: CORS });
  }
});
