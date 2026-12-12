// =====================================================
// Aliascall — hotline-message Edge Function
// 2026-08-21 신설. 핫라인 대화방의 메시지 전송 — 문자/사진/동영상/문서/통화기록.
// 개설자(JWT)든 익명 참가자(memberAnonId)든 다 이걸로 보냄 (사건함의 case-message와 동일 구조).
//
// 2026-08-25 추가: 자리비움 자동응답 (v50)
//   개설자가 자리를 비운 동안(away_status='busy') 참가자가 메시지를 보내면,
//   개설자 명의로 안내 문구를 한 번 자동 발송함.
//   ⚠ "한 번만"이 중요함 — 상대가 세 줄 연달아 보내도 자동응답은 한 번.
//     hotline_away_sent 테이블에 (hotline_id, member_anon_id)로 기록해서 막음.
//   ⚠ 개설자 본인이 보낸 메시지에는 당연히 자동응답하지 않음.
//   ⚠ 자동응답은 원본 메시지가 저장·방송된 뒤에 보냄(순서가 뒤집히면 대화가 어색해짐).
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

async function resolveOwnerUserId(req: Request): Promise<string | null> {
  const authHeader = req.headers.get('authorization');
  if (!authHeader) return null;
  const token = authHeader.replace('Bearer ', '');
  const { data, error } = await supabase.auth.getUser(token);
  if (error || !data.user) return null;
  return data.user.id;
}

// ── 방송 (저장 즉시) ──
// 구독 완료를 기다린 후 발송해서 유실 방지 — 2026-08-21에 겪었던 버그의 교훈
async function broadcastMessage(hotlineId: string, payload: Record<string, unknown>): Promise<void> {
  await new Promise<void>((resolve) => {
    const channel = supabase.channel('hotline-' + hotlineId);
    let settled = false;
    const finish = () => { if (settled) return; settled = true; try { supabase.removeChannel(channel); } catch (_e) {} resolve(); };
    channel.subscribe((status) => {
      if (status === 'SUBSCRIBED') {
        channel.send({ type: 'broadcast', event: 'new-message', payload }).then(finish).catch(finish);
      } else if (status === 'CHANNEL_ERROR' || status === 'TIMED_OUT' || status === 'CLOSED') { finish(); }
    });
    setTimeout(finish, 3000);
  });
}

