# 25秒の映像を描画する

[Film](Sources/Film/Movie.swift) は Swift パッケージから `MetalRenderer` と `LandscapeScenes` を読み込む、無音の動画出力例です。macOS 27、Xcode 27 とレイトレーシング対応 GPU を使います。リポジトリのルートから実行します。

```sh
swift run --package-path Examples/Film -c release Film proof.mp4 --quick --proof
swift run --package-path Examples/Film -c release Film showcase.mp4
```

出力は H.264、Rec.709、1920×1080、24 fps、25秒、600フレームです。同名のファイルがある場合は停止します。`--quick` は960×540で2時点×2サンプルに減らします。`--proof` は各カットの開始・中央・終了の3時点だけを抜き出します。

| 秒 | カット | 焦点距離 | 絞り | 露光の分割数 | 総spp |
| --- | --- | ---: | ---: | ---: | ---: |
| 0〜4 | 雪山への接近 | 35 mm | F8 | 4 | 36 |
| 4〜8 | 積雲のそばを移動 | 24 mm | F8 | 4 | 32 |
| 8〜11 | 水面を見下ろす | 24 mm | F6.3 | 8 | 96 |
| 11〜14 | 草原の手持ち撮影 | 24 mm | F8 | 4 | 48 |
| 14〜17 | 砂利のピント送り | 85 mm | F3.2 | 6 | 96 |
| 17〜19 | 天球儀の全景 | 50 mm | F4 | 8 | 96 |
| 19〜21 | 回転する天球儀の接写 | 135 mm | F2 | 8 | 128 |
| 21〜25 | 剛体衝突のスロー再生 | 50 mm | F3.2 | 16 | 96 |

1. カットごとに [ExposureRenderer](../../Sources/MetalRenderer/ExposureRenderer.swift) を作ります。シャッター角180°で1/48秒を積分します。被写体の時刻は雪山の雲が2.2倍速、最後の衝突が0.51倍速です。カメラは別の時間軸で連続的に動きます。
2. [AVAssetWriterInput.PixelBufferReceiver](https://developer.apple.com/documentation/avfoundation/avassetwriterinput/pixelbufferreceiver) のプールから借りたBGRAピクセルバッファを、Core Video経由でMetalテクスチャとして共有します。
3. `render(to:)` でフィルム処理を適用し、GPU完了後にエンコーダへ渡します。中間画像ファイルやCPUへの画素読み戻しは不要です。

この映像はオフラインで積算しました。操作中の性能は [Mac](../../Benchmarks/README.md) と [iPhone](../../Benchmarks/Device/README.md) の実測を参照してください。
