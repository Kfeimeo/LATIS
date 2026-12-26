# LATIS Stage E5.1 编码任务书：结构化抽象指称、联合输入绑定、反例驱动最小抽象与 Map 安全剪枝

> **交给编码模型的实施提示词（简体中文）**  
> 目标：在已完成的 E5 基础上，优先解决「训练数值共指不等于结构共指」「每个 Hole 独立 FirstFit 容易选错」「MinimalLift 只是事后日志」「Map 枚举成本过高」四个问题。  
> 本轮**不增加 ARC 任务特化规则，不扩大现有 Shape/Map/Region/输入 Feature DSL**；所有改动可独立关闭；优先保证搜索语义、证据链和可审计性。  
> **本轮正式验收：Full400（官方 ARC-AGI-1 training 400 题）为必跑主实验；机制测试 + regression26 + Quick40 仍用于开发与诊断。不得以 Quick40 替代 Full400。**

---

## 0. 角色、资料和硬性约束

你是维护 LATIS（Haskell / GHC 9.10.3）的编码模型。请先阅读仓库真实代码，而不是根据本文件的伪代码猜测接口。以以下已完成工件为**历史实验基线**：

- `LATIS_STAGE_E4.md` / `LATIS_STAGE_E4_REPORT.md`：跨输出 `SceneT` / `ShapeT` / `Hole` / `IOff` / `TRepeat`，跨训练输出归纳共同结构，**不能**直接预测输入；共享结构的 `Verified` 只表示输出重建。
- `LATIS_STAGE_E5_AUDIT.md` / `LATIS_STAGE_E5.md` / `LATIS_STAGE_E5_REPORT.md`：`Output.Template`、`Output.Induce`、`Output.Binding`、`Output.MapConstruct`、`InputCtx`、`BoundOutputProgram`、`Front.outputBindingGate`、`runBoundOutputProgram`，旧回归与机制测试。
- E5 冻结结果目录：`results/stage_e5/e5-20261029-final/`；Quick40 清单：`manifests/e4_quick40.json`，task-id SHA256 为 `a9f7e7652d354b40ae81c4405e6222c77bb703514a2ef780ebe351f6274b4ac4`。
- E5 报告的真实基线：`E5_FrozenE4` **8/40**、`E5_Full` **11/40**（旧 8 + 新增 `543a7ed5`、`b94a9452`、`bb43febb`）；`regression26` **26/26**；机制 15 家族 × 3 seeds 的 `E5_OutputFirstOnly` **45/45 符合预期**，其中正例 33/33 heldout 精确。这些数字不可扩写为 `/400`。
- E5 成本基线：Quick40 上 `E5_Full` 相对 `FrozenE4` 配对墙钟 **211.7 s vs 198.4 s**；输入预检查使 Hole 评估 **422,414 → 30,420**；Map 约 **299,109** 个报告口径下的候选、**64,092** 次渲染、约 **20** 题预算截断；`OutputFirstOnly` Map 候选 **411,599** / 渲染 **70,092** / 预算截断 **22** 题。必须审计候选计数到底代表枚举、预检、组装还是预算消耗，不可混用。
- `543a7ed5` 的 Map 训练精确程序：`Map(InputObjects@UniformBorderColor, KeepSource; ShellAround(1,3); FillInterior(4))`，旧正确候选报告为 `#2628 / 18136`（先辨别两种序号的单位）。
- `bb43febb` 的 E5 程序出现了**跨角色数值共指**：一个 Hole 同时承担一个框的 `Y` 和另一个框的形状高度参数；其某个宽度 Hole 首选 `LargestObject.Right-2`，报告中的结构上更直接备选为 `SmallestObject.Width-1`。这应成为本轮必测的真实病例，但**不能用任务 ID 特判**。
- E5 的 `MinimalLift` 目前只是 Witness：`E5_NoMinimalLift` 的搜索结果不变；本轮必须建立真正影响候选生成/调度的增量最小抽象，并做消融。

### 不可违反的规则

1. **绝不读取官方 ARC test 输出标签**。正式 ARC 只使用 train-only 输入/输出；任何 heldout 输出只能在程序冻结并由 heldout 输入执行得到预测之后用于评分，不能进入候选、优先级、权重或预检查。
2. **不硬编码题目 ID、答案、预先手写的程序或任务类别分支**。上述真实任务 ID 只允许用于诊断、trace 和回归。
3. 保持 E5 `InputExpr` 的运算语法、`Map` 的组件与 Filter 语法、`Region` 深度与 Selector 语义、Shape `Rect/DisjointUnion/Difference` 语义不变。暂不实现 `CountColor/ArgMax`、RelationGraph、复杂多色 Object、任意深度 Region；这些属于未来阶段。
4. **同一种新候选宇宙内的安全剪枝必须证明保全集**；而 E4 Hole 拆分/解释备选会改变候选宇宙，不能拿它与 E5 老宇宙做“候选集合逐项相同”的伪等价声明。
5. 保留 E4 多解释、多角色分配与训练等值但内涵不同的 Input Referents；**禁止以训练签名相同作为逻辑等价证据或删除依据**。共享计算可以，自动合并语义不可。
6. 保持 `runBoundOutputProgram :: BoundOutputProgram -> Grid -> Either ... Grid` 只接收一个输入 Grid。冻结程序不能包含训练输出观测列、案例编号或查表；程序必须逐格重放验证。
7. 不宣称某个训练拟合表达式“就是未知测试集的正确语义”。本轮目标是**更好的结构性 Prior/搜索排序**，不假装可以从有限训练集证明唯一因果解释。
8. 实施期间先审计、再设计、再编码、再做机制测试和 Quick40 预检，最后以冻结二进制运行正式 Full400。遇到报告与实际源码不一致，以源码和重放为准，写明差异，不擅自补造结果。

---

## 1. 本轮必须回答的研究问题

请用可测实验分别回答：

1. 能否从 `E4` 的 `Hole` 记录区分**数值共指（observed co-denotation）**和**有依据的结构共指（structurally grounded equality）**，避免把 `ObjectA.Y` 与 `ObjectB.Height` 因数值巧合合成同一个自由变量？
2. 能否为同一 Hole 的多个训练精确 Input Referent **保留非等价表达式并进行联合排序**，使几何来源更直接、可解释的程序优先，同时不删除可能需要跨对象信息的程序？
3. 能否让「从具体描述开始，逐案例遇到冲突再提升最低限度约束」**实际决定搜索过程**，而不是仅仅事后生成 Lift 日志？
4. 能否在**同一个固定 Map 候选宇宙**中用有证明的前置条件降低候选枚举、完整渲染或运行时间，且没有损失一个合法的 train-exact 程序？
5. 这些措施会不会导致 E5 的 3 个新增 Quick40 解、26 个旧解或既有机制 heldout 回归？CPU、内存、首解位置是否改善？

