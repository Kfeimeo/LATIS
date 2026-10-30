# Stage F0：统一构造式 Scene→Scene 程序归纳（设计与实现）

本文记录 F0 实际实现的类型、语义、DSL、成本、偏序证明范围、接入方式与不支持项。所有内容以源码为准；审计见 [LATIS_STAGE_F0_AUDIT.md](LATIS_STAGE_F0_AUDIT.md)，实验见 [报告](../reports/stage_f0/LATIS_STAGE_F0_REPORT.md)。

## 1. 目标与原则

合成 `f :: Scene -> Either ConstructError Scene`，公共路径仍是 `runConstructProgram :: ConstructProgram -> Grid -> Either String Grid`（`Front.runProgram` 在 `progConstruct` 存在时优先分派）。原则：相等是观察信号（`ObservedAppearanceMatch`），选择是可执行指称（`Filter`/`SelectUnique`），关系是构造依据（`UniqueDisjointProjectionAxis`、`AnchorFromObject`），输出常量是程序的一部分（`GapLiteral`、`AnchorLiteral`、`BgLiteral`）。冻结程序不含 `ObjectRef`、训练 case 索引、观测值或目标像素。

## 2. 对象表示（`Construct.Types` / `Construct.Scene`）

* `newtype ObjectRef = ObjectRef Int`：一次抽取内的实例身份；`extractSceneSeeded :: Maybe Int -> ViewId -> Grid -> Either ConstructError InputScene` 用种子重标号 ref，证明程序结果与枚举序无关（单测与机制族 PermutationInvariantExtraction）。
* `SceneObj { soRef, soColour, soPixels :: PixelSet(绝对), soBounds :: Rect }`；`Appearance { apColour, apMask = pixelSetNormalize soPixels }`（忽略位置、保留局部形状与颜色）；`Bag = Map Appearance Int`（多重集，重复实例计数，不去重）。
* `InputScene { isView, isCanvas, isBackground :: Maybe Int, isObjects :: Map ObjectRef SceneObj }`，由现有 `Geometry.View.viewRegions`（四种背景假设、单色 4 连通）构造，不改分解机制。
* 输出侧：`outputBags :: Grid -> [OutputBag]` 给出每个合法 view 的外观多重集，只作归纳证据。

## 3. 谓词（`Construct.Predicate`）

```
Pred = PAll | IsHollow | IsHollowRectangle | IsSolidRectangle | ColourIs c | ColourIsNot c
     | TouchesCanvasBorder | NotTouchesCanvasBorder | PAnd Pred Pred
```

* `IsHollow o`：bbox 内 `bbox \ mask` 的某个 4 连通分量不触及 bbox 任一边（因而被对象像素包围且不与 bbox 外连通）；允许多孔；颜色无关。C 形、L 形、实心、单像素均为 False。
* `IsHollowRectangle o`：mask 恰为 bbox 减去一个严格内含、非空的矩形（任意厚度）。
* `IsSolidRectangle o`：mask 恰为 bbox。
* 非连通/零背景/NoBackground view 下谓词仍按像素定义求值；`BgFromView` 在 NoBackground 下是 `ViewError`，不随机选。
* 成本：PAll 0；IsHollow/IsSolidRectangle/边界谓词 1；IsHollowRectangle/颜色字面量 2；And 1+两侧。

**可证明偏序**（`refinementEdges`）：`P1 ⪯ P2 ⇔ ∀o. P1 o ⇒ P2 o`，只产生带规则证明的边：`And(P,Q) ⪯ P`、`And(P,Q) ⪯ Q`（及经由其一侧的传递）、`IsHollowRectangle ⪯ IsHollow`（内矩形是不触 bbox 边界的空洞分量）、`P ⪯ PAll`、合取引入。每条边再经 `boundedModelCheck n`（n×n 画布内全部非空 mask × 两种颜色的穷举模型）验证；Python 验证器独立重算。训练签名相等只作“观测桶”，不是边；完整程序之间的偏序 **NotImplemented（Unknown）**。

## 4. DSL（`Construct.Program`）

