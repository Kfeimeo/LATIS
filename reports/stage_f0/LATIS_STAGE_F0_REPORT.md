# LATIS Stage F0 实验报告：统一构造式 Scene→Scene 程序归纳

日期：2026-10-30/31。正式批次：`results/stage_f0/f0-20261030-final3/`（solver SHA256 `a81a1f3a…`，提交 `2a0557b0`，冻结时工作区干净）。所有数字由 `scripts/report_stage_f0.py` 与 `scripts/verify_stage_f0.py` 从逐题 JSON 重算（`summary_complete.json`、`tables_f0.md`、`verification_f0.json`、`mechanism_verification_f0.json`、`full400_construct_taxonomy.json`、`mechanism_summary_f0.json`）。设计见 [LATIS_STAGE_F0.md](../../docs/LATIS_STAGE_F0.md)，源码审计见 [LATIS_STAGE_F0_AUDIT.md](../../docs/LATIS_STAGE_F0_AUDIT.md)。

## 0. 结论（A–G）

**A. 是否第一次直接生成完整的构造程序？** 是。F0 搜索的对象是完整的 `Pack(Filter P, 关系轴, SortByMin, gap, anchor, canvas, bg)` 与 `Place(SelectUnique, E5 组件, anchor, canvas, bg)` AST，只有完整程序被执行并与训练输出逐格比较。输出只用于推导常量（TightBounds 下 anchor = 输出尺寸 − 排布范围；残差背景色）和 sound 的前缀拒绝。冻结程序只含字面量与输入侧可执行表达式，不含 ObjectRef、case 索引或观测值。机制集开发种子与隔离评估种子各 45 个实例，F0 单独求解 39 个，heldout 全部精确；Full400 上真实合成了 6 个 ARC 训练任务的构造程序。

**B. 同外观实例与 CC 融合。** DuplicateAppearanceMultiplicity（两个同色同形空心框）6/6 实例保留了两个实例，选中集合的 Bag 重数为 2。OutputCCFusion（同色框 gap 0 紧贴后融合为一个连通分量）6/6 训练与 heldout 精确，而输出 Bag 从未与输入选择相等（ObservedAppearanceMatch = 0），程序靠构造枚举找到。VariableObjectMultiplicity（2/3/4 个框训练，5 个框 heldout）6/6 heldout 精确。

**C. 群体优先是否减少首次完整求解成本？** 只在部分任务上，且不是普遍结论。机制集里 GroupFirst 与 FairInterleave 的首解执行序号之和相同（30），但 FairInterleave 的前缀推导工作约为 3.2 倍（dev 549,894 对 171,597），IndividualFirst 在 NonTrivialCrossObjectRelation 上首解推迟到第 1500 个执行程序（Place 族先耗尽 75% 份额）。Full400 上两种调度求解的 6 题完全相同，CPU 几乎相等（相对 FrozenE51 分别为 0.2325、0.2319）；1cf80156（Pack）上 GroupFirst 执行 64 个/前缀 35 个，FairInterleave 100/292；9565186b（Place）上 FairInterleave 首解在第 1 个，GroupFirst 在第 4 个。个体优先在输出是单个被选对象、而群体族只产生被拒前缀时更好。

**D. 输出常量与输入关系是否联合归纳？** 是。同一程序中 `GapLiteral 0`、`AnchorLiteral 0 0`、`BgLiteral/BgFromView` 由输出约束推导，`UniqueDisjointProjectionAxis` 与 `SortByMin` 在运行时对选中的输入对象求值。AxisSwitchAcrossCases（训练中横竖排混合）6/6 由关系轴求解；关闭关系轴（F0_NoRelationAxis）后该族 6/6 变为 NoFitInBoundedGrammar，且未被截断。

**E. 训练等价但语义不同的选择是否保留？偏序边是否有证明？** AmbiguousSelectionNegative 中 `IsHollow` 与 `ColourIs c` 在训练上选出同一群体，二者都作为训练精确备选被保留（不合并），按冻结成本选 `IsHollow`，heldout（加入同色实心块）6/6 精确；未读取 heldout 调整。偏序只含有规则证明的谓词边（合取消去/引入、`IsHollowRectangle ⪯ IsHollow`、`P ⪯ All`），每条边再经 3×3 全掩码穷举模型检查；Python 独立重查了 128,222 条边，0 反例；构造的反向蕴含 `IsHollow ⇒ IsHollowRectangle` 被模型检查推翻。完整程序之间的语义偏序未实现（Unknown）。