结果允许为负。**不能只报告候选数下降而隐瞒新索引、缓存、预检、队列维护的真实成本。**

---

## 2. P0：先完成真实代码审计和冻结对照

在修改前生成 `docs/LATIS_STAGE_E51_AUDIT.md`，至少逐项定位实际源码、函数、调用关系和配置：

- `Output.Induce` 的整数/颜色反统一、`Hole` 复用与 `IOff` 生成规则，角色分配与备选规范形；何处使用“训练列相等即同一 Hole”。
- `Output.Template` 的 `SceneT`、`ShapeT`、`ObjectT`、`ColourExpr`、`IntExpr`、`HoleId`、`Bindings`、`renderScene` 与输出证据生成路径。
- `Output.Binding` 的 Frame 推导、输入表达式类型检查、selector 预检、每 Hole `FirstFit`、alternative 存储、绑定预算、`MinimalLift` 的真实调用位置；枚举和执行是否已经共享缓存。
- `Output.MapConstruct` 的 source/filter/component 枚举顺序、现有组件预检、候选计数、预算递增点、渲染重叠判定、背景填充、FirstFit 停止逻辑；查清 **“30–41 万候选”与“每题 3000 程序预算”** 的单位关系，明确何者是完整程序、何者是组合枚举/子候选。
- `Front` 的 E5 先行入口、旧程序优先策略、60 秒 watchdog、早停/预算及记录分发；为什么运行 `OutputFirstOnly` 可以跳过旧搜索；确保正常 E5 和各消融共用单一冻结二进制。
- 精确列出 E4/E5 数据类中的背景 `BgNone`、`UniformResidual` 及局部/绝对帧含义；不要把 `NoResidual` 误作“已观察到任意背景色”。
- 测试脚本与独立 Python 求值器真正重放了哪些路径，何处使用旧解缓存/历史记录；记录当前默认开关和名义上的别名是否完全等价。

审计中附一个 `bb43febb` 参数血缘表，至少包含：`Hole` ID、所有使用它的输出结构角色、观测列、E5 当前 FirstFit 表达式、备选、Frame、是否只有训练共指；附 `b94a9452` 正例作为不会被误拆的结构耦合对照。

先保存并冻结未改造的 E5 对照（源码快照、二进制哈希、任务 manifest 哈希、预算、机器、git 状态）。任何源修改后都不能把旧二进制的墙钟与新二进制直接当作同机配对性能数据。

---

## 3. P0-A：结构化 Hole、坐标帧与共指关系

### 3.1 核心思想

设输出结构包含若干出现位置（occurrence）`s`，每个槽属于一个 **由结构角色决定的类型/帧**：

```haskell
-- 说明语义，最终名称按仓库现有类型确定。
data Axis = XAxis | YAxis

data SemanticSort
  = AbsoluteCoord Axis            -- Canvas 绝对坐标
  | ObjectLocalCoord Axis         -- Shape 局部坐标
  | Length Axis                   -- 同轴长度/距离
  | ObjectCountSort
  | ColourSort
  | BackgroundColourSort         -- 按需要与 ColourSort 的可替换性区分来源

data ReferentOrigin
  = CanvasRole
  | ObjectRole StructuralRoleId
  | RegionRole StructuralRoleId
  | ShapeRole StructuralRoleId
  | SourceCollectionRole StructuralRoleId

data HoleOccurrence = HoleOccurrence
  { slotPath  :: RolePath
  , slotSort  :: SemanticSort
  , origin    :: ReferentOrigin
  , evidence  :: OccurrenceWitness
  }

data CouplingEvidence
  = StructuralIdentityWitness ...
  | ExplicitGeometryConstraint ...
  | ObservedSameValues ...       -- 仅训练共指，不构成自动合并依据
```

这些字段仅示意。**优先沿用已有 `hiRole` / `skRoles` / `HoleInfo` / Frame 体系，不要把所有模块整体重写。** `StructuralRoleId` 来自 E4 跨输出角色匹配 Witness，不依赖光栅序对象编号。类型检查必须在编译/构造候选时完成，不能只在最后比较整数时检查。

### 3.2 严格区分“类型合法”与“结构合理”

- `XCoord` 不得与 `YCoord` 相加或直接比较；`AbsoluteCoord X` 不可不经变换直接当作 `ObjectLocalCoord X`。`Count` 不可直接填位置；`Mod2` 返回计数/模值，不能充当绝对 X/Y 坐标（保留 E5 已修的负例）。
- `AbsoluteCoord Y` 与 `Length Y` **不是同一量纲角色**；同样的训练值不足以将它们自动共享一个 Hole。
- 合法运算如 `AbsX - AbsX -> LengthX`、`LocalX + LengthX -> LocalX`、`AbsX - ObjectOriginX -> LocalX` 要具有显式 Frame 转换证据；操作数语义错误时拒绝构造。
- `Width == Height` 是有意义的**长度之间的几何关系**（比如 Square），不应因为来自 X/Y 轴就一概禁止。使用显式 `EqualLengths` / `SquareWitness` 等结构关系证明，而不是允许任意 X/Y **位置**交叉比较。
- 不要为了消除 `bb43febb` 偶合而损坏 Shell 的内外框偏移关系、同一对象尺寸与相关 Shape 坐标，或 `b94a9452` 的正方形画布 `Canvas(?0 x ?0)`。这些关系如果具有可核验的结构约束，必须能继续表达。
- 任何真正的跨对象相对定位未来可以由 RelationView 表达；本轮**不新增关系图 DSL**。当前可把 `ObjectA` 与 `ObjectB` 的跨角色读依赖记为较高软成本，但**不能禁止**。

### 3.3 Hole 的结构共指规则

对于 E4 归纳时得到的共同 Hole 或 `IOff`：

