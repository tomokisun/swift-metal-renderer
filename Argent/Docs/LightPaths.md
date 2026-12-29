# ガラス、液体、集光

窓や太陽からの光がガラスで曲がると、机の上に明るい筋や色の偏りができます。これをコースティクスと呼びます。小さな光源にカメラ側から偶然たどり着く確率は低いため、対象の光路を光源側からも計算します。

## 実際に描く

[Glass](../Examples/Glass/Sources/Glass) は `Argent` と `Workshop` を使う独立した SwiftPM クライアントです。[光学実験のシーン](../Sources/Workshop/Glass)は Studio アプリの「光学実験」からも選べます。

```sh
swift build --package-path Examples/Glass -c release
export GLASS=Examples/Glass/.build/release/Glass
"$GLASS" Example/Prism.png --shot prism --exr
"$GLASS" Example/Neutral.png --shot prism --no-dispersion --exr
"$GLASS" Example/Ice.png --shot iced --spp 512 --exr
python3 Tools/portfolio.py Example/Light --glass
```

最後のコマンドは[全条件](../Tools/Glass.json)を長辺3840画素で描きます。時間がかかるため、先に `--width 864 --spp 192` での確認を勧めます。

| 指定 | 描画の違い |
| --- | --- |
| `prism` | 断面が正三角形のガラス、丸めた角、遮光板の細い隙間、真鍮のものさし。白色光が紙の上で分かれます。 |
| `prism --no-dispersion` | 同じ位置・光・センサーで、被写体の屈折率を波長に依存しない値に固定します。撮影レンズ側の分散は残します。 |
| `fluted` | 32本の縦溝、厚い底、磨いた縁を持つ空のグラスです。 |
| `water` / `tea` | 液面の高さと屈折率、気泡、照明、撮影条件を固定し、液体の吸収だけを変えます。 |
| `iced` | 紅茶の液面の高さを保ち、氷が占める体積だけ液量を減らします。 |
| `melt` | 同じ氷を上から接写します。合焦距離と反射用の照明も変えます。 |
| `--pt` | 光源からの事前計算を無効にし、カメラからの通常のパストレーシングだけで描きます。 |
| `--height` | 高さを指定してアプリと共通の画角調整を適用します。縦長では照明設備の縁が映らないよう視点を上げます。 |
| `--resolution` / `--photons` | 集光面の横方向の分割数と光源から追跡を始める本数です。カメラの解像度・spp と独立しています。 |

操作中の表示では、コースティクスのカラー情報を保ち、被写体を通るカメラ光線の屈折率を d 線の値に固定します。1サンプルで色ノイズが目立つのを避けるためです。静止すると波長のサンプリングを再開します。アプリの高精細出力とコマンドラインの作例では、積算数と集光面の大きさが違います。

### 形状と媒質

[グラスの断面](../Sources/Workshop/Glass/Solids.swift)を高さ方向に連ね、ガラス・空気・液体が接する輪郭に同じ頂点位置を使います。液体からガラスに入るときに通る界面は1つです。界面の法線が指す側の媒質は `Substance.exterior` で指定します。省略時は空気です。液体の中の気泡でも同じ規則を使います。交差する立体から媒質の優先順を自動で決める仕組みはありません。

```swift
let liquid = stage.register(Substance(.glass, [0.947, 0.727, 0.413],
                                      refractiveIndex: 1.333, abbeNumber: 55))
var glass = Substance(.glass, [0.931, 0.987, 0.966], refractiveIndex: 1.517, abbeNumber: 61)
let dry = stage.register(glass)
glass.exterior = liquid
let immersed = stage.register(glass)
```

ガラスの色は 10 mm 通った後の各成分の透過率です。通った長さに応じて指数的に減衰します。屈折率は d 線の値を基準として、アッベ数から2項のコーシー式で補間します。撮影レンズと被写体の光学界面で同じ波長を使います。380〜740 nm 内の光線を重なりのある三角形状の3つの感度曲線で RGB に戻す近似です。一般の材質の反射率、ガラスの吸収と膜の色は RGB です。光源側の集光も RGB にまとめてからカメラ側に渡します。波長ごとの放射輝度をすべての界面で保持する方式とは差があります。

