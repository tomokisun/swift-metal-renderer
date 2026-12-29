# Argent

Swift 6.4 と Metal で書いた、macOS 27・iOS 27 向けの 3D パストレーサーです。カメラのネジや刻印、ミルクの流れ、柑橘の房、雨粒に映る街まで、形状・材質・光源をコードで生成します。

レンダリングに写真、外部テクスチャ、HDRI、スキャン、学習済みモデルを使いません。アプリのアイコンも同じエンジンで描いています。実写との比較用の写真は評価専用です。

## まず一枚描く

Apple の Metal レイトレーシングに対応した Mac と Xcode 27 系を使います。このフォルダで実行してください。

```sh
swift run -c release argent morning --width 1920 --height 1080 --spp 256 --pilot 32 --out Example/Morning.png --exr
open Example/Morning.png
```

`Morning.png` は sRGB、`Morning.exr` は表示用の平滑化・露出・粒状感を加える前の線形 RGB です。CLI は SwiftPM が同梱する Metal ソースをコンパイルします。アプリの標準経路は Xcode のビルド時にコンパイルします。分散や集光の追加経路は利用時にコンパイルします。

## 画面で操作する

[Argent.xcodeproj](Argent.xcodeproj) を開き、スキーム **ArgentStudio**、実行先 **My Mac** または対応 iPhone を選びます。iPhone へビルドするときは Signing & Capabilities で自分のチームを設定してください。既存のプロジェクトをそのまま使えます。再生成する場合は `xcodegen generate` を実行します。

| 操作 | 効果 |
| --- | --- |
| 上部の ARGENT メニュー、下の構図一覧 | 撮影11構図と光学実験7構図を切り替えます。狭い画面では一覧を横に送れます。 |
| ドラッグ | 被写体の周囲を回ります。 |
| ピンチ、Mac のスクロール | 焦点距離を変えます。 |
| タップまたはクリック | その付近の最初の交点から合焦距離を決めます。 |
| 撮影設定 | 光の向き、焦点距離、絞り、ピント、現像、積算数、反射色や法線などの確認表示を選べます。 |
| サンプル数のボタン | 途中で積算を停止・再開します。目標に達すると自動停止します。 |
| 書き出し | 表示中の PNG を保存するか、現在の構図を高精細な形状で長辺 3840 px に描き直します。PNG と線形 OpenEXR に対応します。 |

Mac では左右矢印で構図を切り替え、R で構図をリセット、I で設定、H で全画面表示、スペースで積算を停止・再開できます。高精細書き出し中は Esc で中止できます。

操作中は少ない画素に光線を飛ばし、直前の視点と照合してノイズを減らします。操作が止まったら表示解像度で新たに積算します。操作中の履歴は保存用の高精細画像には入りません。

### ガラスと光を試す

「ARGENT」の「光学実験」で、プリズム・グラス・水・紅茶・氷と紅茶・氷の接写・雨の窓を選べます。

- プリズムで「撮影設定」を開き「被写体の分散」を切ると、虹が白い筋に戻ります。
- グラスの中身を変更すると、目の位置、合焦距離、現像設定を維持して、光の通り道を再計算します。
- 「光源側からも集光を計算」は、面光源側からガラス経由の光を机の上に記録する設定です。オフのときは必要な経路に偶然出会うまで時間がかかるため、少ないサンプルで影が暗くなる場合があります。

[光学実験の実装と再現方法](Docs/LightPaths.md) を参照してください。コマンドラインでも確認できます。

```sh
swift run --package-path Examples/Glass -c release Glass Example/Prism.png --shot prism --exr
swift run --package-path Examples/Glass -c release Glass Example/Water.png --shot water --spp 512
```

### 雨の窓

[雨粒の形状と動き](Docs/Rain.md) は、ガラスの接触線と水滴の圧力を扱う `RainScene` モジュールの作例です。Studio では時間帯、水滴の量、雨粒が流れ落ちる時点を選べます。[別のコマンド](Examples/Window/Sources/RainWindow)から静止画と4秒間の映像も作れます。

```sh
swift run --package-path Examples/Window -c release RainWindow Example/Rain.png --seed 52 --density 1.79 --stop 5.6 --ev -1.1 --adaptive-filter
```

## 構図と光源

| コマンドの第1引数 | 被写体 |
| --- | --- |
| `desk` / `rangefinder` | フィルムを置いた木の机、カメラ単体 |
| `front` / `mechanism` | 多層レンズ、シャッター速度ダイヤルの接写 |
| `porcelain` / `crema` | 釉薬を掛けた器、コーヒーの液面 |
| `morning` | カメラと飲み物を同じ照明で撮影 |
| `citrus` | ミカンの葉、水滴、果肉、木のまな板 |
| `catalogue` / `bistro` | 白い撮影台、窓に面したカフェ |
| `night` | 6枚の撮影レンズを通した夜の窓辺 |
| `test` / `emblem` | 材質の校正用シーン、アプリ用の絞り羽根 |

光源は `--light window`、`warm`、`cool`、`studio`、`dusk` から選べます。`--light` を省くと構図ごとの初期照明を使います。以下はビルド済みの実行ファイルを使う例です。

```sh
swift build -c release

# 白い磁器を窓辺で撮影。1回の露光から2種類の現像結果を保存
.build/release/argent bistro --process bayer --paired --focal 50 --stop 7.1 --spp 512 --out Example/Cup.png

# 被写界深度とラックフォーカスを1枚に積分
.build/release/argent desk --focus 394 --end-focus 440 --end-eye 157,187,408 --duration 0.04 --spp 384 --out Example/Focus.png

# タイルごとにパスを追跡し、画像全体に光学処理を適用
.build/release/argent citrus --width 3840 --height 2560 --spp 256 --tile 768 --float-exr --out Example/Citrus.png

# 材質や法線を個別に検査
.build/release/argent front --inspect --iris 0.28 --spp 128 --out Example/Glass.png
.build/release/argent --help
```

