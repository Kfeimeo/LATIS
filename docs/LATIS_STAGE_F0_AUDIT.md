# Stage F0 改码前审计（2026-10-30）

本审计在修改任何 Haskell 源码之前写成。所有类型、签名与调用链均来自提交 `ba4cbbc3`（"E51"）的实际源码；凡是提示词建议而仓库中**不存在**的接口（`Region.Tree`/Selection 的对象级 `hasHole`、通用 `ObjectRef`、`SceneView`、`ConstructSketch`）在下文明确标为 **new**，不得假设已经存在。

## 0. 冻结基线元数据

| 项 | 值 | 来源 |
|---|---|---|
| 基线提交 | `ba4cbbc3ace0a80230f9338e18386110eab58341`（父提交 `1db8a6b4`） | `git log` |
| 基线与 E5.1 正式二进制源码一致性 | `git diff 1db8a6b4 ba4cbbc3` 的 10 个源码/测试 hunk 与 `results/stage_e51/e51-20261030-final2/git.diff` 逐 hunk 相同（仅 `reports/README.md` 多了清理说明；`test/RegionMain.hs` 内容相同） | 本次核对脚本 |
| E5.1 正式二进制 | `results/stage_e51/e51-20261030-final2/solver.exe`，SHA256 `78c428bcce9b3f8b5aff264b61c5679c24d8f46e3c84e21ee6f03b7f51810a68` | `code_version.json` |
| 数据 | `data/arc1-training/`（400 题），`combined_sha256_of_task_hashes = 92d2c4df7cecf742ec8f697d5e73d597c6a39cf36a8f4a2b1ea8398536ad6b89`；train-only 副本 `results/stage_e51/e51-20261030-final2/train_only/*.json`（`test=[]`，逐文件 `train_only_sha256` 记录在 `data_manifest.json`） | `data_manifest.json` |
| Quick40 | `manifests/e4_quick40.json`，`task_ids_sha256 = a9f7e7652d354b40ae81c4405e6222c77bb703514a2ef780ebe351f6274b4ac4` | 同上 |
| regression26 | `results/stage_e31/e31-20261028-main/per_task.csv` 中 `E31_Full` 且 `train_exact` 的 26 题（`run_stage_e4.regression26_ids`） | `run_stage_e4.py` |
| E5.1 Full400 | `E51_FrozenE5` 41/400，`E51_Full` 41/400；超时 `264363fd, 484b58aa`；每题 60 s；4 workers；RTS `-M2g -T -l-au`；10 s driver watchdog | `per_task_e51.csv`，`run_stage_e31.RTS` |
| E51_Full 41 题的 program_kind | object_transform 13，bound_output_skeleton 9，ordered_sequence_body 7，input_object_map 6，region_program 4，content_first_output_spec 2 | 同上 |
| E51_Full 的精确配置 | `e4base {outputBinding=e51on}`，`e51on = bindOn {bcMapEnabled=True, bcStructuralHoles=True, bcJointReferents=True, bcStructuralPrior=True, bcMapSafePrune=True}`；`e4base = d0 {contentFirst=contentFirstOn{cfViews,cfGeometry,2400,16000}, regionSearch=regionConfigOn{rcPrecheck,rcLazyMDL}}` | `src/ARC/StageDEvaluate.hs:96-114` |
| 磁盘状态 | `build/` 已被 2026-10-30 清理（无 exe/o/hi）；F0 必须从头重建（app 约 8 min，测试套件各约 2 min） | `reports/cleanup/` |

`F0_FrozenE51` 必须是**同一个新二进制**中 `E51_Full` 的逐字段相同 `Config`（仅 `construct=constructOff`），历史 E5.1 二进制只作交叉核对，不进入配对比较。

## 1. 实际调用链（求解一题）

