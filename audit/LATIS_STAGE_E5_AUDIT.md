# LATIS Stage E5 实施前审计

审计对象：git `d3cb80cd`（E4 提交后的源码；E4 冻结二进制 `fd6172e1…`，运行 `results/stage_e4/e4-20261029-final`）。以下以当前源码为准，先审计、后定义 E5 的类型。

## 1. E4 工件：Hole、Skeleton、Artifact 的真实数据结构

| 类型 / 函数 | 位置 | 内容 |
|---|---|---|
| `IntExpr = ILit Int | IHole HoleId | IOff HoleId Int` | `Output.Template` | `IOff h d` 是从 `h` 派生的关系（渲染时 `evalInt` 读 `h` 加 `d`），不是独立变量 |
| `ColourExpr = CLit | CHole`，`BackgroundT = BgLit | BgHole | BgNone` | 同上 | `BgNone` = 对象覆盖全画布，渲染时若有未覆盖像素即 `Left`；它**不是**"背景可任意指定" |
| `SceneT = TCanvas w h bg [CollectionT]`，`CollectionT = TSingle ObjectT | TRepeat ObjectT count (dx,dy)` | 同上 | 一个 Hole 可以被多个槽引用（如 2dc579da 的 `Canvas(?0x?0)`） |
| `renderScene :: SceneT -> Bindings -> Either String Rendered` | 同上 | 唯一的像素生成路径：对象不交、不出画布、`BgNone` 全覆盖；返回像素来源 |
| `holesOf :: SceneT -> ([HoleId],[HoleId])` | 同上 | 独立整数 Hole / 颜色 Hole（首次出现序） |
| `HoleInfo { hiId, hiType, hiRole, hiValues :: [(case,value)], hiConstraints, hiOrigin="OutputObserved", hiInputBinding="NotAttempted" }` | 同上 | `hiValues` 是训练输出观测值：E5 只能用作**拟合目标**，运行时不可读 |
| `Skeleton { skScene, skBindings :: [(case,Bindings)], skHoles, skViews, skRoles, skCost, skAmbiguity, skRenderOk, … }` | `Output.Induce` | `skBindings` 即每 case 的 θ_j^O |
| `InduceResult { irStatus, irBest, irAlternatives, irScenes, … }`；`induceOutputSkeleton :: InduceConfig -> [Grid] -> InduceResult` | 同上 | 只读输出；`irAlternatives` 是有界备选骨架（≤6） |
| `artifactJSON` | 同上 | `OutputSkeletonArtifact` v1：骨架 + Hole（含观测值）+ Witness |

角色路径（`hiRole`）给出每个 Hole 的结构位置：`canvas/width|height|background`、`object<k>/x|y|colour`、`object<k>/shape/rect/<0..3>`（局部帧矩形坐标：0,2 为 x 向，1,3 为 y 向）、`object<k>/shape/minuend|subtrahend|left|right/...`、`class<k>/count|dx|dy`。E5 由此给 Hole 赋**帧**：x 坐标 / y 坐标 / x 长度 / y 长度 / 计数 / 颜色。

## 2. 输入侧可用的 Feature（已有代码，不虚构）

| 来源 | 位置 | 可复用 |
|---|---|---|
| 视图与对象 | `Geometry.View.viewRegions :: ViewId -> Grid -> Either String ViewResult`（4 视图；对象 = 单色 4 连通分量，`rgPixels`、`rgColors`）；`resolveBackground` 给视图背景色 | 对象的颜色、bbox（x,y,w,h）、面积、数量；视图背景色（`UniformBorderColor`/`UniqueMostFrequentColor` 有色，`NoBackground` 无，`Legacy` 恒 0） |
| Region 树与 Selector | `Region.Program.treeFor :: PartitionBudget -> ViewId -> Grid -> Either String RegionTree`（深度 1）、`resolveSelector`（7 类 Selector，唯一/空/并列结构化判定，E3.1） | `UniqueRegion view selector |> Width/Height/X/Y/ObjectCount` |
| Stage A 尺寸特征 | `Collection.Size.synthesizeSize`（Size2 叶：网格宽高、对象/形状/颜色计数、唯一最大/最小 bbox、集合 bbox、前景格数） | 语义上重叠；但它的叶绑定在旧 `Scene`/`Feature` 结构上，E5 用更小的显式 `InputExpr` 重新实现同类原子特征（宽高、计数、唯一对象属性），避免把 Size2 的 Typed 搜索整个拖入 |
| Stage B `Referent` / VSA | `Collection.Referent`（标量 `LTerm`、`normalize`、`relate`、`VSA`） | 不复用其 DAG（标量语法，叶是对 (object, scene, set) 绑定的观察器）；E5 的 `InputExpr` 是独立的小语法，用精确签名缓存，不按训练取值相等合并候选 |
| Stage C 对象提取 | `Latent.Encode.encode`（背景 0、4 连通） | 等价于 `LegacyView` 的对象 |

**没有**的原语（E5 第一版的 `FeatureUnavailable` 范围）：按行/列的均匀性谓词（25d8a9c8 需要）、图案分类（27a28665）、`CountColor/ArgMax` 的集合统计排序（e50d258f，E6）、多色父对象、8 连通、任意深度 Region。

## 3. 旧求解器的入口顺序与预算