1. 从每个输出 Scene AST 的所有出现位置收集 `HoleOccurrence` 与原始观测列。
2. **仅当存在有效的类型兼容和结构约束 Witness 时**，允许将多个 occurrence 自动识别为一个自由 Hole；若仅有跨案例相同观测值，标为 `ObservedSameValues`，但不要以此宣称全域恒等。
3. 对于观察上相等、结构上未证明同一变量的 occurrence，至少生成一个**拆分候选**，令它们成为不同 Hole，但保留各自的训练观测列；如语法允许，还可保留“显式相等约束”的候选作为对照。切勿默默丢弃原先已找到的 E5 备选。
4. 如果是合法的偏移关系 `IOff(h,d)`，对原来的固定差 `d` 保持结构约束；只有对应的根 Hole 分裂时才按结构依赖重建，不得丢失内框厚度等固定关系。
5. 若拆分产生多个等价观察列，应保留其不同输入绑定搜索空间，不能用签名缓存把它们重并为一个 Hole。
6. 不同输出对象数时不能为了拆分 Hole 暗中按列表下标对齐对象；沿用 E4 的集合/角色匹配 Witness 和有界备选。
7. 不能以“拆分之后训练输出更容易拟合”直接称新解释真实正确；状态应区分 `StructuralGrounded` / `ObservedOnly` / `Ambiguous` / `Unsupported`。

要求记录 `HoleCouplingWitness`：对原绑定和每个拆分候选，输出路径、类型、共享依据、训练列、拆分原因、是否保留为备选、实际重渲染结果。证明所有进入绑定阶段的候选骨架仍能用原输出观测列逐格重构所有训练输出。

### 3.4 注意：放宽 Hole 相等约束会改变候选宇宙

本轮不能一面改变 Hole 结构，一面声称“新旧接受 AST 集合全等”。正确比较是：

- 每个新增骨架/拆分候选**自身**的输出重构精确性；
- 新路径与旧 E5 的 `train_exact` 解集合及可表达性；
- 在**固定的新版候选宇宙**内开/关排序或剪枝的完整差分等价。

如果旧的过度共享骨架在新版被判为“ObservedOnly”，仍可作为**受控低优先级兼容候选**（保留来源和警告），避免误损已找到的解；但不得伪装成有结构证明的共指。

---

## 4. P0-B：联合 Input Referent 搜索与全程序排序

### 4.1 禁止每个 Hole 独立 FirstFit 后立刻终止

原 E5 每个 Hole 选一个在所有训练案例拟合的输入表达式，可能出现：

```text
Hole ?2 (几何长度角色):
  E1 = LargestObject.Right - 2      -- 训练拟合，跨角色绝对坐标依赖
  E2 = SmallestObject.Width - 1     -- 训练拟合，结构来源更直接
```

本轮应保留 `E1/E2` 的**不同内涵**，以及不同骨架/角色分配的备选，而不是只根据数值签名去重或只保存第一项。

采用一个有界的联合方案：

\[
(\widehat Q,\widehat f_1,\ldots,\widehat f_m)
=\arg\min_{\text{train-exact candidates}} C(Q,f_1,\ldots,f_m)
\]

`argmin` 仅在**明确列出的有限候选宇宙与实际已访问前缀内**有意义；预算截断不能报告全域最优。

### 4.2 可实现的联合评分（在机制实验前冻结权重）

建议分解为**解释成本**，而不是拍脑袋给某个 ARC 题加分：

\[
C(P)=C_{SceneTemplate}(Q)
+ C_{uniqueInputExpr}(B)
+ C_{Selectors}(B)
+ C_{FrameConversions}(B)
+ C_{CrossRoleReads}(B)
+ C_{UnjustifiedCoupling}(Q)
\]

- `C_SceneTemplate`：沿用 E4 的结构成本，明确不等于输出逐像素复制成本。
- `C_uniqueInputExpr`：重复使用相同规范化输入表达式的多个 Hole 可以共享计算，计算一次 DAG 节点成本；不能因为观测签名相同就把**不同 AST** 当成一个表达式。
- `C_Selectors`：同一 `(View,Selector)` 共享选择器求值，并计入一次结构复杂度；不同视图不合并。
- `C_FrameConversions`：显式局部/绝对坐标转换有成本，非法转换直接拒绝。
- `C_CrossRoleReads`：某输出角色的尺寸由其他对象位置属性决定时，可作软惩罚（不作为不可能证明）；对于具备明确相对几何约束的跨对象依赖，允许减轻惩罚。
- `C_UnjustifiedCoupling`：没有结构依据但强制共享的自由变量，记录适度惩罚，不能以训练共指给予“免费泛化”的奖励。
- 简单常数优先：如果训练各 case 值一致，保留具体字面优先级；但允许有界备选变量程序保留以供研究，不把训练常数当成已被证明的未知测试规律。

评分使用固定整数或有明确 tie-break 的有序元组；将逐项分数与 `reason_codes` 存档。权重在机制 heldout 评分前冻结，严禁根据 ARC 官方测试标签调参。

### 4.3 搜索数据结构与公平性

- 每个 Hole 生成一小批**语法不同、类型正确且全部训练 case 拟合**的候选表达式：至少覆盖成本最佳、不同依赖来源、不同 selector、不同 Frame 转换的备选，不能只取“首个 +2 个”然后宣称已做联合优化。
- 实现 `TypedReferentCandidate`，保留 `(AST, type/frame, role/dependencies, trainSignature, selectorPrecheckWitness, cost)`；可以按 trainSignature 索引计算，但 VSA/共享 DAG 的 union 不表示语义相等。
- 使用按联合部分成本排序的**有界最佳优先搜索、DP/beam 或 A* 型队列**组合 Hole 绑定。写明所用算法、排序 key、beam 截断规则、全域与局部预算。若成本下界不可证明 admissible，不得宣称精确 A* 最优。
- 跨 E4 备选 Skeleton、当前 skeleton 的 Hole 拆分候选、每 Hole 备选 InputExpr 做**分层公平调度**：每个支路获得最小曝光配额，避免错误 Scene View 上的深搜索占满预算；排序与调度均为软优先级，无安全证据不能删除支路。
- 搜索仍以全部训练输入的真实执行与完整输出网格验证为接受条件。即使所有 Hole 各自的观测列都拟合，也必须完整 `runBoundOutputProgram` 检验作用域、输出合法性、重叠、背景和像素。
- 保留首个 train-exact 候选、当前选中最佳候选和至少一个**结构不同的可行备选**（若存在），记录其不同来源与完整程序成本；被预算截断时不能把候选缺席等同于不存在。
- 指标拆分 `candidate_enumerated / prechecked / signature_evaluated / joint_partials / full_programs_rendered / fits / deferred / remaining`；首解以**固定候选位置**、实际求值次数、总工作量三种口径分别报告。

