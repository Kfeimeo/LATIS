# LATIS Stage F0：统一构造式 Scene→Scene 程序归纳

> **给编码模型的完整实施任务书｜简体中文**  
> 目标：将 LATIS 的主要研究路线从“先对输出反统一，再逐 Hole 匹配输入 Scalar Feature”转到**直接归纳一个完整、可执行的构造函数 `Scene -> Scene`**。保留已有对象表示分解、Shape、Region、严格渲染与旧求解器作兼容基线。  
> **实验制度：Full400 正式必跑**；全部使用 train-only，绝不能读取、评分或调参于官方 test 输出。  
> 这是一次**新的架构阶段**，不是 E5.1 的成本权重微调，也不是给 InputExpr 再加若干 Feature。

---

## 0. 研究立场与不可偏离的要求

请首先完整阅读仓库中 E4、E5、E5.1 的设计、审计、实测报告，以及 `Scene`、`Geometry.View`、`Output.Template/Induce/Binding/MapConstruct`、`Front`、`ARC.StageDEvaluate`、`ArcTrainOnly`、trace/verify 相关源码。**先出实际调用链审计，再改代码。不要假设下面的建议类型已经存在；以实际源码为准适配。**

我们要合成：

```haskell
f :: Scene -> Either ConstructError Scene
-- 在公共 ARC 路径中保持：Grid -> Either Error Grid
```

目标为：

\[
\mathcal H=\{p:\mathrm{Scene}\to\mathrm{Scene}\mid\forall (I_j,O_j)\in Train,\; Render(p(Decompose(I_j)))=O_j\}.
\]

**关键理论要求**：

1. 输入与输出在归纳阶段**共同约束一个完整构造程序**；不再先冻结一个与输入无关的输出骨架，再把独立标量拟合表达式塞进 Hole。
2. 输出对象与输入对象的颜色/局部 Shape 相同，只是**归纳线索（observational evidence）**，不是程序、不是对象指称、不是“这部分函数已完成”的证明。
3. 必须显式得到一个输入运行时可求值的指称：`SelectSet`、`SelectUnique`、`BoundObject`（Map 的局部变量）等。**不能把训练案例中的某个 Object 或 object index 直接写入程序**。
4. 对象匹配和布局构造必须统一进入 `Scene -> Scene` 程序。输出中的 `Gap=0`、`Anchor=(0,0)`、紧边界 Canvas 可以作为程序常量或结构构造符；`Axis`、`Order` 若随输入改变，就必须由输入关系表达式决定。
5. **默认优先尝试群体级构造，再试子群体/个体构造**，但这是有预算的调度优先级，绝不是禁止个体分支；不能因此丢失需要唯一对象或跨对象依赖的程序。
6. **移除“任意输出 Hole 与任意 Input Scalar Feature 数值吻合即可拼接”的新主线**。允许在具有明确结构语义的构造符内部使用严格类型化的尺寸、距离、颜色观察器；禁止全局盲扫标量表达式并把 coincidence 当成对应关系。
7. 保留语义不相同但训练表现相同的候选；训练签名相等只可用于缓存值和分桶，不可作为全域等价证明。保存候选的**抽象偏序 DAG**，不强制生成树，也不伪造比较关系。
8. 每个候选必须可以从**单个新输入**独立执行。输出、输出对象引用、训练 case 索引和目标像素不能出现在冻结的可执行程序里。
9. 保留旧 E5/E5.1 代码用于基线及回归，但**本轮新功能不能仅仅将旧 OutputBinding 换个名称、先运行后补 Witness**。构造 DSL 本身必须能执行并主导新搜索。
10. 不以固定任务 ID 的特判、对公开 evaluation 样例的猜测、官方 test 标签或事后调参作为成果。

### 与历史阶段的关系

- E5 Full400 尚未实测（E5 仅 Quick40/26 regression）；E5.1 同一冻结二进制内的 `FrozenE5` 和 `E51_Full` 均为 **41/400 train-exact（每题 60 s）**，E51 没有新增任务。历史 E3.1 的 26/400 不能当作 E5 当前全量基线。
- E5.1 结构化 Hole、联合 Referent 与安全 Map 剪枝有机制性进展，但 Full400 的绑定候选访问约 106 万 → 603 万，成功数不变。不要复制这类在“每个 Hole 的值”上堆叠的做法。
- E5.1 真增量 MinimalLift 未实现；本轮若不做，就明确保留 `NotImplemented`。**不要再用事后解释冒充真正的增量搜索**。
- E5.1 的 `bb43febb` 说明训练相等不等于语义共指；一个输出角色从哪个输入对象取得数据，不能仅由训练签名或 DAG 共享成本决定。

---

## 1. 先做审计：对象表示、可复用执行器与潜在阻断点

创建 `docs/LATIS_STAGE_F0_AUDIT.md`，至少确认以下实际代码路径与类型：

