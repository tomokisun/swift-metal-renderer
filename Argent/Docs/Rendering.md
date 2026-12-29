# 光線を画素にするまで

Argent の座標は右手系で、上が +Y、長さは mm です。形状の輪郭や法線、表面座標を Swift が決めます。画素に届く光、被写界深度、撮像、現像は Metal が計算します。

## 1. 形状

[Mesh](../Sources/Argent/Mesh.swift) はローカル座標の頂点と三角形の組です。`Stage.place` がスケール、回転、平行移動を順に適用します。法線は逆転置で変換し、鏡映では頂点の順を反転します。改めて検証してからシーンに追加するため、無効なメッシュでシーンが一部だけ変わることはありません。

[Workshop](../Sources/Workshop) では回転面、断面の掃引、曲面パッチ、面取りした板、丸い溝を組み合わせています。刻印の字形も線分と曲線で定義しました。

| 被写体 | 形状と光学上の工夫 |
| --- | --- |
| カメラ | 段付きの鏡筒、平滑な曲面を持つ3枚のレンズ、絞り羽根、細かな溝を切ったダイヤル、スリットのあるネジを個別に構成 |
| フィルム | 紙の折り返し、スプール、円筒上の印刷、フィルム端の穴、革と縫い糸を立体化 |
| 陶器とコーヒー | わずかにいびつな回転面、液面の盛り上がり、曲面の気泡、金属のスプーン、織り目と折れのある布 |
| 夜の窓 | 発光する窓と電球、支持具、室内の照明、離れた建物を配置し、絞りと距離でぼけの大きさを決定 |
| 柑橘 | 房の境界、油胞、果肉の小袋、白い繊維、葉脈、屈折する水滴を mm 単位で配置 |

[Pour.swift](../Sources/Argent/Pour.swift) と [Pour.metal](../Sources/Argent/Shaders/Pour.metal) は、順番に注いだ円盤状の液体が既存の表面を押し広げる動きを逆にたどります。生成するのはミルクの濃度と注いだ時期を表す2成分です。泡の色や法線は交点で求めます。粘性流体全体を解く手法ではありません。

## 2. 光の輸送