```
SetExpr     = ExtractObjects view | FilterSet Pred SetExpr
RefExpr     = SelectUnique (TheOnly | LargestArea | SmallestArea) SetExpr   -- 0 / >1 / 并列 => SelectionError
AxisExpr    = Horizontal | Vertical | UniqueDisjointProjectionAxis           -- 关系轴在运行时对选中集合求值
OrderExpr   = SortByMin                                                      -- 键相等 => OrderError(AmbiguousOrder)
GapExpr     = GapLiteral n (n>=0)
AnchorExpr  = AnchorLiteral x y | AnchorFromObject RefExpr | AnchorKeepSource(仅 Place)
CanvasExpr  = TightBounds | CanvasAsInput
BgExpr      = BgLiteral c | BgFromView
Constructor = Pack{source,axis,order,gap,anchor,align=AlignMin,canvas,bg}
            | Place{source::RefExpr, components::[E5 Component], anchor, canvas, bg}
```

* `UniqueDisjointProjectionAxis`：恰好一轴的 bbox 投影两两不相交才成功；少于两个对象 → `AmbiguousAxis`；两轴皆可 → `AmbiguousAxis`；皆不可 → `NoDisjointAxis`。
* `Pack` 语义：按序保留 Appearance；第一个对象的 bbox 从 anchor 开始，后续 `min = prev.max + 1 + gap`，垂直轴 AlignMin；`TightBounds` 画布 = 放置像素的 `(max x+1, max y+1)`（即 anchor + 范围）；`CanvasAsInput` 下越界是 `LayoutError(OutsideCanvas)`（**执行器自行检查**，共享渲染器只拒绝重叠）。`gap==0` 只表示 bbox 相接，像素可融合。
* `Place`：复用 E5 的 `KeepSource/FillBBox k/ShellAround k/FillInterior`（`MapConstruct.componentObject`）在对象自身位置生成像素，再按 anchor 平移；`AnchorKeepSource` 保留原位置。
* 渲染：`paintPlaced` 直接按 E4 渲染器的像素语义绘制（对象两两不交否则 `RenderError`，画布 1..30，背景填充）；`renderViaTemplate` 保留经 `maskToShape → renderScene` 的模板路径，单测对两者做差分（结果网格与重叠拒绝均一致）。`Place` 的组件像素直接由对象计算（KeepSource = 自身像素、FillBBox k、ShellAround k、FillInterior），`placeComponentsViaE5` 经 E5 `componentObject` 的路径同样只用于差分单测。对象实例的 `IsHollow/IsHollowRectangle/IsSolidRectangle` 事实在抽取时作为惰性字段缓存（`mkSceneObj`，`Construct.Mask` 为纯语义），每次候选执行只读缓存。像素来源（`Placed{plRef,...}`）保留为 provenance。
* 成本（冻结）：Pack/Place 3；Extract 1；Filter = 谓词成本；SelectUnique 2+集合；轴字面量 1 / 关系 2；order 1；gap 1；anchor 字面量 1 / FromObject 2+ref / KeepSource 1；canvas 1；bg 字面量 2 / FromView 1；组件按 E5 `mapCost`。
* `programKind`：`constructive_group_pack` / `constructive_select_place`；JSON 由 `programJSON` 写出，键集合不含 target/output/observed/test/case_index。

## 5. 统一搜索（`Construct.Search`）

候选是完整结构草图 `Family(Selection, Relation, Order, 常量, Canvas, Bg)`，不是逐 Hole 标量：

1. 合法 view（所有训练输入均可用）× 谓词宇宙（基础谓词 + 公共输入颜色字面量 + 最多 24 个二元合取，按成本排序、一般谓词在前）→ 每个 (view, pred) 只求值一次（`SelectionRecord`：每 case 个数、Bag、`observed_appearance_match`、非空、各唯一选择器是否成功）。
2. **DAG 的唯一用途**：若 `P ⪯ Q` 已证明且 `(view,Q)` 在某 case 为空，则 `(view,P)` 不再求值（sound；记录 `dag_pruned`）。`F0_NoSemanticDAG` 关闭此传播，候选集合不变。
3. Pack 族：对每个非空选择 × 轴（关系轴优先，其后字面量）：逐 case 解析轴与序，失败 → 前缀拒绝（`AxisError/AmbiguousAxis` 等）；gap 候选 = 观测 gap（仅当 `ccSetObservation` 且 Bag 匹配且可推导）优先，之后 0..3；`TightBounds` 的 anchor 由 `dims(O_j) - extent_j` 推导（各 case 必须相同且非负，否则 `TightBoundsDimsMismatch` 拒绝）；`CanvasAsInput` 的 anchor = 观测 anchor / (0,0) / `AnchorFromObject r`（r 来自各 case 唯一的 ≤16 个引用）；背景由放置像素以外的残差颜色推导（必须单色，否则 `ResidualNotUniform`），候选 `BgFromView`、`BgLiteral c`。
4. Place 族：各 case 唯一的 (view, pred, selector) × 组件列表（E5 的单/双/三组件组合，颜色 Source 或公共输出颜色）× anchor（TightBounds 推导 / KeepSource(需逐像素一致，sound) / FromObject）× 推导背景。
5. 只有完整程序被执行（`runConstructEnv` 共享每输入一次的抽取环境），逐 case 渲染并与 `O_j` 比较，首个失败 case 即停；`executed`、`prefix_rejected`、`renders`、`selection_evaluations` 分别记账；所有前缀拒绝都是“该前缀下不存在训练精确程序”的 sound 推导。
6. 调度：两族各是惰性候选流（只有被调度器拉取的项才被生成、计数和计费）。`GroupFirst`（Pack 先用至多 75% 预算，再 Place，再回 Pack）、`IndividualFirst`（对称）、`FairInterleave`（按已执行数交替）；预算 2000 个完整程序/题、每族 20,000 个前缀推导；首个拟合后再执行最多 300 个程序收集备选（上限 64 个），语义不同的 AST 一律保留，不按训练签名合并。某族在仍有候选时被任一预算截断即为 `BudgetTruncated`，绝不报告为 NoFit。
7. 未实现族以 `NotImplemented` 列在 `families` 中：`GroupPreserve+Transform`、`MapEach+Construct`、`Compose/MultiSource`；绝不声称穷尽。