- `Scene`/Grid 的输入表示，四种 Background View、单色 4-connected Object 的 extraction，Shape mask 和本地 bbox frame。
- `Output.Template.SceneT` / `renderScene` 的精确像素语义（对象重叠、出界、`BgNone` 未覆盖的拒绝）；可否用于 F0 的验证器；不能悄悄改成“后画者覆盖”。
- `Output.Induce`、`MapConstruct` 现有的枚举序、候选成本与预算位置；明确本轮不会依赖 E4 输出骨架作为 F0 必经入口。
- 现有 `Region.Tree`/Selection、对象分类器 `hasHole`/边界性质是否存在；不存在就按下文实现**纯谓词**，不可虚构接口。
- `Front.main`, `Program`, `runProgram`, `runProgramEvidence`, `Config`, `ArcTrainOnly`, `TraceIO`, JSON/CSV 报告器的接入点，查看是否有位置构造 `Program` 会因新增字段损坏。
- Full400 的任务列表及哈希、E51_FrozenE5 的确切冻结配置、时间预算、超时/watchdog 规则、CPU/RTS 指标；若数据/manifest 与上一阶段不同，必须报告而不能混算。

**特别检查输出分解的陷阱**：两个输入的同色对象被重新紧密相接后，输出中可能融合为一个 4 连通块。因此 `O` 的某一固定 CC 列表不一定与程序放置的对象列表等长。**对象实例的身份来源于构造程序中的 `ObjectRef` 与绘制 provenance，不要求输出观测 CC 与放置对象一一对应**。必要时允许有界的输出潜在分解解释，但最终唯一判据仍是逐像素 `Render == O`；不得依赖一个已知不完整的分解强行排除合法构造。

审计提交中列出 `reuse / adapt / new / intentionally untouched`，附真实文件名、签名、风险和测试。先提交审计与冻结基线元数据，再开始 Stage F0 类型实现。

---

## 2. 核心语义：Scene、对象实例、集合、选择与观测

### 2.1 不修改物体分解的基本机制

维持现有对象分解与多 Background View；本轮不重写多色 Object、8 连通或深层 Region。每个输入 Scene 具有对象实例集合：

```haskell
-- 伪类型，实际按仓库统一
newtype ObjectRef = ObjectRef ...  -- 同一 Scene 中对象实例的不可混淆引用

data SceneView = SceneView
  { inputCanvas  :: Canvas
  , inputObjects :: Set ObjectRef
  , viewId       :: ViewId
  , ...
  }
```

`ObjectRef` 可以依赖运行时 extractor 的内部 ID，但**程序不得按隐式列表序号匹配角色**。重排内部 enumeration 不应改变 `Filter/SelectSet/Map` 的语义。具体 Shape 实例允许重复形状、重复颜色；不能用普通 `Set (Shape,Colour)` 去重。

定义 `Appearance(o)` 为**忽略绝对位置但保留局部像素形状与颜色**的规范化内容，明确平移归一化/局部原点的规则；至少支持相同输入/输出局部 mask 的可判定比较。`Geometry(o)`、`Placement(o)` 与 `Appearance(o)` 必须明确区分。

用于群体观察的外观相等应比较：

\[
Bag\{Appearance(o)\mid o\in S\},
\]

而非以集合消除重复元素。对于与输出 CC 不相容的情况，仅生成 `GroupEvidenceIncomplete` 或其它潜在分解解释，绝不把失败直接当成语法不可表达。

### 2.2 严格区分四类引用/构造

```haskell
-- 伪 DSL：可以用 GADT / ADT / DSL builder 按源码实现
ObjectSetExpr
  = ExtractObjects ViewId
  | Filter ObjectPredicate ObjectSetExpr
  | MapObjects ObjectTransform ObjectSetExpr  -- 后续分级开放

ObjectRefExpr
  = SelectUnique ObjectSetExpr
  | BoundObject BinderId   -- 只在 Map / Let 的合法词法作用域内

ObjectPredicate
  = IsHollow
  | IsHollowRectangle
  | ColourIs ColourExpr
  | TouchesCanvasBorder
  | And ObjectPredicate ObjectPredicate
  -- 其它谓词先证明所需、严格受预算约束

SceneConstructor
  = Pack PackSpec ObjectSetExpr
  | MapConstruct ...
  | Place ObjectRefExpr PositionExpr ...
  | Compose ...
  -- 第一版只实现真正需要且可审计的一小部分
```