- 距離は mm、角度は度、時間は秒です。`--stop 0` でピンホールになります。露出補正は絞りと独立しています。
- `--spp` は画素あたりのサンプル数です。`--pilot 32` を指定すると予備露光を含む平均予算です。最終画像に予備露光は加えません。
- `--tile N` は均一サンプリング用です。全体用の現像バッファは確保するため、必要なメモリ量は解像度にも依存します。
- `--limit 0` で光路ごとの輝度制限を解除できます。既定の上限 60 はまれに現れる明るすぎる点を抑えますが、推定値にも影響します。
- `--lite` は軽量な形状と確率的なガラスの分岐を使います。`--no-filter` と `--iso 0` で平滑化と粒状感を切れます。

- [撮影レンズ](Docs/Optics.md) は `--objective thin`（薄レンズ）、`standard`（6枚・標準）、`macro`（6枚・接写）、`wide`（8枚・広角）から選択します。開放値はそれぞれの設計に従います。光学モデルの例は `swift run -c release argent night --spp 512 --pilot 56 --out Night.png` です。

## ライブラリとして使う

SwiftPM のローカルパッケージにこのディレクトリを追加します。`Argent` が汎用エンジン、`Workshop` が撮影・ガラスの作例、`RainScene` が雨の窓です。[独立したサンプル](Examples/Studio/Sources/MyStudio/main.swift) は `Argent` だけに依存します。

```sh
swift run --package-path Examples/Studio -c release MyStudio Example/Client
```

```swift
import Argent
import Foundation

var stage = Stage()
let brass = stage.register(Substance(.turned, [0.75, 0.44, 0.15], roughness: 0.26, metal: 0.94))
let floor = stage.register(Substance(.slate, [0.12, 0.14, 0.16]))
try stage.place(.plane(width: 1400, depth: 1400), surface: floor)
try stage.place(.box(size: [60, 46, 42], bevel: 4), surface: brass, at: [0, 23, 0])
stage.ambient = [0.06, 0.065, 0.08]
stage.panels = [
    Panel(center: [-95, 150, 54], horizontal: [86, 0, 0], vertical: [0, 0, 74],
          radiance: [7.2, 6.85, 6.43], feather: 0.14)
]
let model = try Engine().prepare(stage)
let lens = Camera(eye: [72, 94, 211], aim: [0, 23, 0], focalMM: 55, fStop: 9)
let film = try model.camera(lens, size: RenderSize(1440, 960))
try film.expose(samples: 256)
try film.savePNG(URL(filePath: "Brass.png"))
```

同じ `Model` を別の画角から何度でも撮影できます。進行中の `Sensor` はひとつの直列処理から使い、視点や乱数のシードを変えるときは `reset` を呼び出してください。長時間かかる `photograph` は UI のメインスレッドから切り離してください。

## 映像

```sh
# 各カットの先頭・中央・末尾だけを試写
.build/release/argent-film Example/Proof --proof --width 960 --spp 32

# 3840 × 2160、毎秒24枚、全624枚。出力には時間がかかります
.build/release/argent-film Example/Frames --width 3840
bash Tools/export.sh Example/Frames Example/Argent-4K.mp4
bash Tools/export.sh Example/Frames Example/Argent-4444.mov

# 6枚レンズで手前の鏡筒から奥のボディへピントを送る、独立した5秒間
.build/release/argent-film Example/NightFrames --night --width 3840
bash Tools/export.sh Example/NightFrames Example/Night-4K.mp4
```

各フレームでレンズ位置、向き、合焦距離、シャッター区間を変えて光線を再計算します。本編は全8カット26秒、夜の窓は別の5秒、雨の窓は別の4秒です。いずれも音声はありません。`--take 1` で最初のカットだけを選べます。範囲は `--first 0 --last 83` のように両端を含めて指定します。設定を記録した `Argent.json` と連番のファイルがあれば同じ条件で再開します。シーンやシェーダー自体を変えたら別の出力先を使ってください。

動画のパッケージ化には FFmpeg と Python 3 を使います。静止画と連番の描画に必要なのは Apple の開発環境だけです。[静止画の撮影条件](Tools/Portfolio.json) は `python3 Tools/portfolio.py Example/Gallery` で再現できます。

## 作例をまとめて確認する

[ローカルギャラリーの作り方](Docs/Gallery.md)に、静止画、映像、比較スライダー、閲覧用 ZIP の準備手順をまとめました。

## Mac 用ローカルビルド

```sh
bash Tools/package_mac.sh Example/LocalRelease
```

Apple Silicon 向けの ad hoc 署名を使います。Apple の公証を受けた配布ビルドではありません。

## 検証と限界

[レンズ断面と光路](Docs/Optics.md) · [実装と参考資料](Docs/Rendering.md) · [実機計測と数値検証](Docs/Measurements.md) · [実写との識別試験](Docs/Study/README.md) · [雨の窓の二択試験](Docs/Study/Rain/README.md) · [実物の箱と76波長で比較](Docs/Study/Physical/README.md)

```sh
MTL_DEBUG_LAYER=1 MTL_SHADER_VALIDATION=1 swift test -c release
```

一部の波長を積分する光学モデルや近似した表面下散乱を使うため、特定のカメラと完全に一致する保証はありません。機械判定では実写と区別できる差が残りました。実写の写真、評価モデル、過去のデモはレンダラーの依存関係に含めていません。
