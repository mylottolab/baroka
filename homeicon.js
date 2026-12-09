/* 📌 가게 바로가기 아이콘 (단골방 · 단골창구 같이 씀) — 2026-12-10
   이 가게 화면을 휴대폰 바탕화면에 「가게 이름 + 가게 사진(또는 첫 글자)」 아이콘으로 올리게 돕습니다.
   · HomeIcon.set(이름, 사진주소, 색)  : 이 화면의 아이콘 · 이름을 그 가게 것으로 바꿔 둠(바탕화면에 추가할 때 이걸 씀)
   · HomeIcon.open({ lang: 'ko'|'en' }) : 휴대폰 종류에 맞는 「바탕화면에 추가」 방법을 그림과 함께 보여 줌
   웹은 아이콘을 직접 만들 수 없어서(브라우저 규칙) 방법을 안내합니다. 앱에서는 안드로이드는 버튼 한 번으로 만듭니다. */
(function(){
  var ICON = null, NAME = '', URL0 = '';
  function first(s){ s = String(s || '').replace(/\[[^\]]*\]/g, ''); var m = s.match(/[\p{L}\p{N}]/u); return m ? m[0] : '?'; }
  function setLink(rel, href, sizes){
    var l = document.querySelector('link[rel="' + rel + '"]' + (sizes ? '[sizes="' + sizes + '"]' : ''));
    if (!l) { l = document.createElement('link'); l.rel = rel; if (sizes) l.sizes = sizes; document.head.appendChild(l); }
    l.href = href;
  }
  function setMeta(name, v){ var m = document.querySelector('meta[name="' + name + '"]'); if (!m) { m = document.createElement('meta'); m.name = name; document.head.appendChild(m); } m.content = v; }
  function draw(name, img, color){
    var c = document.createElement('canvas'); c.width = c.height = 192; var g = c.getContext('2d');
    g.fillStyle = color || '#C2410C'; g.fillRect(0, 0, 192, 192);
    if (img) { var s = Math.min(img.naturalWidth, img.naturalHeight); try { g.drawImage(img, (img.naturalWidth - s) / 2, (img.naturalHeight - s) / 2, s, s, 0, 0, 192, 192); } catch (e) {} }
    else { g.fillStyle = '#FFFFFF'; g.font = '900 104px "Noto Sans KR", "Apple SD Gothic Neo", "Malgun Gothic", sans-serif'; g.textAlign = 'center'; g.textBaseline = 'middle'; g.fillText(first(name), 96, 104); }
    // 오른쪽 아래 작은 집 표시(어느 앱의 바로가기인지)
    g.fillStyle = 'rgba(255,255,255,.95)'; g.beginPath(); g.arc(160, 160, 26, 0, Math.PI * 2); g.fill();
    g.strokeStyle = color || '#C2410C'; g.lineWidth = 5; g.lineJoin = 'round'; g.beginPath(); g.moveTo(146, 162); g.lineTo(160, 150); g.lineTo(174, 162); g.lineTo(174, 174); g.lineTo(146, 174); g.closePath(); g.stroke();
    try { return c.toDataURL('image/png'); } catch (e) { return null; }   // 다른 곳 사진이라 막히면 null
  }
  function apply(name, data){
    ICON = data; NAME = name;
    if (data) { setLink('apple-touch-icon', data); setLink('icon', data, '192x192'); }
    setMeta('apple-mobile-web-app-title', name);
    setMeta('application-name', name);
  }
  function set(name, photo, color){
    NAME = String(name || '').slice(0, 20); URL0 = location.href;
    apply(NAME, draw(NAME, null, color));
    if (photo) { var im = new Image(); im.crossOrigin = 'anonymous'; im.onload = function(){ var d = draw(NAME, im, color); if (d) apply(NAME, d); }; im.src = photo; }
  }
  function kind(){
    var u = navigator.userAgent || '';
    var ios = /iPhone|iPad|iPod/i.test(u) || (/Macintosh/.test(u) && navigator.maxTouchPoints > 1);
    if (/KAKAOTALK|NAVER\(inapp|Instagram|FBAN|FBAV|Line\//i.test(u)) return ios ? 'inapp_ios' : 'inapp_and';
    if (ios) return /CriOS|FxiOS|EdgiOS/i.test(u) ? 'ios_other' : 'ios';
    if (/SamsungBrowser/i.test(u)) return 'samsung';
    if (/Android/i.test(u)) return 'android';
    return 'pc';
  }
  var TX = {
    ko: { t: '바탕화면에 바로가기 만들기', lead: '이 가게 아이콘이 휴대폰 바탕화면에 생겨요. 누르면 이 가게로 바로 들어와요.',
      ios: ['아래쪽(또는 위쪽) <b>공유</b> 단추 <span class="hi-k">□↑</span>를 누르세요', '목록을 올려 <b>「홈 화면에 추가」</b>를 누르세요', '이름을 확인하고 오른쪽 위 <b>「추가」</b>를 누르면 끝!'],
      ios_other: ['이 브라우저에서는 바탕화면에 추가가 안 될 수 있어요', '<b>주소 복사</b>를 눌러 <b>사파리(Safari)</b>에 붙여 넣고 열어 주세요', '사파리에서 <b>공유 □↑ → 「홈 화면에 추가」</b>'],
      android: ['오른쪽 위 <b>⋮</b>(점 세 개)를 누르세요', '<b>「홈 화면에 추가」</b>를 누르세요', '이름을 확인하고 <b>「추가」</b>를 누르면 끝!'],
      samsung: ['아래쪽 <b>≡</b>(메뉴)를 누르세요', '<b>「현재 페이지 추가」 → 「홈 화면」</b>을 누르세요', '<b>「추가」</b>를 누르면 끝!'],
      inapp_and: ['카카오톡 · 네이버 등 앱 안에서는 바로 안 돼요', '오른쪽 위(또는 아래) <b>⋮ → 「다른 브라우저로 열기」</b>(크롬)', '크롬에서 <b>⋮ → 「홈 화면에 추가」</b>'],
      inapp_ios: ['카카오톡 · 네이버 등 앱 안에서는 바로 안 돼요', '오른쪽 아래 <b>공유 또는 ⋯ → 「Safari로 열기」</b>', '사파리에서 <b>공유 □↑ → 「홈 화면에 추가」</b>'],
      pc: ['휴대폰에서 이 화면을 열어 주세요', '<b>주소 복사</b>를 눌러 휴대폰으로 보내세요', '휴대폰 브라우저 메뉴에서 <b>「홈 화면에 추가」</b>'],
      copy: '주소 복사', copied: '주소를 복사했어요.', close: '닫기', app: '단골방 앱에서는 버튼 한 번으로 만들 수 있어요(안드로이드).' },
    en: { t: 'Add this shop to your home screen', lead: 'An icon for this shop will appear on your home screen. Tap it to come straight here.',
      ios: ['Tap the <b>Share</b> button <span class="hi-k">□↑</span>', 'Scroll and tap <b>“Add to Home Screen”</b>', 'Check the name and tap <b>“Add”</b>'],
      ios_other: ['This browser may not support it', 'Tap <b>Copy link</b> and open it in <b>Safari</b>', 'In Safari: <b>Share □↑ → “Add to Home Screen”</b>'],
      android: ['Tap <b>⋮</b> at the top right', 'Tap <b>“Add to Home screen”</b>', 'Tap <b>“Add”</b>'],
      samsung: ['Tap <b>≡</b> at the bottom', 'Tap <b>“Add page to” → “Home screen”</b>', 'Tap <b>“Add”</b>'],
      inapp_and: ['It doesn’t work inside chat apps', 'Tap <b>⋮ → “Open in browser”</b> (Chrome)', 'In Chrome: <b>⋮ → “Add to Home screen”</b>'],
      inapp_ios: ['It doesn’t work inside chat apps', 'Tap <b>Share or ⋯ → “Open in Safari”</b>', 'In Safari: <b>Share □↑ → “Add to Home Screen”</b>'],
      pc: ['Open this page on your phone', 'Tap <b>Copy link</b> and send it to your phone', 'Use the browser menu: <b>“Add to Home screen”</b>'],
      copy: 'Copy link', copied: 'Link copied.', close: 'Close', app: '' }
  };
  function esc(s){ return String(s == null ? '' : s).replace(/[&<>"']/g, function(c){ return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]; }); }
  function open(o){
    o = o || {}; var L = TX[o.lang === 'en' ? 'en' : 'ko'], k = kind(), steps = L[k] || L.android;
    var css = '.hi-bg{position:fixed;inset:0;background:rgba(20,14,10,.5);z-index:9999;display:flex;align-items:flex-end;justify-content:center}' +
      '.hi-s{background:#fff;color:#1F1A16;width:100%;max-width:560px;max-height:90vh;overflow:auto;border-radius:24px 24px 0 0;padding:18px 18px calc(20px + env(safe-area-inset-bottom,0px));display:flex;flex-direction:column;gap:12px;font-family:inherit}' +
      '.hi-s h3{margin:0;font-size:19px}.hi-s p{margin:0;color:#5C5249;font-size:14px;line-height:1.55}' +
      '.hi-pv{display:flex;align-items:center;gap:12px;padding:12px;border-radius:16px;background:#F4EEE6}.hi-pv img{width:60px;height:60px;border-radius:14px;flex:none}.hi-pv b{font-size:15px}' +
      '.hi-st{display:flex;gap:10px;align-items:flex-start;font-size:15px;line-height:1.5}.hi-st i{flex:none;width:26px;height:26px;border-radius:13px;background:#C2410C;color:#fff;font-style:normal;font-weight:900;display:flex;align-items:center;justify-content:center;font-size:14px}' +
      '.hi-k{display:inline-block;border:1px solid #D9CDBE;border-radius:6px;padding:0 5px;font-weight:800}' +
      '.hi-b{min-height:48px;border-radius:14px;border:1px solid #E5DCCF;background:#fff;color:#1F1A16;font:inherit;font-weight:800;font-size:15px;cursor:pointer}.hi-b.p{background:#1F1A16;color:#fff;border:0}';
    var bg = document.createElement('div'); bg.className = 'hi-bg';
    bg.innerHTML = '<style>' + css + '</style><div class="hi-s" role="dialog" aria-modal="true" aria-label="' + esc(L.t) + '"><h3>' + esc(L.t) + '</h3><p>' + esc(L.lead) + '</p>' +
      '<div class="hi-pv">' + (ICON ? '<img alt="" src="' + ICON + '">' : '') + '<div><b>' + esc(NAME) + '</b><p style="font-size:12px">' + esc(location.host) + '</p></div></div>' +
      steps.map(function(s, i){ return '<div class="hi-st"><i>' + (i + 1) + '</i><span>' + s + '</span></div>'; }).join('') +
      (L.app && /android|samsung|inapp_and/.test(k) ? '<p style="font-size:13px">' + esc(L.app) + '</p>' : '') +
      '<div style="display:flex;gap:8px"><button class="hi-b" type="button" data-c style="flex:1">' + esc(L.copy) + '</button><button class="hi-b p" type="button" data-x style="flex:1">' + esc(L.close) + '</button></div></div>';
    function close(){ bg.remove(); }
    bg.addEventListener('click', function(e){ if (e.target === bg) close(); });
    bg.querySelector('[data-x]').onclick = close;
    bg.querySelector('[data-c]').onclick = async function(){
      var u = URL0 || location.href, b = this;
      try { await navigator.clipboard.writeText(u); } catch (e) { var t = document.createElement('textarea'); t.value = u; document.body.appendChild(t); t.select(); try { document.execCommand('copy'); } catch (x) {} t.remove(); }
      b.textContent = L.copied;
    };
    document.body.appendChild(bg);
  }
  window.HomeIcon = { set: set, open: open, kind: kind };
})();