- `Filter` 返回集合，0/1/n 个对象均合法。
- `SelectUnique` 返回 `Either SelectionError ObjectRef`，零个、多于一个、并列必须显式失败；不能 `head`、不能默认第一个。
- `Map` 引入词法作用域的源对象引用，使用 `BinderId` 与词法作用域检查；禁止访问不存在的 binder。
- `Order` 是**显式、有见证的 `Set<ObjectRef> -> Either Error (List ObjectRef)`**，不能默默用读序排列来获得稳定输出。
- 值为常量的 `Colour/Gap/Anchor` 和由输入关系导出的 `Axis/Order` 应是不同 AST 节点；所有帧遵守 x/y/Length/Count/Colour 的严格规则。
- 按颜色选择时，颜色来自 `ColourLiteral` 或有合法绑定范围的颜色来源。无意义的 `Colour == targetOutputPixelAt(...)` 不可执行，必须拒绝。

### 2.3 小范围但真正可执行的 Predicate

`IsHollow` 要有**可独立执行的明确判定语义**：例如在物体局部 bbox 内存在被其对象像素闭合围绕、且与 bbox 外部非连通的非对象像素区域；定义边界、背景、多色和孔洞数量的处理方式。只实现可在现有单色 masks 上精确计算的版本。`IsHollowRectangle` 是更严格的可证明子类；是否等于框线、厚度等须由像素语义判定，不可“凭视觉类别”硬编码。

`IsHollowRectangle(o) => IsHollow(o)` 这样的关系只有在具体语义下证明成立才进语义偏序；若 `IsHollow` 定义为其它语义，需重新验证。针对非连通输入/零背景/NoBackground View，行为必须定义为 `False` 或结构化失败，不得随机选对象。

---

## 3. 群体观察不是程序：从相等证据到可执行选择器

### 3.1 分离三种证据（不能混淆）

1. **ObservedAppearanceMatch**：在训练案例里，某个输出局部形状可与输入局部外观对应。可存在多个匹配和重复对象。
2. **SetMatchWitness**：存在一种多重集合外观匹配/二分图完备匹配，用于提出 `SelectSet` 候选。它不能生成新的输入执行方法；即使匹配成立，也不能直接保存在冻结程序中作为选择器。
3. **ExecutableSelectWitness**：一个输入可执行的 `Predicate` 或结构选择程序，在每个训练输入上选择了候选集合，并与完整构造后的渲染结果一致。只有这一层能写进 `f`。

匹配阶段不得偷偷把训练案例中的 object index 当成程序变量。输出对象可用于**归纳约束**，却不可用于执行期的 `SelectSet`。

### 3.2 群体/个体分层及公平调度

优先级建议：

```text
GroupPreserve + Pack         最高优先级，适合只重排输入对象集合
GroupPreserve + Transform    子群体变换
MapEach + Construct          一层对象局部构造
SelectUnique + Construct     单对象输出
Compose / MultiSource        小数量多来源组合（受限）
```

要求实际实现**有界的轮转/分层调度**，不允许高优先级分支无穷扩展导致 `SelectUnique` 永不运行。为每种 search family 记录 `generated/evaluated/first_fit_position/budget_truncated`。即使第一版只完整实现其中两种，也要保留结构明确的 `NotImplemented` / `OutOfGrammar`，不能伪装枚举过所有族。

请做至少三个消融：`GroupFirst`、`IndividualFirst`、`FairInterleave`，在相同总预算和相同 DSL 下比较找到完整 train-exact 程序的工作量、壁钟与 heldout（机制任务）表现。**不要先验声称群体一定更优**；优先级只作为待测假设。

### 3.3 无效信号不得转成错误剪枝

- `Bag(Appearance(O))` 不是输入对象 Bag 的子多集，并不意味着 Scene→Scene 没有解：输出可以画新对象、改变形状、触碰合并。
- 若群体匹配成立，也不能断言这就是唯一真实规则；仍需选择器和布局器共同验证。
- 有多个形状相同的输入对象时，禁止从有限匹配中凭索引确定唯一来源。
- 群体与个体解释只在可证明的构造等价/抽象关系下共享 DAG 节点；保留未知/incomparable。

---

## 4. 把相对位置和输出常量纳入同一个构造函数

本轮首个目标构造：

```haskell
Pack
  { source = SelectSet ...
  , axis   = AxisExpr
  , order  = OrderExpr
  , gap    = GapExpr
  , origin = AnchorExpr
  , canvas = TightBounds | ...
  , background = BgExpr
  }
```

### 4.1 `Pack` 的规范语义

对已选输入对象保持其局部 `Appearance`，根据 `Order` 得到对象排列，然后使用 `Axis`、`Gap`、`Anchor` 计算全部新坐标：

- 横排：第一个对象从 anchor 开始，下一个对象的 `minX = prev.maxX + 1 + gap`；纵排相应作用在 Y 轴。
- 垂直于排列轴的对齐方式必须显式：第一版支持 `AlignMin`；其它对齐（中线、最大端等）若未实现就标记不可表达。
- `gap >= 0`（第一版不允许负间距/覆盖）；`gap == 0` 表示 bbox 边缘紧密相接，不是像素集合必然连通。
- `TightBounds` 输出画布尺寸是构造的结果，**不是独立从输入 Width/Height 特征拟合出的 Hole**；`origin=(0,0)` 可以是常量，不应强迫绑定到输入坐标。
- 对输出实例可保存其来源 ObjectRef、局部外观及新放置帧的 provenance；允许多个构造对象在渲染后合并成一个 CC。
- 渲染时精确验证边界、覆盖、背景；`BgNone` 不表示任意背景色。选择视图背景或固定背景必须写入 AST 并通过全部训练案例。