**F. Full400 基线是否仍为 41/400？F0_Integrated 增/丢哪些题？** 同一新二进制中 F0_FrozenE51 = **41/400**，与 E5.1 冻结记录逐题一致（466 条可比记录中 465 条程序与 train_exact 完全相同，唯一差异是 Quick40 中 c909285e 的 60 s 超时，见 §5）。F0_Integrated = **41/400，增 0、丢 0**。其中 6 题（1cf80156、1f85a75f、23b5c85d、6d75e8bb、9565186b、be94b721）改由构造程序求解，旧路径未进入。配对 393 题 wall +6.8%、CPU +6.7%。新增 1 个超时 a64e4611（FrozenE51 为 55.8 s 的 no_solution，F0 成本使其越过 60 s；不影响成功集合）。F0 单独为 6/400，全部是旧 41 题的子集。

**G. 是否有测试/评估输出泄漏或任务 ID 特判？** 求解器只读取 `test=[]` 的 train-only 文件（输入时存在 test 对会以退出码 3 拒绝）；源码、脚本、测试中没有任何任务 ID 分支（`a680ac02` 在全仓库无引用；它是公开评估集任务，不在训练数据中，本轮从未读取）。机制 heldout 输出只在预测产生后由评分器读取，Python 验证器也先预测后读取。所有冻结程序 JSON 的键集合不含 target/output/observed/test/case_index/training/heldout；篡改测试中注入 `case_index` 会被拒绝。

阶段判定：**ArchitectureValidated**（机制训练+heldout、类型/隔离/独立验证均通过）；**Full400Improved = 否**（0 增解）；**SearchImproved = 否**（Integrated 更贵，见 §4）；**GeneralizationEvidence = 仅限机制族**（隔离评估种子 39/39 heldout 精确，非官方 test）。

## 1. 实现范围

| 项 | 状态 |
|---|---|
| `Construct.{Mask,Types,Scene,Predicate,Program,Search,Evidence}`、`ARC.ConstructMechanism`、`test/ConstructMain.hs`（50 项单测） | 已实现 |
| 族 `GroupPreserve+Pack`、`SelectUnique+Place` | 已实现 |
| 族 `MapEach+Construct`、`GroupPreserve+Transform`、`Compose/MultiSource` | **NotImplemented**，在每题 `families` 中列出，E5 Map 仅作旧引擎对照 |
| 谓词偏序（可证明子集） | 已实现；完整程序偏序 **NotImplemented** |
| Front 接入（`progConstruct`，`constructGate` 先于 E5；Integrated：构造训练精确即采用，不进入旧路径） | 已实现 |
| trace viewer “构造 Scene→Scene” tab；Python 独立解释器 | 已实现 |

冻结搜索参数：每题 2000 个完整程序执行预算，每族 20,000 个前缀推导预算，gap 0..3，24 个二元合取，首解后 300 个程序的备选窗口（至多 64 个备选），优先族份额 75%。

## 2. 机制集（15 族 × 3 种子；开发种子 1–3，隔离评估种子 4–6）

种子 1–3 在编写语法时可见；种子 4–6 用同一冻结生成器在语法与权重冻结后首次运行，未据其修改任何东西。

| 集合 | 配置 | 实例 | 训练精确 | heldout 精确 | 符合冻结期望 |
|---|---|---:|---:|---:|---:|
| dev | F0_ConstructOnly | 45 | 39 | 39 | 45/45 |
| dev | F0_FrozenE51（旧求解器） | 45 | 6 | 6 | 仅报告 |
| dev | F0_Integrated | 45 | 42 | 42 | 仅报告 |
| eval | F0_ConstructOnly | 45 | 39 | 39 | 45/45 |
| eval | F0_FrozenE51（旧求解器） | 45 | 6 | 6 | 仅报告 |
| eval | F0_Integrated | 45 | 42 | 42 | 仅报告 |

六个 F0 消融配置（ConstructOnly、NoGroupPriority、IndividualFirst、NoRelationAxis、NoSetObservation、NoSemanticDAG）在 dev 与 eval 上均为 **270/270** 符合各自冻结期望（消融期望只在 NoRelationAxis×AxisSwitch、NoRelationAxis×AmbiguousAxis、IndividualFirst×GroupNotSufficient 三处与默认不同，均在运行前写入 `expectedUnder`）。0 超时。

逐族（F0_ConstructOnly，dev 与 eval 相同）：

