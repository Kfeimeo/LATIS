# LATIS Stage F1 实验报告：固定 Shape 代数 + 类型化 Scene→Scene 构造

日期：2026-11-01。正式批次：`results/stage_f1/f1-20261101-main/`（solver SHA256 `a0c097f4…`，基线提交 `4a947de7`，F1 源码为未提交工作区，差异与源码快照分别记录在 `git.diff`、`source_snapshot.zip`）。所有数字由 `scripts/report_stage_f1.py` 与 `scripts/verify_stage_f1.py` 从逐题 JSON 重算（`per_task_f1.csv`、`summary_f1.json`、`tables_f1.md`、`verification_f1.json`、`mechanism_verification_f1.json`）。设计见 [LATIS_STAGE_F1.md](../../docs/LATIS_STAGE_F1.md)，接入审计见 [LATIS_STAGE_F1_AUDIT.md](../../docs/LATIS_STAGE_F1_AUDIT.md)，任务提示词见 `prompts/LATIS_STAGE_F1_SHAPE_ALGEBRA_TYPED_CONSTRUCTION_PROMPT.md`。

> **协议声明（必须先读）**：开发期间，只运行 F1 的探针（`test/F1Probe.hs`）在全部 400 个 ARC 训练任务上反复扫描，用于找 bug、调预算和提速（最后一次扫描 45/400，与正式 F1_FullOnly 相同）。因此 **Full400 对 F1 不是留出集**，下面的 Full400 增解只能说明“语言 + 预算在这批任务上能表达并找到训练精确程序”，不能当作泛化证据。本轮唯一隔离的 heldout 是机制集评估种子 4–6。ARC 官方 test 输出从未读取，所以 Full400 上训练精确的程序在 test 上是否正确未知。

## 0. 结论

**A. Shape 代数与最简 AST 是否可用？** 可用。F1_Shape 旁路对 Full400 的 9,354 个输入对象掩码（Mono4+Mono8）做了归纳：7,656 个在声明的宇宙内求得最简 AST（≤4 叶），3 个为有界最优，1,589 个超出 4 叶预算，106 个超过 300 格（TooLarge）。2,449 个掩码有多个并列最简 AST（全部保留，至多 12 个），共 13,007 个 AST。根节点分布：Union 3,331，Diff 3,016，Rect 2,724，Diag 194，Mul 100。旁路不改程序：F1_Shape 与 F1_Base 逐题相同（train_exact 与程序种类 400/400），配对 wall −1.1%（噪声范围）。

**B. 类型化构造是否找到 Pack/Place 之外的程序？** 是。只运行 F1（F1_FullOnly）解出 **45/400**，F0 单独只有 6/400。45 题中 30 题不在旧的 41 题里：Kronecker 放大/自相似平铺（007bbfb7、c59eb873、b91ae062、ac0a08a4…）、左右/上下两半的 AND/OR/XOR/NOR（0520fde7、1b2d62fb、3428a4f5、99b1bc43…）、洞填充（00d62c1b、a5313dff）、按需 Subtrahend（60b61512）。F0 构造解出的 6 题 F1 全部覆盖（丢 0）。

**C. 统一成本搜索与停止状态是否区分清楚？** 是。F1_FullOnly 的 400 题分为：F1TrainExact 45，NoFitInBoundedGrammar 138（有界语法耗尽、未触及任何预算），BudgetTruncated 216（BankBudget 120、Work+Bank 75、WorkBudget 19、Check+Bank 2），外层超时 1（264363fd，在 F1 之前的共有阶段超时）。截断题不计为 NoFit。验证阶段 `CheckPassedButRenderDiffers` = 0。

**D. 乘法的贡献？** 最大的单一机制。集成配置中关闭 Mul（F1_Full_NoMul）从 71 降到 **60（−11）**：007bbfb7、28bf18c6、9172f3a0、a416b8f3、a61ba2ce、ac0a08a4、b91ae062、c3e719e8、c59eb873、cce03e0d、f25fbde4。机制集里 MulScale、MulTile、SetKronecker、PeriodicTileFactor 四族在 NoMul 下全部失败（符合冻结期望）。

