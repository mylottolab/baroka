/* 📤 위브 보내기 창 (2026-12-05) — 부름 · 누름 · 와파 · 바로너 · 바로카 · 단골창구 · 가림콜 · 폰플러스원 공통
   링크를 보낼 때 「복사」만 되던 것을 카카오톡 · 문자 · 밴드 · 라인 · 텔레그램 · 메일 · 페이스북 · X · 복사 · 휴대폰 공유 중에서 고르게 합니다.
   쓰는 법:  WShare.open({ title: '초대', text: '설명 글', url: 'https://…' })
            WShare.text('설명 글과 주소가 섞인 한 덩어리', '제목')   ← 주소를 글에서 찾아냅니다
   카카오톡: 아래 KAKAO_JS_KEY(카카오 개발자 「JavaScript 키」 · 공개값)를 넣으면 카카오 공유 카드로, 비어 있으면 글을 복사하고 카카오톡을 엽니다.
   ⚠ 사이트마다 이 파일의 KAKAO_JS_KEY 만 다릅니다(카카오 앱이 사이트 주소마다 따로라서). */
(function(){
'use strict';
var KAKAO_JS_KEY = '3a58bd2e5b7edd57b5643fc432d609e3';   // 바로카 (카카오 앱 ID 1680071 · 공개값)
if (window.WShare) return;

function esc(s){ return String(s == null ? '' : s).replace(/[&<>"']/g, function(c){ return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]; }); }
function toast(m){
  var t = document.getElementById('wsToast');
  if (!t) { t = document.createElement('div'); t.id = 'wsToast'; t.style.cssText = 'position:fixed;left:50%;bottom:calc(env(safe-area-inset-bottom,0px) + 90px);transform:translateX(-50%);z-index:100001;background:rgba(20,22,28,.92);color:#fff;padding:10px 16px;border-radius:12px;font:700 14px/1.4 system-ui,sans-serif;max-width:86vw;text-align:center;opacity:0;transition:opacity .2s;pointer-events:none'; document.body.appendChild(t); }
  t.textContent = m; t.style.opacity = '1'; clearTimeout(t._h); t._h = setTimeout(function(){ t.style.opacity = '0'; }, 2600);
}
async function copy(text){
  try { await navigator.clipboard.writeText(text); toast('복사했어요.'); return true; }
  catch (e) {
    var i = document.createElement('textarea'); i.value = text; i.style.position = 'fixed'; i.style.opacity = '0'; document.body.appendChild(i); i.select();
    var ok = false; try { ok = document.execCommand('copy'); } catch (x) {} i.remove();
    toast(ok ? '복사했어요.' : '길게 눌러 복사해 주세요.'); return ok;
  }
}
function kakaoReady(){
  return new Promise(function(ok){
    if (!KAKAO_JS_KEY) return ok(false);
    if (window.Kakao && Kakao.isInitialized && Kakao.isInitialized()) return ok(true);
    var sc = document.createElement('script'); sc.src = 'https://t1.kakaocdn.net/kakao_js_sdk/2.7.2/kakao.min.js'; sc.crossOrigin = 'anonymous';
    sc.onload = function(){ try { if (!Kakao.isInitialized()) Kakao.init(KAKAO_JS_KEY); ok(true); } catch (e) { ok(false); } };
    sc.onerror = function(){ ok(false); }; document.head.appendChild(sc);
  });
}
function openOut(u){
  if (window.AliasNative && typeof AliasNative.openExternal === 'function') { try { AliasNative.openExternal(u); return; } catch (e) {} }
  var a = document.createElement('a'); a.href = u; a.target = '_blank'; a.rel = 'noopener'; document.body.appendChild(a); a.click(); a.remove();
}
var CSS = '#wsBack{position:fixed;inset:0;z-index:100000;background:rgba(0,0,0,.45);display:flex;align-items:flex-end;justify-content:center;animation:wsF .18s}' +
  '@keyframes wsF{from{opacity:0}to{opacity:1}}@keyframes wsU{from{transform:translateY(30px)}to{transform:none}}' +
  '#wsBox{--b:#fff;--i:#141821;--s:#5c6473;--l:#e3e6ec;background:var(--b);color:var(--i);width:100%;max-width:520px;border-radius:22px 22px 0 0;padding:18px max(16px,env(safe-area-inset-right)) calc(18px + env(safe-area-inset-bottom,0px)) max(16px,env(safe-area-inset-left));font:15px/1.5 system-ui,-apple-system,"Apple SD Gothic Neo","Malgun Gothic",sans-serif;animation:wsU .2s;max-height:88vh;overflow:auto;box-sizing:border-box}' +
  '@media (prefers-color-scheme:dark){#wsBox{--b:#1b1f27;--i:#eef1f6;--s:#9aa3b2;--l:#323846}}' +
  '#wsBox h3{margin:0 0 6px;font-size:18px}#wsBox .wsT{margin:0 0 14px;color:var(--s);font-size:13.5px;white-space:pre-wrap;word-break:break-all;max-height:7.5em;overflow:auto}' +
  '#wsBox .wsG{display:grid;grid-template-columns:repeat(4,1fr);gap:8px}' +
  '#wsBox .wsG button{border:1.5px solid var(--l);background:transparent;color:var(--i);border-radius:14px;padding:10px 2px;font:800 13px/1.2 inherit;font-family:inherit;display:flex;flex-direction:column;align-items:center;gap:5px;cursor:pointer}' +
  '#wsBox .wsG button span{font-size:24px;line-height:1}#wsBox .wsX{margin-top:12px;width:100%;border:0;background:var(--l);color:var(--i);border-radius:14px;padding:12px;font:800 15px inherit;font-family:inherit;cursor:pointer}';

function open(o){
  o = o || {};
  var title = o.title || '보내기', text = String(o.text || ''), url = String(o.url || '');
  var all = (text && url && text.indexOf(url) < 0) ? text + '\n' + url : (text || url), E = encodeURIComponent;
  var ios = /iPhone|iPad|iPod/.test(navigator.userAgent);
  var native = window.AliasNative && typeof AliasNative.shareText === 'function';
  var canMore = native || !!navigator.share;
  if (!document.getElementById('wsCss')) { var st = document.createElement('style'); st.id = 'wsCss'; st.textContent = CSS; document.head.appendChild(st); }
  var B = [['kakao', '💬', '카카오톡'], ['sms', '✉️', '문자'], ['band', '🟢', '밴드'], ['line', '🟩', '라인'],
           ['tg', '✈️', '텔레그램'], ['mail', '📧', '메일'], ['fb', '📘', '페이스북'], ['x', '✖️', 'X'], ['copy', '📋', '복사']];
  if (canMore) B.push(['more', '📤', '더 보기']);
  var back = document.createElement('div'); back.id = 'wsBack';
  back.innerHTML = '<div id="wsBox" role="dialog" aria-label="' + esc(title) + '"><h3>📤 ' + esc(title) + '</h3><p class="wsT">' + esc(all) + '</p><div class="wsG">' +
    B.map(function(b){ return '<button type="button" data-ws="' + b[0] + '"><span>' + b[1] + '</span>' + b[2] + '</button>'; }).join('') +
    '</div><button class="wsX" type="button">닫기</button></div>';
  function close(){ back.remove(); }
  back.addEventListener('click', function(e){ if (e.target === back) close(); });
  back.querySelector('.wsX').onclick = close;
  back.querySelectorAll('[data-ws]').forEach(function(btn){ btn.onclick = async function(){
    var k = btn.getAttribute('data-ws'), link = url || ((all.match(/https?:\/\/\S+/) || [])[0] || '');
    if (k === 'kakao') {
      if (link && await kakaoReady()) {
        try { Kakao.Share.sendDefault({ objectType: 'text', text: (text || all).slice(0, 200), link: { mobileWebUrl: link, webUrl: link }, buttonTitle: '열기' }); close(); return; } catch (e) {}
      }
      await copy(all); toast('글을 복사했어요. 카카오톡에서 붙여 넣어 보내 주세요.');
      setTimeout(function(){ location.href = 'kakaotalk://launch'; }, 700); close(); return;
    }
    if (k === 'sms') { location.href = 'sms:' + (ios ? '&' : '?') + 'body=' + E(all); close(); return; }
    if (k === 'band') return openOut('https://band.us/plugin/share?body=' + E(all) + '&route=' + E(link || location.origin));
    if (k === 'line') return openOut('https://line.me/R/share?text=' + E(all));
    if (k === 'tg') return openOut('https://t.me/share/url?url=' + E(link) + '&text=' + E(text || all));
    if (k === 'mail') { location.href = 'mailto:?subject=' + E(title) + '&body=' + E(all); close(); return; }
    if (k === 'fb') return openOut('https://www.facebook.com/sharer/sharer.php?u=' + E(link));
    if (k === 'x') return openOut('https://twitter.com/intent/tweet?text=' + E(text || all) + (link && text ? '&url=' + E(link) : ''));
    if (k === 'copy') { await copy(all); close(); return; }
    if (k === 'more') {
      if (native) { try { AliasNative.shareText(all, title); close(); return; } catch (e) {} }
      try { await navigator.share({ title: title, text: all }); close(); } catch (e) { if (!e || e.name !== 'AbortError') copy(all); }
    }
  }; });
  document.body.appendChild(back);
}
function text(t, title){ t = String(t || ''); var u = (t.match(/https?:\/\/\S+/) || [])[0] || ''; open({ title: title, text: t, url: u }); }
window.WShare = { open: open, text: text, copy: copy };
})();