[Engine.prepare](../Sources/Argent/Engine.swift) は Swift の頂点とインデックスを Metal バッファに転送し、GPU 上で三角形の加速構造を作ります。ガラスの反射を分割する版と確率的に一方を追う版があり、それぞれで使用する材質に応じてパイプラインを特殊化します。カメラだけのシーンでは有機物の表面計算・拡散・湯気の分岐を除けます。[Apple の加速構造の解説](https://developer.apple.com/documentation/metal/ray-tracing-with-acceleration-structures)と[関数の特殊化](https://developer.apple.com/documentation/metal/using-function-specialization-to-build-pipeline-variants)を参照しました。

[Integrate.metal](../Sources/Argent/Shaders/Integrate.metal) が光路を追い、[Illumination.metal](../Sources/Argent/Shaders/Illumination.metal) が矩形の面光源と材質による方向サンプリングを組み合わせます。反射は粗さと方向性を持つ GGX と拡散反射です。直接光の遮蔽には他の発光面も含めます。任意形状の発光メッシュは、光路が表側に到達したときに放射輝度を足します。小さな発光体だけを主照明にするとノイズが増えるため、室内の広い光源には面光源を使っています。反射光の出発点は、交点の座標と三角形の辺の大きさに応じて移動させます。

手法の参考は [PBRT 第4版のパストレーサー](https://www.pbr-book.org/4ed/Light_Transport_I_Surface_Reflection/A_Better_Path_Tracer)、[GGX の可視法線分布](https://jcgt.org/published/0007/04/01/)、[球冠によるサンプリング](https://arxiv.org/abs/2306.05044)、[浮動小数点精度と自己交差](https://developer.nvidia.com/blog/solving-self-intersection-artifacts-in-directx-raytracing/)です。交差補正はこの実装で実測した近似です。

[Optics.metal](../Sources/Argent/Shaders/Optics.metal) はガラス界面のフレネル反射、屈折、全反射と単層の反射防止膜を扱います。膜の干渉を 620、545、460 nm の3点で近似し、ガラス内部では光路長に応じて吸収を計算します。多重反射は確率的な分岐を含みます。ガラスと液体が接する面では、法線側の媒質も指定できます。任意の入れ子を交差順から自動判定するスタックは使いません。

[光源から始まる経路](LightPaths.md)を指定した場合は、面光源から拡散面に至るガラス越しの光を事前に積算します。アッベ数を指定したガラスでは波長に応じて屈折率を変えます。発光面に拡散反射率を設定した場合は、放射した光と面に戻って反射した光を別々に推定します。

[Diffusion.metal](../Sources/Argent/Shaders/Diffusion.metal) は拡散反射の一部を近傍の同一材質へ移します。距離は2つの指数分布から選び、接平面内の点を実際の曲面に投影します。別の材質に当たったときは局所の反射に戻します。[正規化拡散の反射プロファイル](https://www.seanet.com/~myandper/abstract/memo1504.htm)を参考にした近似で、内部光路の完全なランダムウォークとは差があります。葉には薄い面の裏側から入る拡散光も使います。

[Vapor.metal](../Sources/Argent/Shaders/Vapor.metal) は、浮力を模した時間依存の密度場を、視点から最初の遮蔽物まで積分します。湯気による間接光の多重散乱は省略しています。

## 3. レンズと現像

撮影側は標準の薄レンズモデルと[球面レンズを通す方式](Optics.md)から選べます。薄レンズモデルでは結像式で像距離を求め、長辺 36 mm を標準に短辺を画面の縦横比に合わせます。多角形の絞り内と露光区間に光線を分配し、ピント送り、像面倍率の変化、被写界深度、カメラの移動によるブレを積分します。`fStop` は開口の大きさ、`ev` は露出補正です。撮影側の薄レンズと、被写体として置いたカメラのガラスは別々に計算します。

- **フィルム**では周辺減光、光の拡散、ハイライトの圧縮と細かな粒子を適用します。
- **ベイヤー**では波長・実効 F 値・画素間隔から光の広がりを近似し、RGGB の各画素で1色分の電荷を計算します。光子数に依存するノイズと読み出しノイズを加えて14ビットに量子化し、縦横の勾配を使って欠けた色を復元します。最後に近傍の色差の整合性を使い、白黒の境に出る偽色を抑えます。

[Capture.metal](../Sources/Argent/Shaders/Capture.metal) は特定機種の実測プロファイルを使いません。ノイズモデルの参考は [EMVA 1288 Linear](https://www.emva.org/wp-content/uploads/EMVA1288Linear_4.0Release.pdf)、色補間の参考は [Malvar らのベイヤー補間](https://home.cis.rit.edu/~cnspci/references/dip/demosaicking/malvar2004.pdf)です。

## 4. 積算と表示

各画素に線形 RGB の平均、輝度の分散に必要な量、最初の交点の反射色・粗さ・法線・距離を記録します。表示時の平滑化は材質と奥行きの境界をまたがないように重み付けします。

- 均一積算では全画素を同じ回数だけ評価します。異なるバッチ分割でも同じ画素番号とサンプル番号を使います。
- 適応積算では独立した予備露光を行い、8×8画素の領域ごとに必要なサンプル数を先に決めます。予備露光を最終推定から除きます。
- 操作中の [Track.metal](../Sources/Argent/Shaders/Track.metal) は前のカメラへ再投影します。奥行きや面の向きに矛盾があれば履歴を捨てます。履歴は表示専用で、現像前のデータには入りません。
- [Photograph.swift](../Sources/Argent/Photograph.swift) の高精細撮影は、空間フィルターの最大半径7画素をタイルの外側にも描きます。中央だけを合成してから全画面で光学処理を行います。RAW ファイルは一時ファイルに走査線単位で書き、完了時に置き換えます。

PNG は sRGB です。OpenEXR は [OpenEXR のファイル仕様](https://openexr.com/en/latest/OpenEXRFileLayout.html)に沿う非圧縮 B・G・R の走査線データで、sRGB と同じ原色、D65 白色点、線形伝達を使います。[FilmFile.swift](../Sources/Argent/FilmFile.swift) にエンコーダーがあります。RGB は絶対放射測定値ではありません。