| 族 | 结果 | 说明 |
|---|---|---|
| GroupPackHorizontal / Vertical | 6/6 heldout | `Pack(Filter(IsHollow), 关系轴, SortByMin, gap 0, (0,0), TightBounds)`，干扰实心块被排除 |
| AxisSwitchAcrossCases | 6/6 | 必须关系轴；NoRelationAxis 下 NoFit |
| VariableObjectMultiplicity | 6/6 | heldout 对象数多于任何训练 case |
| PermutationInvariantExtraction | 6/6 | 5 种抽取重标号预测逐格相同 |
| DuplicateAppearanceMultiplicity | 6/6 | Bag 重数 2 被保留 |
| OutputCCFusion | 6/6 | 输出 CC 少于放置对象；ObservedMatch 为 0 |
| AmbiguousSelectionNegative | 6/6 | IsHollow 与 ColourIs 备选同时保留 |
| GroupNotSufficient | 6/6 | `Place(SelectUnique, KeepSource; FillInterior)`；Pack 族前缀全部被 sound 拒绝（残差非单色） |
| ConstructNewObjectNegative | NoFit 6/6（预期） | 输出非输入外观；两族均被探索、未截断；**旧求解器 6/6 解出**（E5 骨架绑定），Integrated 保留之 |
| AmbiguousAxisNegative | 6/6 | 关系轴报 AmbiguousAxis/NoDisjointAxis 结构化拒绝，字面轴求解 |
| BackgroundAndCanvas | 6/6 | 奇数种子 `BgLiteral 8`，偶数种子 `BgFromView` |
| ProvenanceAndNoTestLeakage | 6/6 | 程序 JSON 无泄漏键，单输入重放 |
| NonTrivialCrossObjectRelation | 6/6 | `AnchorFromObject(SelectUnique SmallestArea)` |
| SetToListWitness | NoFit 6/6（预期） | `OrderError/AmbiguousOrder` 作为结构化拒绝记录，不回退阅读序 |

旧求解器（F0_FrozenE51）只解出 GroupNotSufficient（E5 Map）与 ConstructNewObjectNegative（E5 骨架绑定），在其余 12 个 F0 正例族上全部失败，说明这些族确实需要新语言。

## 3. 消融（同一 DSL、同一预算）

| 配置（dev / eval） | 首解执行序号之和 | 前缀推导之和 | 选择求值（扣除 DAG 剪枝） | 机制总秒数 |
|---|---:|---:|---:|---:|
| GroupFirst（ConstructOnly） | 30 / 30 | 171,597 / 191,909 | 5,137 / 5,144 | 22.6 / 24.3 |
| IndividualFirst | 4,530 / 4,530 | 577,107 / 584,459 | 5,137 / 5,144 | 23.7 / 28.5 |
| FairInterleave（NoGroupPriority） | 30 / 30 | 549,894 / 557,246 | 5,137 / 5,144 | 35.4 / 51.7 |
| NoSetObservation | 30 / 30 | 183,733 / 203,855 | 5,137 / 5,144 | 17.6 / 23.6 |
| NoSemanticDAG | 30 / 30 | 171,597 / 191,909 | 6,572 / 6,580 | 15.4 / 25.7 |

* 群体优先：在机制集上首解工作不劣于其他调度，前缀工作约为 FairInterleave 的 1/3；IndividualFirst 在跨对象 anchor 族上首解推迟 1500 个程序。Full400 上 6 题解集与 CPU 不变（§0 C）。这是对假设的弱支持，不是普遍结论。
* 集合观测（NoSetObservation）：首解序号不变，前缀工作增加 7%；本套件中没有测得首解收益，因为最便宜的谓词（IsHollow）本已排在最前。负结果保留。
* DAG：只用于在已证明边上传播“某 case 选择为空”，dev 少求值 1,435 个（view, 谓词）选择；所有差分单测中训练精确程序集合与关闭 DAG 时逐 AST 相同；秒数差异在噪声范围内，不声称加速。
* 单测中的小宇宙差分：4 个实例 × 5 种开关（观测、DAG、三种调度）在放开预算后训练精确程序集合逐 AST 相同。

## 4. ARC 正式实验（train-only，4 workers，RTS `-M2g -T -l-au`，同一冻结二进制）

<!-- quoted from tables_f0.md -->

