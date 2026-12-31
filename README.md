# MetalRenderer

**新作 [Argent](Argent/README.md)** は、被写体の形状・材質・光をすべてコードで作った独立の Swift／Metal レンダラーです。[Xcode プロジェクト](Argent/Argent.xcodeproj)と[作例ギャラリー](Products/Argent/Index.html)から確認できます。

Swift 6.4 と Metal Shading Language で実装した、macOS 27・iOS 27 向けの 3D レンダラーです。Swift で構成した同じシーンを、ラスタライズ、ライブレイトレーシング、静止画のパストレーシングで描画できます。

![Swift と Metal で生成した雪山と雲海](Previews/alpine-pt-256.png)

## 実機と実写の検証

- [iPhone 15 Pro の計測](Benchmarks/Device/README.md) では、1280×720の通常描画が全7シーンで平均59.99fps、ライブRTはシーン別で23.97〜59.36fpsでした。
- [Rapier 3D f64との比較](Benchmarks/README.md#剛体シミュレーション)では、箱の積み上げと落下の5条件でSwiftが実機1.68〜7.33倍、M5 Maxで1.76〜7.50倍の処理速度でした。1ステップあたりの所要時間の中央値で比較しています。
- [実写との二択試験](Benchmarks/Perception/README.md)では、改良版の新しい20組のうち17組で参加者1名が実写を正しく選びました。実写と区別できない水準には達していません。

## まず描く

Metal 対応の Mac、Xcode 27 と Metal Toolchain を使います。パッケージにもビューアにも外部ライブラリの依存はありません。Xcode では [MetalRenderer.xcodeproj](MetalRenderer.xcodeproj) を開き、スキーム `Ridgeline`、実行先 `My Mac` を選んで ⌘R を押します。生成済みのプロジェクトが使えます。

ターミナルではプロジェクトのルートで実行します。画像は `renders/` に出力します。

```sh
swift run -c release render alpine --size 1920x1080
swift run -c release render cumulus --scatter neural --samples 96
swift run -c release render armillary --samples 256 --depth 9 --aperture 0.038 --focus 6.75 --exr
swift run -c release render impact --time 1.6 --live --scale 0.7 --depth 4
swift run -c release render gravel --lens 50 --f-stop 2.8 --focus 1.25 --samples 192
swift run -c release render impact --lens 85 --time 1.33 --fps 24 --shutter-angle 180 --intervals 24 --samples 192
swift run -c release render --skin --samples 192
swift run -c release render --help
```

| 描画方式 | API | 主な用途と条件 |
| --- | --- | --- |
| ラスタライズ | `Renderer.draw` / `render` / `snapshot` | 即時プレビュー、影、法線、深度、ワイヤーフレーム。シミュレータでも利用可能 |
| ラスタライズの平均 | `Renderer.makeGatheringSurface` / `snapshot(gathering:)` | 1枚を1〜64回描いて光を平均する。細い線、動き、ピント、影の縁を近似なしで描く |
| ライブ RT | `Renderer.makeLiveTracer` | 動く物体を含む光線追跡。MetalFX で時間方向のノイズ除去と拡大を行う。要 `supportsLiveTracing` |
| 静止画 RT | `Renderer.makePathTracer` | 複数回の反射と屈折、間接光、被写界深度、適応サンプリング、線形 HDR 出力。要 `supportsPathTracing` |

[レンズ、シャッター、手持ち撮影、色調整の使い方](Docs/Photography.md) と [25秒の撮影例](Examples/Film/README.md) も参照できます。

iOS シミュレータではラスタライズを使います。iPhone でのビルドには Xcode の Signing & Capabilities で開発チームを指定してください。対応 OS の指定に使う [PackageDescription の v27](https://docs.swift.org/main/documentation/packagedescription/supportedplatform/macosversion/v27/) に合わせ、マニフェストは Swift Tools 6.4 です。

## 他のアプリに組み込む

Xcode の Add Package Dependencies から Add Local でこのフォルダを追加し、アプリターゲットに **MetalRenderer** をリンクします。次の例はライブラリだけで球と床を作り、`CGImage` と OpenEXR を得ます。ファイルへの出力先は、呼び出し元が書き込めるディレクトリを指定してください。

```swift
import Foundation
import MetalRenderer

let renderer = try Renderer()
let ball = try renderer.makeModel(
    mesh: .sphere(radius: 0.8, segments: 96, rings: 48),
    material: Material(color: [0.72, 0.29, 0.08], roughness: 0.24, metallic: 0.87),
    instances: [Instance(position: [0, 0.8, 0])]
)
let floor = try renderer.makeModel(
    mesh: .heightField(size: [80, 80], columns: 1, rows: 1) { _, _ in 0 },
    material: Material(color: [0.23, 0.26, 0.31])
)
var scene = Scene(models: [floor, ball], sun: Sun(azimuth: 312, elevation: 28))
scene.clouds = CloudLayer(base: 1200, thickness: 900, coverage: 0.38)
let camera = Camera(position: [2.2, 1.55, 3.8], target: [0, 0.78, 0], fieldOfView: 32)
let image = try renderer.snapshot(scene, camera: camera, width: 960, height: 540)

if renderer.supportsPathTracing {
    let film = try renderer.makePathTracer(scene, camera: camera, width: 960, height: 540)
    try film.refine(samples: 32)
    try film.writeEXR(to: URL(fileURLWithPath: "frame.exr"))
}
```

自分のモデルを使う場合は、`Mesh(vertices:indices:)` に三角形を渡すか、ローカルファイルを読み込めます。

```swift
let asset = try renderer.loader.loadAsset(at: modelURL)
let view = asset.camera(aspectRatio: 16.0 / 9)
let light = Sun(shadowCenter: asset.center, shadowRadius: asset.radius * 1.2)
var stage = Scene(models: asset.models, sun: light, haze: 0)
stage.environmentMap = try renderer.loader.loadEnvironment(at: panoramaURL)
let frame = try renderer.snapshot(stage, camera: view, width: 1920, height: 1080)
```

常時描画では `MTKView` の `device` をレンダラーと共有し、`colorPixelFormat` を `.bgra8Unorm_srgb` にします。描画ごとの同期読み戻しは不要です。

```swift
if let drawable = view.currentDrawable {
    try renderer.draw(scene, camera: camera, time: elapsedSeconds, to: drawable)
}
```

## レンダラーの構成

| 名前 | 役割 |
| --- | --- |
| [MetalRenderer](Sources/MetalRenderer) | 形状、カメラ、材質、ライティング、雲、水面、Metal の描画経路と画像出力 |
| [RigidDynamics](Sources/RigidDynamics) | 独立して使える倍精度の剛体シミュレーション |
| [LandscapeScenes](Sources/LandscapeScenes) | コードで組み立てた検証用の7シーン。物理と描画の接続例を含む |
| [Viewer](Viewer) / [render](Sources/RenderCLI) | 対話式ビューアとオフスクリーン描画用の CLI |
| [Film](Examples/Film/README.md) | レンダラーをローカル依存にして動画を書き出す別パッケージの例 |
| [CloudTrainer](Sources/CloudTrainer) | 雲の多重散乱を学習・検証する任意のオフラインツール |
| [Benchmarks](Benchmarks) | Blender Cycles と Rapier との比較用コード。アプリとレンダラーの依存関係には含まれない |

詳細は [描画 API と制約](Docs/Rendering.md)、[ニューラル雲の学習と検証](Docs/NeuralClouds.md)、[実測値と比較条件](Benchmarks/README.md)、[調査した技術と採用範囲](Docs/References.md) にまとめました。

## 出力例

すべてこのレンダラーが描画した静止画です。草原と砂利は [Poly Haven のCC0地表素材](Docs/Photography.md#地表の素材) を使用しています。識別試験の写真と機械判定モデルはレンダラーに含みません。

| 積雲の多重散乱 | 浅瀬の反射と屈折 |
| --- | --- |
| [![積雲](Previews/cumulus-pt-96.png)](Previews/cumulus-pt-96.png) | [![浅瀬](Previews/lagoon-pt-192.png)](Previews/lagoon-pt-192.png) |
| 金属と面光源 | 砂礫と被写界深度 |
| [![天球儀](Previews/armillary-pt-512.png)](Previews/armillary-pt-512.png) | [![砂礫](Previews/gravel-pt-384.png)](Previews/gravel-pt-384.png) |
| 風に揺れる草 | 剛体衝突 |
| [![草原](Previews/meadow-pt-128.png)](Previews/meadow-pt-128.png) | [![衝突](Previews/impact-pt-256.png)](Previews/impact-pt-256.png) |

ビューアではドラッグで視点を動かします。ピンチとホイールは標準では画角を、焦点距離を指定したときは被写体との距離を変更します。タップまたはクリックでパネルを隠し、もう一度押すと戻ります。設定で太陽高度、方位、露出、雲の散乱、焦点距離、手持ちの揺れ、フィルム調を変更できます。静止画RTでレンズを選ぶと、絞りとピントも操作できます。

| キー | 動作 |
| --- | --- |
| ← / → | 作例を切り替える |
| W A S D | 水平移動 |
| Space | 再生 / 一時停止 |
| R / I / H | 初期状態 / 設定 / 操作パネル |
| L / T | ライブ RT / 静止画 RT の切り替え。対応 GPU のみ |
| Esc | 設定を閉じ、操作パネルを表示 |

## 再現

```sh
MTL_DEBUG_LAYER=1 MTL_SHADER_VALIDATION=1 swift test -c release
swift run -c release CloudTrainer --validate
Examples/render-previews.sh
```

[koher さんの作例](https://x.com/koher/status/2136308081277772226) と [Swift・Metal だけで構成する方針](https://x.com/koher/status/2130100636310192505) を参考にしました。雲の照明は [Kyle McDonald 氏の Neural Clouds](https://kylemcdonald.github.io/neural-clouds/) を参考に、独自の雲密度で学習しました。

## ライセンス

[MIT License](LICENSE) です。`Sources/LandscapeScenes/Surfaces/` の表面素材は Poly Haven の CC0 素材で、[出典の一覧](Docs/SurfaceAssets.json)にまとめています。
