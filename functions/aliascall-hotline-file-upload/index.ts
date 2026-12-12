// =====================================================
// Aliascall — hotline-file-upload Edge Function
// 2026-08-21 신설. 핫라인 대화방의 사진/동영상/문서 업로드.
// 파일 종류별로 용량 제한을 다르게 둠 (동영상은 크니까 더 넉넉하게).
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

const LIMITS: Record<string, number> = {
  photo: 8 * 1024 * 1024,       // 8MB
  video: 80 * 1024 * 1024,      // 80MB
  document: 20 * 1024 * 1024,   // 20MB
  audio: 30 * 1024 * 1024,      // 30MB — "같이 듣기" 음원파일용
  voice: 15 * 1024 * 1024,      // 15MB — 2026-08-22 신설: 채팅 음성메시지용(보통 몇 분이면 충분)
};
const ALLOWED_TYPES: Record<string, string[]> = {
  photo: ['image/jpeg', 'image/png', 'image/webp', 'image/gif'],
  video: ['video/mp4', 'video/quicktime', 'video/webm', 'video/x-matroska'],
  document: ['application/pdf', 'application/msword', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'application/vnd.ms-excel', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'application/vnd.ms-powerpoint', 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    'text/plain', 'application/zip'],
  audio: ['audio/mpeg', 'audio/mp3', 'audio/wav', 'audio/x-wav', 'audio/mp4', 'audio/x-m4a', 'audio/aac', 'audio/ogg', 'audio/webm'],
  voice: ['audio/webm', 'audio/ogg', 'audio/mp4', 'audio/mpeg', 'audio/wav'],
};

// 🔴 2026-12-12 이 방 사람만 올릴 수 있게 — 예전엔 방 번호만 알면 누구나 파일을 올려 방 용량을 쓸 수 있었습니다.
//   개설자: 로그인(Authorization) · 참가자: memberAnonId(폰에 저장된 원래 번호) + 승인된 참가자
async function isRoomPerson(req: Request, hotlineId: string, memberAnonId: unknown): Promise<boolean> {
  const auth = req.headers.get('authorization');
  if (auth) {
    const { data } = await supabase.auth.getUser(auth.replace('Bearer ', ''));
    if (data?.user) {
      const { data: h } = await supabase.from('hotlines').select('owner_user_id').eq('id', hotlineId).maybeSingle();
      if (h && h.owner_user_id === data.user.id) return true;
    }
  }
  if (typeof memberAnonId === 'string' && memberAnonId) {
    const { data: m } = await supabase.from('hotline_members').select('status').eq('hotline_id', hotlineId).eq('member_anon_id', memberAnonId).maybeSingle();
    if (m && m.status === 'approved') return true;
  }
  return false;
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { headers: CORS });
  if (req.method !== 'POST') return new Response(JSON.stringify({ error: 'method not allowed' }), { status: 405, headers: CORS });

  try {
    const { hotlineId, base64Data, contentType, fileName, fileType, memberAnonId } = await req.json();
    if (!hotlineId || !base64Data || !contentType || !fileType) {
      return new Response(JSON.stringify({ error: 'hotlineId, base64Data, contentType, fileType가 필요합니다.' }), { status: 400, headers: CORS });
    }
    if (!(await isRoomPerson(req, hotlineId, memberAnonId))) {
      return new Response(JSON.stringify({ error: '이 대화방 참가자만 파일을 보낼 수 있습니다.' }), { status: 403, headers: CORS });
    }
    if (!LIMITS[fileType]) return new Response(JSON.stringify({ error: '지원하지 않는 파일 종류입니다.' }), { status: 400, headers: CORS });
    if (!ALLOWED_TYPES[fileType].includes(contentType)) {
      return new Response(JSON.stringify({ error: '지원하지 않는 파일 형식입니다.' }), { status: 400, headers: CORS });
    }

    const { data: hotline } = await supabase.from('hotlines').select('id, status, tier, duration_months').eq('id', hotlineId).maybeSingle();
    if (!hotline) return new Response(JSON.stringify({ error: '핫라인을 찾을 수 없습니다.' }), { status: 404, headers: CORS });
    if (hotline.status !== 'active') return new Response(JSON.stringify({ error: '종료된 핫라인에는 파일을 보낼 수 없습니다.' }), { status: 410, headers: CORS });

    const bytes = Uint8Array.from(atob(base64Data), (ch) => ch.charCodeAt(0));
    if (bytes.length > LIMITS[fileType]) {
      const limitMb = Math.round(LIMITS[fileType] / 1024 / 1024);
      return new Response(JSON.stringify({ error: `파일 용량이 너무 커요 (최대 ${limitMb}MB).` }), { status: 400, headers: CORS });
    }

    const ext = (fileName && fileName.includes('.')) ? fileName.split('.').pop() : contentType.split('/')[1];
    const path = `${hotlineId}/${Date.now()}_${Math.random().toString(36).slice(2, 8)}.${ext}`;

    const { error: uploadErr } = await supabase.storage.from('hotline-files').upload(path, bytes, { contentType, upsert: false });
    if (uploadErr) return new Response(JSON.stringify({ error: '업로드 실패: ' + uploadErr.message }), { status: 500, headers: CORS });

    const { data: pub } = supabase.storage.from('hotline-files').getPublicUrl(path);

    // 2026-08-23 신설: 파일은 통화 데이터와 달리 계속 보관되고 여러 번 다시 열람되어 실제
    // 원가가 더 드는 자원이라, 기간별 배율을 곱해서 "사용량(GB)"에 반영함. 가격표(원)나
    // "N GB 포함" 문구는 전혀 안 바뀌고, 내부 차감 속도만 정확해짐.
    const { data: plan } = await supabase.from('hotline_pricing_plans').select('file_usage_multiplier').eq('tier', hotline.tier).eq('duration_months', hotline.duration_months).maybeSingle();
    const multiplier = plan?.file_usage_multiplier ?? 1.0;
    const chargedBytes = Math.round(bytes.length * multiplier);
    const { error: usageErr } = await supabase.from('hotline_usage_log').insert({
      hotline_id: hotlineId, reported_by_anon_id: 'file-upload', bytes_relayed: chargedBytes,
    });
    if (usageErr) console.error('[hotline-file-upload] 사용량 기록 실패(파일 자체는 정상 업로드됨):', usageErr.message);

    return new Response(JSON.stringify({ ok: true, url: pub.publicUrl, fileSizeBytes: bytes.length }), { headers: { ...CORS, 'Content-Type': 'application/json' } });
  } catch (err) {
    return new Response(JSON.stringify({ error: String((err as Error).message ?? err) }), { status: 500, headers: CORS });
  }
});