`exhaustiveness`：未截断且无拟合 → `ProvenExhausted(implemented families, bounded predicate universe, gaps 0..maxGap)`；截断 → `ProvenNotExhausted`。

## 6. 接入（`Front`、配置、记录）

* `Config.construct :: ConstructConfig`（默认 `constructOff`，关闭时所有旧路径逐位不变）；`Program.progConstruct`；`Graph.constructRun`。
* `frontSearch`：`constructGate` 在 E5 之前运行；`F0_Integrated` 冻结策略——构造程序训练精确即被选中，E5/旧路径不进入（`f0_old_paths_skipped=1`）；否则 E5 与旧路径按原预算继续；三者都失败才报告失败。`F0_ConstructOnly` 不进入旧路径。工作量：`executed × cases + prefix_rejected + selection_evals` 计入 `operator_applications`；`first_solution_work` 按首个拟合的执行序号×cases 上界记。
* 配置（`StageDEvaluate`）：`F0_FrozenE51`、`F0_ConstructOnly`、`F0_Integrated`、`F0_NoGroupPriority`（FairInterleave）、`F0_IndividualFirst`、`F0_NoRelationAxis`、`F0_NoSetObservation`、`F0_NoSemanticDAG`、`F0_IntegratedNoGroupPriority`。
* 每题 JSON 新增 `construct` 字段（`constructResultJSON`：状态、程序、备选、族统计、选择证据、DAG、访问序、拒绝样本、逐 case witness 链）；`program_kind` 优先报告构造种类；trace viewer 新增“构造 Scene→Scene” tab。

## 7. 机制族（`ARC.ConstructMechanism`）

15 族，每族 3 训练对 + 1 heldout；种子 1–3 为开发集（语法编写期间可见），种子 4–6 为同一冻结生成器的隔离评估集。期望（状态/程序种类/heldout/附加谓词）冻结在 `expectedF0`，`expectedUnder` 只对 `F0_NoRelationAxis × AxisSwitchAcrossCases` 改为 NoFit。heldout 输出仅在 `runProgram` 产生预测后由评分器读取。

## 8. 独立验证（`scripts/verify_stage_f0.py`）

Python 解释器从落盘 JSON 重放：自行抽取对象（四种 view）、谓词、SelectUnique、关系轴、排序、Pack/Place、逐格渲染；检查键泄漏、对象逆序不变性、witness 标志、DAG 边（3×3 穷举模型）、族记账一致；对机制程序在 heldout 输入上独立预测后再读目标；篡改测试（错误轴 → 训练失败；注入 `case_index` → 拒绝）。旧程序种类只做保存网格核对（`grid_check_only`），不冒充独立 AST 执行；`F0_FrozenE51` 逐题与 E5.1 冻结记录比较程序文本与 train_exact。

## 9. 本轮不支持（明确）

`MapEach+Construct`（`BoundObject` 作用域下的逐对象构造，E5 Map 仅作旧引擎对照）、`GroupPreserve+Transform`、`Compose/MultiSource`、非 AlignMin 对齐、负 gap、输出 CC 潜在分解解释、完整程序语义偏序、多色对象、真正增量 MinimalLift。
