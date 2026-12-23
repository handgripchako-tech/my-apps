// ツクールMV/MZ: 今のマップの出入口・人・調べる所を一覧にして、選ぶとそこまで移動する。右上の「移動」ボタン。
(function () {
  if (window.ChakoNav) return;
  var box = null, nav = null, hooked = false, warpMode = false, toastEl = null;

  function onMap() {
    return typeof $gameMap !== 'undefined' && $gameMap && window.SceneManager &&
      SceneManager._scene instanceof Scene_Map && !$gameMap.isEventRunning() && !$gameMessage.isBusy();
  }
  function tr(s) {
    s = String(s == null ? '' : s);
    try { if (window.Hendrix_Localization) s = String(window.Hendrix_Localization(s)); } catch (e) {}
    return s.replace(/\\[A-Za-z]+(\[[^\]]*\]|<[^>]*>)?|\\[^A-Za-z]/g, '').trim();
  }
  function el(parent, tag, text, css) {
    var e = document.createElement(tag);
    if (text) e.textContent = text;
    if (css) e.style.cssText = css;
    parent.appendChild(e);
    return e;
  }
  function toast(text) {
    if (toastEl) toastEl.remove();
    var t = toastEl = el(document.body, 'div', text, 'position:fixed;top:40px;left:50%;transform:translateX(-50%);' +
      'z-index:9998;padding:4px 12px;background:rgba(0,0,0,.7);color:#fff;border-radius:6px;font:14px sans-serif;' +
      'pointer-events:none;white-space:nowrap');
    setTimeout(function () { t.remove(); }, 2500);
  }

  // ---------- 一覧を作る ----------
  function mapName(id) {
    var info = typeof $dataMapInfos !== 'undefined' && $dataMapInfos && $dataMapInfos[id];
    return info ? tr(info.name.replace(/\(using mapid\)|<[^>]*>/g, '')) || 'マップ' + id : 'マップ' + id;
  }
  function label(ev) {
    var text = ev.event().note || '';
    (ev.list() || []).forEach(function (c) { if (c.code === 108 || c.code === 408) text += '\n' + c.parameters[0]; });
    var m = /<Label:\s*([^>]+)>/i.exec(text);
    return m && !/test|prologue/i.test(m[1]) ? tr(m[1]) : '';
  }
  function speaker(list) {
    for (var i = 0; i < list.length; i++) {
      var c = list[i];
      if (c.code !== 101) continue;
      var who = c.parameters[4] || '';
      if (who && !/^(player|this|follower|event|actor|party)\b|^\s|\(/i.test(who)) return tr(who);
    }
    return '';
  }
  function personName(ev) {
    var l = label(ev);
    if (l) return l;
    var name = (ev.event().name || '').replace(/^_+/, '');
    if (name && !/^EV\d+$|^\d|event$/i.test(name)) return tr(name);
    var who = speaker(ev.list());
    if (who) return who;
    var c = /^a_([a-z]+)_/i.exec(ev.characterName());
    return c ? tr(c[1].charAt(0).toUpperCase() + c[1].slice(1)) : '人';
  }
  function transferOf(list) {
    for (var i = 0; i < list.length; i++) {
      if (list[i].code === 201) return list[i].parameters;
    }
    return null;
  }
  var TALK = [101, 102, 117, 125, 126, 127, 128, 301, 302];
  function collect() {
    var out = [];
    $gameMap.events().forEach(function (ev) {
      if (ev._erased || !ev.page() || ev._trigger > 2) return;
      var list = ev.list();
      if (!list || list.length <= 1) return;
      var t = transferOf(list);
      if (t) {
        var dest = t[0] === 0 ? (t[1] === $gameMap.mapId() ? 'この中の別の場所へ' : mapName(t[1]) + ' へ') : '出入口';
        var l = label(ev);
        out.push({ ev: ev, kind: 0, name: (l ? l + '　' : '') + dest, dest: t[0] === 0 ? t[1] : -ev.eventId() });
        return;
      }
      if (!list.some(function (c) { return TALK.indexOf(c.code) >= 0; })) return;
      var ch = ev.characterName();
      var person = ch && ch.charAt(0) !== '!';
      out.push({ ev: ev, kind: person ? 1 : 2, name: person ? personName(ev) : (label(ev) || '調べる') });
    });
    out.forEach(function (o) {
      o.dist = Math.abs($gameMap.deltaX(o.ev.x, $gamePlayer.x)) + Math.abs($gameMap.deltaY(o.ev.y, $gamePlayer.y));
    });
    out.sort(function (a, b) { return a.kind - b.kind || a.dist - b.dist; });
    // 横に並んだ同じ行き先の出入口は1つにまとめる
    var seen = [];
    return out.filter(function (o) {
      if (o.kind !== 0) return true;
      var dup = seen.some(function (p) {
        return p.dest === o.dest && Math.abs(p.ev.x - o.ev.x) + Math.abs(p.ev.y - o.ev.y) <= 3;
      });
      seen.push(o);
      return !dup;
    });
  }
  function arrow(ev) {
    var dx = $gameMap.deltaX(ev.x, $gamePlayer.x), dy = $gameMap.deltaY(ev.y, $gamePlayer.y);
    if (!dx && !dy) return '・';
    var i = Math.round(Math.atan2(dy, dx) / (Math.PI / 4));
    return ['→', '↘', '↓', '↙', '←', '↖', '↑', '↗'][(i + 8) % 8];
  }

  // ---------- 経路 ----------
  // (x,y) に立って d を向くと ev に話しかけられるか（カウンター越し・大きい当たり判定も）
  function facing(ev, x, y, d) {
    var fx = $gameMap.roundXWithDirection(x, d), fy = $gameMap.roundYWithDirection(y, d);
    if (ev.pos(fx, fy)) return true;
    return $gameMap.isCounter(fx, fy) &&
      ev.pos($gameMap.roundXWithDirection(fx, d), $gameMap.roundYWithDirection(fy, d));
  }
  // 目的地に着いていれば向き（足元のイベントは 0）、まだなら -1
  function reached(ev, x, y) {
    if (!ev.isNormalPriority()) return ev.pos(x, y) ? 0 : -1;
    for (var d = 2; d <= 8; d += 2) if (facing(ev, x, y, d)) return d;
    return -1;
  }
  // 途中で踏むと別の場所へ飛ぶマス
  function trapTiles(target) {
    var t = {};
    $gameMap.events().forEach(function (ev) {
      if (ev !== target && !ev._erased && ev.page() && (ev._trigger === 1 || ev._trigger === 2) &&
          transferOf(ev.list() || [])) t[ev.x + ',' + ev.y] = true;
    });
    return t;
  }
  // 幅優先探索。次の一歩の向き。着いていれば 0、行けなければ -1
  function nextStep(ev) {
    var sx = $gamePlayer.x, sy = $gamePlayer.y;
    if (reached(ev, sx, sy) >= 0) return 0;
    var w = $gameMap.width(), traps = trapTiles(ev), seen = {}, q = [[sx, sy, 0]];
    seen[sy * w + sx] = true;
    for (var i = 0; i < q.length && i < 40000; i++) {
      var x = q[i][0], y = q[i][1];
      for (var d = 2; d <= 8; d += 2) {
        var nx = $gameMap.roundXWithDirection(x, d), ny = $gameMap.roundYWithDirection(y, d);
        if (seen[ny * w + nx] || traps[nx + ',' + ny]) continue;
        // 当たると起きる出入口（同じ高さ）は、体当たりで着くので通れなくてよい
        if (!$gamePlayer.canPass(x, y, d)) continue;
        seen[ny * w + nx] = true;
        var first = q[i][2] || d;
        if (reached(ev, nx, ny) >= 0) return first;
        q.push([nx, ny, first]);
      }
    }
    return -1;
  }

  function arrive(ev) {
    nav = null;
    var d = reached(ev, $gamePlayer.x, $gamePlayer.y);
    if (d > 0) {
      $gamePlayer.setDirection(d);
      $gamePlayer.checkEventTriggerThere([0, 1, 2]);
    } else if (d === 0) {
      $gamePlayer.checkEventTriggerHere([0, 1, 2]);
    }
    $gameMap.setupStartingEvent();
  }
  function warp(ev) {
    nav = null;
    var spots = [];
    if (!ev.isNormalPriority()) spots.push([ev.x, ev.y]);
    // 正面（下側）から順に
    [8, 4, 6, 2].forEach(function (d) {
      var back = 10 - d;
      for (var n = 1; n <= 3; n++) {
        var x = ev.x, y = ev.y;
        for (var k = 0; k < n; k++) { x = $gameMap.roundXWithDirection(x, back); y = $gameMap.roundYWithDirection(y, back); }
        if (reached(ev, x, y) >= 0) spots.push([x, y]);
      }
    });
    var ok = spots.filter(function (p) {
      return $gameMap.isValid(p[0], p[1]) && $gameMap.checkPassage(p[0], p[1], 0x0f) &&
        !$gameMap.eventsXyNt(p[0], p[1]).some(function (e) { return e !== ev && e.isNormalPriority(); });
    })[0] || spots[0];
    if (!ok) return toast('そこへは行けませんでした');
    $gamePlayer.locate(ok[0], ok[1]);
    $gamePlayer.center(ok[0], ok[1]);
    arrive(ev);
  }

  function step() {
    var ev = nav.ev;
    if (nav.mapId !== $gameMap.mapId() || ev._erased) { nav = null; return; }
    if (Input.dir4 || Input.isPressed('escape') || TouchInput.isTriggered()) { nav = null; return; }
    var d = nextStep(ev);
    if (d === 0) return arrive(ev);
    if (d < 0) {
      // 人が通りかかっただけかもしれないので少し待つ
      if (++nav.stuck > 60) { toast('歩いて行けないのでワープします'); warp(ev); }
      return;
    }
    nav.stuck = 0;
    $gamePlayer.moveStraight(d);
  }
  function hook() {
    if (hooked) return;
    hooked = true;
    // 全部のプラグインが読み込まれた後（最初に開いたとき）に包む
    var move = Game_Player.prototype.moveByInput;
    Game_Player.prototype.moveByInput = function () {
      if (nav && !this.isMoving() && this.canMove()) {
        $gameTemp.clearDestination();
        return step();
      }
      return move.apply(this, arguments);
    };
    var dash = Game_Player.prototype.isDashing;
    Game_Player.prototype.isDashing = function () {
      return nav ? !$gameMap.isDashDisabled() : dash.apply(this, arguments);
    };
    var start = Game_Map.prototype.setupStartingEvent;
    Game_Map.prototype.setupStartingEvent = function () {
      var r = start.apply(this, arguments);
      if (r) nav = null;   // 途中でイベントが始まったら移動はやめる
      return r;
    };
  }

  // ---------- メニュー ----------
  function close() { if (box) { box.remove(); box = null; } }
  function button(text, f, color) {
    var b = el(box, 'button', text, 'display:block;width:100%;margin:4px 0;padding:11px;text-align:left;' +
      'font-size:16px;color:#fff;background:' + (color || '#334') + ';border:1px solid #778;border-radius:6px');
    b.onclick = f;
  }
  function draw() {
    box.textContent = '';
    button('閉じる', close);
    button('移動のしかた： ' + (warpMode ? 'ワープ' : '歩く（無理ならワープ）'), function () { warpMode = !warpMode; draw(); });
    var items = collect();
    if (!items.length) el(box, 'div', 'このマップには行き先がありません', 'padding:8px');
    var kind = -1;
    items.forEach(function (o) {
      if (o.kind !== kind) {
        kind = o.kind;
        el(box, 'div', ['出入口', '人', '調べる'][kind], 'color:#ff9;margin:10px 0 2px');
      }
      button(arrow(o.ev) + ' ' + o.name + '（' + o.dist + '歩）', function () {
        close();
        if (!onMap()) return;
        if (warpMode) return warp(o.ev);
        nav = { ev: o.ev, mapId: $gameMap.mapId(), stuck: 0 };
      }, ['#264a3a', '#334', '#3a3040'][o.kind]);
    });
  }

  window.ChakoNav = {
    close: close,
    toggle: function () {
      if (box) return close();
      if (nav) { nav = null; return toast('移動をやめました'); }
      if (!onMap()) return;
      hook();
      box = el(document.body, 'div', '', 'position:fixed;top:4%;bottom:4%;left:22%;right:22%;overflow-y:auto;' +
        'z-index:9999;padding:10px;background:rgba(10,10,30,.93);color:#fff;border-radius:10px;font:16px sans-serif;touch-action:pan-y');
      if (window.innerHeight > window.innerWidth) box.style.left = box.style.right = '4%';
      // メニューを触った操作がゲームに伝わらないようにする
      ['touchstart', 'touchmove', 'touchend', 'touchcancel', 'mousedown', 'mouseup', 'pointerdown', 'pointerup', 'wheel']
        .forEach(function (t) { box.addEventListener(t, function (e) { e.stopPropagation(); }, { passive: true }); });
      draw();
    }
  };
})();