**E. Mono8 / 特殊激活 / 类型细化的贡献？** Mono8：−3（28bf18c6、a87f7484、f25fbde4；机制族 Mono8Crop）。F1_Construct（无 Mono8、无激活、无按需解释、无细化）67，比 F1_Full 少 4 题：上述 3 题加 a61ba2ce（需要按需 `UnionOverlap`）。类型细化：解集不变（71），但关闭后新增 4 个超时（3631a71a、7837ac64、8731374e、a64e4611，均为原本无解的题），配对 wall +69.5%（对 F1_Full 的 +30.4%）；30 道新增题的首解检查数之和从 49,259 增到 57,453（+16.6%）；机制集 dev 检查数从 125,818 增到 140,446（+11.6%），等价特征合并从 56 变 0。**细化省的是工作量，不增加解。**

**F. Full400 基线与集成结果。** 同一新二进制中 F1_Base（= F0_Integrated）= **41/400**，与 F0 冻结记录 train_exact 逐题一致（400/400）；程序种类 396/400 一致，4 处差异都是 F0 批次中 60 s 超时、本批完成为 no_solution 的题（3631a71a、7837ac64、8731374e、a64e4611），不影响解集。F1_Full = **71/400，增 30、丢 0**。另有 9 道原 41 题改由 F1 程序求解、旧路径未进入（3aa6fb7a、445eab21、5521c0d9、5582e5ca、810b9b61、aabf363d、b1948b0a、c8f0f002、d5d6de2d）。代价：配对 397 题 wall +30.4%、CPU +29.8%，最大 live 内存 434 → 735 MiB；超时集合与 F1_Base 相同（3 个）。regression26（300 s）两配置均 26/26，F1_Full 中 6 题由 F1 程序求解。

**G. 泄漏与任务 ID。** 求解器只读取 `test=[]` 的 train-only 文件；`src/`、`app/`、`test/`、`scripts/` 中没有 a57f2f04 或任何新增解题任务 ID 的引用（grep 核对）。冻结程序 JSON 不含 target/output/observed/test/case_index 键；篡改测试中注入 `case_index` 被拒绝。a57f2f04 只用其训练对做了一次定性诊断（§6），结果未改动任何代码。

**H. 失败与反例。** 隔离评估种子中 MulTile-4 heldout 失败（生成器巧合，§2）；Full400 上 F1_FullOnly 的 45 道解中 17 道有多个训练等价备选（新增 30 题中 12 道，最多 16 个），按冻结成本和生成顺序取一个，test 上是否正确未知；67385a82 的程序（成本 20，Diff 套 Diff）很可能是训练巧合而不是任务规则。

阶段判定：**ArchitectureValidated**（单测、机制集 dev 与隔离 eval、Python 独立重放、不变性检查均通过）；**Full400Improved = 是，但不是留出证据**（+30/−0，Full400 在开发中被扫描过）；**SearchImproved = 否**（集成配置更贵 +30%）；**GeneralizationEvidence = 仅机制集**（隔离 eval 种子 251/255 符合期望，1 个真实 heldout 失败）。

成功判据的冻结情况：运行前冻结的是预算、配置与消融（二进制 SHA 固定）、机制集期望表（`ARC.F1Mechanism`，评估种子运行前写入）、heldout 划分（种子 4–6）和审计文档 §3 的不变性检查。**没有在运行前书面冻结 ARC 级的数值成功阈值**，上面的阶段判定沿用 F0 报告的定义，这是本轮协议上的缺口。

## 1. 实现范围

| 项 | 状态 |
|---|---|
| `Construct.ShapeAlg`：Rect、Diag（仅 Mono8）、Union（允许重叠）、Difference、非交换块乘法 Mul；Intersection 只作为观察节点 | 已实现 |
| 最简 AST 归纳：叶 / 极大矩形与对角线覆盖 / `Diff(Rect bbox, 补集)` / Kronecker 分解 / 连通分量；≤4 叶、≤12 并列、分支定界 | 已实现 |
| 节点引用 Subtrahend / Minuend / LeftFactor / RightFactor / UnionOverlap（在全部最简 AST 上解析，歧义报 Ambiguous）与按需非最简解释 | 已实现 |
| `Construct.F1Lang`：类型化 Scene 程序（选择、Unique、MapEach、形状构造、定位、Keep/Blank 底、AsInput/LayerFrame 画布），共享定义只计一次的成本 | 已实现 |
| `Construct.F1Search`：成本有序全局队列、类型化空位、sound 前缀拒绝、观察等价去重、完整训练验证、首解同优先级备选 | 已实现 |
| 类型细化与特殊激活（绝对位置、奇数中心、单像素合并、因子引用、投影对齐） | 已实现 |
| Front 接入（F0 失败后运行 F1，训练精确即采用）；`ModalColour/RarestColour` 谓词（不进入 F0 宇宙） | 已实现 |
| `ARC.F1Mechanism`（17 族）、`test/F1Main.hs`（34 PASS）、Python 独立解释器 | 已实现 |
| 多绘制层、F1 内排序/Pack、多色形状、Intersection 算子、包含关系、区域相对整数除法、比包围盒大的瓦片帧、完整程序语义偏序、ML/TSL 排序 | **NotImplemented** |

