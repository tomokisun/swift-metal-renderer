# iPhone 15 Pro 実機測定

2026年12月29日 JST に Device MCP で、USB 接続の iPhone 15 Pro（iPhone16,1、Apple A17 Pro GPU、iOS 27.2.1、低電力モード無効）を選択しました。インストール、起動、出力の取得、設定の操作、画面確認を同じ実機に限定しました。画面ミラーリング中の計測です。

## 測定結果

下表の通常描画とライブRTは **画面に表示されたフレーム** から求めた速度です。右3列はGPU完了を1枚ずつ待つ独立した測定の中央値です。静止画RTでは1回の更新で1サンプル追加し、ノイズ除去と表示を行います。

| シーン | 通常 fps | ライブRT fps | 通常 GPU ms | ライブRT GPU ms | 静止画RT GPU ms/更新 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 雪山 | 59.99 | 32.82 | 8.92 | 30.50 | 85.73 |
| 浅瀬 | 59.99 | 23.97 | 8.70 | 37.47 | 203.77 |
| 積雲 | 59.99 | 34.93 | 8.67 | 29.18 | 91.93 |
| 草原 | 59.99 | 25.51 | 14.79 | 36.15 | 134.78 |
| 砂利 | 59.99 | 59.36 | 6.76 | 14.54 | 39.66 |
| 天球儀 | 59.99 | 32.80 | 5.05 | 28.75 | 185.10 |
| 衝突 | 59.99 | 45.58 | 7.78 | 20.23 | 116.80 |

- 専用アプリ `RidgelineLab` の Release ビルドです。レンダラーとシーンは通常アプリと同じローカルパッケージです。アプリ全体の操作遅延やXcode上のシミュレータ速度は計測値に含みません。
- フィルム調を有効にした軽量設定で、出力は1280×720画素、60fpsを要求する MTKView に実際に提示しました。ライブRTは640×360画素で1本ずつ光線を追跡し、最大4散乱点、MetalFXで時間方向のノイズ除去と復元を行います。静止画は出力解像度で最大8散乱点です。
- 通常とライブはシーンごとに準備24枚、計測120枚です。正順と逆順で2回走らせ、表示された区間数の合計を各試行の表示時間の合計で割りました。正順と逆順の間の時間は含みません。未表示はこの4走ではゼロでした。シーン構築、シェーダーの初期コンパイルは含みません。描画のためのシーン時刻は提出ごとに1/60秒進めています。
- [MTLDrawable.presentedTime](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime) が正のフレームを表示済みとして、ゼロは未表示として集計しました。値は試行内で相対時刻に変換してから保存します。`--serial` は直前のコマンドバッファの完了まで次の提出を待ち、[gpuEndTime](https://developer.apple.com/documentation/metal/mtlcommandbuffer/gpuendtime) と `gpuStartTime` の差を測ります。通常とライブは準備24枚・計測72枚、静止画は準備8枚・計測32枚です。複数フレームを並行処理する場合、GPU時間は重なるため逆数を表示FPSに換算できません。
- 通常の正順は温度状態 `nominal`、逆順は `fair`、ライブ両走とも `fair` です。ライブRTの浅瀬では正順22.47fps、逆順25.70fpsでした。連続描画では、[通常の草原](../Results/iPhone15Pro/cinema-sustained-meadow.json)が3,600枚で59.77fps、表示間隔p95が16.67ms、最長29.17ms、[ライブの浅瀬](../Results/iPhone15Pro/final-sustained-lagoon.json)が1,560枚で22.05fps、p95が58.35ms、最長75.02msでした。いずれも提出したフレームの未表示はゼロです。提出そのものが遅れた場合にも表示間隔は延びます。

[全試行の集計CSV](../Results/iPhone15Pro/frames.csv) と [GPU・表示時刻の実測JSON](../Results/iPhone15Pro) を同梱しています。通常fpsは `cinema-raster` と `final-raster-reverse`、ライブfpsは `sharp-live-warm` と `sharp-live-reverse` です。直列は `cinema-serial-raster`、`final-serial-live`、`final-serial-still` を使用しました。`portrait-*` は初回版の縦画面652×1414、`*-a` と `*-serial` は初回版の横画面の記録です。[開発途中の試行](../Results/iPhone15Pro/variants) は分離しています。最初の反射まで確率的に打ち切る案は、暗い拡散面での分散が大きく不採用としました。同案での連続試行は19.67fps、未表示5枚でした。現在は最初の反射を必ず追跡し、2回目以降の暗い経路のみ生存確率で補正します。

## 物理演算

[Swift](../../Sources/DynamicsBench/Fixtures.swift) と [Rust](../Rapier/src/lib.rs) の倍精度コードを同じアプリにリンクしました。Rustの静的ライブラリはこの検証アプリ専用で、通常版やライブラリの依存に含みません。毎回新しいワールドを作り、準備を終えてからステップ時間を測ります。各ラウンドで条件の開始位置を回し、各条件の実行順を交互にしました。1ラウンドの予熱後に12ラウンドを計測し、先行エンジンを入れ替えてもう1セット計測しました。5条件とも各エンジンが先行12回、後行12回です。中央値と95パーセンタイルは1試行のステップ平均を24個並べて求めた値です。

[2セットの集計値](../Results/iPhone15Pro/physics.csv)、[1セット目](../Results/iPhone15Pro/physics-a.json)、[2セット目](../Results/iPhone15Pro/physics-b.json) を確認できます。実機の120組中119組でSwiftの所要時間が短く、回転落下の1組ではSwift 75.52 µs、Rapier 58.26 µsでした。除外せず集計しました。原因は特定していません。

## 再現

Xcode 27 と XcodeGen、rustup の stable ツールチェーンを使用します。通常のiOS開発署名でインストールできる端末が必要です。アプリ内の下部ボタンでも既定条件を開始できます。

```sh
Benchmarks/Device/build.sh DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_STYLE=Automatic
python3 Benchmarks/Device/summarize.py
```

Device MCP の `list_devices` と `select_device` で対象の実機を決め、以降の呼び出しはすべて同じUDIDを明示します。`install_app` で `.build/phone-lab/Build/Products/Release-iphoneos/RidgelineLab.app` をインストールし、`launch_app` に下記の引数を渡します。Bundle IDは `com.tomokisun.MetalRenderer.RidgelineLab` です。`get_app_output` の `LAB DONE` を確認した後、`app_files` で `Documents/lab-<mode>.json` をモードごとに別名で保存します。計測を完了したファイルだけを `summarize.py` の引数に渡すフォルダに配置します。

```text
--mode physics --rounds 12
--mode physics --rounds 12 --rapier-first
--mode raster
--mode live
--mode raster --scenes impact,armillary,gravel,meadow,cumulus,lagoon,alpine
--mode live --scenes impact,armillary,gravel,meadow,cumulus,lagoon,alpine
--mode raster --serial --frames 72
--mode live --serial --frames 72
--mode still --serial --warmup 8 --frames 32
--mode raster --frames 3600 --scenes meadow
--mode live --frames 1560 --scenes lagoon
```