[氷](../Sources/Workshop/Glass/Ice.swift)はスーパー楕円体の断面積を高さ方向に積分し、静止時に体積の91.7%が沈む高さを数値的に求めます。氷の角の溶け方と小さな気泡による体積変化はこの積分に含めません。密度比、屈折率、液体の吸収は作例用の設定値です。[USGS の水と氷の密度の解説](https://www.usgs.gov/water-science-school/science/water-density)と[氷の光学定数の資料](https://atmos.uw.edu/~sgw/PAPERS/1984_Icemcx.pdf)を参考にしました。

## パストレーサーへの組み込み

```swift
let paper = stage.register(Substance(.paper, [0.81, 0.79, 0.72], relief: 0, specular: 0))
try stage.place(.plane(width: 1500, depth: 1500), surface: paper)
stage.caustics = CausticPlane(
    surface: paper, center: [30, 0, 18], horizontal: [180, 0, 0], vertical: [0, 0, -120],
    size: RenderSize(1536, 1024), panel: 0, photons: 1 << 26)
let model = try engine.prepare(stage)
print(model.causticBytes, model.causticGPUSeconds)
```

この例では `stage` にガラスの形状と面光源を追加してから `prepare` を呼びます。集光面は1枚で、両半軸の外積が明るい側を向くように指定します。材質は凹凸、鏡面成分、金属、透過、表面下散乱のない拡散面に制限しています。面光源は1つを指定し、ほかの光源や環境光は従来の追跡で扱います。

1. [Swift](../Sources/Argent/LightPaths.swift) がガラス全体を含む境界球を求めます。GPU は発光面の一様な点から、球を覆う立体角に向けて光線を出します。光源の面積・射出角の余弦・立体角・総試行数から1本の光束を計算します。集光に成功した本数で割ると光量が過大になるため、外した光線も総数に含めます。
2. [Metal](../Sources/Argent/Shaders/Photons.metal) がフレネル反射・全反射・屈折・吸収を追跡します。光源からは光束を運ぶので、カメラ側の放射輝度輸送で使う屈折率比の二乗は掛けません。最大40回の界面を通り、1回以上ガラスを経由して最初に指定の面に届いた光を、隣接する4点へ分配します。
3. [カメラ側](../Sources/Argent/Shaders/Integrate.metal) では、その面で照度に拡散反射率を掛け、π で割って加算します。これに対応する「指定面からガラスだけを経て指定光源へ戻る」放射成分は除きます。ガラスを通らない直接光、別の面で反射した光、別の光源、光源の表面で反射した光は残します。
4. 視点を変えても同じ `Model` の集光計算を使えます。照明や材質・形状を変えたら再度 `prepare` します。通常の構図ではこの処理を省きます。集光・分散・隣接媒質・発光面の拡散反射を指定した場合だけ、追加のシェーダーをコンパイルします。

補間のため細い筋は格子幅に応じて柔らかくなります。面の境界や遮蔽の近くでは光が隣の区画へにじみます。浮動小数点の並列加算の順序で最下位ビットが変わることがあります。背景となる手法は [Jensen のフォトンマッピングの論文](https://graphics.stanford.edu/~henrik/papers/ewr7/ewr7.html)です。

## 同じ合計本数での試験

[試験コード](../Sources/ArgentLab/CausticBench.swift)では、半径15 mm の球と拡散面の間にピンホールを置き、128 × 96 画素で球が集めた光を直接観察しました。判定には現像・ノイズ低減・光量制限を使わず、線形 RGB を使用しました。比較基準はこのレンダラーで別のシードを用い、縦横4倍の各画素を4096サンプルで計算して平均したものです。1画素相当65,536本で、実測の正解画像ではありません。

| 方式 | 集光バッファ | RMSE 中央値 | 12回中の最大 RMSE |
| --- | ---: | ---: | ---: |
| カメラから512 spp | 0 B | 0.080721 | 0.081657 |
| 32 spp と集光、指定範囲のみ | 1,812,736 B | 0.011451 | 0.037000 |
| 32 spp と集光、縦横4倍まで同じ細かさ | 28,483,840 B | 0.011423 | 0.011694 |
| 32 spp と集光、範囲外の間接光だけ粗く記録 | 2,276,864 B | 0.011423 | 0.011694 |

各方式とも開始光線は6,291,456本です。集光ありの方式はカメラ側393,216本と光源側5,898,240本を使いました。交差判定の総回数・処理時間は同じではありません。[全48条件の数値](Caustics.csv)を掲載しています。

狭い記録範囲では、シード2197で画面外の面から戻る経路に明るい点が残りました。既定では `extendIndirect` を有効にし、画角外に出た間接光用に粗い格子を追加します。全面を細かく記録した場合に比べてこの試験での集光バッファは92.0%減りました。別のシーン・光源でも同じ改善率になる保証はありません。

```sh
swift run -c release argent-lab --caustics .build/CausticCheck
MTL_DEBUG_LAYER=1 MTL_SHADER_VALIDATION=1 swift test -c release --filter LightPathsTests
```
