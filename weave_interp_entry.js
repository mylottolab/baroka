/* =====================================================================
   위브앱 — 첫 화면 「🌐 AI 통역」 입구 (weave_interp_entry.js · 2026-11-29)
   7개 앱 첫 화면이 같은 파일을 씁니다(복사).

   <script src="weave_interp_entry.js" defer
           data-url="https://….supabase.co" data-key="(공개 anon 키)"
           data-after="#dial"  또는  data-before="#backOld"  또는  data-append="#pFind"></script>

   · 카드 하나: [🌐 마주 보고 통역] [통역 시간 · 남은 n분]
   · 판매를 열기 전(LIVE=false)에는 통역 시간이 있는 계정에만 보입니다(시험용 · 애플 심사 계정).
     판매를 열 때는 아래 LIVE 를 true 로 바꾸면 모든 분에게 보입니다.
   · 로그인 정보는 이 폰에 저장된 것을 읽어 잔액만 물어봅니다(바꾸는 것 없음).
   ===================================================================== */
(function () {
  var LIVE = false;
  var me = document.currentScript;
  var D = (me && me.dataset) || {};
  var EN = (navigator.language || 'ko').slice(0, 2) !== 'ko';

  function token() {
    try {
      for (var i = 0; i < localStorage.length; i++) {
        var k = localStorage.key(i);
        if (!/auth/.test(k)) continue;
        var v = JSON.parse(localStorage.getItem(k) || 'null');
        var s = v && (v.access_token ? v : v.currentSession);
        if (s && s.access_token && (!s.expires_at || s.expires_at * 1000 > Date.now())) return s.access_token;
      }
    } catch (e) {}
    return null;
  }
  async function balance() {
    var t = token(); if (!t || !D.url || !D.key) return null;
    try {
      var r = await fetch(D.url + '/rest/v1/rpc/interp_balance', { method: 'POST',
        headers: { apikey: D.key, Authorization: 'Bearer ' + t, 'Content-Type': 'application/json' }, body: '{}' });
      if (!r.ok) return null;
      var j = await r.json(); return j && typeof j.seconds_left === 'number' ? j.seconds_left : null;
    } catch (e) { return null; }
  }
  function card(sec) {
    var c = document.createElement('div');
    c.id = 'wiEntry';
    c.style.cssText = 'display:flex;gap:10px;align-items:stretch;margin:12px 0;font-family:inherit';
    var a = 'flex:1;display:flex;flex-direction:column;justify-content:center;gap:3px;text-decoration:none;border-radius:16px;padding:14px 16px;min-width:0;';
    var m = sec == null ? '' : (EN ? Math.floor(sec / 60) + ' min left' : '남은 ' + Math.floor(sec / 60) + '분');
    c.innerHTML =
      '<a href="interp_face.html" style="' + a + 'flex:1.4;background:linear-gradient(135deg,#2B6CF6,#1638A8);color:#fff">' +
        '<b style="font-size:17px">🌐 ' + (EN ? 'Face-to-face interpreter' : '마주 보고 통역') + '</b>' +
        '<span style="font-size:12.5px;opacity:.9">' + (EN ? 'Talk with foreigners on one phone' : '외국인과 휴대폰 하나로 대화') + '</span></a>' +
      '<a href="interp_buy.html" style="' + a + 'background:#F2A33A;color:#1B1200">' +
        '<b style="font-size:15px">' + (EN ? 'Interpreting time' : '통역 시간') + '</b>' +
        '<span style="font-size:12.5px;font-weight:700">' + (m || (EN ? 'Buy' : '사기')) + '</span></a>';
    return c;
  }
  function place(el) {
    var q = function (s) { try { return s && document.querySelector(s); } catch (e) { return null; } };
    var t;
    if ((t = q(D.after))) t.parentNode.insertBefore(el, t.nextSibling);
    else if ((t = q(D.before))) t.parentNode.insertBefore(el, t);
    else if ((t = q(D.append))) t.appendChild(el);
    else return false;
    return true;
  }
  async function run() {
    if (document.getElementById('wiEntry')) return;
    var sec = await balance();
    if (!LIVE && !(sec > 0)) return;
    place(card(sec));
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', run); else run();
})();