`Front.main`：`sizeStep` → `sizeFirstPaths` → `contentFirstGate` → `regionGate` → `outputSkeletonSidecar`（E4，仅记录）。E4 sidecar 在最后：旧路径耗尽 60 s 时 E4/E5 得不到运行机会（E4 Quick40 的 3 道 60 s 超时正是如此）。E5 必须有 (a) `OutputFirstOnly`：只跑 E4 归纳 + E5 绑定，不进入旧路径；(b) `Integrated/Full`：E5 作为第四族，但**先于**旧路径以自己的有界候选预算运行，旧路径随后照常；有旧精确解时保留旧程序（E5 结果作为备选记录），无旧解时采用 E5 的 `InputProgramTrainExact`。这样 E5 的曝光不依赖旧路径的墙钟，而旧路径的数学语义与预算不变（只是启动晚了 E5 的有界时间）。

`Program` 字段：`progRegion :: Maybe RegionProgram` 独占式产生输出（`runProgram` 先查它）。E5 增加 `progBound :: Maybe BoundOutputProgram`，`runProgram` 先查 `progBound`，再 `progRegion`，再旧路径；`runProgramEvidence` 对 `progBound` 走与 Region 相同的"网格重编码"见证路径。`Program` 的位置构造只在 `Front.mkProgram`（`runProgramObjects`/`sizeFirstObjects` 用位置模式匹配）——都要加一个字段。`program_kind` 判定在 `TraceIO`、`RegionMechanism`、`ArcTrainOnly`/驱动器脚本（`region`/`content_first`/`legacy`）需加 `bound_output`。

## 4. 数据隔离面

- `ArcTrainOnly.runStage` / `TraceIO`：拒绝含 test 的任务文件；`frontSearch mode conf examples` 只收训练对。E5 的绑定目标 `y_h` 来自 `Skeleton.skBindings`（训练输出观测），拟合在 `Front` 内完成；`BoundOutputProgram` 持久化时**不含**任何观测值、case 索引或训练网格，`runBoundOutputProgram :: BoundOutputProgram -> Grid -> Either String Grid` 只有一个输入网格参数。
- 机制 heldout：`ARC.OutputMechanism`/新 `ARC.BindingMechanism` 中 heldout 输出只在 `runBoundOutputProgram heldoutInput` 之后由评分比较读取。
- 禁止项的实现方式：`InputExpr` 没有 case 索引、没有网格查表构造子；颜色/整数常量只能是训练上**全部相等**的观测值（`Constant`）。

## 5. E4 的成本结构（E5 必须避免重复）

E4 Quick40：sidecar 墙钟 +6%，其中 shape 备选枚举 15.4 s / 40 题占绝大部分，反统一与渲染毫秒级。E5 在同一次 `frontSearch` 中只调用 **一次** `induceOutputSkeleton`（E5 先行时，E4 sidecar 复用该结果，不再重算），绑定搜索的候选评估按 (view, selector, attr) 缓存一次性计算的输入特征值。

## 6. E5-B 的范围边界（现有提取器下）

- 输入对象 = 单色 4 连通；`543a7ed5` 的输入对象是颜色 6 的空心/实心框，输出为每个框加厚度 1 的颜色 3 外壳并把框内的背景填成 4，且**两个外壳在 case 2 中共享像素**（同色重叠）——E4/E5 的渲染语义拒绝任何重叠（E4 设计 §1），因此即便 `Map` 语法可表达，本题会停在 `RenderInvalid(overlap)`；这是审计预判，报告中要逐步骤核实。**实测推翻了这一预判**：在 `UniformBorderColor` 视图下训练对中没有两个外壳共享像素，`Map(KeepSource; ShellAround 1 colour 3; FillInterior colour 4)` 逐格精确（见报告 §3）。
- `bb43febb`：颜色 5 对象保留 + 内部填 2，是一层 `Map` + `KeepSource`/`FillInterior` 可表达的候选。
- `e50d258f`：面板选择需要 `CountColor/ArgMax`，不属于 `Map`。

## 7. 最小可行接口与分阶段清单

1. `Synthesis.Collection.Output.Binding`：`InputCtx`（每输入一次：各视图对象/背景/Region 树）、`InputExpr`（Int/Colour 两类，带帧）、`evalInputExpr`、候选枚举（常量 → 原子 → ±k → 差 → mod2）、Selector 预检查、`bindSkeleton`、`BoundOutputProgram`、`runBoundOutputProgram`、`MinimalLift` 链与 Witness、JSON。
2. `Synthesis.Collection.Output.MapConstruct`：`SourceSet`（`InputObjects view | Filter pred`）、一层 `Map` 的 per-object lambda（`KeepSource | FillBBox | ShellAround k | FillInterior`，颜色 `SourceColour | Const`），画布/背景表达式，枚举 + 渲染拟合，`CollectionMapWitness`。
3. `Front`：`Config.outputBinding :: BindConfig`，`Program.progBound`，`runProgram` 分派，`main` 的 E5 先行入口与 `OutputFirstOnly`，`Graph.outputBindingRun`，`e5_*` 计数。
4. `ARC.BindingMechanism`（15 家族 × 3 seeds，输入携带信息，heldout 只在预测后评分）、`ARC.StageDEvaluate` 配置 `E5_FrozenE4 / E5_OutputFirstOnly / E5_BindingOnly / E5_Full / E5_NoMinimalLift / E5_ConstantFirstOff / E5_NoInputPrecheck / E5_EfficientOldBaseline`，`app/Main.hs` 命令 `binding-mechanism`。
5. `ArcTrainOnly`/`TraceIO`/viewer（"Output-first Binding"页）、`test/BindingMain.hs`、`scripts/run_stage_e5.{py,ps1,sh}`、`report_stage_e5.py`、`verify_stage_e5.py`。