冻结预算：形状成本 ≤11；每题 800 次验证、25 万次检查、2,000 万绑定求值工作单位（组合按帧面积加权）；每库 6 万组合、1.2 万条目；24 个作用域；MapEach 每 case ≤30 个绑定；首解同优先级至多 16 个备选。归纳：4 叶、12 并列、4000 工作单位、≤300 格。注：`code_version.json` 的 `budgets.f1` 文字说明误写为 400 万工作单位（脚本中的旧描述字符串）；冻结二进制实际为 2,000 万，逐题记录中的 Config Show 与 `f1_work` 最大值 20,000,845 可证实。该字符串已在 `scripts/run_stage_f1.py` 中改正，冻结批次文件未改。

## 2. 机制集（17 族 × 3 种子；开发种子 1–3，隔离评估种子 4–6）

种子 1–3 在编写语言和期望表时可见；种子 4–6 在二进制与期望表冻结后首次运行，未据其修改任何东西。

| 集合 | 配置 | 实例 | 训练精确 | heldout 精确 | 符合冻结期望 |
|---|---|---:|---:|---:|---:|
| dev | F1_FullOnly | 51 | 42 | 39 | 51/51 |
| dev | F1_ConstructOnly | 51 | 27 | 24 | 51/51 |
| dev | F1_FullOnly_NoMul | 51 | 27 | 27 | 51/51 |
| dev | F1_FullOnly_NoMono8 | 51 | 39 | 36 | 51/51 |
| dev | F1_FullOnly_NoRefinement | 51 | 42 | 39 | 51/51 |
| dev | F1_Base（旧求解器） | 51 | 27 | 21 | 仅报告 |
| dev | F1_Full（集成） | 51 | 45 | 42 | 仅报告 |
| eval | F1_FullOnly | 51 | 42 | 38 | 50/51 |
| eval | F1_ConstructOnly | 51 | 27 | 23 | 50/51 |
| eval | F1_FullOnly_NoMul | 51 | 27 | 27 | 51/51 |
| eval | F1_FullOnly_NoMono8 | 51 | 39 | 35 | 50/51 |
| eval | F1_FullOnly_NoRefinement | 51 | 42 | 38 | 50/51 |
| eval | F1_Base（旧求解器） | 51 | 27 | 21 | 仅报告 |
| eval | F1_Full（集成） | 51 | 45 | 41 | 仅报告 |

合计 dev 255/255、eval 251/255 符合期望；0 超时。eval 的 4 个不符全是同一个实例 **MulTile-4**（4 个含 Mul 的配置各计一次）：该种子的训练输入恰好都有满的底行，于是 `PartMask(Y 2/3)` 在训练上与 `Rect(3,1)` 等价，平局中赢的是这个巧合程序，heldout 报错 `Part: length 2 not divisible into 3 parts`。这是真实失败，保留并报告，未修改生成器或期望。

逐族（F1_FullOnly；单元格为训练精确 / heldout 精确 / 实例，dev 与 eval 除 MulTile 外相同）：