### 4.4 防止 `bb43febb` 式的错误排序

构造机制家族，使两个绑定在训练上都成立，但在**结构性 heldout** 上一个错、一个对：

- 一个表达式依赖目标对象的自身宽度；另一个依赖无关对象的绝对位置；在训练案例中人为设为数值相等。
- 对 heldout 只改变无关对象的位置而保留目标对象宽度。
- **先冻结结构排序，再运行 heldout 预测和评分**；按机制族统计正确首选比例及前 K 候选覆盖率。
- 将这类机制与 `bb43febb` 的训练程序作**诊断性对照**，不要声称 `bb43febb` 的官方未知 test 正确性已知。
- 还应包含需要真正跨对象引用的正例，防止软惩罚变成“永远只选局部属性”的偏见。

---

## 5. P1-A：把 MinimalLift 变成真正的增量搜索，而不是日志

### 5.1 用户提出的搜索原则

\[
\boxed{\text{具体最优解释}\to\text{跨案例检验}\to\text{反例}\to\text{最小必要抽象}} 
\]

例如：

```text
O1 = Shell(Red, side=5, thickness=1)
  => Shell(Red, 5, 1)
O2 = Shell(Blue, side=5, thickness=1)
  => Shell(?Colour, 5, 1)             只提升 Colour
O3 = Shell(Green, side=7, thickness=1)
  => Shell(?Colour, ?Side, 1)         再提升 Side
```

所有具体值来自训练输出观察，可用于 E4 结构归纳；**最后必须另外从输入绑定独立 Hole**。禁止把每个训练案例的输出值保留在冻结程序内。

### 5.2 必须真正执行的算法

1. 从某个训练输出及其**多种有限合法 Scene/Shape 解释**开始，生成一组具体 `SceneT` 候选（不是一开始把所有变化参数都变 Hole）。每个候选仍须有结构成本和精确输出重建 Witness。
2. 依次纳入其它训练输出；检测导致 `Render`/结构匹配失败的**具体约束**，包括颜色、尺寸、位置、Shape AST、角色分配等。不能仅靠观测列的“首个变化索引”重放事后日志。
3. 对单个冲突枚举**最小合法提升**：字面→类型化 Hole，必要时 Hole→有约束关系、角色匹配替代，或切换同输出的其他 Scene/Shape AST；禁止为了方便一次提升所有槽。
4. 用**偏序/有界前沿**保存互不支配的候选；抽象不是预定义单链。颜色提升与尺寸提升可以互不比较。同成本 tie-break 不得删除没有证明等价的结构候选。
5. 每个阶段证明 `candidate` 能准确重建**当前所有已见训练输出**，并生成 `MinimalLiftWitness`（旧约束、反例 case、被替换路径、保留的约束、前后成本、匹配/Scene 备选、前缀重建）。
6. 所有训练输出纳入后，生成与 E4 `Skeleton` / `OutputSkeletonArtifact` 兼容的候选，交给 P0-B 的联合输入绑定；不能绕开输入执行验证。
7. 如果变化来自**对象数不同、可变集合角色无法表达**，应明确标记 `UnsupportedVariableMultiplicity` 或交由现有 E5 `Map` 搜索，不准用按 case 的分支、排序下标或每像素 Hole 勉强覆盖。
8. 为消除训练案例顺序偏差，至少测试 case 顺序置换后结果的 `CanonicalSkeleton` 集合/成本是否相同；若有预算使其不同，应报告 `OrderSensitiveUnderBudget`，不能冒称语义不变。

### 5.3 必须做的真实消融

- `E51_IncrementalLift`：采用以上实际增量过程作为候选生成/优先级入口。
- `E51_EagerAntiUnify`：保留 E4 已有一次性全列 anti-unification 作为真实对照，不改输出语言。
- `E51_LiftWitnessOnly`：仍走老 E4 全列算法，事后生成与 E5 相同的 Lift 记录；用于证明新的增量过程**确实改变了候选访问/搜索工作量**。
- 允许 `IncrementalLift` 在表示预算有限时回退老路径，但必须记录 `FallbackReason` 和比例；如果所有任务都回退，不能宣称反例驱动算法已经生效。
- 测量反例数、各 lift 类别、前沿大小、候选生成量、结构渲染数、找到首个共享骨架的工作、最后完整 InputProgramTrainExact 的位置。别只比较最终 train-exact。

### 5.4 最具体表示的优先级不等于错误的贪心性

若 `Shape` 的最短具体 AST 无法跨输出共享，而稍贵的具体 AST 可共享（E4 的 `AlternateShapeASTs`），必须允许继续访问后者。先保留字面只是在**当前结构候选内**优先不放宽约束，不能因此锁死早期错误的 View/Object/Shape 解释。

---

## 6. P1-B：Map 搜索的安全必要条件与惰性组合

### 6.1 语义绝对不变

E5 Map 语法保持：

```text
Source   ::= InputObjects(view) | Filter(pred, InputObjects(view))
pred     ::= all | colour==c | colour!=c | area>=n
component::= KeepSource | FillBBox | ShellAround | FillInterior
canvas   ::= AsInput | Fixed(width,height)
background ::= AsInput | Fixed(colour)
```

各组件颜色仍只允许现有 `SourceColour` / 合法常量色；不新增组件、不让对象跨画布、不允许覆盖重叠、不新增条件分支；最终仍走 E4 `renderScene` 的**无交并**语义。`Map` 输出顺序无关；绝不为减少冲突而偷偷改成“后画覆盖前画”。

### 6.2 针对当前语义可证明安全的必要条件

**选择 Filter 之后**，对被选中的每个训练输入对象，任何必画出的 `(pixel,colour)` 都必须与训练目标相应像素一致；否则由于完整程序不允许相互覆盖/擦除，该候选不可能成功。典型证据：

