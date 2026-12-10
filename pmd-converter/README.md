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

## かんたん変換 (任意の曲)
    python3 convert.py song.nsf <曲番号> out.M    # 曲番号は1から。out.wav に元の音も出る
出力名を `.mid` にすると GS 音源向け MIDI (nsf2mid.py、矩形波=Square、三角波=Sine Wave、ループは1回分 + loopStart/loopEnd マーカー、ノイズはGMドラム)。
ループは loopfind.py がログから自動検出 (単体: `python3 loopfind.py d.log`)。
テンポの端数による周回ごとの±1フレームの揺れは許容。「天地を喰らうII」で 1〜10曲目のループ検出を確認
(6曲目は 370 / 1473。.M の A/B/C の音程は NES と全ティック一致)。
バンク切り替え / 拡張音源の NSF は未対応。

## MIDI -> NSF
    python3 mid2nsf.py in.mid out.nsf [--p1 CH] [--p2 CH] [--tri CH]
矩形波2 + 三角波 + ノイズ。指定なしは一番低いパート=三角波、高い順に矩形波1/2。
和音は上の音(三角波は下の音)だけ。DPCM とピッチベンドは未対応。32KB まで。
6曲目を MIDI にして NSF に戻し、nsf2wav で音程の食い違いが無いことを確認 (実機/他プレーヤーは未確認)。

## 現行版: nsf2m.py (v3)
    python3 nsf2m.py d.log <イントロのフレーム数> <ループのフレーム数> out.M
    # d.log は nsf2wav の LOG=1 出力 (末尾 2 列が矩形波の duty)。6曲目は 369 1473
ループ長は `python3 nsf2m.py d.log auto out.M` でも自動。
1フレーム=1ティックで音量・duty を保持。FM A=三角波, B/C=矩形波, SSG I=ノイズ。
conv.py / mk.py / mml.py / mkm.py は旧版 (強弱が失われる)。

## 旧版のメモ
- 「天地を喰らうII」6曲目で、A/G/H の音程が全ティック一致
- まだ曲固定の値: テンポ (F16)、ループ (LOOP/LOOP_AT/END)、TimerB、ファイル名
- 割り当て: 矩形波=SSG G,H / 三角波=FM A / ノイズ=SSG I のノイズ (ROM不要)
- .M のオクターブ: FM は midi//12-1、SSG は midi//12-2 (MML版は未コンパイルで、オクターブがずれる可能性あり)
- ドラムは SSG ノイズ。OPNA リズムは音源データのない再生ソフトで無音になるため使わない

## 次
v3 / MIDI の聴き比べ → アプリ化 → PSF 読み込み、NSF/PSF 書き出し
