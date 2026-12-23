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
  // ---------- 右上の「オート」ボタン: 戦闘を自動で進める。もう一度押すか戦闘終了で解除 ----------
  var auto = false, mark = null, installed = false;
  function setAuto(v) {
    auto = v;
    if (v && !mark) {
      mark = el(document.body, 'div', 'オート中', 'position:fixed;top:8px;left:50%;transform:translateX(-50%);' +
        'z-index:9998;padding:4px 12px;background:rgba(0,0,0,.6);color:#ff9;border-radius:6px;font:14px sans-serif;pointer-events:none');
    } else if (!v && mark) { mark.remove(); mark = null; }
  }
  function installAuto() {
    if (installed) return;
    installed = true;
    var isAuto = Game_BattlerBase.prototype.isAutoBattle;
    Game_BattlerBase.prototype.isAutoBattle = function () {
      return (auto && !!this.isActor && this.isActor()) || isAuto.call(this);
    };
    // オート中はスキルを使わず、通常攻撃だけ（相手はランダム）
    var make = Game_Actor.prototype.makeAutoBattleActions;
    Game_Actor.prototype.makeAutoBattleActions = function () {
      if (!auto) return make.apply(this, arguments);
      for (var i = 0; i < this.numActions(); i++) this.action(i).setAttack();
      this.setActionState('waiting');
    };
    var end = BattleManager.endBattle;
    BattleManager.endBattle = function () { setAuto(false); return end.apply(this, arguments); };
    var update = Scene_Battle.prototype.update;
    Scene_Battle.prototype.update = function () {
      // コマンド入力の途中で押されたときは、残りの入力を1コマずつ自動で済ませる
      var party = this._partyCommandWindow, actor = this._actorCommandWindow;
      if (auto && BattleManager.isInputting()) {
        if (party && party.active) {
          party.deactivate(); this.commandFight();
        } else if (actor && actor.active && BattleManager.actor()) {
          BattleManager.actor().makeActions(); actor.deactivate(); this.selectNextCommand();
        }
      }
      update.call(this);
    };
  }
  // 戦闘の画面がすでに作られていても効くように、読み込まれしだい入れる
  var wait = setInterval(function () {
    if (typeof Scene_Battle === 'undefined' || typeof BattleManager === 'undefined') return;
    clearInterval(wait);
    installAuto();
  }, 200);

  window.ChakoCheat = {
    // 左上の Q / W ボタン（分類やキャラの切り替え）
    key: function (name) {
      if (!window.Input && typeof Input === 'undefined') return;
      Input._currentState[name] = true;
      setTimeout(function () { Input._currentState[name] = false; }, 100);
    },
    auto: function () {
      if (installed && inGame() && $gameParty.inBattle()) setAuto(!auto);
    },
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