1. `ARC.ArcTrainOnly.runStage :: Stage -> FilePath -> FilePath -> Int -> IO ()`：读取 train-only 文件（含 test 对则 `exit 3`），`runConfigured conf stageB stageC ms pairs` 在 `System.Timeout.timeout (ms*1000)` 内执行 `F.frontSearch F.SafeOnline conf pairs` 并 `evaluate (length (show f))`（**强制整个 Front 记录**，因此任何“未计算”字段必须是 `Nothing`，不能靠惰性），然后用 `trainExactOn pairs (F.runProgram p)` 独立复核 train-exact，写出单个 JSON（`program_kind` 在 `ArcTrainOnly.hs:386` 硬编码分派：`progBound` → `boundProgramKind`，`progRegion` → `region_program`，…）。
2. `Synthesis.Collection.Front.frontSearch :: Mode -> Config -> [(Grid,Grid)] -> Front`（`Front.hs:374`）。顺序：`sizeStep` → `outputBindingGate`（E5，**先于旧路径**）→（若 `bcOutputFirstOnly` 则结束）→ `sizeFirstPaths` → `contentFirstGate` → `regionGate` → 新旧都 train-exact 时**旧程序优先**（`Front.hs:481-485`）→ `outputSkeletonSidecar`。
3. `runProgram :: Program -> Grid -> Either String Grid`（`Front.hs:225`）按 `(progBound, progRegion)` 分派；否则走 `runProgramObjects`（旧 Size-first / content-first）。`runProgramEvidence`（`Front.hs:235`）对 region/bound 程序把输出网格重新编码为对象作为 witness。
4. `Program` 记录（`Front.hs:212`）共 12 个字段；**两处位置模式匹配**：`runProgramObjects p@(Program enc _ _ _ _ perm _ _ view cfp _ _)`（`:250`）和 `sizeFirstObjects (Program _ ex defs lib dep _ size tr _ _ _ _)`（`:267`）；`mkProgram`（`:438`）位置构造。新增 `progConstruct` 字段必须同步改这三处。`Graph`（`:83`）由 `seedGraph`（`:344`）位置构造（21 个参数）；`Config`（`:113`）由 `defaultConfig`（`:117`）位置构造。`Synthesis/Collection.hs` 与 `Triggered.hs` 的同名 `Program` 是独立类型，不受影响。
5. 工作量记账：`operator_applications` 计数器 + `refinements` 长度 = `search_work`；每条路径在进入时记 `startWork<-currentWork`，拟合时 `setMetric "first_solution_work"`。E5 的记账单位是候选访问 × case + precheck + Map 渲染（`Front.hs:500`）。
6. 配置注册：`ARC.StageDEvaluate.namedConfigsD :: [(String,Config)]`；`parseStage "stage-d-<Name>"` 通过 `SD.configByNameD`。新增 F0 配置只需追加到该表。
7. JSON 输出钩子：`ARC.ContentFirstEvaluate.{regionJSONOf, outputSkeletonJSONOf, outputBindingJSONOf}`，在 `ArcTrainOnly.hs:385` 与 `ARC/TraceIO.hs:204` 两处被读取；viewer `scripts/trace_io_viewer.js:251` 的 `TABS` 表与 `viewBinding()`（`:631`）是新增 tab 的模板。
8. 机制矩阵模板：`ARC.BindingMechanism.runMechanismB :: FilePath -> [String] -> IO ()`，每实例 3 训练对 + 1 heldout，`frontSearch` 180 s 超时，heldout 输出只在 `runProgram p (fst held)` 之后由评分器读取。CLI 分派在 `app/Main.hs:237`。

## 2. 对象表示（reuse）

* 输入 `Grid`：`Latent.Grid`（`Grid`、`Coord{cx,cy}`、`Dimensions{gridWidth,gridHeight}`、`mkGrid`、`rows`、`cell`、`coords`）。颜色 0..9。
* 四种 View：`Geometry.View.ViewId = LegacyView | BackgroundView BackgroundHypothesis`，`BackgroundHypothesis = Color0 | UniformBorderColor | UniqueMostFrequentColor | NoBackground`；`allBackgroundViews` 只含后三种；`viewRegions :: ViewId -> Grid -> Either String ViewResult`，`Region{rgId,rgPixels::PixelSet,rgColors,rgView}` 是**单色 4 连通分量**，`rgId` 按首像素光栅序编号（`View.hs:100-115`）。`resolveBackground` 对 tie/多色边界返回 `Left`（结构化失败）。
* `Geometry.Cover`：`PixelSet = Set Coord`，`pixelSetNormalize`（平移归一化，min x/y → 0），`boundsOfPixels :: PixelSet -> BoundsE`（`PixelBounds Rect | EmptyBounds`），`Rect{rx0,ry0,rx1,ry1}`（闭区间）。**Appearance 的归一化规则即 `pixelSetNormalize` + 颜色**，可判定相等。
* `Output.InputCtx.inputCtx :: Grid -> InputCtx`：每个 view 的 `ObjInfo{oiColour,oiX,oiY,oiW,oiH,oiArea,oiMask}` 按 `(y,x)` 读序排列；`selectObj` 的 `OnlyObject/Largest/Smallest/ObjectOfColour` 零个、并列均 `Left`。F0 复用 `viewRegions`（而不是 `InputCtx` 的列表序）构造自己的 `ObjectRef` 表。
* 对象级谓词：`Synthesis.Collection.Shape.isShell :: ShapeMask -> Bool` 通过 `recognizePrim` 的 `Shell w h t` 原语判定（厚度 t 均匀、内矩形严格在内）；**不存在**一般 `hasHole`/`IsHollow`。`Region.Program`/`ContentFirst` 的 `IsShell` 谓词都调用它。F0 的 `IsHollow`（bbox 内被对象像素包围且不与 bbox 外连通的非对象像素分量）与 `IsHollowRectangle`（mask == 外矩形 \ 严格内矩形）按 §4 **new** 实现为纯函数，`IsHollowRectangle ⇒ IsHollow` 可由定义证明（内矩形是一个不触 bbox 边界的空洞分量）。
* 输出侧：`Output.Scene.outputScenes` 给出每个输出每个合法 view 的 `OutObj{ooColour,ooX,ooY,ooMask(normalised),ooSize,ooAlts}`；`Region.Scene.sceneFromRegions` 要求残差单色或空（`UniformResidual c | NoResidual`）。F0 只用其中的 **(colour, normalised mask) 多重集** 作为 `ObservedAppearanceMatch` 证据，不用 `ooAlts`（E4 Shape 备选）。

