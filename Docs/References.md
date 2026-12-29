# 設計で参照した資料

目標は、Swift からシーンを記述し、Apple の GPU で対話的な描画と高品質な静止画の両方を作れることです。以下は機能を選ぶ際に照合した公開情報です。この環境で同じ入力を与えて直接比較した外部実装は、Blender Cycles と Rapier です。[測定値と比較上の注意](../Benchmarks/README.md) を別に記載しています。

## 作品とボリューム

- koher さんの [Swift と Metal の投稿](https://x.com/koher/status/2130100636310192505) と [レンダラーで描いた4例](https://x.com/koher/status/2136308081277772226) が出発点です。投稿本文の確認に [公開タイムライン](https://www.sotwe.com/koher) を使い、添付されていた [雪山](https://pbs.twimg.com/media/HaWdWVabYAAMBAW.jpg)、[浅瀬](https://pbs.twimg.com/media/HaWdWVZboAAwsAn.jpg)、[草原](https://pbs.twimg.com/media/HaWdWVWaMAAO1aY.jpg)、[砂礫](https://pbs.twimg.com/media/HaWdWVUbQAAL_7C.jpg) を見比べました。各作例の形状・材質は手続き的に生成しています。
- Kyle McDonald 氏の [Neural Clouds](https://kylemcdonald.github.io/neural-clouds/)、[処理の解説](https://kylemcdonald.github.io/neural-clouds/process/)、[公開実装の学習手順](https://github.com/kylemcdonald/neural-clouds/blob/main/offline/README.md) を参照しました。直接光と多重散乱の分離、複数の広さでの可視性の参照、GPU 上での小規模な推論を採用しました。本実装は複数の雲配置を Swift と Metal で生成し、独自のネットワークを学習しています。リンク先のグリッド・映像・学習済み重みは配布物に含みません。
- [Deep Scattering](https://arxiv.org/abs/1709.05418) の階層的な密度情報と放射輝度予測を参照し、計算量と入力の局所性を検討しました。今回の検証は自作した手続き生成分布に限定しています。
- [Hillaire の大気散乱モデル](https://doi.org/10.1111/cgf.14050) から、光学特性を先に積分して描画時に参照する設計を検討しました。この実装では地球の曲率、空気・エアロゾルとオゾンの密度を使います。高次散乱は簡易式です。

## レンダリングの比較

| 資料 | 着目点と実装への反映 |
| --- | --- |
| [Apple の Metal レイトレーシング](https://developer.apple.com/videos/play/wwdc2021/10150/) と [加速構造](https://developer.apple.com/documentation/metal/mtlaccelerationstructure) | 三角形とインスタンスを分離しました。動くモデルは上位の加速構造を更新し、ラスタライズ用の頂点・インデックスを共有します。 |
| [Metal 4 と MetalFX](https://developer.apple.com/videos/play/wwdc2025/211/) と [リアクティブマスク](https://developer.apple.com/documentation/metalfx/mtlfxtemporaldenoisedscalerbase/reactivemasktexture) | ライブ RT で動き、深度、粗さ、材質と反応マスクを渡し、履歴が不安定な反射面の残像を抑えます。コマンドの発行には `MTLCommandQueue` を使用します。 |
| [Blender Cycles のサンプリング](https://docs.blender.org/manual/en/5.0/render/cycles/render_settings/sampling.html) | サンプル数、適応停止、ノイズ除去を分けました。比較では両側の適応停止とノイズ除去を切り、同一のカメラと光源で測定しました。 |
| [Unreal Engine の Lumen](https://dev.epicgames.com/documentation/en-us/unreal-engine/lumen-technical-details-in-unreal-engine) と [Path Tracer](https://dev.epicgames.com/documentation/en-us/unreal-engine/path-tracer-in-unreal-engine) | 操作中の応答と、時刻を固定した積算描画を区別しています。画面空間の反射には視野外を表現できない制約があるため、RT ではシーン全体に対して交差を調べます。 |
| [Unity HDRP のパストレーシング](https://docs.unity3d.com/Packages/com.unity.render-pipelines.high-definition@17.0/manual/Ray-Tracing-Path-Tracing.html) | カメラを変えた際に蓄積を破棄し、追跡する深さとサンプル数を個別に設定可能にしました。 |
| [Open Image Denoise](https://github.com/RenderKit/oidn) と [SVGF](https://research.nvidia.com/labs/rtr/publication/schied2017spatiotemporal/) | ノイズ除去の補助情報を比較しました。静止画では分散、法線、深度、反射色を使う自前の à trous フィルタ、ライブ RT では MetalFX を使っています。 |

光輸送の詳細は [PBRT 第4版の多重重点サンプリング](https://www.pbr-book.org/4ed/Light_Transport_I_Surface_Reflection/A_Better_Path_Tracer)、[Heitz の GGX 可視法線](https://jcgt.org/published/0007/04/01/)、[Ureña らの球面上の矩形サンプリング](https://www.ugr.es/~curena/publ/2013-egsr/)、[Burley の Owen スクランブル](https://www.jcgt.org/published/0009/04/01/) を参照しました。これらを [Scattering.h](../Sources/MetalRenderer/Shaders/Scattering.h) と [PathTracing.h](../Sources/MetalRenderer/Shaders/PathTracing.h) に実装しています。

## 剛体シミュレーションの比較

| 資料 | 着目点と採用範囲 |
| --- | --- |
| [Jolt のモーション品質](https://jrouwe.github.io/JoltPhysics/_motion_quality_8h.html) と [性能試験](https://github.com/jrouwe/JoltPhysics/blob/master/Docs/PerformanceTest.md) | 離散判定と掃引の使い分け、複数種類の入力での測定を参考にしました。高速度の球に対して相対運動で最初の接触時刻を求めます。 |
| [PhysX の剛体力学](https://nvidia-omniverse.github.io/PhysX/physx/5.8.0/docs/RigidBodyDynamics.html) | 摩擦を接平面上の2成分で扱い、合力の大きさが摩擦円を越えないようにします。 |
| [Box2D Solver2D](https://box2d.org/posts/2024/02/solver2d/) と [Bullet の逐次インパルス法](https://github.com/bulletphysics/bullet3/blob/master/src/BulletDynamics/ConstraintSolver/btSequentialImpulseConstraintSolver.cpp) | 前ステップからの初期値、累積インパルスの制限、位置補正による余分な運動エネルギーの防止を参考にしました。 |
| [Rapier の連続衝突判定](https://rapier.rs/docs/user_guides/javascript/rigid_body_ccd/) | 衝突の見逃しに加え、衝突時刻以降の残り時間の扱いを比較しています。倍精度の Rust 版を独立した参照実装として実測しました。 |
| [Havok Physics](https://www.havok.com/havok-physics/) と [RealityKit の CCD](https://developer.apple.com/documentation/realitykit/physicsbodycomponent/iscontinuouscollisiondetectionenabled) | CCD の適用範囲を検討しました。自作ライブラリは高速な球に指定して使い、すべての凸体や回転する形状の連続判定は保証しません。 |

## 撮影と表示の評価

- [ARRIのシャッター解説](https://www.arri.com/resource/blob/178016/ad23969317dafff402f0902d47bb4ab7/alexa-studio-electronic-and-mirror-shutter-white-paper-data.pdf#page=7) を参考に、シャッター角とフレームレートから露光区間を決めました。時刻ごとの姿勢、焦点面、照明から放射輝度を積分します。
- [Burleyの拡散モデル](https://blog.selfshadow.com/publications/s2015-shading-course/burley/s2015_pbs_disney_bsdf_notes.pdf#page=7)、[PBRTの表面下散乱](https://www.pbr-book.org/3ed-2018/Light_Transport_II_Volume_Rendering/Sampling_Subsurface_Reflection_Functions)、[GPU Gems 3の肌の描画](https://developer.nvidia.com/gpugems/gpugems3/part-iii-rendering/chapter-14-advanced-techniques-realistic-real-time-skin) を参考に、直接照明の局所反射とRGB別の拡散を分けました。
- [Metalの関数特殊化](https://developer.apple.com/documentation/metal/mtllibrary/makefunction%28name%3Aconstantvalues%3A%29) を利用し、ライブRTでそのフレームに含まれる材質や照明に応じたパイプラインを使います。[表示時刻](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime) とコマンドバッファのGPU実行時間は別々に計測しています。
- [地表の素材](Photography.md#地表の素材) と [実写試験用写真の出典](../Benchmarks/Perception/README.md) は用途を分けています。実写試験で用いた画像、機械判定モデル、Rapier はレンダラーの実行に不要です。