| 族 | FullOnly | ConstructOnly | NoMul | NoMono8 | 旧求解器 | 说明 |
|---|---|---|---|---|---|---|
| MulScale / MulTile / SetKronecker | 3/3/3（eval MulTile 3/2/3） | 3/3/3 | 0/0/3 | 3/3/3 | 0/0/3 | 只有 F1 能解；需要 Mul |
| PeriodicTileFactor | 3/3/3 | 0/0/3 | 0/0/3 | 3/3/3 | 0/0/3 | 需要 LeftFactor/RightFactor 激活 |
| UnionOverlap | 3/3/3 | 0/0/3 | 3/3/3 | 3/3/3 | 0/0/3 | 需要 UnionOverlap 节点 |
| OddCentre | 3/3/3 | 0/0/3 | 3/3/3 | 3/3/3 | 0/0/3 | 需要 Centre 激活 |
| ProjectionAlign | 3/3/3 | 0/0/3 | 3/3/3 | 3/3/3 | 3/0/3 | 旧求解器训练拟合、heldout 全错 |
| Mono8Crop | 3/3/3 | 0/0/3 | 3/3/3 | 0/0/3 | 3/3/3 | 需要 Mono8 |
| HoleFill / MapEachCount / NonMinimal / PixelEquivalence / TiedAST | 3/3/3 | 3/3/3 | 3/3/3 | 3/3/3 | 3/3/3 | 新旧都能解 |
| InsufficientEvidence | 3/0/3（预期） | 3/0/3 | 0/0/3 | 3/0/3 | 3/0/3 | 1 个训练对，训练拟合但 heldout 错（预期） |
| EvenCentreNegative / SelectionAmbiguityNegative | 0/0/3（预期） | 0/0/3 | 0/0/3 | 0/0/3 | 0/0/3 | 偶数范围无整数中心；选择歧义不回退 |
| OrderAmbiguityNegative | 0/0/3（预期） | 0/0/3 | 0/0/3 | 0/0/3 | 3/3/3 | F1 不取阅读序；旧求解器解出，集成配置保留 |

只有 F1 才能解的族：MulScale、MulTile、SetKronecker、PeriodicTileFactor、UnionOverlap、OddCentre（ProjectionAlign 旧求解器只在训练上拟合）。

**冻结的 F0 机制集**（15 族 × 种子 1–6）：F1_Base 与 F1_Full 训练/heldout 均为 42/45（与 F0_Integrated 相同，dev 与 eval 一致）；F1_FullOnly 3/45。F1 接入没有改变 F0 机制结果。

**按需非最简解释**：机制集 dev 请求 12,799 次、成功 936 次（eval 11,760 / 966）。在 NonMinimal 族里，按需解释得到的 C(H) 等于或高于显式写出 `Diff` 的程序，所以选中的通常是显式构造；按需解释主要在节点引用上起作用（Full400 中 60b61512 的 `Subtrahend(x, on-demand)`、a61ba2ce 的 `UnionOverlap(x, on-demand)`）。

## 3. 消融（Full400，集成配置，同一二进制与预算）

| 配置 | Train exact | 对 F1_Full 的差 | 超时 | F1 程序解出 | 配对 wall 相对 F1_Base |
|---|---:|---|---:|---:|---:|
| F1_Full | 71 | — | 3 | 39 | +30.4%（397 题） |
| F1_Construct | 67 | −28bf18c6 −a61ba2ce −a87f7484 −f25fbde4 | 3 | 34 | +25.0% |
| F1_Full_NoMul | 60 | −11（见 §0 D） | 3 | 28 | +39.7% |
| F1_Full_NoMono8 | 68 | −28bf18c6 −a87f7484 −f25fbde4 | 4 | 36 | +33.6%（396 题） |
| F1_Full_NoRefinement | 71 | 0 | 7 | 39 | +69.5%（393 题） |

NoMul 反而更贵：F1 解得更少，更多题落回 60 s 的旧路径。“F1 程序解出”含原 41 题中改由 F1 求解的 9 题。

## 4. ARC 正式实验（train-only，4 workers，RTS `-M2g -T -l-au`，同一冻结二进制）

<!-- quoted from tables_f1.md -->

