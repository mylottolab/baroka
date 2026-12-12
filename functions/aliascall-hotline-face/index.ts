// =====================================================
// Aliascall — hotline-face Edge Function (🔴 2026-12-12 신설 · 59_hotline_face_away.sql)
//   회선방에서 「내 얼굴」을 정합니다: 그림 글자(🐶 🌸 ☕) 또는 작게 줄인 사진. 빈 값이면 지움(첫 글자로).
//     POST { hotlineId, memberAnonId?, face }
//   · 개설자: 로그인(Authorization) · 참가자: 폰에 저장된 원래 번호 + 승인된 참가자
//   · 사진은 화면이 160px 정도로 줄여 data:image/… 로 보냄(60KB 이하). 원본 · 위치정보는 남지 않음(캔버스로 다시 그림).
//   · 암호화(Secure) 방은 그림만 — 서버가 사진을 갖고 있으면 「서버도 못 본다」는 약속과 맞지 않음.
//   · 바꾸면 방 사람들에게 'face-changed' { anonId: 가린 번호, face } 를 알림(서버가 보내므로 남이 흉내 못 냄).
//   Verify JWT: 끔(참가자는 로그인 없음) — 다른 회선방 함수와 같게.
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
//   ⚠ aliascall_hotline_messages · aliascall_hotline_message · aliascall-hotline-mark-read 세 곳이 같은 방식이어야 합니다.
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
const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

async function resolveOwnerUserId(req: Request): Promise<string | null> {
  const authHeader = req.headers.get('authorization');
  if (!authHeader) return null;
  const { data, error } = await supabase.auth.getUser(authHeader.replace('Bearer ', ''));
  if (error || !data.user) return null;
  return data.user.id;
}

async function broadcast(hotlineId: string, event: string, payload: Record<string, unknown>): Promise<void> {
  await new Promise<void>((resolve) => {
    const channel = supabase.channel('hotline-' + hotlineId);
    let settled = false;
    const finish = () => { if (settled) return; settled = true; try { supabase.removeChannel(channel); } catch (_e) {} resolve(); };
    channel.subscribe((status) => {
      if (status === 'SUBSCRIBED') channel.send({ type: 'broadcast', event, payload }).then(finish).catch(finish);
      else if (status === 'CHANNEL_ERROR' || status === 'TIMED_OUT' || status === 'CLOSED') finish();
    });
    setTimeout(finish, 3000);
  });
}

const PHOTO_RE = /^data:image\/(jpeg|webp|png);base64,[A-Za-z0-9+/=]+$/;

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { headers: CORS });
  if (req.method !== 'POST') return json({ error: 'method not allowed' }, 405);
  try {
    const { hotlineId, memberAnonId, face } = await req.json();
    if (!hotlineId) return json({ error: 'hotlineId가 필요합니다.' }, 400);
    const { data: hotline } = await supabase.from('hotlines').select('id, owner_user_id, status, tier').eq('id', hotlineId).maybeSingle();
    if (!hotline) return json({ error: '핫라인을 찾을 수 없습니다.' }, 404);
    if (hotline.status !== 'active') return json({ error: '종료된 핫라인입니다.' }, 410);

    const ownerId = await resolveOwnerUserId(req);
    let me: string;
    if (ownerId) {
      if (hotline.owner_user_id !== ownerId) return json({ error: '이 핫라인의 개설자가 아닙니다.' }, 403);
      me = 'owner-' + ownerId;
    } else {
      if (!memberAnonId) return json({ error: '로그인 또는 memberAnonId가 필요합니다.' }, 400);
      const { data: m } = await supabase.from('hotline_members').select('status').eq('hotline_id', hotlineId).eq('member_anon_id', memberAnonId).maybeSingle();
      if (!m || m.status !== 'approved') return json({ error: '이 핫라인의 참가자가 아닙니다.' }, 403);
      me = String(memberAnonId);
    }

    const f = typeof face === 'string' ? face.trim() : '';
    if (!f) {
      await supabase.from('hotline_member_faces').delete().eq('hotline_id', hotlineId).eq('member_anon_id', me);
    } else {
      const isPhoto = f.startsWith('data:');
      if (isPhoto) {
        if (String(hotline.tier || '').endsWith('_secure')) return json({ error: '암호화 대화방에서는 그림 얼굴만 쓸 수 있어요.', code: 'secure_no_photo' }, 400);
        if (f.length > 60000 || !PHOTO_RE.test(f)) return json({ error: '사진이 너무 크거나 형식이 맞지 않아요.' }, 400);
      } else if ([...f].length > 8 || /[<>"'&\\]/.test(f)) {
        return json({ error: '그림 얼굴은 짧은 그림 글자만 쓸 수 있어요.' }, 400);
      }
      const { error } = await supabase.from('hotline_member_faces')
        .upsert({ hotline_id: hotlineId, member_anon_id: me, face: f, updated_at: new Date().toISOString() }, { onConflict: 'hotline_id,member_anon_id' });
      if (error) return json({ error: '저장 실패: ' + error.message }, 500);
    }
    await broadcast(hotlineId, 'face-changed', { anonId: await pubId(hotlineId, me), face: f || null });
    return json({ ok: true, face: f || null });
  } catch (err) {
    return json({ error: String((err as Error).message ?? err) }, 500);
  }
});