### 4.2 输入关系决定 Axis/Order，输出观察约束常量

至少实现：

```haskell
AxisExpr
  = Horizontal
  | Vertical
  | UniqueDisjointProjectionAxis SourceSetBinder

OrderExpr
  = SortByMin AxisExpr SourceSetBinder
  -- 在表达式决定的轴上排序；相等键必须明确报 Ambiguous

GapExpr    = GapLiteral NonNegativeInt
AnchorExpr = AnchorLiteral X Y
CanvasExpr = TightBounds
```

`UniqueDisjointProjectionAxis(S)` 只在 `X` 或 `Y` 中**恰好一轴**让选中对象的 bbox 投影两两不相交时成功。两个轴都满足、两个轴都不满足、对象太少不足以判断时，必须返回 `AmbiguousAxis` 或 `NoDisjointAxis`，不能依赖扫描次序任选。视具体机制可以留 `Horizontal/Vertical` 作为固定轴候选。

`SortByMin` 在相等键时也不能默认 `ObjectRef` 内部 ID 排序；若可以用显式次级键或可证明置换不影响最终渲染，须有 Witness，否则报歧义。布局结果必须在对象枚举置换下保持语义等价。

**输出约束与输入来源不可混淆**：`Gap=0`、`Anchor=(0,0)` 是从训练输出发现的候选常量，只在真正的构造程序中参与计算；`Axis` 是对运行时输入集合求值的关系程序。如果训练对中的 Gap 不同，没有一致常量/允许的表达式，不能硬塞为 0；应继续留作未拟合或合法的关系候选。

### 4.3 最小范围 `Map` 和 `SelectUnique` 分支

为了保证“群体优先不阻断个体”，本轮应尽可能复用 E5 的 `KeepSource/ShellAround/FillInterior/FillBBox` 构造语义，但需要将其接入**同一个构造式 DSL**的 `Map` / `BoundObject` 作用域，而不是先运行旧 Map 然后给出新的名称。

第一阶段如果因成本无法全部迁移，可以明确实现 `GroupPreserve+Pack`、`SelectUnique+Place` 两族，并将原 E5 Map 作为**旧引擎对照**；报告不得声称新 `MapConstruct` 全量实现。`SelectUnique+Place` 至少应覆盖一个输出对象可由输入选中的对象保留、重置 anchor/重建紧边界的正例。

---

## 5. 统一的部分程序搜索（而非两段式 Hole 绑定）

### 5.1 候选状态

```haskell
ConstructSketch
  { partialProgram   :: TypedSceneProgram
  , unresolvedNodes  :: [TypedProgramHole]
  , inputEvidence    :: [SelectOrRelationEvidence]
  , outputEvidence   :: [OutputConstraint]
  , costLowerBound   :: Cost
  , semanticBucket   :: ...
  , provenance       :: ...
  }
```

这里的 Hole 是 `?SourceSet`、`?Predicate`、`?Layout`、`?Gap`、`?Background` 等**构造语法位置**，**不是**旧 E4 的单独输出 Width/X/Y/Colour 标量 Slot。一个候选中 `SelectSet` 与 `Pack` 必须联合存在，才能构成完整 `Scene->Scene` 程序。

建议用 goal-directed / bidirectional constraints：

1. 从输出观测提出保留外观子多集、相对排序、紧密编排、背景等**候选约束**。
2. 从输入运行时可用的 `ExtractObjects/Filter/Unique/Relations` 提出有类型的构造节点。
3. 用目标约束过滤**当前不可能满足目标**的部分程序，但剪枝必须是 sound（例如 Pack 必需绘制的颜色与目标像素冲突）；不能因为尚缺少部分对象像素就拒绝前缀。
4. 不断扩展统一的 `ConstructSketch`；**只有完整程序**执行 `for all train IO` 验证并产生 `TrainExact`。
5. 共享子程序和缓存计算可用于降低成本，但不得把不同 AST 的语义身份合并。

要明确：在部分程序里使用输出约束是归纳时的**搜索信息**，并不等于测试时能访问输出。构造 AST 冻结后 `runConstructProgram :: Program -> Grid -> Either Error Grid` 只读输入。

### 5.2 最小 DSL、深度和成本

第一版只允许浅层可解释程序：`SelectSet+Pack`、`SelectUnique+Place`、小范围 `Map`（若实现）；不要同时增加通用循环、递归、任意像素算术或通用 Bool AST。