- 必画像素越界：`InvalidOutOfCanvas`，只有画布尺寸已经确定时才能判定。
- 必画像素的颜色与训练目标不一致：`GuaranteedColourMismatch`；不能假定后续组件可以修正它。
- 已确定组件之间必然重叠且 renderer 拒绝该重叠：`GuaranteedOverlap`；若对象是否入选 Filter 尚不确定，不能提前剪。
- 已确定画布/背景与未覆盖像素矛盾：只有证明剩余组件不可能填补这些像素，才可以剪，**不能**仅凭“当前部分图没有该像素”就剪。
- 组件本身若在某 case 完全不适用，不等于其在所有程序中无效；必须考虑 `Filter` 选择和作用域。

特别注意：用户对 E5 旧「source×component」预检的质疑可能成立。先复查旧预检是否真的对**可能被 Filter 排除**的对象也强制了适用性条件；若有，改为带 `FilterPredicate`/实际选中集合的必要条件，并对旧预检与新预检分别做全宇宙差分。

只允许使用**训练输入与训练目标**进行拟合期必要条件判断；冻结后的 Map 程序和未见输入运行时不能携带或查询训练目标。

### 6.3 逐层构造与缓存

建议构建惰性候选流水线：

```text
(View, SourceSet, Filter)
   -> 每个训练 case 的被选中对象集合
   -> 组件的单独可行性/像素必要条件
   -> 非冲突组件组合
   -> Canvas/Background 选择
   -> 完整执行与训练目标逐格验证
```

- 一旦前缀条件足以证明任何后缀都不能成功，就生成 `MapPruneWitness`，记录前缀/作用域、首个反例 `(case, pixel, expected, emitted)` 或碰撞对象，证明使用的语法限制，以及该前缀覆盖的候选数量。
- 用不可变精确键缓存每个 `(输入 case, view, filter AST, source object identity in that view, component AST, colours, geometry)` 的部分结果；跨不同 View/Frame/预算不混缓存。训练目标相关的可行性缓存也必须含目标的确切身份或只在一次 task 范围内存活。
- 对称组件顺序去重只在确实交换律成立且渲染结果/成本相同的情况下使用规范形；两个候选输出相同但 AST 或来源不同，保留可审计的别名而不是宣称语义全域等价。
- 对既有 Source/Filter/组件/Canvas 进行低成本排序；排序可以用语法成本、已证明的输入选择性作为软 Prior，但任何不可能证明以外的候选都不能永久删除。
- 对 Map 使用明确的 `budget` 单位：`enumerated_complete_programs`、`prechecked_complete_programs`、`rendered_complete_programs`、`budget_charged`；再记录 `source_filter_states` / `component_prefixes` / `combinations_considered`。让 3000 预算和几十万枚举记录之间的关系一眼可复核。
- 必须保留跨视图/Filter 的公平曝光；为了一个优先级而把 `543a7ed5` 正确候选推到预算之外，是回归风险，应直接用数据展示。

### 6.4 剪枝正确性：四组合和完整有限宇宙

建立四组合：`旧预检开/关 × 新必要条件剪枝开/关`，另设 `新惰性枚举开/关` 的同宇宙对照。

在**规模足够小、无预算截断、FirstFitStop=False** 的机制宇宙中：

\[
\boxed{Accepted_{on}=Accepted_{off}}
\]

逐个 `MapProgram` AST 比较被接受集合；对被新预检删除的候选，用独立的 Python 或 Haskell 朴素 renderer 证明确实无法 fit。对程序数量巨大无法全部枚举的 ARC 题，只能声明有限预算下的逐任务前缀与结果比较，**不能从 40 题得出整个语法的完备性证明**。

加入专门负控制：

- 某个组件对全部输入对象不适用，但合法 Filter 可以排除相关对象，不能错误剪掉有效程序。
- 源对象及 Shell / FillInterior 产生不同颜色，合并组件时不得覆盖。
- 一次案例背景不可观察，但其他案例背景可观察，不得凭空选择一个训练外的颜色。
- 只有未完成的部分输出与目标不一致，但完整程序可补齐时，不能提前剪。
- 真正的跨对象复制/多个组件协作反例，证明剪枝没有把有必要的共同结构丢掉。

---

## 7. P2：惰性输出 Shape 备选与阶段公平调度（资源优化）

E4/E5 的 Shape 备选枚举是明显成本项。要求在**不改变 Shape DSL、精确性与备选语义**的前提下：

1. 先枚举已有低成本 Rect / Shell / 局部最优 AST 所需的结构；只有跨输出对齐失败、成本改进可能或调度轮到某支路时，才展开跨层备选。
2. 使用 E3.1 的精确归一化 Mask + 预算 + DSL 版本缓存语义；只共享可证明相同的计算。不以 hash 碰撞风险的单独 digest 作为语义键。
3. 保存 `NotComputed`、`BoundedBest`、`ProvenOptimalInUniverse` 与 `BudgetTruncated` 的区别；未生成备选不能当作不存在；有界 grammar 的最优不能冒称全域最优。
4. `AlternateShapeASTs` 与 `RegionAsWholeOutput` 机制不得因为过早局部最优而消失；保留必要的有界多解释前沿。
5. 新的 E5.1 工作量应该计入真实 `search_work` 或单列新的 `structure_work`/`binding_work`/`map_work`，不能靠把成本移到不计费 sidecar 伪装提速。
6. 在 60 秒 Quick40 下避免 E5 搜索抢占旧路径全部预算：实现可关闭的每家族工作配额/公平调度或清晰的总预算保留策略；预算不足标为 `BudgetTruncated` 并继续保留旧求解器入口。不要仅凭墙钟微调到特定任务。

如果本阶段时间/复杂度不足，可将 P2 标注为 `NotImplemented`，不要因为实现 P2 而阻塞 P0 的完整结果和 P1 的安全性验证。

---

## 8. 类型、Witness、候选状态和数据隔离

### 8.1 最少应有的证据结构

可沿用现有记录格式增补以下 JSON 域（名称可按代码风格调整，但语义不可省）：

```text
hole_provenance:
  role_path / semantic_sort / frame / structural_role_id
  observed_values_by_training_case
  coupling_class: Structural | ObservedOnly | Ambiguous | Unsupported
  evidence_of_equality / split_alternative_ids

referent_frontier:
  skeleton_id / alternative_id
  hole_id / expr_ast / expr_frame / train_signature
  dependencies / selector_evidence / cost_breakdown
  candidate_status / budget_or_truncation

joint_bindings:
  selected_program / selected_cost / bounded_best_status
  rejected_or_deferred_alternatives / first_fit_candidate_index
  all_train_grid_witnesses

minimal_lift:
  previous_concrete_template / failing_case
  relaxed_constraint / exact_minimality_scope
  preserved_constraints / case_prefix_renders / cost_delta

map_pruning:
  source_filter_scope / component_prefix / counterexample_pixel
  necessary_condition / rejected_program_count / proof_or_replay
  candidate_universe_accounting
```