| 阶段 | 配置 | 覆盖 | Train exact | 超时 | F1 解出 | F1 TrainExact / NoFit / Truncated | Wall 和 (s) | CPU 和 (s) |
|---|---|---:|---:|---:|---:|---|---:|---:|
| Full400 60 s | F1_Base | 400/400 | **41** | 3 | 0 | — | 2241.3 | 1990.8 |
| Full400 60 s | F1_Shape | 400/400 | **41** | 3 | 0 | — | 2217.6 | 1973.7 |
| Full400 60 s | F1_Construct | 400/400 | **67** | 3 | 34 | 34 / 140 / 217 | 2756.1 | 2485.2 |
| Full400 60 s | F1_Full | 400/400 | **71** | 3 | 39 | 39 / 136 / 216 | 2867.0 | 2584.9 |
| Full400 60 s | F1_Full_NoMul | 400/400 | 60 | 3 | 28 | 28 / 170 / 193 | 3060.1 | 2775.3 |
| Full400 60 s | F1_Full_NoMono8 | 400/400 | 68 | 4 | 36 | 36 / 139 / 215 | 2940.5 | 2561.5 |
| Full400 60 s | F1_Full_NoRefinement | 400/400 | 71 | 7 | 39 | 39 / 132 / 216 | 3631.8 | 2976.8 |
| Full400 60 s | F1_FullOnly | 400/400 | 45 | 1 | 45 | 45 / 138 / 216 | 1381.5 | 1241.7 |
| Full400 60 s | F1_ConstructOnly | 400/400 | 40 | 1 | 40 | 40 / 142 / 217 | 1191.7 | 1064.2 |
| regression26 300 s | F1_Base | 26/26 | 26 | 0 | 0 | — | 132.1 | 122.6 |
| regression26 300 s | F1_Full | 26/26 | 26 | 0 | 6 | 6 / 8 / 7 | 146.2 | 136.6 |

集成配置中 F1 只在 F0 族失败后运行（F1_Full 尝试 391 题），NoFit/Truncated 列只统计尝试过 F1 的题。Quick40 本轮 **not_run**：Full400 覆盖了它的全部任务，且 F0 报告已说明 Quick40 只用于消融筛选。

**F1_FullOnly 与旧解集的关系**：45 题 = 30 新 + 15 旧（1cf80156、1f85a75f、23b5c85d、3aa6fb7a、445eab21、5521c0d9、5582e5ca、6d75e8bb、810b9b61、9565186b、aabf363d、b1948b0a、be94b721、c8f0f002、d5d6de2d）。旧 41 题中 F1 单独解不了的 26 题由 F0/E5/旧路径保留（集成配置丢 0）。F0_ConstructOnly 的 6 题全在其中。

**新增 30 题（F1_Full）**：