候选按**完整程序结构的 MDL / 可审计成本**排序，包括 `Extractor`、选择谓词、关系轴、排序、布局、构造组件和常量。若存在无法证明的“跨对象必然来源”，只能作为不确定解释或 Prior，不能写成定理。

要求冻结：候选 grammar、成本、Beam/branch budget、调度策略、tie-break、每种 family 的份额。可以使用最小 best-first / bounded beam，但必须说明其是否有 admissible lower bound；**不能把有界最优叫全局最优**。

与旧 E5.1 `jointCost` 的不同：成本节点的主角是 `SelectSet/Order/Pack/Map` 整体结构，而不是“给 N 个 Hole 找 N 个恰巧数值一致的标量源”。

### 5.3 可证明语义抽象偏序 DAG

候选 Predicate 的抽象偏序可由有界逻辑蕴含导出，例如对于语义严格定义的谓词：

\[
P_1\preceq P_2\iff \forall o,\;P_1(o)\Rightarrow P_2(o).
\]

这里 `P1` 更具体、`P2` 更一般。对 `And(P,Q)` 可验证其包含于 `P` 的满足集合；其它关系只在逻辑证明充分时进入偏序边。

完整程序的偏序若无法证明，**标记 Incomparable/Unknown，不要根据训练上相同的输出强行排序**。记录：

- `ObservationalSignature`: 训练 IO 上的选择集/渲染结果；只用于索引缓存和共享枚举工作。
- `SemanticRefinementEdge`: 带规则/范围/证明 Witness 的语义特化边。
- `ConstructionEquivalence`: 有限 grammar 内可验证的恒等重写，必须有独立差分或数学证明。
- `CandidateCost`: 搜索调度/排序成本，不是语义偏序。

如果只实现 Predicate 级偏序，也必须说明“完整程序语义偏序 NotImplemented”，不强制补假边。所有 DAG 边经过独立验证；不存在环，不能把训练签名等价当作一条双向语义边。

---

## 6. 以 a680ac02 为架构讨论例，不用其官方测试泄漏

用户提出的公开案例：<https://arcprize.org/tasks/a680ac02>。

在用户所讨论的训练对里，输入包含空心框和实心块；输出保留空心框的局部外观，并把它们按输入中可识别的相对方向和顺序紧密重新排列。该案例**仅用于说明目标 DSL 和构造式推理**，不能在正式代码里出现该 ID 的特判。

请优先在**自行生成的独立合成机制任务**中实现下列程序族，并冻结生成 seed：

```haskell
f s = do
  let objects = extractObjects s
  let selected = filter IsHollow objects
  axis <- uniqueDisjointProjectionAxis selected
  ordered <- sortByMin axis selected
  pack selected ordered (GapLiteral 0) (AnchorLiteral 0 0)
       AlignMin TightBounds (BgLiteral 0)
```

这里只是一条要能被搜索到的**候选**，不是唯一真实规则；背景、框大小、排列方式都应在机制任务中受控变化，不能假定公开任务所有未知输入都符合。

### 机制生成要求

生成多个训练 IO（至少 3 对）和一个独立 heldout IO。heldout 输出仅在程序冻结、对 heldout 输入完成预测后才被评分器读取。至少覆盖：

1. **GroupPackHorizontal**：若干空心对象 + 干扰实心对象；需要只选空心群体、依序水平紧排、Gap=0。
2. **GroupPackVertical**：纵向紧排；由输入关系决定轴。
3. **AxisSwitchAcrossCases**：同一程序的训练案例既有横排也有竖排；直接把输出固定为水平应失败。
4. **VariableObjectMultiplicity**：输入框数 2/3/4 与输出数同步变化，不能写死两个输出对象。
5. **PermutationInvariantExtraction**：同一个 Scene 的内部 Object enumeration 随机打乱，预测像素不得变化。
6. **DuplicateAppearanceMultiplicity**：两个甚至多个同色同形对象必须保留实例数量，不能 `Set Appearance` 去重。
7. **OutputCCFusion**：输出中同色对象紧贴后合并为一个 CC，构造程序仍能重放像素，不依赖输出 CC 数。
8. **AmbiguousSelectionNegative**：两个 Predicate 在训练中选出同一群体，但 heldout 分歧；前沿保留歧义，不利用 heldout 改写选择。
9. **GroupNotSufficient**：输出需要单独选择一个对象；群体优先不应使个体分支饥饿。
10. **ConstructNewObjectNegative**：输出并非输入外观子多集；不得把 group-match 不成立当作全 DSL 失败。
11. **AmbiguousAxisNegative**：两个轴均可解释或均不可解释；`Unique...` 必须返回结构化失败，不能任取。
12. **BackgroundAndCanvas**：输出背景/画布收紧，测试 `BgNone`、常量背景、输入背景候选的区别。
13. **ProvenanceAndNoTestLeakage**：冻结 AST 不含任何目标观测、训练对象索引、case 索引；输入单参重放。
14. **NonTrivialCrossObjectRelation**：需要由另一个对象决定布局或位置；不能盲目把一切都限制为同一对象来源。
15. **SetToListWitness**：相同排序键或位置退化时失败/显式处理；没有隐式稳定阅读序。

