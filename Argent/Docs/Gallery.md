# 作例の作成と確認

`Index.html` とその隣のフォルダを一緒に置いてください。ネット接続は不要です。静止画の左右キー、Mac と実機の切り替え、光学実験の境界線、映像の再生を使えます。

- **Argent-Viewer.zip** は閲覧用です。Mac の縮小版 JPEG、iPhone の実機出力、1080p の映像を収めます。原寸 PNG、線形 OpenEXR、4K 映像と編集用 ProRes は元の作品フォルダにあります。
- **Argent-Source.zip** は最新のライブラリ、アプリ、コマンドライン、テスト、計測記録です。実写を入力に使わずレンダリングできます。
- **Argent-Captures.zip** は長時間の撮影を始めた時点で保管した作例ごとの Swift・Metal ソースです。対象ごとにビルドできるよう、必要なターゲットだけの SwiftPM 定義を添えました。各連番の撮影条件は同梱の `Argent.json` で確認できます。
- **Argent-Studio-macOS.zip** は Mac の実行用です。Apple Silicon、macOS 27、ローカル ad hoc 署名です。

## 1枚からギャラリーを作る

Python 3.11 以降と FFmpeg を使います。検査用に NumPy と Pillow を用意します。パッケージのルートから次のように実行します。

```sh
swift build -c release
mkdir -p Review
python3 Tools/portfolio.py Review/Gallery --only Dial
python3 Tools/gallery.py Review --available --mac-only
open Review/Index.html
```

`--available` は描画できた分だけ表示します。`--mac-only` は比較用の実機画像が手元にない場合に使います。元の作品フォルダには [実機試験](Measurements.md) で生成した18枚を `iPhone/desk.png` などの名前で収録しました。実機出力は元の計測条件、フレームと対応する記録です。再測定した数値でページを構成する場合は、[集計スクリプト](../Tools/timing.py)で作成した CSV を `Docs/Metrics/studio-motion.csv` と `Docs/Metrics/studio-stills.csv` に置きます。

## 全構図と光学実験

```sh
python3 Tools/portfolio.py Review/Gallery
swift build -c release --package-path Examples/Glass
swift build -c release --package-path Examples/Window
python3 Tools/portfolio.py Review/Light --glass
python3 Tools/portfolio.py Review/Light --rain
python3 Tools/verify_gallery.py Review/Gallery --table Review/Files.csv
python3 Tools/verify_gallery.py Review/Light --glass --table Review/Light.csv
python3 Tools/verify_gallery.py Review/Light --rain --table Review/Windows.csv
```

検査内容はファイル全体のデコード、解像度、伝達関数、透明度、EXR の各走査線の位置と長さ、有限値、最小値と最大値です。記録する SHA-256 は手元の同一ファイルを確認するための照合値です。

[実験用の箱との照合](Study/Physical/README.md)を行った場合は、作例の合成画像 `Matte.png`、`Mirror.png`、`Paint.png` と `CCD.csv`、`Regions.csv` を `Review/Bench/` に置くと、照合結果が追加されます。実写の TIFF は含めません。

## 4K と 1080p

```sh
.build/release/argent-film Frames/Argent --width 3840
.build/release/argent-film Frames/Night --night --width 3840

Examples/Window/.build/release/RainWindow --movie Frames/Rain --width 3840 --spp 528 --slices 11 --density 1.78
for film in Argent Night Rain; do
    python3 Tools/verify_frames.py "Frames/$film" --metrics "$film.csv"
    bash Tools/export.sh "Frames/$film" "Review/$film-4K.mp4"
    bash Tools/export.sh "Frames/$film" "Review/$film-4444.mov"
    bash Tools/export.sh "Frames/$film" "Review/$film-1080p.mp4" 1920
    python3 Tools/verify_movie.py "Frames/$film" "Review/$film-4K.mp4" Review/Quality
    python3 Tools/verify_movie.py "Frames/$film" "Review/$film-4444.mov" Review/Quality
    python3 Tools/verify_movie.py "Frames/$film" "Review/$film-1080p.mp4" Review/Quality --width 1920
done
```

連番の重複、欠落、寸法違い、空の画像、1行だけ不自然な値が続く箇所を調べます。細い水平の反射光も候補になるため、該当する画素は前後のフレームと一緒に確認します。

映像では sRGB から BT.709 へ伝達関数を変換します。H.264 と ProRes 4444 はともに毎秒24枚で音声なしです。ProRes は編集用の4:4:4映像で、元の連番は現像後の8ビット PNG です。高ビット深度の未現像データが必要な場合は静止画の OpenEXR を使ってください。

[映像の検査](../Tools/verify_movie.py)では全フレームのタイムスタンプを調べ、映像を sRGB に戻し、連番の RGB 値との間で PSNR と SSIM を算出します。1080p 版では連番も 1080p に縮小してから比較します。この検査の対象はエンコードによる変化です。実写に見える度合いは判定しません。

## 閲覧用の書き出しとテスト

```sh
python3 Tools/gallery.py Review --mac-only --compact Review/Argent-Viewer.zip
xcrun swiftc -parse-as-library -O Tools/check_gallery.swift -o .build/check-gallery
.build/check-gallery Review/Index.html .build/ReviewCheck
```

実機画像を揃えたら `--mac-only` を外します。テストは macOS の WebKit で、1440、390、320 画素幅のレイアウトを開き、画像の切り替え、比較スライダー、映像の読み込みを確認します。iPhone 上の Safari を操作した試験とは別です。

## 作例と最新版の差

同じフレーム番号で再計算しても、後の形状・材質・交差処理の変更により画素値が変わります。[試写の比較記録](Proof.csv)では、各カットの先頭・中央・末尾を 512 × 288、48 spp で選びました。撮影用ソースから別にビルドした実行ファイルで、本編と夜の窓の2作品・計27枚の PNG は撮影時の実行ファイルの結果とバイト単位で一致しました。最新版との平均絶対差の最大値は8ビットの色成分で0.269でした。

静止画では柑橘と夜景を 720 × 480、64 spp で検査しました。撮影用ソースからのビルドで PNG と OpenEXR はともにバイト単位で一致しました。集光計算を使うプリズムの分散なしの試写では 864 × 576、192 spp で色成分の最大差が2でした。雨の動画についても、384 × 216、528 spp、時分割数11で35番のフレームを検査し、撮影時と同じ PNG になることを確認しました。別の OS や GPU、全解像度での完全一致は保証しません。