| 阶段 | 配置 | 覆盖 | Train exact | 超时 | F0 解出 | Wall 和 (s) | CPU 和 (s) |
|---|---|---:|---:|---:|---:|---:|---:|
| Full400 60 s | F0_FrozenE51 | 400/400 | **41/400** | 6 | 0 | 2554.7 | 2044.1 |
| Full400 60 s | F0_Integrated | 400/400 | **41/400** | 7 | 6 | 2713.1 | 2124.8 |
| Full400 60 s | F0_ConstructOnly | 400/400 | 6/400 | 1 | 6 | 663.7 | 567.2 |
| Full400 60 s | F0_NoGroupPriority | 400/400 | 6/400 | 1 | 6 | 661.2 | 565.3 |
| Quick40 60 s | F0_FrozenE51 | 40/40 | 10/40 | 6 | 0 | 550.8 | 161.4 |
| Quick40 60 s | F0_Integrated | 40/40 | 10/40 | 6 | 0 | 546.7 | 166.9 |
| Quick40 60 s | 其余 6 个 F0 消融 | 40/40 | 0/40 | 1 | 0 | ≈228 | ≈158 |
| regression26 300 s | F0_FrozenE51 | 26/26 | 26/26 | 0 | 0 | 123.9 | 117.3 |
| regression26 300 s | F0_Integrated | 26/26 | 26/26 | 0 | 5 | 118.9 | 111.9 |

Full400 未运行的配置：IndividualFirst、NoRelationAxis、NoSetObservation、NoSemanticDAG（**not_run**，仅 Quick40 与机制集）。

**增/丢**：F0_Integrated 对 FrozenE51 增 `[]`、丢 `[]`，交集 41；regression26 增 `[]`、丢 `[]`。改由构造程序求解的 6 题：

| 任务 | 旧程序种类 / 旧 wall | F0 程序 | 首解序号 | F0 搜索 ms | 新 wall |
|---|---|---|---:|---:|---:|
| 1cf80156 | ordered_sequence_body / 0.44 s | `Pack(Objects@Legacy, Horizontal, gap 0, (0,0), TightBounds, bg FromView)` | 0 | 2.8 | 0.14 s |
| 1f85a75f | object_transform / 4.89 s | `Place(SelectUnique[LargestArea](Objects), KeepSource, (0,0), TightBounds)` | 0 | 228.7 | 1.56 s |
| 23b5c85d | object_transform / 3.15 s | `Place(SelectUnique[SmallestArea](Objects), KeepSource, (0,0), TightBounds)` | 0 | 30.6 | 1.70 s |
| 6d75e8bb | input_object_map / 2.76 s | `Place(SelectUnique[TheOnly](Objects), KeepSource; FillInterior[2], KeepSource, AsInput)` | 288 | 131.4 | 0.30 s |
| 9565186b | object_transform / 4.57 s | `Place(SelectUnique[LargestArea](Objects), KeepSource, KeepSource, AsInput, bg 5)` | 4 | 34.0 | 0.48 s |
| be94b721 | object_transform / 2.44 s | `Place(SelectUnique[LargestArea](Objects), KeepSource, (0,0), TightBounds)` | 0 | 25.0 | 0.72 s |

旧求解器保留策略：Integrated 中构造程序训练精确时被采用，E5 与旧路径不进入（`f0_old_paths_skipped`），因此这 6 题的旧程序只存在于 FrozenE51 记录中，不再在 Integrated 中执行或计费。构造失败时 E5 与旧路径按原预算执行，构造搜索不再被调用。

## 5. 成本（Full400，双方均未超时的 393 题配对）

| 统计 | FrozenE51 | Integrated | ConstructOnly |
|---|---:|---:|---:|
| CPU / s | 1991.0 | 2124.8（+6.7%） | 448.3 |
| GC CPU / s | 403.9 | 435.8 | 102.0 |
| Mutator CPU / s | 1587.2 | 1689.0 | 346.3 |
| 累计分配 / TB | 3.411 | 3.739 | 1.316 |
| 最大 RTS live / MiB | 449.5 | 434.0 | 59.4 |
| Wall 和 / s | 2108.4 | 2252.6（+6.8%） | 479.8 |
| F0 搜索计时和 / s | 0 | 148.6 | 143.1 |

F0 搜索中位 0.3 s/题，最大 4.9 s。ConstructOnly 的 wall 含 F0 之前的旧 Size 阶段与 shape 审计（所有配置共有），不全是 F0 成本。阶段计时可能嵌套，不能相加成总时间。工作量单位：执行的完整程序 × cases + 前缀拒绝 + 选择求值；记录中的 `selection_evaluations` 计入了被 DAG 剪掉的选择记录（已知记账不精确，表 3 已扣除；不影响搜索）。首解工作 `first_solution_work` 以首解执行序号 × cases 为上界。