// ── 2026-08-25 신설: 자리비움 자동응답 ──
// 실패해도 원본 메시지 전송을 막지 않도록 오류를 삼킴.
async function maybeSendAwayReply(
  hotlineId: string,
  ownerUserId: string,
  memberAnonId: string,
  awayMessage: string,
  ownerNickname = '개설자',   // 2026-08-27(v59): 자동응답도 같은 이름으로 나가야 함
  // 2026-08-27(v60): 참가자가 자리비움일 때는 그 참가자 명의로 나갑니다.
  //   비워두면 예전처럼 개설자 명의입니다.
  replyAsAnonId?: string,
): Promise<boolean> {
  try {
    // ① 이 사람에게 이미 보냈는지 확인 (한 번만 보내기)
    // ⚠ 2026-08-27(v60): 4인 방에서 두 명이 동시에 자리비움일 수 있습니다.
    //   키를 memberAnonId만으로 잡으면 첫 사람 것만 나가고 나머지가 막힙니다.
    //   "누가 보냈고 누가 응답하는지"를 함께 담아 각각 한 번씩 나가게 합니다.
    const dedupKey = replyAsAnonId ? (memberAnonId + '|' + replyAsAnonId) : memberAnonId;
    const { data: already } = await supabase
      .from('hotline_away_sent')
      .select('member_anon_id')
      .eq('hotline_id', hotlineId)
      .eq('member_anon_id', dedupKey)
      .maybeSingle();
    if (already) return false;

    // ② 기록을 먼저 남김.
    //    같은 사람이 동시에 두 건을 보내도 중복 발송되지 않도록, 발송보다 기록을 앞에 둠.
    //    (실패하면 이미 다른 요청이 선점한 것이므로 조용히 그만둠)
    const { error: markErr } = await supabase
      .from('hotline_away_sent')
      .insert({ hotline_id: hotlineId, member_anon_id: dedupKey });
    if (markErr) return false;

    // ③ 개설자 명의로 안내 문구 저장
    const senderAnonId = replyAsAnonId || ('owner-' + ownerUserId);
    const { data: reply, error: replyErr } = await supabase
      .from('hotline_messages')
      .insert({
        hotline_id: hotlineId,
        sender_anon_id: senderAnonId,
        sender_nickname: ownerNickname,
        message_type: 'text',
        content: awayMessage,
      })
      .select('id, created_at').single();
    if (replyErr) { console.error('[away-reply] 저장 실패', replyErr); return false; }

    await broadcastMessage(hotlineId, {
      id: reply.id,
      sender_anon_id: await pubId(hotlineId, senderAnonId),   // 🔴 2026-12-12 가린 번호
      sender_nickname: ownerNickname,
      message_type: 'text',
      content: awayMessage,
      file_name: null,
      original_mime_type: null,
      reply_to_message_id: null,
      created_at: reply.created_at,
      auto_reply: true, // 화면에서 "자동응답" 꼬리표를 붙이는 데 씀
    });
    return true;
  } catch (e) {
    console.error('[away-reply] 오류(무시하고 진행)', e);
    return false;
  }
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { headers: CORS });
  if (req.method !== 'POST') return new Response(JSON.stringify({ error: 'method not allowed' }), { status: 405, headers: CORS });

  try {
    const body = await req.json();
    const { hotlineId, text, fileUrl, fileType, fileName, fileSizeBytes, callLog, memberAnonId, originalMimeType, replyToMessageId } = body;
    if (!hotlineId) return new Response(JSON.stringify({ error: 'hotlineId가 필요합니다.' }), { status: 400, headers: CORS });
    if (!text && !fileUrl && !callLog) {
      return new Response(JSON.stringify({ error: '메시지 내용이 없습니다.' }), { status: 400, headers: CORS });
    }

    const ownerId = await resolveOwnerUserId(req);
    let senderAnonId: string;
    let senderNickname: string;

    // 2026-08-25: away_status, away_message 함께 조회 (v50)
    // 2026-08-27(v59): subscription_id 함께 조회 — 개설자 표시 이름을 찾기 위함
    const { data: hotline } = await supabase
      .from('hotlines')
      .select('id, owner_user_id, status, expires_at, away_status, away_message, subscription_id')
      .eq('id', hotlineId).maybeSingle();
    if (!hotline) return new Response(JSON.stringify({ error: '핫라인을 찾을 수 없습니다.' }), { status: 404, headers: CORS });
    if (hotline.status !== 'active' || new Date(hotline.expires_at) < new Date()) {
      return new Response(JSON.stringify({ error: '이 핫라인은 기간이 만료되었습니다.' }), { status: 410, headers: CORS });
    }

    if (ownerId) {
      if (hotline.owner_user_id !== ownerId) return new Response(JSON.stringify({ error: '이 핫라인의 개설자가 아닙니다.' }), { status: 403, headers: CORS });
      senderAnonId = 'owner-' + ownerId;
      // 2026-08-27(v59): 구독에 등록한 이름이 있으면 그것을 씁니다.
      // ⚠ 의뢰인 화면에 "개설자"라고 뜨는 건 어색합니다. "김변호사"가 자연스럽습니다.
      //   값이 없으면 예전처럼 '개설자'로 둡니다(기존 8종은 그대로).
      senderNickname = '개설자';
      if (hotline.subscription_id) {
        const { data: sub } = await supabase
          .from('hotline_subscriptions').select('display_name')
          .eq('id', hotline.subscription_id).maybeSingle();
        if (sub?.display_name) senderNickname = sub.display_name;
      }
    } else {
      if (!memberAnonId) return new Response(JSON.stringify({ error: '로그인 또는 memberAnonId가 필요합니다.' }), { status: 400, headers: CORS });
      const { data: member } = await supabase.from('hotline_members').select('nickname, status').eq('hotline_id', hotlineId).eq('member_anon_id', memberAnonId).maybeSingle();
      if (!member || member.status !== 'approved') return new Response(JSON.stringify({ error: '이 핫라인의 참가자가 아닙니다.' }), { status: 403, headers: CORS });
      senderAnonId = memberAnonId;
      senderNickname = member.nickname;
    }

    let messageType: string;
    let content: string | null = null;
    if (callLog) { messageType = 'call_log'; content = callLog; }
    else if (fileUrl) { messageType = fileType && ['photo', 'video', 'document'].includes(fileType) ? fileType : 'document'; content = fileUrl; }
    else { messageType = 'text'; content = text; }

    const { data: msg, error: msgErr } = await supabase
      .from('hotline_messages')
      .insert({
        hotline_id: hotlineId, sender_anon_id: senderAnonId, sender_nickname: senderNickname,
        message_type: messageType, content,
        file_name: messageType !== 'text' && messageType !== 'call_log' ? (fileName || null) : null,
        file_size_bytes: fileSizeBytes || null,
        original_mime_type: originalMimeType || null, // 2026-08-21 신설: 암호화된 파일을 복호화 후 정확히 재구성하기 위함
        reply_to_message_id: replyToMessageId || null, // 2026-08-22 신설: 답장(꼬리물기)
      })
      .select('id, created_at').single();
    if (msgErr) return new Response(JSON.stringify({ error: '메시지 저장 실패: ' + msgErr.message }), { status: 500, headers: CORS });

    // ── 저장 즉시 방송 ──
    await broadcastMessage(hotlineId, {
      id: msg.id, sender_anon_id: await pubId(hotlineId, senderAnonId), sender_nickname: senderNickname,   // 🔴 2026-12-12 가린 번호
      message_type: messageType, content, file_name: fileName || null,
      original_mime_type: originalMimeType || null, reply_to_message_id: replyToMessageId || null,
      created_at: msg.created_at,
    });

    // ── 2026-08-27(v60): 개설자가 보낼 때, 참가자가 자리비움이면 자동응답 ──
    // ⚠ 연인·가족 사이에서는 양쪽 다 상태를 알려야 의미가 있습니다.
    //   전문관리용은 참가자 자리비움을 쓰지 않으므로 자연히 걸리지 않습니다
    //   (그쪽 hotline_members.away_status는 항상 'available'입니다).
    if (ownerId && messageType !== 'call_log') {
      const { data: others } = await supabase
        .from('hotline_members')
        .select('member_anon_id, nickname, away_status, away_message')
        .eq('hotline_id', hotlineId).eq('status', 'approved').eq('away_status', 'busy');
      for (const m of (others || [])) {
        if (!m.away_message) continue;
        if (m.member_anon_id === senderAnonId) continue; // 나 자신은 제외
        await maybeSendAwayReply(hotlineId, hotline.owner_user_id, senderAnonId,
                                 m.away_message, m.nickname || '상대방', m.member_anon_id);
      }
    }

    // ── 2026-08-25: 자리비움 자동응답 ──
    // 참가자가 보낸 경우에만, 그리고 개설자가 자리비움일 때만.
    // 통화기록(call_log)에는 응답하지 않음 — 사람이 쓴 말이 아니기 때문.
    let awayReplied = false;
    if (!ownerId && messageType !== 'call_log'
        && hotline.away_status === 'busy' && hotline.away_message) {
      // 개설자 표시 이름을 함께 넘김(자동응답도 같은 이름으로 보이게)
      const { data: subForName } = hotline.subscription_id
        ? await supabase.from('hotline_subscriptions').select('display_name').eq('id', hotline.subscription_id).maybeSingle()
        : { data: null };
      awayReplied = await maybeSendAwayReply(hotlineId, hotline.owner_user_id, senderAnonId, hotline.away_message,
                                             subForName?.display_name || '개설자');
    }

    return new Response(JSON.stringify({ ok: true, messageId: msg.id, createdAt: msg.created_at, awayReplied }), { headers: { ...CORS, 'Content-Type': 'application/json' } });
  } catch (err) {
    return new Response(JSON.stringify({ error: String((err as Error).message ?? err) }), { status: 500, headers: CORS });
  }
});
