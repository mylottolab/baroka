// =====================================================
// Aliascall — hotline-member-away Edge Function (🔴 2026-12-12 신설 · 59_hotline_face_away.sql)
//   참가자의 자리비움(「수업 중이야」 등). 화면은 2026-08-27(v60)부터 이 함수를 불렀는데, 서버에 배포된 적이 없어
//   참가자 자리비움이 조용히 안 되고 있었습니다. 화면이 쓰는 그대로 맞춰 새로 만듭니다.
//     POST { hotlineId, memberAnonId, action: 'get' | 'set' | 'addPreset' | 'delPreset', status, message, label, presetId }
//   · 승인된 참가자만(폰에 저장된 원래 번호). 개설자는 원래대로 화면이 직접 hotlines 에 저장합니다.
//   · 저장: hotline_members.away_status / away_message — 개설자가 글을 보내면 aliascall_hotline_message 가 이 사람 이름으로 자동응답.
//   · 문구: hotline_away_presets (member_anon_id = 이 사람). 개설자 문구(member_anon_id 비어 있음)와 섞이지 않음.
//   Verify JWT: 끔(참가자는 로그인 없음).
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

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { headers: CORS });
  if (req.method !== 'POST') return json({ error: 'method not allowed' }, 405);
  try {
    const b = await req.json();
    const { hotlineId, memberAnonId, action } = b;
    if (!hotlineId || !memberAnonId) return json({ error: 'hotlineId, memberAnonId가 필요합니다.' }, 400);
    const { data: m } = await supabase.from('hotline_members').select('status, away_status, away_message')
      .eq('hotline_id', hotlineId).eq('member_anon_id', memberAnonId).maybeSingle();
    if (!m || m.status !== 'approved') return json({ error: '이 핫라인의 참가자가 아닙니다.' }, 403);

    if (action === 'get') {
      const { data: presets } = await supabase.from('hotline_away_presets').select('id, label, message, sort_order')
        .eq('hotline_id', hotlineId).eq('member_anon_id', memberAnonId).order('sort_order');
      return json({ ok: true, status: m.away_status || 'available', message: m.away_message || '', presets: presets || [] });
    }
    if (action === 'set') {
      const status = b.status === 'busy' ? 'busy' : 'available';
      const message = status === 'busy' ? String(b.message || '').trim().slice(0, 300) : null;
      const { error } = await supabase.from('hotline_members').update({ away_status: status, away_message: message })
        .eq('hotline_id', hotlineId).eq('member_anon_id', memberAnonId);
      if (error) return json({ error: '저장 실패: ' + error.message }, 500);
      // 상태를 바꾸면 「이 사람 이름으로 이미 자동응답을 받은 사람」 기록을 지워, 다음에 다시 한 번 나가게
      await supabase.from('hotline_away_sent').delete().eq('hotline_id', hotlineId).like('member_anon_id', '%|' + memberAnonId);
      return json({ ok: true, status, message: message || '' });
    }
    if (action === 'addPreset') {
      const label = String(b.label || '').trim().slice(0, 30), message = String(b.message || '').trim().slice(0, 300);
      if (!label || !message) return json({ error: '이름과 문구를 함께 적어 주세요.' }, 400);
      const { count } = await supabase.from('hotline_away_presets').select('id', { count: 'exact', head: true })
        .eq('hotline_id', hotlineId).eq('member_anon_id', memberAnonId);
      if ((count || 0) >= 20) return json({ error: '문구는 20개까지 둘 수 있어요.' }, 400);
      const { data: preset, error } = await supabase.from('hotline_away_presets')
        .insert({ hotline_id: hotlineId, member_anon_id: memberAnonId, label, message, sort_order: count || 0 })
        .select('id, label, message, sort_order').single();
      if (error) return json({ error: '저장 실패: ' + error.message }, 500);
      return json({ ok: true, preset });
    }
    if (action === 'delPreset') {
      if (!b.presetId) return json({ error: 'presetId가 필요합니다.' }, 400);
      await supabase.from('hotline_away_presets').delete().eq('id', b.presetId).eq('hotline_id', hotlineId).eq('member_anon_id', memberAnonId);
      return json({ ok: true });
    }
    return json({ error: 'bad action' }, 400);
  } catch (err) {
    return json({ error: String((err as Error).message ?? err) }, 500);
  }
});
