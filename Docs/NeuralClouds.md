# 雲の中で何度も散乱した光を予測する

[Kyle McDonald 氏の Neural Clouds](https://kylemcdonald.github.io/neural-clouds/) と [本人による解説](https://kylemcdonald.github.io/neural-clouds/process/) を参考に、光源を直接見通せる経路と、雲の中で何度も散乱した経路を分けています。雲の形、学習用の光路、ネットワーク、重みはこのリポジトリで生成しています。

| 一次散乱と小さな環境光 | ニューラル多重散乱を加えた結果 |
| --- | --- |
| ![一次散乱](../Previews/single/cumulus.png) | ![ニューラル多重散乱](../Previews/neural/cumulus.png) |

上の2枚は、カメラ、雲の形、太陽、露出が同一です。光を遮る厚い雲の下部にも、周囲で散乱した光が回り込みます。比較用の `.single` にも最低限の環境光と遠景の霞みを残しています。

## 設定する

```swift
scene.clouds = CloudLayer(
    base: 1350, thickness: 930, coverage: 0.43, density: 1.05,
    wind: [13.5, 3.5], shape: .cumulus, lighting: .neural, seed: 111
)
```

`base` は雲底の高さ、`thickness` は層の厚さです。`coverage` は分布を制御する 0〜1 の値で、0 で雲を消せます。画面の被覆率は視点に依存します。`shape` には背の高い積雲の `.cumulus`、雲海向けの `.stratiform` があります。照明は `.single`、`.approximate`、`.neural` を切り替えられます。

```sh
swift run -c release render cumulus --scatter single --output renders/direct
swift run -c release render cumulus --scatter neural --output renders/neural
swift run -c release render cumulus --sun 8 --azimuth 95 --time 12 --samples 64
```

## 実行時の処理

1. [CloudField.swift](../Sources/MetalRenderer/CloudField.swift) が積雲の基部と複数の上昇柱を配置します。[CloudField.h](../Sources/MetalRenderer/Shaders/CloudField.h) が楕円体を滑らかに結合し、複数のスケールのセル状ノイズで表面を削ります。境界から遠い領域は大きな歩幅で進み、境界に近い場所で細かな侵食を評価します。
2. 太陽へ向かう光学的厚さと透過率、上方の開放度、密度を3Dテクスチャに保存します。ミップレベルが異なるテクスチャ参照から、近傍と広い領域の照明を取得します。風は形と光の両方の参照位置を動かします。
3. [Atmosphere.h](../Sources/MetalRenderer/Shaders/Atmosphere.h) で手前の直接光を積分します。散乱位相関数には前方・後方の2成分を持つ Henyey–Greenstein モデルを使っています。
4. 同じ位置の密度、境界距離、高さ、視線と太陽の方向、周囲の透過率など16入力から、太陽由来と空由来の2つの間接光成分を推論します。16 → 16 → 16 → 2 の全結合ネットワークで、バイアス込み578パラメータです。重みは半精度で、パディングを含む GPU バッファは1,160バイトです。雲形状・光学テクスチャ用のメモリは別に使います。

## 学習と検証

[CloudTransport.h](../Sources/MetalRenderer/Shaders/CloudTransport.h) の教師計算は、不均一な雲密度で衝突地点を確率的に選ぶデルタトラッキングを使います。一次散乱の後から歩き始め、衝突時に太陽光の寄与を、雲層から出たときに上下の環境光を記録します。1光路につき最大640試行、実衝突320回、散乱アルベド0.996です。80回を超えると確率的に打ち切り、生き残った光路の重みを補正します。

- 学習候補は48条件 × 4,096地点です。密度などの検査で3地点を除き、196,605地点 × 1,024光路、計201,323,520光路に相当する教師値を学習しました。積雲と層状雲で密度・雲量・太陽角度を変え、積雲は配置のシードも変えています。層状雲は同じ基底ノイズを使います。
- [Network.swift](../Sources/CloudTrainer/Network.swift) が学習集合の特徴量を標準化し、放射輝度の平方根を Adam で100エポック学習します。標準化定数は最初の層へ織り込み、半精度の [CloudWeights.swift](../Sources/MetalRenderer/CloudWeights.swift) を出力します。
- 検証は別の6条件、24,576地点で行い、各地点の教師に4,096光路を使います。実行時と同じ Metal 推論関数で評価します。

| 間接光の推定方法 | 太陽成分の RMSE | 空成分の RMSE |
| --- | ---: | ---: |
| 間接光をゼロと仮定 | 3.45674 | 0.41608 |
| 光学的厚さと高度による簡易近似 | 3.13282 | 0.16725 |
| 学習済みの半精度モデル | **0.98169** | **0.05893** |
| 教師の推定標準誤差の二乗平均平方根 | 0.08624 | 0.00541 |

最終版では積雲を36群の上昇柱と周囲の小さな雲から作り、雲海には弱い乱流を使います。最終分布で[直前の重みを再評価](../Benchmarks/Results/CloudTransfer.txt)した際のRMSEは太陽成分1.21694、空成分0.05973でした。同じ分布で再学習し、上表の値になりました。分布を変更する前のRMSEと直接比較はできません。

[測定ログ](../Benchmarks/Results/CloudTraining.txt) の単位はモデルが出力する線形の相対放射輝度です。簡易近似には保存した光学的厚さを使っています。表示用の `.approximate` には近距離の追加積分が入ります。この測定では画面全体の画像誤差、実写との一致度、他の雲モデルに対する優位性は評価していません。

```sh
# 組み込み済みの重みで独立した検証条件を再計算
swift run -c release CloudTrainer --validate

# 小規模な動作確認
swift run -c release CloudTrainer --quick

# 学習し直す。既存の組み込み重みは変更しない
swift run -c release CloudTrainer --output .build/CloudWeights.swift
```

教師も有限のステップ数と、事前計算した光の透過率を使う近似です。雲は水平方向に周期的で、風に合わせて移動します。水蒸気の発生や流体運動は解いていません。訓練時と大きく異なる密度・形状・位相関数を使う場合、比較条件を増やして再学習してください。