每族 3 seeds，明确列出预先冻结的期望（TrainExact/NoFit/RuntimeAmbiguous/OutOfGrammar/预算截断）、程序种类、若存在可表达 oracle 的可枚举性、搜索是否到达、heldout 预测精确性。不要为了让机制通过而在看过 heldout 后修改语法或权重；若修改，旧机制全部变为开发集，须重新生成隔离评估集。

**真正的 F0 验收重点**：不是识别出“输入输出群体相等”，而是自动合成完整的 `SelectSet → RelationAxis → Order → Pack → Scene` 程序，靠一个新输入运行得出像素预测。

---

## 7. 验证、防泄漏与正反例

实现两条互不依赖的执行链：

1. **Haskell 主执行器**：运行冻结 AST，直接生成 Scene/Grid；记录完整输入对象选择、关系、顺序、放置、颜色来源和输出像素 provenance。
2. **Python 独立解释器**：解析实际落盘的构造程序 JSON，不复用 Haskell 的输出网格、已观察的结果或原始训练输出；从输入 Grid 独立提取对应对象（至少覆盖机制所需 View 和 predicate）、执行选择/排序/Pack、逐格渲染。只有最后评分步骤读取训练目标核对精确性。

必须覆盖：

- Selected `ObjectRef` 的数组序变化与重复外观保留；打乱输入对象内部顺序不改变结果。
- 完整程序独立重放全部训练 pairs、所有机制 heldout 预测；不把“改变输入时输出也变化”当成正确性证明。
- `SelectUnique` none/tie、`UniqueDisjointProjectionAxis` none/two-valid、`Sort` ties 的错误路径。
- 坐标平移不变性：对允许的 Pack 机制，对输入对象整体平移且相对次序不变时，紧布局不应随输入绝对 X/Y 漂移。
- `Gap=0` 的 bbox 边界语义、Canvas TightBounds、背景残差、渲染不重叠或一致重叠政策。
- ObjectSet、Bag(Appearance)、List 的类型层分离和重复元素测试。
- 输出 CC fusion：源 ObjectRef 可有多个，而输出重提取 CC 可以少于放置对象。
- 构造程序 JSON 拒绝 `target/output/observed/test/case_index` 或输入网格查表字段；临时用于拟合的 Witness 与执行 AST 严格分开。
- 抽象偏序边可由独立 Python 或 exhaustive bounded model 验证；反例应自动推翻错误蕴含。若没有可证明关系，保留 incomparable。
- 旧程序与新构造程序 `program_kind` 不混淆；包括独立 verifier 未覆盖的旧语言程序，必须标注验证等级。

对于 group-match 的剪枝，额外要求穷举小 Scene universe 的 on/off 差分：如果剪掉任何存在合法完整构造程序的任务，视为严重语义错误。允许 `Unknown`，但不允许将未知当成不可能。

---

## 8. 公平实验：Quick40、regression26 与 **Full400 必须完成**

### 8.1 正式配置（同一冻结代码版本）

至少提供：

| Config | 搜索模式 | 目的 |
|---|---|---|
| `F0_FrozenE51` | 原 E51_Full 路径；F0 禁用 | 当前基线、应该与冻结代码语义一致 |
| `F0_ConstructOnly` | 只执行新构造 DSL | 测量 F0 自身覆盖率及失败原因 |
| `F0_Integrated` | 新构造搜索 + 旧求解器 | 测量真实增解与代价 |
| `F0_NoGroupPriority` | 同 DSL / 预算，取消群体优先 | 群体调度消融 |
| `F0_NoRelationAxis` | 禁用输入关系轴，保留固定轴 | 验证 Axis 表达能力 |
| `F0_NoSetObservation` | 不使用群体外观证据指导排序，但不改变 DSL | 检验输出观测的搜索价值 |
| `F0_NoSemanticDAG` | 保留全部候选，关闭偏序辅助调度 | 检查偏序 DAG 不会误删合法 AST |

**必须完整运行 Full400** 的至少是 `F0_FrozenE51` 与 `F0_Integrated`，且二者均 `400/400`；`F0_ConstructOnly` 若成本允许也应运行 Full400，否则如实标注 `not_run`、只报 Quick40/定向任务，不得推断全量。`NoGroupPriority` 推荐 Full400，以检验主要架构假说；其它全量消融若未运行必须标 `not_run`。

**时限必须公平**：沿用 **每题 60 s**、4 workers、统一 RTS 配置和同一任务顺序/哈希，在同一新冻结二进制运行两个正式 Full400 config。不能给 Integrated 额外 10 s 构造预算再给旧求解器完整 60 s，却与 60 s 基线直接比较。预算内如何切分/交错 F0 与旧族，要在实验前冻结、逐题记账；旧路径可能因此回归，须如实记录，不能暗中通过跳过某些题或事后延时消除回归。