**Full400 失败构成（F0_ConstructOnly，400 题）**：ConstructTrainExact 6，NoFitInBoundedGrammar 158（两族已穷尽有界语法），BudgetTruncated 235（Place 族 109 题耗尽 2000 程序预算、126 题耗尽前缀预算；Pack 族 3 题），超时 1（264363fd）。前缀拒绝类别：ResidualNotUniform 3.23M、TightBoundsDimsMismatch 0.57M、CanvasDimsMismatch 0.40M、BackgroundInconsistent 21k、AmbiguousOrder 17k、NoDisjointAxis 7k、AmbiguousAxis 6k；执行失败类别：LayoutError 180k、Mismatch 101k。截断题不可称为 NoFitInBoundedGrammar。

**ObservedMatch 与真实求解的区分**：Full400 中只有 21 题出现过任一 ObservedAppearanceMatch（某选择的外观多重集在每个 case 都等于某个输出分解），其中 1 题最终训练精确；399 题存在非空的可执行选择器。相等信号既不充分（20 题无解）也不必要（5 个 Place 解与机制集 CC 融合族均无该信号）。

**偏序 DAG**：Full400 + Quick40 + regression26 中独立重查已证明边 128,222 条（含各题重复），0 反例；DAG 剪掉的选择 19,849 个（ConstructOnly Full400）；完整程序偏序 Unknown。

## 6. 独立验证与可复现性

* `verification_f0.json`：1972 条正式记录，**0 失败**，`all_checks_passed = true`。其中 23 条构造程序由 Python 独立解释器从落盘 AST 重放：自行抽取对象、谓词、SelectUnique、关系轴、排序、Pack/Place、逐格渲染；全部训练精确，对象逆序不变，无泄漏键，witness 标志一致。143 条旧语言程序只做保存网格核对（`grid_check_only`），**不是**独立 AST 执行。
* `mechanism_verification_f0.json`：dev/eval 各 270 个保存的构造程序独立重放，训练精确、heldout 精确（先预测后读目标）、置换不变、与 Haskell 判定一致均为 270/270；篡改测试：改错轴 → 训练失败，注入 `case_index` → 拒绝。
* F0_FrozenE51 与 E5.1 冻结记录：466 条可比记录 465 条程序文本与 train_exact 相同；语义差异 0；仅 Quick40 c909285e 一条超时差异（E5.1 为 41 s wall 解出，本批在 60 s 超时；该题在本批 Full400 与 regression26 中两配置均解出，属于 60 s 边界上的墙钟波动）。
* 单测 `validation/Construct-tests.log`：50 PASS，含渲染器差分（直接绘制 = E4 模板渲染器，包括重叠拒绝）与组件差分（直接像素 = E5 `componentObject`）。

**批次沿革（均保留、不入分母）**：`f0-20261030-final`（Place 前缀检查为 O(n²) 列表查找、背景推导读错视图，Integrated 因超时丢 1c786137）；`f0-20261030-final2`（生成器把背景色赋给对象、c909285e 因 F0 成本超时）；两者均有 `SUPERSEDED.md`。`final3` 在会话中断时 Quick40 完成 284/320（前 284 条与两个机制进程并发运行），一条被截断的记录改名 `*.interrupted` 后由同一冻结二进制续跑，机制矩阵从头重跑，说明见 `validation/RESUME_NOTE.txt`。Full400 在机器空闲时单独运行。

## 7. 下一阶段还缺什么

1. **MapEach+Construct**：`BoundObject` 词法作用域下的逐对象构造仍未实现；E5 Map 解的 6 题中 5 题仍依赖旧引擎。
2. **前缀爆炸**：Place 族的组件 × 颜色 × anchor 组合在 235 题上被截断，主因是“残差非单色”在完整组件列表上逐一推导。应把残差检查提升为组件级必要条件（与 E5.1 Map 安全剪枝同类的 sound 规则），并按输出颜色约束组件颜色。
3. **多色对象与输出潜在分解**：所有对象仍是单色 4 连通分量；输出 CC 只作证据，没有潜在分解解释。
4. **外观不保持的新对象构造**（ConstructNewObjectNegative 类）、非线性重排、非 AlignMin 对齐、负 gap。
5. **更丰富的关系**：只有不相交投影轴与 `AnchorFromObject`；对象间对齐、包含、计数驱动的布局均未实现。
6. **完整程序语义偏序**与备选排序：目前只有谓词级可证明边，备选按冻结语法成本排序。
7. **集成调度**：构造搜索先于 E5 且在 60 s 内顺序执行，使 a64e4611 从 no_solution 变为超时；应改为按题预算的交错调度并预先冻结份额。
8. 记账：`selection_evaluations` 应扣除 DAG 剪枝记录；E5.1 遗留的真正增量 MinimalLift 仍为 NotImplemented。
