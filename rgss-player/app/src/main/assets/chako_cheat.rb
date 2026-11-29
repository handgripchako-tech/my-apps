# chako_cheat.rb  （ツクールプレーヤーが毎回置く）
# 画面右上の「チート」ボタン（パッドの SELECT）でチートメニューを開く。VX / VX Ace 両対応。

module ChakoCheat
  ROWS = 10
  @busy = false
  @nodmg = false
  @tick = 0

  class << self
    attr_accessor :nodmg

    # 毎フレーム呼ばれる
    def check
      return if @busy
      @tick += 1
      keep_full if @nodmg && @tick % 10 == 0
      pressed = begin
        Input::Controller.triggerex?(4) # BACK = SELECT
      rescue StandardError
        false
      end
      return unless pressed
      return unless in_game?
      @busy = true
      begin
        run_menu
      rescue StandardError => e
        print "[cheat] #{e.class}: #{e.message}\n"
      ensure
        @busy = false
      end
    end

    def in_game?
      defined?($game_party) && $game_party && defined?($data_items) && $data_items
    end

    def ace?
      defined?(RPG::BaseItem) ? true : false
    end

    # ---------- チートの中身 ----------
    def members
      $game_party.members
    end

    def mhp(a); a.respond_to?(:mhp) ? a.mhp : a.maxhp; end
    def mmp(a); a.respond_to?(:mmp) ? a.mmp : a.maxmp; end

    def keep_full
      return unless in_game?
      members.each do |a|
        next if a.respond_to?(:dead?) && a.dead?
        a.hp = mhp(a)
        a.mp = mmp(a)
      end
    rescue StandardError
      nil
    end

    def gold(n)
      $game_party.gain_gold(n)
      "#{n}G 手に入れました"
    end

    def heal
      members.each { |a| a.recover_all }
      "全員回復しました"
    end

    def level_up(n)
      members.each do |a|
        max = a.respond_to?(:max_level) ? a.max_level : 99
        a.change_level([a.level + n, max].min, false)
      end
      "全員のレベルを #{n} 上げました"
    end

    def power_up
      members.each do |a|
        if a.respond_to?(:add_param) # Ace
          a.add_param(0, 100)
          a.add_param(1, 50)
          (2..7).each { |i| a.add_param(i, 10) }
        else # VX
          a.maxhp += 100
          a.maxmp += 50
          a.atk += 10
          a.def += 10
          a.spi += 10
          a.agi += 10
        end
      end
      "全員の能力を上げました"
    end

    def item_list(kind)
      data = case kind
             when 0 then $data_items
             when 1 then $data_weapons
             else $data_armors
             end
      (data || []).compact.select { |it| it.name && !it.name.empty? }
    end

    # ---------- 画面 ----------
    def sound(name)
      Sound.send(name)
    rescue StandardError
      nil
    end

    def wait_frame
      Graphics.chako_update_orig
      Input.update
    end

    def make_window
      w = Window.new
      w.x = 32
      w.y = 24
      w.width = Graphics.width - 64
      w.height = Graphics.height - 48
      w.z = 9999
      w.windowskin = begin
        Cache.system("Window")
      rescue StandardError
        Bitmap.new("Graphics/System/Window") rescue nil
      end
      pad = w.respond_to?(:padding) ? w.padding : 16
      w.contents = Bitmap.new(w.width - pad * 2, w.height - pad * 2)
      w.back_opacity = 230
      w
    end

    # 一覧を出して選ばせる。選んだ番号（キャンセルは nil）を返す。
    # rows は文字列の配列、title は上の行、extra は左右キーで変える値（nil なら無し）
    def choose(w, title, rows, index = 0, &on_lr)
      top = 0
      loop do
        index = 0 if index >= rows.size
        top = index if index < top
        top = index - ROWS + 1 if index >= top + ROWS
        c = w.contents
        c.clear
        lh = 24
        c.font.color = Color.new(255, 255, 160)
        c.draw_text(4, 0, c.width - 8, lh, title.respond_to?(:call) ? title.call : title)
        c.font.color = Color.new(255, 255, 255)
        rows[top, ROWS].each_with_index do |r, i|
          c.draw_text(12, lh * (i + 1) + 4, c.width - 24, lh, r.respond_to?(:call) ? r.call : r)
        end
        if rows.size > ROWS
          c.draw_text(0, lh * (ROWS + 1) + 4, c.width - 4, lh, "#{index + 1}/#{rows.size}", 2)
        end
        w.cursor_rect.set(4, lh * (index - top + 1) + 4, c.width - 8, lh)
        loop do
          wait_frame
          if Input.repeat?(Input::DOWN)
            index = (index + 1) % rows.size
            sound(:play_cursor)
            break
          elsif Input.repeat?(Input::UP)
            index = (index - 1) % rows.size
            sound(:play_cursor)
            break
          elsif Input.repeat?(Input::RIGHT) || Input.repeat?(Input::LEFT)
            if on_lr
              on_lr.call(Input.repeat?(Input::RIGHT) ? 1 : -1)
              sound(:play_cursor)
            elsif rows.size > ROWS
              step = Input.repeat?(Input::RIGHT) ? ROWS : -ROWS
              index = [[index + step, 0].max, rows.size - 1].min
              sound(:play_cursor)
            end
            break
          elsif Input.trigger?(Input::C)
            sound(:play_decision)
            return index
          elsif Input.trigger?(Input::B) || Input::Controller.triggerex?(4)
            sound(:play_cancel)
            return nil
          end
        end
      end
    end

    def run_menu
      w = make_window
      msg = "チートメニュー（キャンセルで閉じる）"
      menu = [
        ["お金 +1万", -> { gold(10_000) }],
        ["お金 +10万", -> { gold(100_000) }],
        ["アイテムを手に入れる", -> { item_menu(w) }],
        ["武器を手に入れる", -> { item_menu(w, 1) }],
        ["防具を手に入れる", -> { item_menu(w, 2) }],
        ["全員回復", -> { heal }],
        ["全員レベル +1", -> { level_up(1) }],
        ["全員レベル +10", -> { level_up(10) }],
        ["全員の能力アップ", -> { power_up }],
        [-> { "HP/MP が減らない: #{@nodmg ? 'ON' : 'OFF'}" },
         -> { @nodmg = !@nodmg; keep_full if @nodmg; "HP/MP が減らない: #{@nodmg ? 'ON' : 'OFF'}" }],
      ]
      idx = 0
      loop do
        title = -> { "#{msg}  所持金 #{$game_party.gold}G" }
        idx = choose(w, title, menu.map(&:first), idx)
        break if idx.nil?
        r = menu[idx][1].call
        msg = r if r.is_a?(String)
      end
    ensure
      if w
        w.contents.dispose if w.contents
        w.dispose
      end
      # 閉じたときのボタンがゲームに伝わらないように、離すまで待つ
      20.times do
        wait_frame
        break unless Input.press?(Input::C) || Input.press?(Input::B)
      end
    end

    def item_menu(w, kind = 0)
      list = item_list(kind)
      return "（ありません）" if list.empty?
      amounts = [1, 10, 99]
      ai = 0
      idx = 0
      got = nil
      loop do
        title = -> { "#{got || '決定で入手'}  個数 ←#{amounts[ai]}→" }
        rows = list.map do |it|
          -> { "#{it.name}  （#{$game_party.item_number(it)}）" }
        end
        idx = choose(w, title, rows, idx) { |d| ai = (ai + d) % amounts.size }
        return nil if idx.nil?
        it = list[idx]
        $game_party.gain_item(it, amounts[ai])
        got = "#{it.name} を #{amounts[ai]} 個"
      end
    end
  end
end

module Graphics
  class << self
    alias_method :chako_update_orig, :update unless method_defined?(:chako_update_orig)
    def update(*a)
      chako_update_orig(*a)
      ChakoCheat.check
    end
  end
end