`ObservedSameValues` 不得显示成 `ConfirmedStructuralEquality`。所有确认为结构恒等的约束要给出具体**有限表示语言内的证明**；训练一致只能给 `CaseAgreement`。`PendingDependency` / `BoundedBest` 等用语保持 Stage B/E3 的语义，不得混淆。

### 8.2 输入程序与 oracle 必须严格分离

E4 的 `skBindings`/`HoleInfo.hiValues` 只能在拟合时读取；冻结 `BoundOutputProgram` 及其 JSON 不得泄漏观测列或案例编号。显示诊断时允许把“训练目标/输出观测”存于单独 Witness，不能进入用于执行预测的 AST。

- Map 的目标像素预检属于**训练拟合**，冻结 Map 不读目标。
- `Output-first` 完整程序必须从训练输入重新执行并比较每格；官方测试输出完全不可用。
- 合成机制的 heldout：先保存选择的第一名程序与排序，之后调用该程序预测 heldout 输入，最后才打开 heldout 输出评分；不同消融不得偷偷用 heldout 重新排序。
- 人工 Oracle / 程序可表达性判断必须列为独立的 oracle 标记，不能混入 `Reached` / `TrainExact`。

---

## 9. 必须新增/保留的机制测试

### 9.1 原有回归不可丢

- E4 的 14 家族 × 3 seeds（如成本可承受，至少运行相关 `VariableShellGeometry`、`AlternateShapeASTs`、`NonUniqueRoleAssignment`、`DifferentObjectCounts`、`PairwiseInconsistentAlignment`、`RegionAsWholeOutput`，并在阶段验收时补齐 14 家族）。
- E5 的 15 家族 × 3 seeds，包含 `ConstantColourFirst`、`SharedHoleCoupling`、`MinimalLiftOnlyNecessary`、`AlternativeOutputASTNeeded`、`SetMapVariableCountNonlinear`、`FilterMapInputOnly`、`CrossCaseObjectPermutation`、`MapOverlapInvalid`、`OutputOnlyNotInputExecutable`。
- `Stage B` 的 Referent/VSA 代码若未改动，可不跑 >30 min 长套件，但必须明确记 `not_run`；若改其核心 NF/VSA，要求至少相关回归并做独立 witness check。

### 9.2 新机制家族：建议至少 12 族 × 3 seeds

1. `ObservedEqualAcrossDifferentFrames`：Y 位置和高度训练列相等，但语义角色不同；必须区分，允许结构正确的独立绑定。
2. `TrueSharedHoleFromShell`：Shell 内外框偏移是有来源的结构耦合，禁止误拆。
3. `SquareCanvasLegitimateCoupling`：Width 与 Height 相等具有正方形几何 Witness，不能机械禁止跨轴**长度**关系。
4. `AccidentalAbsoluteVsLocal`：画布局部坐标混淆应被拒绝或要求显式转换。
5. `TrainEquivalentDifferentDependencies`：两个输入表达式训练签名相同；heldout 改变无关对象位置，结构性优先级能选出更合适表达式。
6. `NecessaryCrossObjectDependency`：真正需要跨对象几何，不能因软惩罚失去可解性。
7. `ConstantShouldStayLiteral`：输入颜色变化、输出颜色恒定，常数首选的 heldout 正确。
8. `MinimalLiftColourThenSize`：红色 Shell→蓝色 Shell→更大 Shell，只提升必要变量，保留厚度字面。
9. `MinimalLiftBranching`：同一失配有至少两种合法结构/抽象解释，前沿应保留而非贪心锁死。
10. `CasePermutationAndRoleAmbiguity`：训练 case 顺序变化与角色歧义，给出完全语义候选集合或有界截断声明。
11. `MapFilterScopeSafety`：过滤掉不符合组件条件的输入对象后可以精确完成，错误 source 级预检不得杀死解。
12. `MapComposablePrefix`：部分输出缺像素但后续组件能补齐，不得过早剪。
13. `MapOverlapMustReject`：重叠仍拒绝，绝不可改变 Renderer 语义。
14. `MapSharedColourDifferentView`：同色/不同 View 结果、缓存作用域必须精确。
15. `BudgetTruncatedNotExhausted`：Map/绑定候选上限触发时不得误报无解；Universe 记账一致。

每族至少三种尺寸/颜色/对象位置随机扰动种子；随机种子在实验前冻结。对于需要判断“首选是否正确泛化”的族，另建一个隐藏 heldout 案例；**禁止利用 heldout 去修正族专属排序规则**。

### 9.3 必查真实任务

| 任务 ID | 必查点 | 正确的结论口径 |
|---|---|---|
| `bb43febb` | Hole 的 Y/高度跨角色共指；`Largest.Right-2` 与 `Smallest.Width-1` 候选/排序 | 训练解释与结构 Prior；不能声称官方未知测试泛化正确 |
| `b94a9452` | 正方形几何与双色对象绑定是否保留 | 新版 Full 训练精确重放 |
| `543a7ed5` | Map 组件完整规则、候选位置、预算、输入顺序无关 | 必须能被新语法枚举并访问；回归与成本均记录 |
| `2dc579da` | 以 Region 相对坐标绑定，`Mod2` 不能填绝对 X/Y | 原输出/绑定候选正确重放 |
| `5582e5ca` | 颜色指称和稳定字面 Shape | 原行为保留 |
| `e50d258f` | 仍缺 `CountColor/ArgMax`，不得硬编码求解 | 保留明确的 `FeatureUnavailable`/`NoCandidate` 状态 |
| `25d8a9c8`、`27a28665` | 未有逐行均匀性、图案分类特征 | 不能因搜索改进虚报 Feature 已可表达 |

---

## 10. 实验配置、对照、预算与数据制度

### 10.1 新配置（名称可略改，必须存在精确对应）

