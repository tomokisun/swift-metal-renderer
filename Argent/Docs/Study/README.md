# 実写との識別試験

**初回の32組では CLIP と SigLIP の両方が、全組で実写の方を高く評価しました。** 白い撮影台とカフェに変更した再試験でも同様でした。実写と区別できないという目標は、この試験では達成できていません。人間の正答率や誤認率は測っていません。

別の被写体については[雨の窓29組の二択試験](Rain/README.md)を、空間的な光の分布については[コーネル大学の実測値との比較](Physical/README.md)を参照してください。

## 比較条件

CG はすべて Argent の Swift コードと Metal カーネルから生成しました。比較用の写真をレンダラーへ渡していません。実写画像と判定モデルは別の評価ディレクトリに保管し、配布アプリ、作例、ソースアーカイブには含めていません。

- 被写体はフィルムカメラ16組とコーヒー16組です。それぞれ CG 1枚と実写1枚を組にしました。32人の異なる作者名で、被写体と撮影機種を確認できる Wikimedia Commons の写真を選びました。出典、作者名、ライセンス、原画像の照合値を [Pairs.csv](Pairs.csv) にまとめました。
- CG は 1080 × 810、1画素あたり平均576サンプル、独立した予備露光40サンプルを含みます。最初の撮影条件を [study_frames.sh](../../Tools/study_frames.sh) に記録しています。
- モデルは [CLIP ViT-B/32](https://huggingface.co/openai/clip-vit-base-patch32) と [SigLIP B/16 224](https://huggingface.co/google/siglip-base-patch16-224) です。手元に用意した重みをそのまま使用し、学習や追加学習は行っていません。
- 画像をシャッフルして、それぞれのモデルの標準前処理を適用しました。モデルが見る情報は画素と共通の英文だけです。「写真」と「CG」を表す3対の英文の類似度の差を平均し、組内で値の大きい方を実写と判定しました。ファイル名、撮影機種、ライセンスは判定に使いません。[判定コード](../../Tools/photo_observer.py)で英文を確認できます。

## 結果

| 描画条件 | CLIP 正答 | SigLIP 正答 | CLIP 同種内 AUC | SigLIP 同種内 AUC |
| --- | ---: | ---: | ---: | ---: |
| 当初の机と陶器 | [32/32](clip.csv) | [32/32](siglip.csv) | 1.0000 | 0.9961 |
| 白背景とカフェ、フィルム現像 | [32/32](film/clip.csv) | [32/32](film/siglip.csv) | 0.9980 | 1.0000 |
| 白背景とカフェ、ベイヤー現像 | [32/32](bayer/clip.csv) | [32/32](bayer/siglip.csv) | 0.9980 | 1.0000 |
| 同一条件で再撮影、薄レンズ | [32/32](thin/clip.csv) | [32/32](thin/siglip.csv) | 0.9980 | 1.0000 |
| 同一条件で再撮影、6枚または8枚の撮影レンズ | [32/32](compound/clip.csv) | [32/32](compound/siglip.csv) | 0.9980 | 1.0000 |

AUC は同じ種類の被写体で可能な実写と CG の総当たり比較です。実写が高い割合を集計し、同点は0.5としました。1に近いほど区別が容易です。再試験は同じ32枚の実写を再利用しています。構図とレンズ設定を引き継ぎ、背景・器・照明をまとめて変えた条件です。個々の変更の因果効果は分離できません。2種類の現像には同じ露光データを使いました。

初回の画面全体では、輝度信号の画面平均の中央値が、カメラで CG 0.231、実写 0.481、コーヒーで CG 0.459、実写 0.461 でした。コーヒーでは暗部と明部の差が小さく、5・95パーセンタイルの中央値は CG 0.190〜0.716、実写 0.094〜0.836 でした。[輝度と色の集計](tone.csv)は表示用 RGB の統計で、物理的な照度は示しません。

同じ組を中央の幅・高さ各33%まで絞った場合の正答数は [CLIP 28/32](clip-detail.csv)、[SigLIP 30/32](siglip-detail.csv) でした。中心に写るものも変わるため、背景だけの影響とは断定できません。

### 撮影レンズの効果

撮影レンズだけを変更した32組の CG も別途描きました。同じバージョンで、白い背景とカフェ、同じカメラ位置・絞り・焦点距離、ベイヤー現像に揃えています。設定は [reshoot.py](../../Tools/reshoot.py) の `--compare-lenses` で確認できます。焦点距離45 mm 未満なら広角（3枚の画像）、それ以上で合焦距離が焦点距離の5.2倍未満なら接写（5枚）、残りを標準（24枚）にしました。設計による歪曲・周辺減光・像倍率の変化は残しています。

薄レンズから複数枚のレンズに変えたとき、CG に対する「写真」と「CG」のスコア差が写真側に動いた画像は、CLIP で20/32、SigLIP で18/32でした。変化量の中央値は順に +0.0462、+0.0198 です。モデルごとの出力値の差であり、確率ではありません。**どちらのモデルでも組内の判定は1件も変わりませんでした。** これらは同じ写真を繰り返し用いた比較で、独立した160組の試験としては扱えません。プリズムとグラスの光学作例はこの比較の対象外です。

### 読み取れる範囲

実写には製品の種類、背景、画角、加工、圧縮のばらつきがあります。CG は限られた形状を何度も撮影しています。製品名や画作りの違いだけでも判定できる可能性があります。2つのモデルは知覚実験専用の評価器ではなく、この結果を人の見分けやすさや実写との一致度に変換することはできません。

## 人が回答する場合

[目視テストの準備](../../Tools/prepare_trial.py)は、CG を描いた後に実写と CG を同じ表示条件に整え、ローカルのテストページを作ります。配布アーカイブには空のテンプレートと準備プログラムだけを収録しています。実写はレンダラーに読み込ませません。第三者の写真を含むため、生成先には公開サイトや配布フォルダを指定しないでください。

- 対象はカメラとコーヒーの計32組（複数枚レンズの条件）、[雨の窓](Rain/README.md)の29組です。
- 24問なら各題材8組ずつ、61問ならすべてを出題します。順序をシャッフルし、実写の位置が左右にほぼ同じ回数ずつ現れるようにします。Exif の向きを反映し、色プロファイルがある場合は sRGB に変換して、中央の4:3を672 × 504画素に揃えます。形式は同じ JPEG です。
- 回答が終わるまで正否は表示しません。保存ボタンで端末内に結果を JSON として書き出せます。サーバーへの送信機能はありません。目視テストの結果は機械判定とは分けて扱います。あらかじめ作品を見ている人には学習効果が生じるため、その場合の結果は初見での識別率とは異なります。

```sh
python3 Tools/prepare_trial.py "$PHOTOS" .build/comparison/lenses/compound .build/RainStudy .build/PrivateTrial
open .build/PrivateTrial/Index.html
```

## 再評価

Python 3、NumPy、Pillow、PyTorch、Transformers、SentencePiece が必要です。記録時は PyTorch 2.9.1 と Transformers 4.57.6 を使用しました。写真は [Pairs.csv](Pairs.csv) の出典と利用条件を確認し、対応する `id.jpg` の名前でローカルに用意します。判定前に SHA-256 を照合します。CG の `renderSHA256` は初回作成時の記録です。後続の形状・描画処理の改良や GPU の違いによって出力は変わり得ます。

以下はパッケージのルートで実行します。`WEIGHTS` の下に `clip/` と `siglip/`、`PHOTOS` の下に評価用の JPEG を置きます。これらをアプリに組み込む必要はありません。

```sh
swift build -c release
bash Tools/study_frames.sh .build/comparison/base
python3 Tools/reshoot.py .build/comparison/alternate
python3 Tools/reshoot.py .build/comparison/lenses --compare-lenses
python3 Tools/photo_observer.py Docs/Study/Pairs.csv .build/comparison/base "$PHOTOS" "$WEIGHTS" .build/comparison/scores
python3 Tools/study_diagnostics.py Docs/Study/Pairs.csv .build/comparison/base "$PHOTOS" "$WEIGHTS" .build/comparison/detail
```

2回目の `photo_observer.py` では対象フォルダに `.build/comparison/alternate/film` または `.build/comparison/alternate/bayer` を指定します。レンズの比較では `.build/comparison/lenses/thin` と `.build/comparison/lenses/compound` を指定し、出力先もそれぞれ別にします。公開元で差し替えられた画像は別の標本として扱ってください。
