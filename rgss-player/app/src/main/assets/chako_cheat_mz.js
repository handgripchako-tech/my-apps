// ツクールMV/MZ用のチートメニュー（VX版 chako_cheat.rb と同じ内容）。右上の「チート」ボタンで開閉。
(function () {
  if (window.ChakoCheat) return;
  var on = { nodmg: false, onehit: false, noenc: false, exp: false, thru: false };
  var patched = false, box = null, msg = '', page = null, amount = 1;

  function inGame() {
    return typeof $gameParty !== 'undefined' && $gameParty && typeof $dataItems !== 'undefined' &&
      $dataItems && $gameParty.members().length > 0;
  }
  function patch() {
    if (patched) return;
    patched = true;
    var dmg = Game_Action.prototype.executeHpDamage;
    Game_Action.prototype.executeHpDamage = function (target, value) {
      if (value > 0 && on.nodmg && target.isActor()) value = 0;
      if (value > 0 && on.onehit && target.isEnemy()) value = Math.max(value, target.hp);
      return dmg.call(this, target, value);
    };
    var enc = Game_Player.prototype.canEncounter;
    Game_Player.prototype.canEncounter = function () { return !on.noenc && enc.call(this); };
    var rate = Game_Actor.prototype.finalExpRate;
    Game_Actor.prototype.finalExpRate = function () { return rate.call(this) * (on.exp ? 5 : 1); };
    setInterval(function () {
      if (!on.nodmg || !inGame()) return;
      $gameParty.members().forEach(function (a) {
        if (!a.isDead()) { a.setHp(a.mhp); a.setMp(a.mmp); }
      });
    }, 200);
  }
  function each(f) { $gameParty.members().forEach(f); }
  function gold(n) { $gameParty.gainGold(n); msg = n + ' 手に入れました'; }
  function level(n) {
    each(function (a) { a.changeLevel(Math.min(a.level + n, a.maxLevel()), false); });
    msg = '全員のレベルを ' + n + ' 上げました';
  }
  function power() {
    each(function (a) {
      a.addParam(0, 100); a.addParam(1, 50);
      for (var i = 2; i < 8; i++) a.addParam(i, 10);
    });
    msg = '全員の能力を上げました';
  }
  function el(parent, tag, text, css) {
    var e = document.createElement(tag);
    if (text) e.textContent = text;
    if (css) e.style.cssText = css;
    parent.appendChild(e);
    return e;
  }
  function button(text, f) {
    var b = el(box, 'button', text, 'display:block;width:100%;margin:4px 0;padding:10px;text-align:left;' +
      'font-size:16px;color:#fff;background:#334;border:1px solid #778;border-radius:6px');
    b.onclick = function () { f(); draw(); };
  }
  function toggle(key, label) {
    button(label + '： ' + (on[key] ? 'ON' : 'OFF'), function () {
      on[key] = !on[key];
      if (key === 'thru') $gamePlayer.setThrough(on.thru);
    });
  }
  function close() { if (box) { box.remove(); box = null; } }
  function draw() {
    if (!box) return;
    box.textContent = '';
    el(box, 'div', msg || 'チートメニュー', 'color:#ff9;margin-bottom:4px');
    el(box, 'div', '所持金 ' + $gameParty.gold(), 'margin-bottom:4px');
    if (page) {
      button('← もどる', function () { page = null; });
      button('1回の個数： ' + amount + '（押して切替）', function () { amount = amount === 1 ? 10 : amount === 10 ? 99 : 1; });
      page().forEach(function (it) {
        if (!it || !it.name) return;
        button(it.name + '（' + $gameParty.numItems(it) + '）', function () {
          $gameParty.gainItem(it, amount);
          msg = it.name + ' を ' + amount + ' 個';
        });
      });
      return;
    }
    button('閉じる', close);
    button('お金 +1万', function () { gold(10000); });
    button('お金 +10万', function () { gold(100000); });
    button('アイテムを手に入れる', function () { page = function () { return $dataItems; }; });
    button('武器を手に入れる', function () { page = function () { return $dataWeapons; }; });
    button('防具を手に入れる', function () { page = function () { return $dataArmors; }; });
    button('全員回復', function () { each(function (a) { a.recoverAll(); }); msg = '全員回復しました'; });
    button('全員レベル +1', function () { level(1); });
    button('全員レベル +10', function () { level(10); });
    button('全員の能力アップ', power);
    toggle('nodmg', 'HP/MP が減らない');
    toggle('onehit', '一撃で倒す');
    toggle('exp', '経験値 5倍');
    toggle('noenc', '敵と遭遇しない');
    toggle('thru', '壁をすり抜ける');
  }
  window.ChakoCheat = {
    toggle: function () {
      if (box) return close();
      if (!inGame()) return;  // タイトル画面などでは開かない
      patch();
      msg = ''; page = null;
      box = el(document.body, 'div', '', 'position:fixed;top:5%;bottom:5%;left:20%;right:20%;overflow-y:auto;' +
        'z-index:9999;padding:12px;background:rgba(10,10,30,.93);color:#fff;border-radius:10px;font:16px sans-serif;touch-action:pan-y');
      // メニューを触った操作がゲームに伝わらないようにする
      ['touchstart', 'touchmove', 'touchend', 'touchcancel', 'mousedown', 'mouseup', 'pointerdown', 'pointerup', 'wheel']
        .forEach(function (t) { box.addEventListener(t, function (e) { e.stopPropagation(); }, { passive: true }); });
      draw();
    }
  };
})();