| 配置 | 用途 |
|---|---|
| `E51_FrozenE5` | 原 E5_Full 语义，所有 E5.1 新功能关闭，供同二进制配对对照 |
| `E51_StructuralHolesOnly` | 只修改 Hole 结构共指候选，不做联合重排/新 Map 剪枝 |
| `E51_JointReferentsOnly` | 原 E5 骨架 + 联合 Input Referent 排序 |
| `E51_IncrementalLiftOnly` | 真正的增量最小抽象；绑定/Map 仍旧策略 |
| `E51_MapPruneOnly` | 原 E5 骨架/绑定 + 新 Map 安全剪枝与惰性枚举 |
| `E51_Full` | 四项联用，可选开启 P2 惰性 Shape |
| `E51_NoStructuralPrior` | 保留联合候选宇宙和搜索，只关闭结构 Prior 软评分（消融） |
| `E51_NoMapSafePrune` | 固定新版 Map 宇宙，关闭安全剪枝作差分对照 |
| `E51_EagerAntiUnify` | 与 `IncrementalLift` 同语言的 E4 一次性归纳对照 |
| `E51_LiftWitnessOnly` | 只事后生产 lift 日志的假增量负对照 |

不得把“未启用的配置”和“没有记录的配置”混为一谈。预算、枚举顺序、模型和 runtime 在输出记录中可重放，配置必须显示各开关真实值。

### 10.2 运行规模——Full400 是本阶段必须完成的正式验收

**开发循环**（每次修改）：相关 Haskell 单元测试 + 一两个新的机制家族 + `bb43febb`/`543a7ed5` 等定向题，不跑完整 Quick40。

**阶段正式验收（必须完成 Full400）**：

1. 新机制家族 ≥12×3（建议 15×3），对照 `FrozenE5`、相关单项和 `Full`；安全剪枝仍需小宇宙全枚举差分。
2. 固定 **Quick40**：用于正式 Full400 之前的预检和定位；至少运行 `E51_FrozenE5`、`E51_Full`、`E51_NoStructuralPrior`，60 s/task。不得重新抽样或把 `/40` 外推为 `/400`。
3. **Full400（强制）**：在代码、配置、manifest、预算和二进制冻结后，对官方 ARC-AGI-1 training 400 题逐题运行。至少运行 `E51_FrozenE5` 与 `E51_Full` 两个配对配置；为评估结构 Prior，再运行 `E51_NoStructuralPrior` 全量消融。若该消融计算成本过高，先对 40 题及变化任务运行，但报告必须明确 `Full400_NoStructuralPrior = not_run`，不得冒充已执行；`FrozenE5` 与 `Full` 两组 Full400 不可省略。
4. **统一正式预算**：全量两组必须使用相同的每题时间上限、确定性 SearchWork 上限、worker 数、输入顺序和资源设置；建议 60 s/task 与 E5 Quick40 口径可比，若选择 300 s/task，则两个配置均采用 300 s 并单独标注预算差异。记录超时、截断、退出状态，严禁把 `BudgetTruncated` 当成语法穷尽。
5. 旧解 **regression26**：`E51_FrozenE5` 与 `E51_Full`，300 s/task，至少保留 26/26；如果 Full400 的统一预算低于 300 s，旧解回归与 Full400 必须分别报告，不得混用分母或暗中延长个别题预算。
6. E5 三道新增任务 `bb43febb`、`b94a9452`、`543a7ed5`：单独 trace 与程序重放，检查在 Full400 统一预算内是否仍被搜索到。
7. **全量统计**：明确给出 `FrozenE5 /400`、`E51_Full /400`、两者交集、新增与丢失 task ID、逐题程序、首解工作量、超时与预算截断；E5 之前的历史 `26/400` 不是 E5 Full400 的实测基线，禁止把 Quick40 的 `+3` 直接写成 `29/400`。
8. **独立重放**：对所有 `E51_Full` train-exact 结果使用独立求值器逐格核验训练 IO；输出逐题 CSV/JSON、运行日志、manifest hash、冻结二进制 hash。Full400 跑完再汇总，不允许用局部已完成任务冒充 400 题全量。
9. **额外消融**：`NoMapSafePrune`、`EagerAntiUnify`、`LiftWitnessOnly` 等可先在机制集、Quick40 和受影响任务上运行；若要宣称全量效果，必须额外跑对应 Full400，不得用局部数据代表全量。

目标是**不减少** `E5_Full` 的 Quick40 **11/40**、保留回归 **26/26**、不丢掉 E5 的三道新增题；若某候选排序或严格帧证明造成暂时回归，必须报告并修复其可表达性或兼容前沿，不能隐瞒。机制 heldout 首选率应高于无结构 Prior 对照；如果没有改善，也按真实负结果验收。对相同性能数据，使用相同冻结二进制内的不同运行配置、匹配 worker 数和一致的系统负载；必要时重复测量，CPU 时间优先于单次墙钟。

### 10.3 核心统计字段

至少记录：

- `train_exact`、`first_fit_candidate_index`、`selected_program`、备选程序与 `first_fit_exposure`，每任务 Program.Kind 和旧解回归情况；
- `e4_scene_time`、`e4_shape_alternatives_time`、`e51_incremental_lift_time`、`e51_joint_bind_time`、`e51_map_precheck_time`、`e51_map_render_time`、旧搜索时间；
- `hole_observed_codenotation`、`hole_structurally_grounded`、`hole_splits`、`cross_frame_rejected`、`alternative_skeletons_explored`；
- `referents_enumerated`、`referents_signature_evaluated`、`referents_distinct_intensional_ast`、`joint_partials_visited`、`joint_programs_rendered`、`joint_score_components`；
- `map_source_filter_states`、`map_component_prefixes`、`map_complete_candidates_considered`、`map_prechecked`、`map_rendered`、`map_execution_budget_used`、`map_budget_truncated`、`map_universe_consistent`；
- `rts_allocated_bytes`、`rts_max_live_bytes`、`rts_gc_cpu_ns`、`rts_mutator_cpu_ns`、合计 CPU/墙钟；
- `first_solution_work` 与 `operator_applications` 要么准确计入新的候选构造工作，要么明确单列 `structure_work`、`binding_work`、`map_work`，不能只计最终渲染次数。

---

## 11. 独立验证和失败报告要求

实现 `scripts/verify_stage_e51.py` 或扩展现有 E5 验证器：