## 3. 渲染器精确语义（reuse，不改）

`Output.Template.renderScene :: SceneT -> Bindings -> Either String Rendered`（`Template.hs:70-105`）：

* 画布 1..30，否则 `Left`；对象按集合顺序绘制，**任何重叠 → `Left "overlaps"`**（不是后画者覆盖）；对象像素出界不裁剪：`mkGrid`/`evalShape` 之前没有越界检查，越界像素最终因不在 `coords dims` 内而不出现在网格里——**审计发现**：`renderScene` 本身不拒绝出界像素（`paint` 只检查重叠；`rows'` 只枚举画布内坐标），E5 Map 依靠 `candidates` 的 `consistent` 预检和 `mandatoryConflict` 拒绝越界。F0 的 Pack/Place 执行器必须**自行显式检查出界**（`Construct.Pack` 中 `placedInside`），不能依赖 renderer。
* `BgNone` = 每个像素都必须是对象像素，否则 `Left`；`BgLit c` 填充残差。`rdProvenance :: Map Coord String` 记录 `"c<i>"`/`"residual"`。
* 决定：F0 执行器把放置结果转换为**全字面量** `SceneT`（`MapConstruct.maskToShape :: PixelSet -> Maybe (ShapeT,Int,Int)` 把任意 mask 写成行程 `TRect` 的 `TUnion`），由 `renderScene sc M.empty` 渲染，并在之前做出界检查。这样 F0 与 E4/E5 共享同一像素语义，Python 验证器可复用 `verify_stage_e4.render`。

## 4. 现有枚举/预算位置（adapt 或 intentionally untouched）

* `Output.Induce.induceOutputSkeleton`（E4 反统一）与 `Output.Binding.bindTask`（E5/E5.1 绑定）：F0 **不以它们为入口**；`F0_ConstructOnly` 不调用它们；`F0_Integrated` 在构造搜索之后原样调用 `outputBindingGate`（E5 语义不变）。
* `Output.MapConstruct.Component = KeepSource ColourSpec | FillBBox Int ColourSpec | ShellAround Int ColourSpec | FillInterior ColourSpec` 与 `componentObject :: Component -> ObjInfo -> Either String (Maybe ObjectT)`（`MapConstruct.hs:84-96`）：F0 的 `Place` 族**复用这两个定义**（`ObjInfo` 由 F0 的对象实例转换而来），不复制语义；`mapCost` 的组件成本也复用。`fitMapWith`/`candidates` 枚举序、3000 预算、安全剪枝不动。
* `Region.Search`、`ContentFirst`、Size-first、Stage A–D：不动。
* `BindConfig`/`e5on`/`e51on`：不动；F0 新增独立的 `ConstructConfig`。

## 5. 分解陷阱（审计确认）

* 输出 CC 列表 ≠ 放置对象列表：`viewRegions` 对输出只能给出 4 连通分量；两个同色对象在 `Gap=0` 紧贴后融合为一个分量。因此 F0 的 `Bag(Appearance(O))` 证据只在多个输出 view 上计算、只用于**调度**（GroupObserved 证据），**不用于剪枝**；最终判据是 `Render == O`。
* `NoBackground` view 下 `vrBackground = Nothing`：`BgFromView` 对该 view 必须返回结构化失败。
* `LegacyView` 的 `vrBackground = Just 0`。
* `UniqueMostFrequentColor` 在输入上可能因 tie 不合法：`legalViewsOf` 规则（所有训练输入都合法）沿用。

## 6. 实验基础设施（reuse / adapt）

