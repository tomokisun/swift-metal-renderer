# 実物を撮った CCD 画像との照合

被写体の違いを減らして、机やカメラの作例とは独立に光の分布を調べました。コーネル大学が測定した箱の寸法を使い、Swift で床・壁・天井・2つの台と面光源を組みました。物体のメッシュや他のソフトの CG は読み込んでいません。

**鏡面の条件で、7枚に対する相対 L2 誤差の中央値は19.0%でした。** 背の高い台に白い塗装を仮定すると30.6%です。これは明るさの空間分布の比較です。人が見て実写と思う割合を表す値ではありません。

## 条件と結果

[7フィルター × 3条件の数値](CCD.csv) · [15領域の集計](Regions.csv) · [Swift のテスト装置](../../../Sources/ArgentLab/ReflectanceBench.swift) · [比較処理](../../../Tools/box_report.py)

| 背の高い台と内壁 | 相対 L2 誤差の範囲 | 相対 L2 中央値 | Pearson 相関の中央値 | 15領域の平均絶対誤差の中央値 |
| --- | ---: | ---: | ---: | ---: |
| 白い台、拡散壁 (matte) | 29.8〜34.2% | 30.6% | 0.886 | 0.112 |
| 鏡面の台、拡散壁 (mirror) | 16.4〜24.2% | 19.0% | 0.960 | 0.059 |
| 鏡面の台、光沢のある塗装 (paint) | 15.5〜27.3% | 18.7% | 0.960 | 0.057 |

公開されている拡散面用の寸法表と、実際の CCD 画像では背の高い台の外観が違います。実写には低い台が映り込んでいます。鏡面の条件は金属の反射率を一律 0.90、粗さを 0.045 と置いた近似です。素材の測定値とは確認できていません。[鏡面の台を用いた研究例](https://www.graphics.cornell.edu/pubs/1991/SAWG91.pdf)もあります。

paint は、最初の照合の後で塗装の光沢への感度を調べた追加条件です。鏡面以外の塗装部分にエンジンの既定値である垂直入射反射率 0.04 と粗さ 0.52 を使いました。鏡面と拡散壁の組み合わせに比べて、500〜700 nm の5枚で相対誤差が減り、400・450 nm の2枚で増えました。3条件で同じ実写を使いました。独立な検証用データは確保していません。

## 実験方法

1. [コーネル大学の測定資料](https://bowers.cornell.edu/computer-graphics/data)から、寸法、塗料3色の分光反射率、光源の放射スペクトルを取得しました。描画用の表は数値だけです。作品の造形、シェーダー、iPhone アプリはこの装置やデータに依存しません。
2. 400〜700 nm を4 nm刻みで評価し、1回の描画の3成分を別々の波長に割り当てました。最後の組で重複する2成分は積分に使いません。各波長 512 × 512 画素、2048 spp、最大40バウンス、光量制限・ノイズ除去なしです。天井の発光面には入射光の78%を拡散反射する成分も加えました。
3. 公開寸法表の作図用のカメラと CCD の構図には違いがあります。実写の開口部と背面の見かけの幅の比を参考に3条件共通の視点を決めました。位置は (278, 273, −1350) mm、焦点距離 55 mm、撮像面は幅 25 mm 相当のピンホールです。実測したカメラの外部標定値は入手していません。
4. [CCD の実写7枚](https://bowers.cornell.edu/computer-graphics/data)は公開された 1280 × 1024 画素、16ビット TIFF です。明るさの比較では大学が用意したシミュレーション画像を使っていません。カメラ・フィルター・レンズの応答を各波長へ線形補間し、放射エネルギーを光子数へ変換する波長の重みを掛け、台形則で各チャンネルを積分しました。CSV の波長は写真のファイル名にある公称値で、フィルターの中心波長と一致するとは限りません。測定表の外にある紫外線・赤外線の寄与は計算していません。
5. 550 nm の写真で部屋の8隅を読み、合成像の座標から実写の座標へのアフィン変換を求めました。描画後に7枚すべてに同じ変換を使います。残差の二乗平均平方根は室内の8隅で 6.25 画素、変換に使わなかった台の10頂点で 4.70 画素です。値は CCD 画像の画素単位です。レンズの歪曲や位置ずれも測定誤差に入ります。
6. 露光時間・感度の絶対校正値がないため、画像ごとに背面の白い領域 32 × 24 画素の平均を1としました。このためフィルター間の絶対光量や白色点の差は判定していません。外周と天井の発光部を除いた共通の 181,176 画素を比較しました。各領域に個別の色・コントラスト補正を施していません。

相対 L2 誤差は、正規化した CG と実写の差の二乗和の平方根を、正規化した実写の二乗和の平方根で割った値です。RMSE は差の二乗平均平方根です。15領域の値は各領域内で平均した後に絶対誤差を求め、同じ重みで平均しています。例えば 550 nm の mirror 条件では緑の壁の相対信号が実写 0.456 に対して CG 0.319、手前の床は実写 0.768 に対して CG 0.651 でした。鏡面の粗さや光源の角度特性、実物の塗装、撮影位置など、どれがどの程度寄与したかは分離できていません。

## 再現方法

Swift・Metal の実行には対応する Mac が必要です。前処理と比較には Python 3、NumPy、SciPy、Pillow、FFmpeg を使います。準備コマンドの `--fetch` を指定した場合だけ、外部の公開データを取得します。取得元は[参照先と照合値](../../../Tools/box_measurements.py)に記録しています。

```sh
root=.build/physical
python3 Tools/box_measurements.py "$root" --fetch --references --cie
swift build -c release --product argent-lab
xcrun swiftc -O Tools/box_color.swift -o "$root/box_color"

for treatment in matte mirror paint; do
    .build/release/argent-lab --box "$treatment" "$root/TestLamp.csv" "$root/$treatment" 2048
    "$root/box_color" "$root/$treatment" "$root/cie.csv" "$root/$treatment.png"
done

python3 Tools/box_report.py "$root" "$root/mirror" "$root/matte" "$root/result" --paint "$root/paint"
```

表示用のカラー画像は [CIE 1931 2°等色関数](https://www.cie.co.at/datatable/cie-1931-colour-matching-functions-2-degree-observer)と描画した76波長だけから[Swiftで積分](../../../Tools/box_color.swift)しました。光源色を基準に [Bradford 変換](https://www.w3.org/TR/css-color-4/#color-conversion-code)で D65 へ順応させ、共通の倍率16で sRGB 表示にしています。CCD との誤差計算はこの表示変換の前に行います。

測定資料の出典は Cornell University Program of Computer Graphics, Cornell Box Data / Light Measurement Data です。[装置の解説](https://bowers.cornell.edu/cornell-box)と[検証手法に関する論文](https://www.graphics.cornell.edu/pubs/1997/PFTG97.pdf)を参照できます。等色関数は CIE (2019), Colour-matching functions of CIE 1931 standard colorimetric observer, [DOI 10.25039/CIE.DS.xvudnb9b](https://doi.org/10.25039/CIE.DS.xvudnb9b), [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) です。外部の測定表・写真・等色関数はソースアーカイブに同梱しません。
