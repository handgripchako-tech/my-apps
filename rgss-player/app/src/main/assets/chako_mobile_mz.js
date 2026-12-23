// ツクールMV/MZ: 街は縦画面（上にゲーム、下に会話文と選択肢）、ダンジョンと戦闘は横画面。右上の「縦横」でマップごとに変更。
(function () {
  if (window.ChakoMobile) return;
  var PAD = 290;   // 下の操作ボタンの高さ（PadView の縦画面の配置に合わせる）
  var mode = 'landscape', forced = null, lastMap = 0, lastKey = '';
  var panel = null, nameEl, textEl, choicesEl, shown = '';

  function scene() { return window.SceneManager && SceneManager._scene; }
  function isA(name) { var s = scene(); return !!s && !!s.constructor && s.constructor.name === name; }
  function onMap() { return typeof Scene_Map !== 'undefined' && scene() instanceof Scene_Map; }
  function portraitNow() { return window.innerHeight > window.innerWidth; }
  function tr(s) {
    s = String(s == null ? '' : s);
    try { if (window.Hendrix_Localization) s = String(window.Hendrix_Localization(s)); } catch (e) {}
    return s;
  }
  function load() {
    try { return JSON.parse(localStorage.getItem('chakoOrient:' + document.title) || '{}'); } catch (e) { return {}; }
  }
  function save(v) {
    try { localStorage.setItem('chakoOrient:' + document.title, JSON.stringify(v)); } catch (e) {}
  }
  function isDungeon() {
    if (/Enemy Level|Block Vision Region/i.test($dataMap.note || '')) return true;
    var info = $dataMapInfos[$gameMap.mapId()];
    if (info && /passage|cave|forest|nest|path to|reservoir|highway|camp|testing/i.test(info.name)) return true;
    return ($dataMap.events || []).some(function (e) {
      return e && e.pages.some(function (p) { return p.list.some(function (c) { return c.code === 301; }); });
    });
  }
  function want() {
    if (isA('Scene_Battle')) return 'landscape';
    if (isA('Scene_Title') || isA('Scene_Boot')) return 'landscape';
    if (onMap() && scene().isActive() && typeof $gameMap !== 'undefined' && $gameMap && $dataMap && $gameMap.mapId()) {
      var id = $gameMap.mapId();
      if (id !== lastMap) { lastMap = id; forced = null; }
      return forced || load()[id] || (isDungeon() ? 'landscape' : 'portrait');
    }
    return forced || mode;   // メニューなどは今の向きのまま
  }

  // ---------- 画面の配置 ----------
  function zoom() {
    if (!portraitNow() || !onMap()) return 1;
    var fit = window.innerWidth * Graphics.height / Graphics.width;
    return Math.max(1, Math.min(1.7, window.innerHeight * 0.42 / fit));   // 左右を切って大きく見せる
  }
  function hookGraphics() {
    var scale = Graphics._updateRealScale;
    Graphics._updateRealScale = function () {
      scale.apply(this, arguments);
      if (portraitNow()) this._realScale = window.innerWidth * zoom() / this._width;
    };
    var center = Graphics._centerElement;
    Graphics._centerElement = function (element) {
      center.apply(this, arguments);
      if (element !== this._canvas) return;
      if (portraitNow()) {
        element.style.margin = '0';
        element.style.bottom = element.style.right = 'auto';
        element.style.top = '0px';
        element.style.left = (window.innerWidth - element.width * this._realScale) / 2 + 'px';
      }
    };
  }
  // 拡大中は主人公が切れないように左右に動かす
  function follow() {
    var c = Graphics._canvas;
    if (!portraitNow() || !onMap() || typeof $gamePlayer === 'undefined' || !$gamePlayer) return;
    var s = Graphics._realScale, w = c.width * s, iw = window.innerWidth;
    var left = Math.round(Math.max(iw - w, Math.min(0, iw / 2 - $gamePlayer.screenX() * s))) + 'px';
    if (c.style.left !== left) c.style.left = left;
  }

  // ---------- 下の会話欄 ----------
  function el(parent, tag, css) {
    var e = document.createElement(tag);
    e.style.cssText = css;
    parent.appendChild(e);
    return e;
  }
  function makePanel() {
    panel = el(document.body, 'div', 'position:fixed;left:6px;right:6px;bottom:' + PAD + 'px;overflow-y:auto;z-index:50;' +
      'padding:10px 12px;box-sizing:border-box;background:#14142a;color:#fff;border:1px solid #667;border-radius:10px;' +
      'font:19px/1.6 sans-serif;touch-action:pan-y;display:none');
    nameEl = el(panel, 'div', 'color:#fd8;font-size:16px');
    textEl = el(panel, 'div', 'white-space:pre-wrap');
    choicesEl = el(panel, 'div', '');
    ['touchstart', 'touchmove', 'touchend', 'touchcancel', 'mousedown', 'mouseup', 'pointerdown', 'pointerup', 'wheel']
      .forEach(function (t) { panel.addEventListener(t, function (e) { e.stopPropagation(); }, { passive: true }); });
    // タップで次の文へ
    panel.addEventListener('click', function () {
      if ($gameMessage.isChoice()) return;
      Input._currentState.ok = true;
      setTimeout(function () { Input._currentState.ok = false; }, 80);
    });
  }
  function choiceWindow() {
    var s = scene();
    return s && ((s._messageWindow && s._messageWindow._choiceListWindow) || s._choiceListWindow);
  }
  function plain(s) {
    var mw = scene()._messageWindow;
    s = tr(s);
    if (mw) s = mw.convertEscapeCharacters(s);
    return s.replace(/\x1b[A-Za-z]*(\[[^\]]*\]|<[^>]*>)?|\x1b./g, '')
      .replace(/<\/?[A-Za-z][^>]*>/g, '')
      .replace(/([^\x00-\x7f])\n(?=[^\x00-\x7f])/g, '$1').replace(/\n/g, ' ').trim();
  }
  function speaker() {
    var face = /^_([a-z]+)_/i.exec($gameMessage.faceName() || '');
    if (face) return tr(face[1].charAt(0).toUpperCase() + face[1].slice(1));
    var who = $gameMessage.speakerName ? $gameMessage.speakerName() : '';
    if (who === 'player') return $gameParty.leader() ? tr($gameParty.leader().name()) : '';
    if (!who || /^(this|follower|event|actor|party)\b|^\s|\(/i.test(who)) return '';
    return plain(who);
  }
  function message() {
    var on = portraitNow() && onMap() && typeof $gameMessage !== 'undefined' && $gameMessage &&
      ($gameMessage.hasText() || $gameMessage.isChoice());
    if (!on) {
      if (panel && shown) { panel.style.display = 'none'; shown = ''; }
      return;
    }
    if (!panel) makePanel();
    var cw = choiceWindow(), ready = $gameMessage.isChoice() && cw && cw.active && cw.isOpen();
    var key = $gameMessage.allText() + '|' + (ready ? $gameMessage.choices().join('|') : '') + '|' + window.innerHeight;
    if (key === shown) return;
    shown = key;
    panel.style.display = 'block';
    panel.style.top = Math.round(Graphics._canvas.height * Graphics._realScale + 6) + 'px';
    panel.scrollTop = 0;
    nameEl.textContent = speaker();
    textEl.textContent = plain($gameMessage.allText());
    choicesEl.textContent = '';
    if (!ready) return;
    $gameMessage.choices().forEach(function (c, i) {
      var b = el(choicesEl, 'button', 'display:block;width:100%;margin:6px 0;padding:10px;text-align:left;' +
        'font-size:19px;color:#fff;background:#2c3a5c;border:1px solid #889;border-radius:8px');
      b.textContent = plain(c);
      b.onclick = function (e) {
        e.stopPropagation();
        var w = choiceWindow();
        if (w && w.active) { w.select(i); w.processOk(); }
      };
    });
  }

  function tick() {
    requestAnimationFrame(tick);
    try {
      var m = want();
      if (m !== mode) { mode = m; console.log('[orient] ' + m); }
      var key = window.innerWidth + 'x' + window.innerHeight + (onMap() ? 'm' : '');
      if (key !== lastKey) { lastKey = key; Graphics._updateAllElements(); }
      follow();
      message();
    } catch (e) {
      if (!tick.told) { tick.told = true; console.log('[probe] 縦画面の処理で失敗: ' + e.message); }
    }
  }
  var wait = setInterval(function () {
    if (!window.Graphics || !Graphics._canvas || !scene()) return;
    clearInterval(wait);
    hookGraphics();
    tick();
  }, 200);

  window.ChakoMobile = {
    flip: function () {
      var next = mode === 'portrait' ? 'landscape' : 'portrait';
      forced = next;
      if (onMap()) { var v = load(); v[$gameMap.mapId()] = next; save(v); }
    }
  };
})();
