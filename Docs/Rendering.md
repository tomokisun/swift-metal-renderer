# Swift からレンダラーを使う

[最小の例](../README.md#他のアプリに組み込む) では `MetalRenderer` だけを import します。標準の座標系は右手系で、上が +Y、カメラの正面がローカルの −Z です。長さは標準でメートル、時間は秒、カメラの垂直画角と太陽角度は度で指定します。四元数を作るときの角度はラジアンです。

## フレームの組み立て

1. `Renderer` を描画コンテキストごとに一度作ります。コマンドキュー、パイプライン、ノイズテクスチャ、空と雲のキャッシュを所有します。同じインスタンスへの描画要求は直列に送ってください。
2. `renderer.loader` は `Sendable` です。メッシュの作成とアップロードをバックグラウンドに分離できます。作成した GPU オブジェクトは同じ Metal デバイス上で使います。
3. `Mesh` の三角形は反時計回りが表です。`Instance` の正の拡大率、回転、平行移動を適用した後、`Model.transform` を適用します。インスタンス配列内の各要素には独立した色を掛けられます。
4. 描画先は 1 サンプルの `.bgra8Unorm_srgb` です。`render` が返すコマンドバッファは投入済みです。CPU が画素を読む場合は完了後にアクセスします。`snapshot` は CPU に読み戻すまで待機します。

```swift
let mesh = Mesh.roundedBox(size: [0.9, 0.9, 0.9], radius: 0.06)
let copper = Material(color: [0.86, 0.40, 0.21], roughness: 0.28, metallic: 1)
let copies = (0..<20).map { i in
    Instance(position: [Float(i % 5) - 2, 0.45, Float(i / 5) - 1.5])
}
var group = try renderer.makeModel(mesh: mesh, material: copper, instances: copies)
group.transform.rotation = simd_quatf(angle: seconds * 0.4, axis: [0, 1, 0])
```

上の例では四元数に `import simd` を使います。同じモデルを値コピーして親の姿勢だけを変えても頂点・インデックス・インスタンスの GPU バッファは共有されます。可変の剛体との接続例は [Impact.swift](../Sources/LandscapeScenes/Impact.swift) にあります。

## 形状と材質

- [Mesh.swift](../Sources/MetalRenderer/Mesh.swift) は自由なインデックス付き三角形、球、箱、角丸の箱、トーラス、回転体、標高グリッドを扱います。標高関数は X と Z を受け取ります。`TerrainErosion` を渡すと、下り勾配への流量配分と傾斜の緩和を生成時に計算します。
- [AssetImport.swift](../Sources/MetalRenderer/AssetImport.swift) は Model I/O で読み取れるローカルの静的なモデルを扱います。階層の姿勢と上方向を反映し、サブメッシュごとに材質を保持します。法線がなければ稜線を分けて生成します。テストには OBJ を使用しました。スキニング、モーフ、モデルに含まれるカメラやアニメーション、任意のシェーダーグラフの移植には未対応です。
- 色は線形 RGB で渡します。色画像は `loadTexture(at:sRGB: true)`、法線と ORM は `false` で読み込みます。ORM の R は遮蔽、G は粗さ、B は金属度です。G と B はパラメータに掛けるため、マップをそのまま使う場合は両方の係数を 1 にします。
- 薄い布や葉には `Material(translucency: 0.5, transmittedTint: [0.9, 1, 0.5])` のように指定します。`translucency` は 0〜1 で、正の値を指定すると、面の裏から届く太陽・点光源・面光源の光と拡散環境光をその割合で通します。透過光には表面の色と `transmittedTint`（非負の線形 RGB、既定は白）が掛かります。ORM の B は指定した透過率に影響しません。背景は透けません。
- ラスタライズでは裏向きの法線で環境光を求め、表の環境光と同じ遮蔽を掛けます。`Plate` があれば光の格子を使います。レイトレーシングでは裏側に影の光線を飛ばし、空まで見通せる方向からの光を足します。
- 透過率の既定値は 0 です。`.leaves` と `.grass` では 0 のときに従来の透過量を使い、透過色だけを変えられます。透過の指定を `metallic` の 0 以外の値、`.skin`、`refractionIndex` と併用すると、描画前に `RenderError.invalidResource` を返します。
- 接空間法線の緑は正の従法線方向です。メッシュのアップロード時に `normalMap` があれば不足した接線を生成します。後から追加するときは、アップロード前に `try mesh.recalculateTangents()` を呼びます。ミラー UV の継ぎ目は頂点を分けてください。
- 毎フレーム形が変わるメッシュは `loader.makeDeformableModel(vertices:triangles:material:)` で作ります。`Vertex` を並べたバッファを `Renderer.commandQueue` 上の compute などで書き換え、`Model.revision` を変えると影も描き直します。ラスタライズ専用で、ライブ RT と静止画 RT は `RenderError.invalidTrace` を返します。
- 影だけを落とす形は `loader.makeSilhouette(points:triangles:material:)` で作れます。`SilhouettePoint` は位置とUVだけの16バイトで、`Vertex` の3分の1です。`isVisible` を `true` にすると `RenderError.invalidResource` になります。
- 頂点ごとの色は `loader.makeVertexColors(_:)` で作り、`Model.vertexColors` に渡します。RGB は材質の色に掛かり、A は既定で無視します。`loader.makeVertexColors(colors, alpha: .skyVisibility)` では、A を空の見える割合（0 で遮蔽、255 で全開）として線形に補間し、ORM の R と掛け合わせます。通常の環境光と板の光の格子に効き、屋外の `skylightField` では空から直接届く光だけに効きます。太陽の直射光、点光源、面光源、発光には影響しません。頂点色はラスタライズ専用で、RT は `RenderError.invalidTrace` を返します。
- `Material.alphaCutoff` を設定すると、色画像のアルファが低い部分を面と影の両方から切り抜きます。切り抜きは早期の深度判定を妨げるため、専用パイプラインは設定した材質だけに使います。不透明なモデルの後に並べ、重なる枚数を抑えてください。ラスタライズ専用で、RT は `RenderError.invalidTrace` を返します。
- 屈折率を設定した閉じたメッシュはレイトレーシングで理想誘電体として描きます。`color` は媒質を単位距離進んだときの透過色です。入れ子の媒質、色収差、粗いガラスの屈折、一般的なアルファ合成は未対応です。

```swift
var glass = Material(color: [0.74, 0.94, 0.99])
glass.refractionIndex = 1.5
var source = AreaLight(
    center: [0, 4, 0], halfU: [1.2, 0, 0], halfV: [0, 0, 0.6],
    radiance: [8, 7.1, 6.5]
)
source.isVisibleToCamera = false
scene.areaLights = [source]
```

面光源の向きは `cross(halfU, halfV)` です。上の例は下向きです。光源なしの環境を作るときは `scene.environment = .zero`、`scene.sun.intensity = 0`、`scene.haze = 0` とします。点光源と面光源はそれぞれ64個までです。

`scene.haze` の霞は、既定では青い遠近の色に向かいます。空の地平線に合わせるときは `scene.hazeColor = HazeColor(awayFromSun:towardSun:)` に放射輝度を渡します。太陽を向くほど `towardSun` に近づきます。パストレーサーの一次光線にも効きます。海面の霞は、これまでどおり空の色を使います。

太陽の影の縁は、既定では影マップの約1.7画素の幅です。`scene.sun.shadowBlur = ShadowBlur(metersPerMeterOfDrop:widestMeters:)` を渡すと、影を落とす物から離れるほど縁が広がります。`metersPerMeterOfDrop` は、影が光の向きに1 m進むごとに広がる半径（m）です。晴天の太陽の見かけの大きさなら約0.005で、大きくすると薄曇りや窓越しの光に近づきます。接しているところは既定の幅のままなので、足もとは浮きません。影マップの参照は、日なたで8回、影の近くで24回です（既定は8回）。`nil` のときの画素は変わりません。ラスタライズ専用で、RT は `RenderError.invalidTrace` を返します。RT では `angularRadius` を使います。

動く物の足もとには `scene.occluders` で柔らかい影を付けます。物を十数個までの `Capsule` に置き換えて `Occluder` にまとめると、周りの面に届く環境光がその分だけ減ります。太陽の影は影マップのままです。`skin` の範囲で外を向いた面は、その物自身とみなして暗くしません。1場面で32体・128個までです。ラスタライズだけに効き、レイトレーサーは自分で遮蔽を求めます。

窓や照明の光を頂点カラーと環境マップに焼き込んだ部屋では、`scene.bakedLight = BakedLight(fill:lamps:)` で焼き込んだ光源を教えると、`occluders` がその光源をさえぎり、反対側へ柔らかい影が伸びます。光は足さず、焼き込み済みの明るさから、隠れた分だけを引きます。`fill` は向きのない明るさ、`BakedLamp` の `intensity` と `range` は焼き込みに使った点光源と同じ値、`radius` は光源の半径（m）で、大きいほど影の縁が柔らかくなります。光源は8個までです。`occluders` が空のときは何も変わりません。ラスタライズだけに効きます。

粗い面に環境マップの硬い縁や点状の光が出るときは `scene.filtersReflections = true` にします。写り込みを粗さに見合う角度でぼかし、粗い面の輪郭が白く光りすぎないように反射率を下げ、1画素より細かい法線の変化を粗さに足し、輪郭で裏を向いた補間法線を視線に直交する向きまで戻します。既定は `false` で、そのときの画素は変わりません。ラスタライズだけに効きます。

被写界深度は `scene.focus = Focus(distance:apertureRadius:)` で付けます。`distance` はピントの合う面までの視線方向の距離、`apertureRadius` は入射瞳の半径で、どちらも世界の単位です。実際のレンズに合わせるときは `Lens` の `apertureRadius` を渡します。半分の解像度でぼかしてから表示の直前に合成し、ぼけの半径は画面の高さの1.8%までです。`nil` のときは描画の回数も画素も変わりません。ラスタライズ専用で、レイトレーサーは `TraceSettings` の絞りを使います。

### 屋外の場所ごとの光

会場の `light.json`、地面の高さ、`sky.bin` と、太陽の方向に合う日の格子を一度読み込みます。空の色や太陽の強さは描画時に変えられます。

```swift
scene.skylightField = try renderer.loader.loadSkylightField(
    at: directory, sun: directory.appendingPathComponent("sun-3.bin"))
```

メモリ上のデータには `makeSkylightField(low:spacing:count:heights:ground:sky:sun:)` を使います。`low` と `count` は X、Z の順で、`heights` は各地点の地面からの高さを昇順に並べます。地面は Z、X 順の Float32、空と日は係数、Y、Z、X 順の RGBA16Float で、いずれも X が最速です。

`.skyVisibility` の頂点 A がある面では、空から直接届く光の割合に A だけを使い、空と日の照り返しは格子から受け取ります。最下段から地面までは最下段の値を使い、格子の外側の1マスで通常の環境光に戻ります。`nil` が既定です。`Plate` と併用すると `RenderError.invalidResource`、RT では `RenderError.invalidTrace` になります。

## 三つの描画経路

### ラスタライズ

[Renderer.swift](../Sources/MetalRenderer/Renderer.swift) が太陽の深度マップ、形状と材質の G-buffer、ボリューム、遅延ライティング、最終色変換を順に処理します。カメラ空間では逆 Z、影には通常の正射影深度を使います。影は光源・形状・姿勢などの変更時に更新します。拡散と GGX 鏡面反射、画面空間の近接遮蔽、薄い葉の透過、面光源の4点近似、輪郭の平滑化を行います。影の投影範囲は `Sun.shadowCenter` と `shadowRadius` に合わせてください。点光源や面光源による遮蔽は RT で評価します。

#### 何回も描いて平均する

1枚の絵を1〜64回に分けて描き、光を平均します。画素の中の位置、レンズの中の位置、太陽の円盤の上の位置は、レンダラーが1回ごとに動かします。シャッターが開いている間の動きは、呼び出し元が `sample.shutter`（-0.5〜0.5）に合わせたシーンとカメラを渡して入れます。位置の並びは回数ごとに決まっていて、乱数は使いません。同じ入力からは同じ絵が出ます。

```swift
let surface = try renderer.makeGatheringSurface(width: 1920, height: 1080)
var picture = surface.open(.sixteen, onto: output)
drawing: while true {
    let moment = middle + Double(picture.sample.shutter) * openSeconds
    switch try renderer.render(scene(at: moment), camera: camera(at: moment), time: Float(middle), through: picture) {
    case let .next(rest, _): picture = rest
    case let .developed(surface, command):
        keep(surface, until: command)
        break drawing
    }
}
```

`GatheringSurface` と `OpenPicture` はコピーできません。描くたびに `picture` を渡して次の `picture` を受け取るので、順番の抜けや重複、描き終える前の現像はコンパイルできません。やめるときは `picture.abandon()` で面を取り戻します。回数は `SampleCount(24)` のように作り、1〜64の外では `nil` になります。1回だけなら、ふつうの `render` と同じ画素になります。

- 出力は `bgra8Unorm_srgb` か `rgba16Float` です。`rgba16Float` には、トーンカーブとフィルムの処理まで終えた同じ絵が、8ビットに丸める前の線形の値で入ります。ふつうの `render` も同じです。
- 足すのはトーンカーブの前の線形の光です。使う面は `rgba16Float` の1枚だけで、回数を増やしても増えません。
- `scene.focus` のぼけと `sun.shadowBlur` は、1回ごとの描画では使いません。レンズと太陽の円盤（`sun.angularRadius`）の上を動かした平均が代わりになります。呼び出し元が描く静止した影（`StillShadow`）には、`sample.sunlight(from:)` の太陽を渡してください。
- 1回分の明るさは、露出を掛けて白になる明るさの16倍までに抑えます。1回にだけ写った鋭い反射が、コマごとに光って見えるのを防ぐためです。何回も写る明るいところは、抑えても白のままです。
- 仕上がった絵の上に載せる煙や霧は `behind:` で渡します。返したテクスチャーのアルファの分だけ、その回の光を軽く数えます。

### 静止画 RT

[TraceGeometry.swift](../Sources/MetalRenderer/TraceGeometry.swift) がメッシュごとの下位加速構造と、各配置を格納する上位加速構造を作ります。[PathTracing.h](../Sources/MetalRenderer/Shaders/PathTracing.h) はカメラ光線と影光線を Metal の交差判定に渡し、面光源と環境マップを多重重点サンプリングで扱います。経路数を増やすと画素ごとの平均と分散が更新されます。

```swift
let settings = TraceSettings(
    maxDepth: 8, aperture: 0.015, focusDistance: 4,
    radianceLimit: 0, noiseThreshold: 0.015, seed: 123
)
let film = try renderer.makePathTracer(
    scene, camera: camera, time: seconds, width: 1920, height: 1080,
    settings: settings
)
try film.refine(samples: 128)
let preview = try film.snapshot()
let radiance = try film.linearPixels()
```

- `samples` は累積パス数の上限です。`noiseThreshold` を正にすると32サンプル以降、相対標準誤差が小さい画素を省きます。品質比較時は既定値の 0 を使用します。
- `radianceLimit` は極端に明るい経路を抑えます。正の値にすると推定値に偏りが生じます。CLI と API の既定は 0、ビューアの静止画 RT は 30 です。
- `reset(camera:)` は形状を再利用し、画素の蓄積をリセットします。光源・モデル・時刻を変える場合は新しい `PathTracer` を作ります。
- `snapshot`、表示用の `draw`、任意の出力テクスチャへ書く `render(to:)` には露出、トーンマッピング、任意のノイズ除去を適用します。`linearPixels`、`writeEXR`、`writePFM` はフィルタ前の線形値です。画像全体の読み戻しには別途メモリを使用します。
- 適応停止や最大深度によって微小な光源やまれな集光経路の誤差が残ります。静止画は1辺16,384画素以内、RT は全体で16,777,216画素以内です。実際に利用可能なサイズはデバイスの空きメモリにも依存します。

### ライブ RT

[LiveTracer.swift](../Sources/MetalRenderer/LiveTracer.swift) は毎フレーム、GPU で親子の姿勢と前フレームの変換を更新します。上位加速構造を refit し、入力画素ごとに1本の経路を追跡します。法線、粗さ、拡散色、鏡面色、深度、モーションベクトルなどを MetalFX に渡します。

```swift
let live = try renderer.makeLiveTracer(scene, camera: camera, width: 1920, height: 1080, scale: 0.7)
try live.draw(scene, camera: camera, time: seconds, to: drawable)
```

`scale` は各辺の比率です。出力先の幅と高さは作成時に固定します。動かすときは同じ順番のモデルの `transform` を更新します。メッシュ、インスタンス配列、テクスチャの差し替え、光源数や出力サイズの変更には再作成が必要です。カメラのカットや時刻のジャンプの際は `resetHistory()` を呼びます。細線、急な移動、水面の反射では一時的なにじみが残ることがあります。

## 空・雲・海

[Sky.swift](../Sources/MetalRenderer/Sky.swift) と [ScatteringSky.h](../Sources/MetalRenderer/Shaders/ScatteringSky.h) で球状大気中のレイリー散乱、ミー散乱、オゾン吸収を数値積分します。高次散乱と地表付近の霞みは近似です。照明は環境マップ、単色環境、手続き生成の空の順で優先します。HDR 環境マップは正距円筒図法で上が +Y、画像の中央が −Z です。拡散照明には球面調和関数、RT には輝度と立体角による確率分布を使います。

[雲](NeuralClouds.md) は単一の高度層です。水面は水平面と時間変化する波の法線で表現します。ラスタライズでは画面内の海底と雲を参照し、RT は反射・屈折方向に光線を飛ばします。[WaterLight.swift](../Sources/MetalRenderer/WaterLight.swift) と [Ocean.h](../Sources/MetalRenderer/Shaders/Ocean.h) は、波面の法線で太陽光を屈折させます。カメラ付近の14 m四方をワールド座標の格子にそろえ、水面下0.65、1.35、2.70 mで光の集中を計算し、深さで補間します。範囲外や水深5 m以上では平均照度に戻します。水深変化に合わせた3平面近似で、水面自体のうねり、砕波、多重集光、流体力学の計算は含みません。

## 剛体との接続

`RigidDynamics` は任意の別ライブラリです。球、向き付きの箱、カプセルに対応します。固定・運動学的・動的な剛体、回転慣性、摩擦、反発、距離・球ジョイント、レイキャスト、スリープを実装しています。

```swift
import RigidDynamics

var physics = PhysicsWorld()
physics.add(RigidBody(.box(halfExtents: [10, 0.1, 10]), motion: .fixed, position: [0, -0.1, 0]))
let id = physics.add(RigidBody(.sphere(radius: 0.5), position: [0, 3, 0], restitution: 0.7, continuous: true))
physics.advance(by: 1.0 / 60.0)
let p = SIMD3<Float>(physics.bodies[id].position)
```

標準刻みは 1/120 秒です。`impact` では描画時刻を挟む2状態の位置を線形補間し、回転は球面線形補間します。物理ソルバーには固定刻みの状態だけを使います。高速衝突の連続判定は `continuous: true` の球の直線掃引に限ります。相手の移動は相対速度で扱い、区間内の姿勢は固定近似です。1ステップ32件まで衝突時刻を分割します。任意の三角形メッシュの衝突、流体、布、破壊シミュレーションには対応していません。

## 動画とカメラの補足

[撮影設定](Photography.md) に実寸レンズ、移動、露光時間、表示処理の例をまとめました。ライブRTは描画に必要な材質や光源をフレームごとに判定し、使わない機能を除いたMetalシェーダーを再利用します。シーンの姿勢と材質が同じなら、カメラだけを動かしても加速構造は再構築しません。草には風の時間変化があるため毎フレーム更新します。

ライブRTの暗い経路は2回目の表面散乱以降に確率的打ち切りを行い、継続時は生存確率で重みを補正します。パスの上限、放射輝度の上限、時間方向のノイズ除去に起因する差は残ります。静止画やオフライン露光は同じ早期打ち切りを使いません。[テスト](../Tests/MetalRendererTests/LiveSamplingTests.swift)では均一な拡散面と間接光を含む2面の平均輝度を検査しています。
