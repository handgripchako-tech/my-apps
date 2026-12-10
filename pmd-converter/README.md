# pmd-converter (試作)

ゲーム音源(NSFなど)を PMD の .M に変換する。曲データはこのリポジトリに入れない。

## 手順 (作業用フォルダで実行)
    gcc -O2 -w -o nsf2wav nsf2wav.c
    LOG=1 ./nsf2wav song.nsf <曲番号-1> 190 t6.wav 2>t6.log
    python3 mkm.py      # TENCHI06.M (途中で TENCHI06.MML / preview.wav も出る)
    S=<98fmplayer の clone 先 (github.com/myon98/98fmplayer)>
    gcc -O2 -w -I$S -o play play.c $S/fmdriver/{fmdriver_common,fmdriver_pmd,ppz8}.c \
      $S/libopna/{opna,opnaadpcm,opnadrum,opnafm,opnassg,opnassg-sinc-c,opnatimer}.c -lm
    ./play > ticks.txt && python3 cmp.py   # m.raw = 再生音 (s16le 55467Hz 2ch)

## 現状
- 「天地を喰らうII」6曲目で、A/G/H の音程が全ティック一致
- まだ曲固定の値: テンポ (F16)、ループ (LOOP/LOOP_AT/END)、TimerB、ファイル名
- 割り当て: 矩形波=SSG G,H / 三角波=FM A / ノイズ=SSG I のノイズ (ROM不要)
- .M のオクターブ: FM は midi//12-1、SSG は midi//12-2 (MML版は未コンパイルで、オクターブがずれる可能性あり)
- ドラムは SSG ノイズ。OPNA リズムは音源データのない再生ソフトで無音になるため使わない

## 次
テンポとループの自動検出 → 任意の曲を指定して変換 → アプリ化 → PSF 読み込み、NSF/PSF 書き出し
