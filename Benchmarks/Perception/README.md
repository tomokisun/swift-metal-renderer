# 実写とレンダーの二択試験

2026年12月29日、Mac上で実写とCGを左右に並べ、実写だと思う方を選ぶ試験を行いました。**改良版の追加試験では、参加者1名が20組中17組で実写を選び、3組でCGを選びました。** 2種類の機械判定は各19組で実写を選びました。偶然の正答率は50%です。今回の試験では実写と区別できました。

## 観測結果

正答数は実写を正しく選んだ組数です。人の回答とモデルによる自動判定は別々に集計しました。

| 画像セット | 参加者1名 | CLIP | SigLIP | 記録 |
| --- | ---: | ---: | ---: | --- |
| 初回・5題材各8組 | 40/40 | 40/40 | 40/40 | [人の集計](../Results/Perception/human-summary.csv)・[機械](../Results/Perception/scores.csv) |
| 改良版・同じ写真とカメラ配置 | 再出題せず | 40/40 | 40/40 | [機械](../Results/Perception-v2/scores.csv) |
| 改良版・新しい写真と撮影位置、実寸レンズと露光 | 17/20 | 19/20 | 19/20 | [人の集計](../Results/Perception-optical/human-summary.csv)・[機械](../Results/Perception-optical/scores.csv) |
| 追加20組・同じ画角で撮影効果を無効化 | 再出題せず | 19/20 | 19/20 | [機械](../Results/Perception-control/scores.csv) |

| 追加試験の題材 | 人 | CLIP | SigLIP |
| --- | ---: | ---: | ---: |
| 雪山 | 4/4 | 4/4 | 3/4 |
| 積雲 | 4/4 | 4/4 | 4/4 |
| 砂利 | 2/4 | 3/4 | 4/4 |
| 浅瀬 | 3/4 | 4/4 | 4/4 |
| 草原 | 4/4 | 4/4 | 4/4 |

- 改良版の追加20組で人がCGを選んだ割合は15%です。正答率85%の参考値として、各組を独立と仮定した Wilson 95% 区間は64.0〜94.8%です。同じ人が同じシーンの別構図を見ており、一般の観客の識別率を推定するには十分な試験ではありません。
- 参加者は過去の作例を知り得る状態で、初回の前に機械判定の集計値も共有済みでした。どちらが実写かは回答中に開示していません。追加20組は初回と画像ファイルが重複せず、機械判定結果を回答後に共有しました。写真の撮影者や撮影場所には共通点があります。人の2回の差を、改良の因果効果とは解釈できません。
- 同一の追加20組で、絞りによるぼけ、手持ちの揺れ、時間積分、フィルム処理をまとめて無効にすると、両モデルとも全20組の選択が有効時と一致しました。この実験から撮影効果だけの優位性は示せません。
- 改良版の40組について、全ペアの左右と提示順を反転する検査も実行しました。両モデルとも40/40組で選択が反転し、反転前後のスコア差の和は全組でゼロでした。[反転時の記録](../Results/Perception-v2/reversed)も保存しています。

## 条件

1. [初回の写真40枚](Photographs.csv) は34人、[追加写真20枚](Additional.csv) は18人の撮影者によるものです。Wikimedia Commons の公開情報から撮影機種、作者、ライセンスを確認しました。同じ題材の写真を選び、CGとの明白な違いになる人物や飛行機の翼が目立つ候補は外しました。同一地点の厳密な再現ではなく、構図・天候・カメラ処理の違いも手掛かりになります。写真の撮影情報は真正性を保証するものではありません。
2. CGは1280×720、高精細、256 spp、最大8散乱点です。[40構図](shots.py)はカメラの位置と角度、時刻、太陽を指定しました。[追加20構図](optical_shots.py)は24〜85 mmのレンズ、24 fpsで180°のシャッター、手持ち強度0.38、8時点×32 sppです。ピンホール対照では近距離での画角変化も合わせました。試験用写真はCGの背景やテクスチャに使っていません。
3. [Normalize.swift](Normalize.swift)で両側とも画像の向きを反映し、中央を16対9に切り抜き、sRGB・960×540・JPEG品質0.92に統一しました。元ファイル名や撮影情報を渡しません。元の写真に残る圧縮痕やカメラ処理までは除去できません。
4. [prepare.py](prepare.py)で各題材の実写位置を左右同数にし、出題順を無作為化しました。回答用の `Deck` と採点用の `key.json` を分け、画像のSHA-256も保存しました。[Study.swift](Study.swift)は参加時に再度順番を混ぜ、左右も参加ごとに一括で入れ替える場合があります。全回答後に採点します。氏名や端末IDは保存しません。個人の回答ファイルはソース配布物に含めません。
5. [observe.py](observe.py)は学習済みの[OpenAI CLIP ViT-B/32](https://huggingface.co/openai/clip-vit-base-patch32)と[Google SigLIP B/16](https://huggingface.co/google/siglip-base-patch16-224)を固定してローカルで動かしました。写真とCGを表す3対の文に対するロジットの差を平均し、大きい方を実写として選択します。ファイル名や正解表をモデル入力にせず、判定を保存してから[採点](grade.py)しました。追加学習はしていません。事前学習データと公開写真の重複の有無は不明です。

## 再実行

リポジトリのルートから実行します。下記の例は改良版です。初回は当時のソース一式 `Products/MetalRenderer-evaluated-v1.zip` を使います。撮影済みデータがある出力先は上書きせず、新しいフォルダで実行してください。異なるGPUやツールチェーンでは出力が完全に一致しない場合があります。

```sh
swift build --scratch-path .build/photo-run -c release --product render
export RENDER_BIN="$PWD/.build/photo-run/release/render"
uv venv --python 3.12 .build/perception-env
uv pip install --python .build/perception-env/bin/python -r Benchmarks/Perception/requirements.txt
PY="$PWD/.build/perception-env/bin/python"
P=Benchmarks/Perception
D=.build/perception
"$PY" "$P/optical_shots.py" "$D/images"
"$PY" "$P/prepare.py" "$D/photos" "$D/images" "$D/test" --optical --seed 2026122902
"$PY" "$P/observe.py" "$D/test/Deck" "$D/models" "$D/output" --download
"$PY" "$P/grade.py" "$D/test/key.json" "$D/output/clip.json" "$D/output/siglip.json" --csv "$D/scores.csv"
"$PY" "$P/reverse.py" "$D/test" "$D/models" "$D/output" "$D/reversed"
"$PY" "$P/build-study.py" "$D/test" "$D/Study.app"
open "$D/Study.app"
```

写真は出典に記載された公開URLから取得し、SHA-256が異なれば停止します。初回のモデル取得後は `--download` を外せます。同じ写真・別の描画条件を再計測するときは `optical_shots.py` に `--control` を付け、別の保存先に出力します。40組の再描画では `shots.py` を使い、`prepare.py` の `--optical` と `--seed` を外します。人の回答はアプリと同階層の `PhotoResponses` に保存されます。対象のキーと回答ファイルを `grade.py` に渡して集計できます。