回归集 26 道历史旧解：每题 300 s，要求优先努力做到 26/26 且保留执行语义；若损失任何一题，列明是否由预算调度、类型错误、Scene 渲染变化导致。Quick40 每题 60 s，用于开发预检；Full400 正式与 Quick40 不得混用分母。

### 8.2 正式成功和失败指标

每配置至少输出：

- 总 coverage、train-exact 数 `/400`、增解/丢解/交集 ID、timeout、OOM、exception、budget truncated、语法不可表达（只有证明时才能下结论）和未穷尽搜索数量。
- `program_kind`: `constructive_group_pack`、`constructive_select_place`、`constructive_map`（若实现）、旧 `bound_output_skeleton`、`input_object_map`、旧 region/content/legacy。
- 首个 **完整可执行程序** 的候选索引、首次训练精确时真正的已计费工作量（不能把收集备选的总成本当成首次拟合成本）。
- CPU、wall、RTS GC/mutator、累计分配、峰值 live；Decompose/GroupMatch/Select/Axis/Order/Pack/Render/Search 各阶段成本与单位，避免嵌套计时相加成总时间。
- 群体级与个体级：候选数、拒绝原因、访问顺序、时间份额、先命中哪一族、保留候选数量。
- `ObservedMatch` 数、转化为 `ExecutableSelector` 的数量、完整程序 train-exact 数，区分仅相等信号与真实 solve。
- 抽象偏序 DAG：节点、已证明边、unknown、观测等价桶、候选保留数；不得拿“训练值相同”作已证明语义边。
- 旧求解器保留策略：新旧都 TrainExact 时究竟选择哪个程序，另一个是否仍记录、执行成本如何计量。

### 8.3 准入/验收边界

**阶段成功不以 Full400 必须高于 41/400 为逻辑前提**：因为 F0 是新架构首版，可能机制正确但 Full400 暂时没有增解。必须诚实区分：

- `ArchitectureValidated`：真正直接合成完整构造程序，机制 train+heldout 成功，类型/隔离/独立验证通过。
- `SearchImproved`：在相同程序语言/比较宇宙与公平预算下首解候选工作或 wall/CPU 下降；不得凭某个指标单独下结论。
- `Full400Improved`：同预算下成功集合净增且新增程序能独立执行；如果 41/400 不变，就明确为 0 增益。
- `GeneralizationEvidence`：独立冻结机制 heldout 支持某构造族的规则泛化，不能由官方 train-exact 或输入扰动产生输出变化替代。

除 Full400 必跑外，最低工程验收：实现两个真实的 Construct family（至少 `SelectSet+Pack`、`SelectUnique+Place`），至少一个跨水平/垂直变化且对象数量变化的机制族合成出同一程序并 heldout 精确；同一训练中两个不同 Predicate 的可能解释不会被错误合并；完成独立 Python 重放、无 test 泄漏、旧求解器不因默认关闭 F0 被影响。

---

## 9. 代码组织建议、步骤和交付物

不要先写全系统再跑测试。分为有边界的小提交：

**F0-A — 审计与类型（必须）**

- 创建 `docs/LATIS_STAGE_F0_AUDIT.md`，记录冻结基线与调用链。
- 实现 `Construct.Types` / `Construct.Scene`、`ObjectRef`、Set/Bag、Appearance、严格 Select/BoundObject scopes、所有必要 Error。
- 为外观匹配与复制/紧缩构造编写小单测。

**F0-B — 可执行构造 DSL（必须）**

- 实现 `Construct.Eval`、`SelectSet`、`SelectUnique`、`Axis`、`Order`、`Pack`、`TightBounds`，优先复用已有渲染器而不改变旧语义。
- 同一程序覆盖 horizontal/vertical/variable cardinality 的合成训练与 heldout。

**F0-C — 统一搜索与候选前沿（必须）**

- 实现 `Construct.Search`：从输入/输出约束产生完整 ConstructSketch 搜索，不调用旧 E5 标量绑定来替换 `?Width/?X`。
- 有界群体优先与个体公平调度，训练观测相等不作为全域等价，输出 Witness 仅影响归纳。
- 实现谓词偏序 DAG 的可证明子集；如果完整程序偏序无法证明，保留 unknown。

**F0-D — 独立验证、Front 接入（必须）**

- 新增 `progConstruct` 分派与证据路径，旧程序原样可执行；`output_binding` 与 `constructive_search` trace 分开。
- `Front` 中形成 `F0_ConstructOnly / F0_Integrated / F0_FrozenE51`，不要让 F0 的成功标志覆盖旧程序真实结果。
- Python 独立解释器验证冻结构造程序。新增 trace 页显示 GroupObserved → Selector → Relation → Placement → Render 的 Witness 链。