* `scripts/run_stage_e51.py`：`prepare` 从 `results/stage_e5/e5-20261029-final/train_only` 复制 train-only 字节（已清理？核对：该目录仍存在 `train_only/*.json`）；F0 的 `run_stage_f0.py` 改为从 `results/stage_e51/e51-20261030-final2/train_only` 复制并记录 `e51_train_only_sha256` 对比；`run_stage_e4.one` 逐题子进程（`arc-train-only-stage --stage stage-d-<cfg> … +RTS -M2g -T -l-au -ol<eventlog>`，`timeout_ms/1000+10` watchdog）直接复用；`guard_out` 改为 `results/stage_f0/`。
* `report_stage_e51.py` / `verify_stage_e51.py`：报告结构复用（按 phase/config 分组、分母检查）；验证器**新写**（独立解释器），只复用 `verify_stage_e5.components/view_background`（对象提取）与 `verify_stage_e4.render`（像素渲染）。
* 构建：直接 `E:/ghcup/ghc/9.10.3/bin/ghc.exe -O2 -XGHC2021 -rtsopts -eventlog -fno-omit-yields -isrc -tmpdir build/f0-tmp -outputdir build/f0-app app/Main.hs -o build/latis-stage-f0.exe`（与 `run_stage_e51.ps1` 相同 flags）。`latis.cabal` 需登记新模块（`exposed-modules`）和 `construct-tests` 套件。

## 7. 变更清单

| 类别 | 文件 / 符号 | 说明 | 风险 | 测试 |
|---|---|---|---|---|
| **reuse** | `Latent.Grid`, `Geometry.View.viewRegions/resolveBackground`, `Geometry.Cover.{pixelSetNormalize,boundsOfPixels}`, `Output.Template.renderScene`, `Output.MapConstruct.{Component,componentObject,maskToShape,mapCost}`, `Output.InputCtx.ObjInfo` | 对象分解、归一化、渲染、组件语义 | renderer 不检查出界（§3） | F0 执行器显式出界检查 + 单测 |
| **adapt** | `Front.Config`（+`construct :: ConstructConfig`），`Front.Program`（+`progConstruct :: Maybe ConstructProgram`），`Front.Graph`（+`constructRun :: Maybe ConstructResult`），`runProgram`/`runProgramEvidence` 分派，`frontSearch` 新 `constructGate`，`defaultConfig`/`seedGraph`/`mkProgram`/两处位置模式 | 新字段 | 位置构造处遗漏会编译失败（可见） | `ghc -fno-code` 类型检查；regression26 |
| **adapt** | `ARC.StageDEvaluate.namedConfigsD` | 追加 `F0_*` 配置 | 无 | 配置 Show 文本写入每题 JSON |
| **adapt** | `ARC.ArcTrainOnly.runConfigured`（`program_kind` 分派 + `construct` JSON 字段），`ARC.ContentFirstEvaluate`（+`constructJSONOf`），`ARC.TraceIO`（+`construct` 字段），`scripts/trace_io_viewer.js`（+tab） | 记录与可视化 | 旧字段保持 | viewer 自测 |
| **adapt** | `app/Main.hs`（`construct-mechanism` 命令），`latis.cabal` | CLI/模块登记 | 无 | — |
| **new** | `src/Synthesis/Collection/Construct/{Types,Scene,Predicate,Program,Search,Evidence}.hs` | ObjectRef/Appearance/Bag、谓词、DSL AST+执行、统一 sketch 搜索与调度、偏序 DAG 与 witness | 见设计文档 | `test/ConstructMain.hs` |
| **new** | `src/ARC/ConstructMechanism.hs` | 15 族 × 3 seeds 机制 | 族设计陷阱（E4/E5 经验：颜色逐 case 变化、尺寸变化、避免旧求解器偶然拟合） | 机制矩阵 |
| **new** | `scripts/run_stage_f0.{py,ps1,sh}`, `report_stage_f0.py`, `verify_stage_f0.py` | 驱动/报告/独立验证 | 分母混用 | `summary_complete.json` 检查 |
| **intentionally untouched** | `Output.Induce`, `Output.Binding`, `Output.StructuralHoles`, `Region.*`, `ContentFirst`, Stage A–D, `Synthesis.Collection.{Relation,Shape,...}` 的 `isShell` 等 | 旧求解器语义与基线 | — | `F0_FrozenE51 == E51_Full` 逐题程序比较 |

## 8. 本轮明确不做（NotImplemented，报告与 JSON 中标注）

* `MapConstruct` 构造符（`Map/BoundObject` 词法作用域下的逐对象构造）：语法节点保留为 `NotImplemented`，E5 Map 作为旧引擎对照。
* `GroupPreserve+Transform`、`Compose/MultiSource`：不实现。
* 完整程序级语义偏序：不实现（Unknown）；只实现谓词级可证明边。
* 非 AlignMin 对齐、负 Gap、输出 CC 潜在分解解释：不实现。
* 真正增量 MinimalLift（E5.1 遗留）：仍为 NotImplemented。
