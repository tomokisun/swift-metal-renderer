# 雨の窓

[RainScene](../Sources/RainScene) は公開ライブラリ `Argent` を使う独立モジュールです。建物、路面、車、信号と照明の前に、厚さ3.8 mm のガラスを置きました。街明かりのぼけも雨粒の中に映る小さな風景も、同じシーンを通る光線で描きます。背景画像、水滴用のテクスチャ、撮影映像は使いません。

## 見る・撮る

Studio の「光学実験」から「雨の窓」を選択します。「撮影設定」では時刻と水滴の量を切り替えられます。「静止」は窓全体に水滴がある構図です。0〜4秒のボタンで、動く作例の各時点の形状を確認できます。時点を変えるとシーンを再構築します。連続再生用の4秒間の映像は下のコマンドで作成します。

```sh
swift build -c release --package-path Examples/Window
export RAIN=Examples/Window/.build/release/RainWindow
"$RAIN" Example/Rain.png --seed 52 --density 1.79 --weather midnight --stop 5.6 --ev -1.1 --roll 1.3 --adaptive-filter --exr
"$RAIN" Example/Sunset.png --weather sunset --focal 71 --distance 187 --stop 9 --seed 799 --density 2
"$RAIN" Example/Day.png --weather daylight --pitch -6 --ev -0.3 --stop 7.1
python3 Tools/portfolio.py Review/Light --rain
```

- `--weather` は `midnight`、`blue`、`sunset`、`daylight` から選択します。同じシードで `--density 0` と `--density 1.79` を比較すると、同一の通り・照明・カメラで水滴の寄与を調べられます。
- `--yaw`、`--pitch`、`--roll` は度、`--distance` と `--focus` は mm です。`--disperse` は水とガラスの屈折率を波長に応じて変えます。
- `--lite` は小滴の数と曲面の分割数を減らし、ガラスの分岐を確率的に処理します。`--adaptive-filter` は下記のノイズ処理を有効にします。線形 EXR はこの処理の前の値です。

## 水滴の形状

[Capillarity.swift](../Sources/RainScene/Capillarity.swift) では、接触線を固定した球冠を基準に、鉛直面での重力の効果を一次近似しました。接触半径を R、無次元半径を q、接触角を θ とし、ボンド数を `(R/2.71 mm)²` で近似します。上限は0.8です。球冠に対するヤング・ラプラス方程式の一次の補正 g について、次を半径方向に96分割して解きます。

```
a(q) = sqrt(1 − q² sin²θ)
d/dq [ q a³ dg/dq ] − a g/q = q²
g(0) = g(1) = 0
```

高さは方位角に対して上下で逆符号の補正を加えます。大粒の上端が窓に食い込まないよう、球冠の高さに対する補正率を双曲線正接で制限し、その導関数から法線も変えています。実際の輪郭は接触線の凹凸と傾きを加えた非円形です。この場合の圧力計算は近似です。参考にしたのは[傾斜面の液滴の計算](https://pmc.ncbi.nlm.nih.gov/articles/PMC6930299/)と[接触線が円形の場合の解析](https://www.sciencedirect.com/science/article/abs/pii/S0167278920305054)です。

[Field.swift](../Sources/RainScene/Field.swift) は水滴を囲む円を使って、窓を重み付きボロノイ領域に分けます。[Pane.swift](../Sources/RainScene/Pane.swift) はこの区画内にガラスと空気、ガラスと水、水と空気の3つの境界を構成します。水滴の足元に余分な空気層はありません。動画では動く水滴の隣の区画が変形しても、静止した水滴の頂点の位置を固定します。

## 動く物体の露光

[Flow.swift](../Sources/RainScene/Flow.swift) は、動き始める時刻の異なる5つの流れを扱います。各粒は有効な重力と速度に比例する抵抗を仮定して加速します。終端速度は 23〜34.5 mm/s です。小さい粒から取り込んだ水量と、後に残す水量を移し替えます。動く水滴の曲面を三角形にした後に投影面積と平均高さを積分し、接触線を動かさずに高さと法線を補正します。

[試験](../Tests/RainSceneTests/FlowTests.swift)では4秒間を193時点で調べ、対象の流れの合計水量の変動は 10⁻⁹ mm³ 未満でした。別の10時点では生成した三角形から求めた体積の相対誤差は 10⁻⁵ 未満でした。流路、動き出す時刻、終端速度、取り込む水の割合は手続き的な設定です。接触線の離脱や合体の全過程を流体方程式から予測するモデルではありません。

[Film.swift](../Examples/Window/Sources/RainWindow/Film.swift) は1コマの露光を11個の等時間区間に分け、各区間の中央で水滴と車の位置を更新して加速構造を作ります。区間内でもカメラ位置と姿勢を補間します。中央の区間を基準に `Sensor.integrate` で各区間の線形 RGB の平均と輝度の偏差平方和を合成します。被写体の動きは時分割近似のため、非常に速い変化には分割数を増やしてください。

```sh
# まず5コマ試写
"$RAIN" --movie Example/RainProof --width 864 --spp 120 --slices 5 --proof --density 1.78

# 4K、24 fps、シャッター開角144度、1コマ11区間 × 48サンプル
"$RAIN" --movie Frames/Rain --width 3840 --spp 528 --slices 11 --density 1.78
bash Tools/export.sh Frames/Rain Review/Rain-4K.mp4
```

## ぼけと細部を保つノイズ処理

[Develop.metal](../Sources/Argent/Shaders/Develop.metal) の追加処理は、輝度の分散と局所的な色差に応じて平滑化を強めます。近傍の変化に方向性がある箇所では元の方式を残します。Swift からは `Sensor.adaptiveDenoising = true` または `CaptureOptions.adaptiveDenoising = true` を指定します。通常のノイズ低減も有効にしてください。

試作に使った35番のフレームでは、[最初の実装](ShutterFirst.csv)で高勾配部の誤差が増えました。[方向を考慮した結果](Shutter.csv)では、従来の 7.350 から 7.301 に下がりました。

[別の5フレームによる確認](ShutterCheck.csv)は0、24、48、72、95番を使いました。384 × 216 画素、528 spp の同一露光の3種類の現像を、異なるシードの8448 spp の画像と照合しました。基準画像はノイズ低減なしです。表は8ビットの表示 RGB の RMSE を各フレームで求めてから平均した値です。

| 方式 | 全体 | 低勾配部 | 高勾配部 |
| --- | ---: | ---: | ---: |
| 処理なし | 5.751 | 5.151 | 7.697 |
| 従来 | 4.913 | 4.057 | 7.405 |
| 分散と方向に応じた処理 | 4.566 | 3.554 | 7.330 |

基準の輝度勾配が上位20%の画素を高勾配部としています。全5フレームで従来方式から全体の誤差が下がりました。4K で同じ改善率になる保証はありません。実写に対する評価は別の[雨の窓29組の二択試験](Study/Rain/README.md)です。

```sh
"$RAIN" --movie .build/Short --width 384 --proof --spp 528 --slices 11 --density 1.78 --path-seed 52771 --compare-filter
"$RAIN" --movie .build/Long --width 384 --proof --spp 8448 --slices 11 --density 1.78 --path-seed 113852 --compare-filter
for frame in 0 24 48 72 95; do
  python3 Tools/measure_shutter.py .build/Short .build/Long ".build/$frame.csv" --frame "$frame"
done
```