| 任务 | C(H) | 首解检查序号 | 备选 | F1 搜索 ms | 程序 |
|---|---:|---:|---:|---:|---|
| 007bbfb7 | 15 | 506 | 2 | 102 | `LayerFrame, Blank 0, MapEach x∈Objects: Mul(SetMask(Objects), SetMask(Objects)), ColourOf x` |
| 00d62c1b | 15 | 2244 | 1 | 1447 | `AsInput, KeepInput: Diff(SetMask(Filter IsSolidRectangle @NoBackground), SetMask(Objects)), 4` |
| 0520fde7 | 18 | 688 | 1 | 53 | `LayerFrame: Diff(Part X0/2, Diff(Part X0/2, Part X1/2)), 2`（交集写成两次 Diff） |
| 1b2d62fb | 16 | 319 | 1 | 62 | `LayerFrame, Blank 8: Union(Part X0/2, Part X1/2), 0` |
| 25d8a9c8 | 15 | 294 | 4 | 31 | `AsInput, Blank 5, MapEach: Diff(RowBand x, InCanvas x), 0` |
| 28bf18c6 | 17 | 146 | 1 | 13 | `LayerFrame, MapEach x∈Objects/8: Mul(Rect(2,1), ObjMask x), ColourOf x` |
| 3428a4f5 | 20 | 1836 | 1 | 543 | `LayerFrame: Union(Diff(Y0/2, Y1/2), Diff(Y1/2, Y0/2)), 3`（XOR） |
| 60b61512 | 15 | 3344 | 1 | 1033 | `AsInput, KeepInput, MapEach x∈Objects/8: Subtrahend(x, on-demand), 7, at Keep x` |
| 6430c8c4 | 16 | 693 | 1 | 67 | `LayerFrame, Blank 3: Union(Y0/2, Y1/2), 0`（NOR） |
| 67385a82 | 20 | 19286 | 2 | 8176 | `AsInput, KeepInput, With x=Unique[LargestArea]: Diff(SetMask, Diff(SetMask(IsSolidRectangle), InCanvas x)), 8`（疑似巧合） |
| 9172f3a0 | 16 | 542 | 12 | 232 | `LayerFrame, MapEach: Mul(InCanvas x, SetMask(@NoBackground)), ColourOf x` |
| 94f9d214 | 16 | 810 | 1 | 85 | `LayerFrame, Blank 2: Union(Y0/2, Y1/2), 0` |
| 99b1bc43 | 20 | 2139 | 1 | 583 | 同 3428a4f5 的 XOR |
| a416b8f3 | 17 | 723 | 16 | 95 | `LayerFrame, MapEach: Mul(Rect(2,1), InCanvas x), ColourOf x` |
| a5313dff | 15 | 1266 | 1 | 421 | `AsInput, KeepInput: Diff(SetMask(Filter NotTouchesCanvasBorder @NoBackground), SetMask(Objects)), 1` |
| a61ba2ce | 18 | 88 | 1 | 16 | `LayerFrame, MapEach: Mul(UnionOverlap(x, on-demand), ObjMask x), ColourOf x` |
| a87f7484 | 14 | 19 | 1 | 31 | `LayerFrame, With x=Unique[LargestArea](Objects/8): ObjMask x, ColourOf x` |
| ac0a08a4 | 18 | 1468 | 16 | 371 | `LayerFrame, MapEach: Mul(InCanvas x, Rect(NumColours, NumColours)), ColourOf x` |
| b2862040 | 12 | 58 | 1 | 62 | `AsInput, KeepInput: SetMask(Filter IsHollow @UniqueMostFrequentColor), 8` |
| b91ae062 | 18 | 1581 | 16 | 1181 | 同 ac0a08a4 |
| b9b7f026 | 16 | 8 | 4 | 25 | `LayerFrame, MapEach x∈Filter IsHollow: Rect(1,1), ColourOf x` |
| c3e719e8 | 18 | 686 | 2 | 710 | `LayerFrame, MapEach: Mul(SetMask(Filter IsModalColour), InCanvas x), ColourOf x` |
| c59eb873 | 17 | 901 | 10 | 258 | `LayerFrame, MapEach: Mul(InCanvas x, Rect(2,2)), ColourOf x` |
| cce03e0d | 18 | 6594 | 4 | 2510 | `LayerFrame, MapEach: Mul(SetMask(Filter ColourIs 2), InCanvas x), ColourOf x` |
| ce4f8723 | 16 | 742 | 1 | 120 | `LayerFrame: Union(Y0/2, Y1/2), 3` |
| dae9d2b5 | 16 | 384 | 1 | 43 | `LayerFrame: Union(X0/2, X1/2), 6` |
| f25fbde4 | 16 | 421 | 1 | 22 | `LayerFrame, MapEach x∈Objects/8: Mul(ObjMask x, Rect(2,2)), 4` |
| f2829549 | 16 | 406 | 1 | 42 | `LayerFrame, Blank 3: Union(X0/2, X1/2), 0` |
| f76d97a5 | 17 | 483 | 4 | 121 | `AsInput, Blank 0, MapEach x∈Filter ColourIsNot 5: SetMask(Filter ColourIs 5), ColourOf x` |
| fafffa47 | 16 | 584 | 1 | 51 | `LayerFrame, Blank 2: Union(Y0/2, Y1/2), 0` |

（完整程序文本见 `per_task_f1.csv` 的 `f1_program` 列；未特别注明的视图为 `Objects@Legacy`。）F1_Base 中这 30 题都是 no_solution（wall 0.9–17.4 s）。F1 首解 C(H) 中位 16；首解检查序号中位 584，最大 19,286（67385a82，工作量 1,730 万，是 2,000 万预算下唯一接近上限的解）。

**读程序的几点观察**：两半布尔运算是最常见的新解（10 题），交集因为不是算子，要写成 `Diff(A, Diff(A, B))`，成本 18；颜色数驱动的放大（ac0a08a4、b91ae062）由 `Rect(NumColours, NumColours)` 作为乘法因子表达；新增 30 题中 12 道有多个训练等价备选，最多 16 个——它们在 test 上可能给出不同答案，本轮无法判断哪个正确。

## 5. 成本（Full400 配对，各配置与 F1_Base 双方均未超时的题）

| 统计 | F1_Base | F1_Full | F1_Construct | F1_FullOnly | F1_Shape |
|---|---:|---:|---:|---:|---:|
| 配对题数 | 397 | 397 | 397 | 397 | 397 |
| Wall 和 / s | 2061.3 | 2687.0（+30.4%） | 2576.1（+25.0%） | 1291.8 | 2037.6（−1.1%） |
| CPU 和 / s | 1990.8 | 2584.9（+29.8%） | 2485.2（+24.8%） | 1213.3 | 1973.7（−0.9%） |
| 最大 RTS live / MiB | 433.8 | 734.6 | 782.0 | 569.3 | 426.9 |