1. **纯 Python 独立解释器**重放所有保存的完整 `BoundOutputProgram`：输入 Grid → 特征 → Hole → Shape / Map → Canvas → 逐格输出，和全部训练目标严格相等。
2. 对每个 Hole 类型、角色、局部/绝对帧及跨 Hole 关系再检查；篡改训练绑定观测不应影响冻结程序执行；将 Hole 路径/Frame 改成非法组合必须被验证拒绝。
3. `HoleCouplingWitness`、`MinimalLiftWitness` 独立重算关联案例的观测/反例/渲染；不能只验证原 Haskell 输出的 `true` 布尔值。
4. 对 Map 的安全剪枝，逐个取得被剪候选或可审计前缀，用**独立 renderer**验证必要条件；小规模全宇宙逐 AST 比较接受集合；测试 Filter 排除案例。
5. 检查 `train_only/test=[]` 和冻结程序只读输入的 API/JSON 隔离；通过恶意注入 case index、output observed bytes 或 target grid 的负例测试。
6. heldout 预测只在 program freeze 之后调用；评分与训练结果分列；遇到程序对输入扰动不变化时不能无故判错误，避免以“预测发生变化”替代泛化正确性。
7. 对计时器、预算状态、候选宇宙和 witness 引用的一致性做机器核验。`BudgetTruncated` 与 `ExhaustedInBoundedGrammar` 不能互换。

独立 Python 的验证结果要给出每个具体 fail 的 task id、candidate id、反例像素/帧与最短重放命令，而不是仅一个总计通过数。

---

## 12. 必须交付的源码、文档与报告

以仓库实际命名规范为准，至少交付：

1. **真实 Haskell 源码修改**：`Output.Induce`/`Template`/`Binding`/`MapConstruct` 中必要的结构型、搜索、缓存和预检；必要时新增 `Output.ReferentSelection` 或 `Output.MinimalLift` 模块。不要只写设计文字，不要把功能伪装成 `report-only`。
2. **可单独开启关闭的配置和准确计数**；E5 冻结配置不受新逻辑影响，旧求解器仍可运行。
3. **测试**：Haskell 单元/性质/负例，至少 12 家族 × 3 seeds，原 E4/E5 机制相关回归，Quick40 预检、regression26 与正式 Full400 的明确脚本、输入数据哈希和全量逐题原始记录。
4. **独立验证**：`scripts/verify_stage_e51.py`、可从原始 JSON/CSV 重算的 `scripts/report_stage_e51.py`，与现有 `run_stage_e5.py` 类似的 `run_stage_e51.{py,ps1,sh}`（平台不支持时清楚声明）。
5. **文档**：
   - `docs/LATIS_STAGE_E51_AUDIT.md`：先验审计、真实源码事实、历史计数单位澄清；
   - `docs/LATIS_STAGE_E51.md`：类型与 Frame、Hole 共指规则、成本与联合搜索、MinimalLift、Map 安全证明、预算与代价；
   - `reports/stage_e51/LATIS_STAGE_E51_REPORT.md`：所有正/负结果、Full400 配对主结果、Quick40、regression26、逐项消融、机制 heldout、失败任务与后续优先级。
6. **可复现运行工件**：`results/stage_e51/<run_id>/`，包含冻结二进制、sha256、git 状态和 diff、source snapshot、配置、manifest hash、seed、每题原始记录、逐项耗时、独立核验 JSON、表格重算结果、至少 `bb43febb` / `543a7ed5` / `2dc579da` 的详细 trace。

### 实施顺序（优先保留已完成的成果）

- **Step 0（必须）**：审计 + 冻结 E5 对照 + 重放 `bb43febb` 的 Hole 血缘链。
- **Step 1（P0）**：Hole 的角色/Frame/共指 Witness + 类型约束；先通过 Shell/Square/accidental-Y-height 测试。
- **Step 2（P0）**：联合 Referent 候选前沿、全程序成本与公平调度；先跑反例机制 heldout，再接入 Quick40。
- **Step 3（P1）**：真实增量 MinimalLift，和旧一次性反统一做消融；不要只重写日志。
- **Step 4（P1）**：Map 的作用域安全必要条件、惰性枚举、差分证明；必须保留 `543a7ed5`。
- **Step 5（可选 P2）**：输出 Shape 备选惰性化与工作配额；不能牺牲 E4 `AlternateShapeASTs`。
- **Step 6**：机制全套 → Quick40 预检 → regression26 → 冻结源码与二进制 → **Full400 配对主实验（FrozenE5 与 Full，必跑）** → 全量结构 Prior 消融（推荐）→ 独立 Python 重放 → trace → 真实报告。

**如果资源不足，允许先交付完整 P0 + P1-Map、将增量 MinimalLift 或 P2 明确标记 `NotImplemented`，但绝不以事后 LiftWitness 冒充实际增量搜索，也绝不捏造未运行的消融/全量实验。**

---

## 13. 最终回答格式

最终报告必须逐项回答，而不是只给 `PASS`：

1. **在 `bb43febb` 上，哪些 Hole 是训练数值巧合，哪些具有结构证据？拆分候选是否保留？**
2. **训练等价的两个 Input Referent，哪一个被排在前面，为什么？** 贴出具体成本分解；明确这只是 Prior，不能声称有未知 ARC test 证明。
3. **MinimalLift 是否真的改变搜索？** 若 `NoMinimalLift` 仅改变日志、算法实际仍一样，直接承认未完成。
4. **Map 安全剪枝是否保全集？** 给出固定有限宇宙的 AST 接受集合对比、被删前缀的独立反例和预算记账，特别说明 Filter 作用域。
5. **Full400 中 `FrozenE5` 与 `E51_Full` 各是多少 `/400`？** 新增/丢失哪些 task ID？Quick40 `/40` 和旧解回归 `/26` 各是多少？是否保留三个新增程序？改变了哪些 Program/首解位置？有哪些超时/预算截断？
6. **成本和可靠性如何？** 给出配对 CPU/墙钟、分阶段耗时、候选数、分配和 GC；对无收益或失效的优化保留负结论。
7. **后续 E6 应做什么？** 明确 `e50d258f` 所需的 `CountColor/ArgMaxUnique` 仍是未实现能力，不要把它混作本轮优化成功。

> **核心原则：**  
> 训练取值相同只构成 CaseAgreement；抽象是带类型变量的部分表示，必须允许在结构不变时优先保留具体常数；泛化候选之间靠可验证的依赖、类型、构造角色和明确的有界成本排序，而不是按枚举顺序随便接受第一条。安全剪枝靠必要条件证明，性能靠实测，不靠猜测。
