# レンズと撮影

`Camera` は画角と姿勢、`Lens` は焦点距離と絞り、`Shutter` は一枚を露光する時間を担当します。距離はメートル、焦点距離とフィルムゲートの長辺はミリメートルです。

## 35mmレンズで2m先の被写体にピントを合わせる

```swift
import MetalRenderer

let camera = Camera(position: [0, 1.5, 2], target: [0, 1.5, 0])
let lens = Lens(focalLength: 35, fNumber: 2.8, focusDistance: 2)
let framed = try lens.frame(camera, aspectRatio: 16.0 / 9.0)
let renderer = try Renderer(quality: .high)
renderer.filmResponse = .cinema
let capture = try renderer.makePathTracer(
    scene, camera: framed, width: 1920, height: 1080,
    settings: lens.applying(to: TraceSettings(maxDepth: 8)))
try capture.refine(samples: 128)
let image = try capture.snapshot()
```

- ゲートの長辺は既定36 mmです。画角は縦横比に合わせて短辺をクロップし、近距離では薄レンズの像距離を考慮します。カメラ位置を変えない場合、焦点距離を変えると写る範囲が変わります。背景との遠近感は視点の位置によって変わります。
- 入射瞳の半径は焦点距離÷F値÷2です。レンズ面上の円盤をサンプリングし、焦点面を通る光線を追跡します。絞りと露光時間を変えても平均光量を保つ設定です。実際の撮影で絞りやシャッター速度に合わせて露出を補う場合に相当し、ISO感度や特定の実レンズの収差は再現していません。
- CLIの `--distance` は注視点を固定してカメラを前後させます。`--focus` はピントを合わせる軸方向の距離です。`--lens` は画角と絞りを決め、`--fov` や従来の `--aperture` と排他です。ラスタとライブRTはこのうち画角を反映し、絞りによるぼけは静止画と露光積算で評価します。

## 露光中の動き

[ExposureRenderer](../Sources/MetalRenderer/ExposureRenderer.swift) に時刻ごとのシーンと姿勢を返します。最初にメッシュを構築し、露光中は同じバッファを使って各インスタンスの加速構造を更新します。モデル数、メッシュ、インスタンスの配列、テクスチャ、光源数は同じショット内では固定です。

```swift
import MetalRenderer
import LandscapeScenes

let renderer = try Renderer(quality: .high)
renderer.filmResponse = .cinema
var world = try Landscape.impact.makeWorld(using: renderer.loader, quality: .high)
let camera = world.camera
var end = camera
end.position.x -= 0.6
let move = CameraMove(from: camera, to: end, duration: 4, handheld: 0.32)
let shutter = Shutter(frameRate: 24, angle: 180)
let film = try renderer.makeExposureRenderer(
    world.scene, camera: camera, width: 1920, height: 1080)
try film.expose(center: 1.33, shutter: shutter, intervals: 24, samplesPerInterval: 8) { t in
    let focus = Lens.focus(from: 11, to: 14, fraction: t / 4)
    let glass = Lens(focalLength: 85, fNumber: 2.8, focusDistance: focus)
    return ExposureSample(scene: world.scene(at: t), camera: move.camera(at: t), time: t, lens: glass)
}
let image = try film.snapshot()
```

24 fps・180°では、フレーム中心から前後に各1/96秒、合計1/48秒を露光します。光を均等な時間区間に分けて加算し、最後に1回だけ表示変換します。時間に偏りが出るため適応停止は使えません。被写体が速い場合は `intervals` を増やします。`CameraMove` は始点と終点で速度と加速度がゼロになる5次曲線で、手持ちの揺れは実時間に対する並進と回転で重ねます。ピントの移動は距離の逆数で補間します。被写体の運動はシーン側で与えます。

| 瞬間露光、0° | 1/48秒、180° |
| --- | --- |
| [![瞬間露光](../Previews/shutter-0/impact-motion-192.png)](../Previews/shutter-0/impact-motion-192.png) | [![180度](../Previews/shutter-180/impact-motion-192.png)](../Previews/shutter-180/impact-motion-192.png) |

両方とも時刻1.33秒、85 mm、F2.8、192 spp、粒状感0です。比較用コマンドは [render-previews.sh](../Benchmarks/render-previews.sh) にあります。

## 光と色

衝突と天球儀では、複数の矩形光源を使っています。窓に相当する大きな光源で影の端を柔らかくし、反対側の細長い光源で輪郭や金属の映り込みを作ります。物体同士の遮蔽と反射は光線追跡で評価します。ラスタ表示の面光源は4点近似です。

[FilmResponse](../Sources/MetalRenderer/FilmResponse.swift) と [Film.h](../Sources/MetalRenderer/Shaders/Film.h) では線形HDRの輝度を複数の半径に広げます。レンズ周辺の光量低下、暗部と明部の色、彩度・コントラスト、ハイライトの圧縮、輝度に応じた単色粒子を最後に処理します。CLI・アプリ・動画は `.cinema` を既定とし、ライブラリの初期値は `nil` です。`--neutral` はこの追加処理を無効にします。どちらでも `linearPixels()`、PFM、OpenEXRは表示変換前です。

## 材質

- `Material(.skin)` はUV座標に追従する色むら、毛穴、細いしわと皮脂の粗さを持ちます。レイトレーシングでは最初に見えた肌の直射光の一部を、同じインスタンス上の近傍点から評価します。[Burleyの正規化拡散](https://blog.selfshadow.com/publications/s2015-shading-course/burley/s2015_pbs_disney_bsdf_notes.pdf#page=7) を参考にした接平面上の近似です。赤・緑・青それぞれの距離パラメータは1.45、0.61、0.32 mmです。ラスタでは波長別の回り込みを近似します。皮膚を層別に追跡する生体モデルではありません。
- `Mesh.fibers(count:length:rootWidth:seed:)` は三角形面積に比例して根を配置し、先が細くなる短い曲線状のリボンを生成します。両面材質で描いてください。[接写例](../Previews/skin-pt-384.png) は半径42 mmの球と18,000本の産毛です。人物そのものの識別試験はしていません。`--skin --model <path>` は読み込んだ全サブメッシュに肌を適用します。衣類などはSwift側で材質を個別に指定します。
- `Material(.satin)` はUVに沿って粗さを変える金属研磨面の近似です。

## 地表の素材

[Poly Haven のライセンス](https://polyhaven.com/license)に従い、以下のCC0素材だけをサンプル用の `LandscapeScenes` に同梱しました。[ファイルごとの出典とSHA-256](SurfaceAssets.json)で取得した原本を照合できます。

| 素材 | 作者 | 使用箇所 |
| --- | --- | --- |
| [Ganges River Pebbles](https://polyhaven.com/a/ganges_river_pebbles) | Amal Kumar | 砂利の反射色、法線、遮蔽・粗さ・金属度、変位 |
| [Grass Ground](https://polyhaven.com/a/grass_ground) | Charlotte Baglioni | 草原の地表の反射色 |

`DisplacementMap` は上から下に並んだ標本配列、または8ビット単色のローカル画像から読み込みます。UV原点を左下とし、繰り返し境界で双線形補間します。砂利ではおよそ2.16 mごとの走査データで実際の三角形を変位させます。写真を背景として貼る処理はありません。