F1 搜索时间（尝试过 F1 的题）中位 0.95 s（F1_Full）。原 41 题在 F1_Full 中先跑 F1、F1 失败后才进入旧路径，这些题上 F1 耗时中位 79 ms、最大 4.2 s，没有因此丢题或超时。F1_Full 的搜索计数总和：检查 649 万次、验证 133 次、工作 29.6 亿单位；拒绝中代数类 6,439 万（主要是帧超 30 的 Mul、冗余 Union/Diff、空结果）、输出类 1,312 万、类型类 408 万；观察等价合并 194 万。

## 6. a57f2f04 定性诊断（公开评估题，只用训练对）

按方案要求，a57f2f04 只作诊断：把训练对抽成 `test=[]` 的文件，用冻结二进制同源的 F1 探针运行一次；**其输出、任务 ID 与规则都没有写入求解器**，诊断后没有修改任何代码。

结果：BudgetTruncated，2.6 s，WorkBudget + BankBudget，1,727 个库条目、291,767 次组合、8,705 次检查、0 次完整验证。最多的拒绝是 `algebra:MulFrameOver30`（175,263）。缺的表达能力：

1. **包含关系**：图案块与它所在的大区域之间的“在内部”关系，F1 只有选择谓词，没有对象间关系；
2. **区域相对的整数除法**：平铺次数 = 区域尺寸 ÷ 图案尺寸，F1 的 Mul 因子只能来自形状或常量/颜色数；
3. **比包围盒更大的瓦片帧**：图案的周期单元带背景边距，大于其像素包围盒，而 F1 的 `ObjMask` 帧就是包围盒。

三项都列在设计文档 §7 的“不支持”中。

## 7. 独立验证与可复现性

* `verification_f1.json`：Full400 + regression26 共 3,652 条记录，267 个 F1 程序由 Python 独立解释器从落盘 AST 重放（自行抽取视图、做 Shape 归纳、解析节点、渲染）：**0 失败**，全部训练精确、对象顺序置换不变、无泄漏键、与 Haskell 的判定一致。
* `mechanism_verification_f1.json`：dev / eval 各 216 个保存的 F1 程序独立重放，与 Haskell 一致 216/216；篡改测试：改颜色 → 训练失败，注入 `case_index` → 被检测。
* 不变性：F1_Base 与 F0 冻结记录 train_exact 400/400 一致；冻结 F0 机制集 42/45 不变；F1_Shape 与 F1_Base 逐题相同。
* 单测 `test/F1Main.hs`：34 PASS（含 F0 `Place` 与等价 F1 程序的差分、`SceneF1` 经 `runConstructProgram` 分派、并列 AST 保留、按需解释）。
* 验证器第一次运行与 regression26 并发，读到了部分 regression 记录（3,603 条）；regression26 完成后已在完整目录上重跑，上面是重跑的数字。

## 8. 下一阶段还缺什么

1. **ARC 级留出评估**：Full400 已在开发中被扫描。要得到真实泛化证据，需要在一个开发中没碰过的集合上跑冻结二进制（例如公开评估集，只给训练对，预测后再由评分器读 test 输出），并在运行前冻结数值成功阈值。
2. **训练等价备选的选择**：12 道新解（F1_FullOnly 共 17 道）有多个训练等价备选，现在按成本 + 生成顺序取一个。需要完整程序的语义偏序或基于更多结构的排序（ML/TSL 接口已留，未使用）。
3. **截断**：216 题被预算截断，主要是库组合上限（BankBudget）。MulFrameOver30 类的拒绝可以前移到类型层（帧乘积在生成前就能算出）。
4. **表达能力**：Intersection 作为算子（现在要写两次 Diff）；包含关系；区域相对整数除法；带边距的瓦片帧；多绘制层与多色形状（a57f2f04 的三项缺口）。
5. **成本**：集成配置 wall +30%、live 内存 +70%。可以按题预算交错调度，或在 F1 前用更便宜的必要条件过滤。
6. **非方形 Rect 原子**：MulTile-4 的失败说明 `Rect(w,h)` 原子太少时，巧合的 Part 程序会赢平局。