**F0-E — 正式消融与 Full400（必须）**

- 先固定机制样本、语法、评分、预算和随机种子；Quick40、regression26。
- 修正测试阻断错误后冻结二进制/commit/data manifest；再在同一冻结版本运行完整 `F0_FrozenE51` 和 `F0_Integrated` **Full400 400/400**。
- 如最终修复会影响搜索或执行，正式批次必须整体重跑；旧批次作为 superseded，不混分母。
- 运行 `report_stage_f0.py` 与 `verify_stage_f0.py`，由逐题文件独立重算成功集合及成本，并生成结果表；不可手抄结果。

**建议源码模块（以审计适配为准）**：

```text
src/Synthesis/Collection/Construct/
  Types.hs
  Scene.hs
  Predicate.hs
  Select.hs
  Relation.hs
  Pack.hs
  Program.hs
  Search.hs
  Evidence.hs

test/ConstructMain.hs
app/ARC/ConstructMechanism.hs
scripts/run_stage_f0.{py,sh,ps1}
scripts/report_stage_f0.py
scripts/verify_stage_f0.py
```

**必须交付**：

1. `docs/LATIS_STAGE_F0_AUDIT.md`：真实源码审计、架构冲突、冻结基线。
2. `docs/LATIS_STAGE_F0.md`：最终真实类型、语义、DSL、成本、偏序证明范围、接入与不支持项。
3. `reports/stage_f0/LATIS_STAGE_F0_REPORT.md`：机制/消融/Quick40/regression26/**Full400**，新增与丢失 ID、失败分层、CPU/内存/候选工作、负结果。
4. `results/stage_f0/<frozen_run>/`：配置、seed、数据哈希、commit、binary SHA、全部逐题 JSON、RTS/trace、机制 heldout 冻结输出、独立验证结果。
5. Haskell 单测与 Python 独立执行重放；正式 `all_checks_passed` 不得覆盖标记 `NotImplemented` 或 legacy 独立执行器不支持的情况。
6. 一个明确的“**下一阶段还缺什么**”段落：如多色对象、OutputCC latent grouping、非线性重排、复杂关系、外观不保持的新物体构造、完整程序偏序、性能瓶颈。不要把不支持项写成已实现。

---

## 10. 硬性禁止和最终验收检查表

**禁止**：

- 把完整输出模板 `Q(O_train)` 拿来再做每个 Hole 的 Scalar Feature 数值拟合并称为新构造搜索。
- 固定跨案例的“第 k 个输出对象 → 第 k 个输入对象”，或将阅读序当作未经解释的 `Set -> List`。
- 因训练 Feature 相同而共享不同 AST、消掉候选或宣布语义等价。
- 把群体相等视为对应已证明；必须验证一个可运行的 `SelectSet`。
- 在训练案例中产生的 ObjectRef / literal object mask 直接作为任意测试输入中的可执行指称；常量形状的独立构造语法如确有需要须显式声明成本和作用域，不能伪装输入引用。
- 通过未定义的对象、背景或填充行为让 Renderer 默认产出正确目标。
- 用 heldout 评分反向更新搜索次序、Predicate 或权重；正式评估数据只允许在冻结程序后评分。
- 只展示合成机制通过，而不运行 Full400 正式基线与 Full400 F0_Integrated。
- 用历史 26/400 替代 E5.1 Full400 41/400 对照，或把新程序使输入扰动有变化当作泛化证明。
- 把被预算截断的程序族称为 `NoFitInGrammar`、把验证不完整的旧程序称为独立 AST 重放。
- 将高成本研究性重构暗中修改全部旧算子；一切兼容变化都要有 Regression diff。

**最终简短结论必须回答**：

A. F0 是否第一次直接生成 `Scene -> Scene` 的完整 Select/Order/Pack 构造程序，而不是“相等的外观证据”？

B. 相同外观的不同对象是否能被保留为不同实例？输入输出对象数变化/CC 合并时是否仍能正确渲染？

C. 群体优先是否真的减少“首次完整求解”的成本？什么时候个体优先更好？

D. 输出常量（如 Gap=0）与输入依赖关系（如 Axis/Order）是否在同一程序中联合归纳？

E. 多个训练等价但语义不同的 Select Predicate 是否被保留？偏序边是否有证明？

F. Full400 新基线是否仍为 41/400？F0_Integrated 增/丢哪些题？成本及失败构成是什么？

G. 是否有官方 test/公开 evaluation 输出或针对某个任务 ID 的策略泄漏？如果无法验证零泄漏，就不能宣称正式泛化结果。

**最终原则**：

> **相等是观察信号，选择是可执行指称，关系是构造依据，输出常量是程序的一部分。LATIS 搜索的是完整的 `Scene -> Scene` 构造程序，而不是一包恰好数值匹配的 Scalar Feature。**
