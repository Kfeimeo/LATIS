# LATIS Stage E5 实测报告：Output-first Binding 与一层 Map

<!-- artifact-cleanup-20261030 -->
> 2026-10-30 清理说明：本阶段的旧失败搜索原始详情与日志已清理，汇总、成功记录和快照保留；原始记录全量重算命令不再保证可用。详见[清理记录](../cleanup/LATIS_ARTIFACT_CLEANUP_20261030.md)。

运行：`results/stage_e5/e5-20261029-final`（冻结二进制 `19b76f5afc34e50c…`，GHC 9.10.3，Windows 11，4 workers；数据与 E3.1/E4 相同，`combined_sha256_of_task_hashes` `92d2c4df…`；Quick40 清单 hash `a9f7e765…` 与 E4 相同）。设计见 [docs/LATIS_STAGE_E5.md](../../docs/LATIS_STAGE_E5.md)，审计见 [docs/audit/LATIS_STAGE_E5_AUDIT.md](../../docs/audit/LATIS_STAGE_E5_AUDIT.md)。第一次完整运行 `e5-20261029-main` 发现 `Mod2` 候选只对其参数而不对奇偶值做帧检查（2dc579da 的 x Hole 被绑定到 `SmallestObject.X mod 2`），修正后重跑为 `-final`；两次运行的其它结论一致，本报告只引用 `-final`。

**本阶段不是 /400 结果**：默认只跑 Quick40（/40）、26 道旧解回归（/26）与机制矩阵；`full400 = not_run`。历史 26/400 来自 E3.1/E4 冻结运行，不是本阶段数据。

## 0. 测试与核验状态

| 项目 | 结果 |
|---|---|
| `test/BindingMain.hs`（新） | 25/25 PASS（评估器、帧规则、冻结程序只读一个网格且 JSON 无观测值、常量优先与 ConstantFirstOff 消融、预检查等价、MinimalLift 链、负例、Map 顺序不变/重叠拒绝/Filter/预检查、并列角色分配备选、机制矩阵 45/45、`E5_FrozenE4 == E4_Off`、4 道 ARC 定向任务） |
| `test/OutputMain.hs`（E4） | 148/148 PASS（E4 的备选去重改动不影响任何断言） |
| `test/RegionMain.hs`（E2/E3/E3.1，>1 h） | 1469/1469 PASS（`validation/Region-tests.log`；在 `Program` 记录新增 `progBound` 字段后单独运行，源码与冻结二进制只差 `Binding.hs` 中 `Mod2` 帧检查一行，Region 套件不经过该路径） |
| 机制矩阵 | 15 族 × 3 seeds × 7 配置 = 315 行，0 超时；`E5_OutputFirstOnly` 45/45 符合冻结期望（状态、程序种类、heldout 预测、家族附加谓词；由 `verify_stage_e5.py` 从记录字段独立重算，与求解器自己的标志 45/45 一致） |
| 独立核验 `verify_stage_e5.py` | 332 条记录，40 个 `InputProgramTrainExact` 程序**全部**由 Python 独立求值器从训练输入逐格重放成功；观测列 +1 篡改 32/32 使记录的绑定失效；输入互换 40/40 改变输出；输入扰动（改色 / 平移）40/40 改变预测；Map 顺序不变性 8/8；隔离检查 40/40（程序 JSON 无 `observed`/`case_index`/训练网格）；`E5_FrozenE4` 没有任何绑定记录；`E5_Full` 相对 `E5_FrozenE4` 失去 0 题；`all_checks_passed=true` |
| trace 查看器 | 3 页（bb43febb / 543a7ed5 / 2dc579da，`E5_OutputFirstOnly`），自检 0 错误；`e5_cards` 在 2dc579da 上渲染 5 Hole 行、3 Witness 行、5 lift 行 |

## 1. 机制矩阵（15 族 × 3 seeds；heldout 输出只在预测后由评分读取）

| 家族 | 期望（状态 / 种类 / heldout） | E5_FrozenE4 | E5_OutputFirstOnly | E5_BindingOnly | E5_Full | E5_NoMinimalLift | E5_ConstantFirstOff | E5_NoInputPrecheck |
|---|---|---|---|---|---|---|---|---|
| ConstantColourFirst | TrainExact / S / ✓ | Off | S✓ ×3 | S✓ ×3 | S✓ ×3 | S✓ ×3 | **S✗ ×3** | S✓ ×3 |
| ColourHoleInputBinding | TrainExact / S / ✓ | Off | S✓ ×3 | S✓ ×3 | S✓ ×3 | S✓ ×3 | S✓ ×3 | S✓ ×3 |
| SizeFromInputCanvas | TrainExact / S / ✓ | Off | S✓ ×3 | S✓ ×3 | S✓ ×3 | S✓ ×3 | S✓ ×3 | S✓ ×3 |
| SizeFromInputObjectBounds | TrainExact / S / ✓ | L✓ ×3 | S✓ ×3 | S✓ ×3 | L✓ ×3 | L✓ ×3 | L✓ ×3 | L✓ ×3 |
| ShellInputBoundGeometry | TrainExact / S / ✓ | L✓ ×3 | S✓ ×3 | S✓ ×3 | L✓ ×3 | L✓ ×3 | L✓ ×3 | L✓ ×3 |
| SharedHoleCoupling | TrainExact / S / ✓ | Off | S✓ ×3 | S✓ ×3 | S✓ ×3 | S✓ ×3 | S✓ ×3 | S✓ ×3 |
| MinimalLiftOnlyNecessary | TrainExact / S / ✓ | Off | S✓ ×3 | S✓ ×3 | S✓ ×3 | S✓ ×3 | S✓ ×3 | S✓ ×3 |
| AlternativeOutputASTNeeded | TrainExact / S / ✓（`skeleton_index>0`） | Off | S✓ ×3 | S✓ ×3 | S✓ ×3 | S✓ ×3 | S✓ ×3 | S✓ ×3 |
| BackgroundUnobservedNegative | FeatUnavail / - / ✗ | Off | FeatUnavail ×3 | FeatUnavail ×3 | FeatUnavail ×3 | FeatUnavail ×3 | FeatUnavail ×3 | FeatUnavail ×3 |
| InputIndistinguishableOutputsNegative | Conflict / - / ✗ | Off | Conflict ×3 | Conflict ×3 | Conflict ×3 | Conflict ×3 | Conflict ×3 | Conflict ×3 |
| SetMapVariableCountNonlinear | TrainExact / M / ✓ | Off | M✓ ×3 | NoSkeleton ×3 | M✓ ×3 | M✓ ×3 | M✓ ×3 | M✓ ×3 |
| FilterMapInputOnly | TrainExact / M / ✓ | L✓ ×3 | M✓ ×3 | NoSkeleton ×3 | L✓ ×3 | L✓ ×3 | L✓ ×3 | L✓ ×3 |
| CrossCaseObjectPermutation | TrainExact / M / ✓（order_invariant） | Off | M✓ ×3 | NoSkeleton ×3 | M✓ ×3 | M✓ ×3 | M✓ ×3 | M✓ ×3 |
| MapOverlapInvalid | FeatUnavail / - / ✗（Map 失败含 `RenderInvalid(overlap)`） | Off | FeatUnavail ×3 | FeatUnavail ×3 | FeatUnavail ×3 | FeatUnavail ×3 | FeatUnavail ×3 | FeatUnavail ×3 |
| OutputOnlyNotInputExecutable | FeatUnavail / - / ✗ | Off | FeatUnavail ×3 | FeatUnavail ×3 | FeatUnavail ×3 | FeatUnavail ×3 | FeatUnavail ×3 | **Budget ×3** |

S = 绑定骨架，M = Map，L = 旧求解器程序，Off = 绑定路径未运行；✓/✗ = heldout 预测是否精确。汇总：`E5_OutputFirstOnly` 33/45 train-exact、33/45 heldout 精确（12 行为三个负例族，按设计无程序）；`E5_FrozenE4` 9/45（旧求解器只解 SizeFromInputObjectBounds / ShellInputBoundGeometry / FilterMapInputOnly）；`E5_BindingOnly` 24/45（没有 Map 的三个集合族失去）；`E5_ConstantFirstOff` 33 train-exact 但 heldout 30/45——ConstantColourFirst 的三个实例把训练上恒为 4 的颜色绑定到输入特征（`leastFrequentColour` 等），heldout 输入换色后预测错误，这正是"最具体表示优先"要防的失效；`E5_NoInputPrecheck` 结果相同，但 OutputOnlyNotInputExecutable 因 20000 次评估预算耗尽而报 `BudgetTruncated` 而非穷尽后的 `InputFeatureUnavailable`；`E5_NoMinimalLift` 结果相同、lift 事件 0。

## 2. Quick40（40 题，60 s，4 workers）

| 配置 | train-exact | 程序种类 | 与 FrozenE4 同程序/同 exactness | 失去 | 新增 | E5 状态分布 | Hole 绑定/总 | 绑定评估 / 预检跳过 / 候选 | Map 候选 / 渲染 | Map 预算截断题 | 配对墙钟 frozen→cfg（37 共同题） | 峰值 live |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| E5_FrozenE4 | **8/40** | CF 2 / Region 4 / transform 1 / seq 1 | — | — | — | 未运行 | — | — | — | — | 198.4 s | 155 MB |
| E5_OutputFirstOnly | **5/40** | 骨架 4 / Map 1 | 29 | 0b148d64 1c786137 aabf363d beb8660c c909285e d9fac9be | 543a7ed5 b94a9452 bb43febb | NoSkeleton 30 / FeatUnavail 5 / TrainExact 5 / 超时 1 | 19/32 | 30420 / 8540 / 58978 | 411599 / 70092 | 22 | 93.7 s（0.47×） | 55 MB |
| E5_BindingOnly | 4/40 | 骨架 4 | 30 | 同上 6 题 | b94a9452 bb43febb | NoSkeleton 30 / FeatUnavail 5 / TrainExact 4 | 19/32 | 30420 / 8540 / 58978 | 0 | 0 | 96.8 s | 55 MB |
| **E5_Full** | **11/40** | 旧 8 + 骨架 2 + Map 1 | 37 | **无** | 543a7ed5 b94a9452 bb43febb | NoSkeleton 28 / FeatUnavail 5 / TrainExact 5 / 超时 3 | 19/32 | 30420 / 8540 / 58978 | 299109 / 64092 | 20 | 211.7 s（**1.07×**） | 173 MB |
| E5_NoMinimalLift | 11/40 | 同 Full | 37 | 无 | 同 Full | 同 Full（lift 事件 0） | 19/32 | 同 Full | 同 Full | 20 | 219.5 s（1.11×） | 167 MB |
| E5_ConstantFirstOff | 11/40 | 同 Full | 37 | 无 | 同 Full | 同 Full | 107/120（全部字面槽被提升） | 37776 / 33950 / 210803 | 同 Full | 20 | 221.1 s（1.11×） | 136 MB |
| E5_NoInputPrecheck | 11/40 | 同 Full | 37 | 无 | 同 Full | 同 Full | 19/32 | **422414** / 0 / 552502 | 同 Full | 20 | 222.5 s（1.12×） | 139 MB |

- 三个 60 s 超时（0dfd9992、264363fd、484b58aa）在 `E5_FrozenE4` 与 `E5_Full` 下相同（旧路径的 high_cost 题）；`E5_OutputFirstOnly` 只在 264363fd 超时（E4 归纳本身超过 60 s，E4 运行中同样如此）。
- `E5_OutputFirstOnly` 的 5 个 E5 程序：2dc579da、5582e5ca（旧求解器也解）、bb43febb、b94a9452（新，绑定骨架）、543a7ed5（新，Map）。E4 在 Quick40 上有 9 个 Verified 骨架：4 个全部 Hole 可绑定（2dc579da 5/5、5582e5ca 1/1、bb43febb 5/5、b94a9452 6/6），5 个不可（25d8a9c8 0/2、27a28665 0/1、6773b310 1/5、aabf363d 1/6、d9fac9be 0/1）。
- `E5_OutputFirstOnly` 失去的 6 道旧解：4 道没有 E4 骨架（0b148d64、1c786137、beb8660c、c909285e：对象数不定或超过 8 个对象），2 道有骨架但 Hole 不可绑定（aabf363d、d9fac9be）；Map 对它们也无拟合。`E5_Full` 把旧路径放在 E5 之后仍保留全部 8 道旧解且程序文本相同（37/40 同程序同 exactness，其余 3 题即新增题）。
- 成本：E5-A 绑定本身很便宜（Quick40 全部 40 题 30420 次候选评估，渲染 1 ms；每题的 E5 墙钟 0.2–2.5 s，其中 E4 的 Shape 备选枚举 11.4 s/40 题占大头，与 E4 报告一致）；E5-B Map 在 20–22 题上耗尽 3000 个程序的预算（候选总数 29.9 万）。Selector 预检查把评估次数从 422414 降到 30420（13.9×），结果逐题相同。

## 3. 定向任务表（`E5_OutputFirstOnly`；`OracleProgramExecutable` 为人工审计列，其余为测量值）

| 任务 | 分层 | 骨架存在 / E4 状态 | 绑定目标数 | 输入特征覆盖 | Map 源可用 | Oracle 程序可表达 | 可枚举 | 到达 | TrainExact | 程序种类 | 预算截断 | 失败阶段 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 543a7ed5 | representation_failure | 否 / RepresentationUnavailable | 0 | 0/0 | 是 | 是（Map）；审计预判的外壳重叠**被推翻** | 是 | 是（Map #2628 / 18136，预检丢弃 888 个 (source, component)） | **是** | input_object_map | Map 预算截断（拟合发生在截断前） | — |
| bb43febb | representation_failure | 是 / Verified | 5 | 5/5 | — | 部分（Map `KeepSource; FillInterior 2`）；实际由骨架绑定解出 | 是 | 是（757 次评估） | **是** | bound_output_skeleton | 否 | — |
| b94a9452 | construction_failure | 是 / Verified | 6 | 6/6 | — | 部分（尺寸 + 颜色交换） | 是 | 是（4556 次评估） | **是** | bound_output_skeleton | 否 | — |
| 2dc579da | solved_regression | 是 / Verified | 5 | 5/5 | — | 部分（Region 属性 + 最小对象） | 是 | 是（654 次评估） | **是** | bound_output_skeleton | 否 | — |
| 5582e5ca | solved_regression | 是 / Verified | 1 | 1/1 | — | 未审计 | 是 | 是（11 次评估） | **是** | bound_output_skeleton | 否 | — |
| 25d8a9c8 | random_unsolved | 是 / Verified | 2 | 0/2 | 是 | 否（逐行均匀性谓词） | 是 | 否 | 否 | — | 否 | InputFeatureUnavailable → Map NoFitInBoundedGrammar（110 候选） |
| 27a28665 | representation_failure | 是 / Verified | 1 | 0/1 | 是 | 否（图案分类） | 是 | 否 | 否 | — | Map 截断 | InputFeatureUnavailable → Map BudgetTruncated |
| 6773b310 | random_unsolved | 是 / Verified | 5 | 1/5 | 是 | 未审计 | 是 | 否 | 否 | — | 否 | InputFeatureUnavailable → Map NoFit（744 候选） |
| aabf363d | solved_regression | 是 / Verified | 6 | 1/6 | 是 | 未审计 | 是 | 否 | 否 | — | Map 截断 | InputFeatureUnavailable → Map BudgetTruncated |
| d9fac9be | solved_regression | 是 / Verified | 1 | 0/1 | 是 | 未审计 | 是 | 否 | 否 | — | 否 | InputFeatureUnavailable → Map NoFit（1856 候选） |
| e50d258f | representation_failure | 否 / RepresentationUnavailable | 0 | 0/0 | 是 | 否（CountColor/ArgMax，E6） | 否 | 否 | 否 | — | 否 | OutputStructureUnavailable → Map NoCandidate |

冻结的 E5 程序（全部由 Python 独立重放逐格精确；见 `report_digest.json`）：

- **bb43febb**：`Canvas(10x10, bg 0) { Place(Rect(0,0,?0,4) \ Rect(1,1,?0-1,3), 5, at (?0-4,?1)); Place(Rect(0,0,?0-2,2), 2, at (?0-3,?1+1)); Place(Rect(0,0,?2,?1+1) \ Rect(1,1,?2-1,?1), 5, at (?3,?4)); Place(Rect(0,0,?2-2,?1-1), 2, at (?3+1,?4+1)) }`，`?0 := LargestObject.Width-1; ?1 := LargestObject.Y; ?2 := LargestObject.Right-2; ?3 := SmallestObject.X; ?4 := SmallestObject.Y`。注意 E4 骨架把两个框的 y/宽度通过偏移关系耦合到同一个 Hole（`?1` 同时是第一个框的 y 和第二个框的高度参数）——训练上成立但语义可疑；`?2 := LargestObject.Right-2` 同样是对第二个框宽度的一个巧合拟合（备选 `SmallestObject.Width-1` 才是语义正确的）。**首个拟合不等于正确泛化**，见 §5。
- **b94a9452**：`Canvas(?0x?0, no residual) { Place(Rect(0,0,?0-1,?0-1) \ Rect(?1,?1,?2,?2), ?3, at (0,0)); Place(Rect(0,0,?4,?4), ?5, at (?1,?1)) }`，`?0 := LargestObject.Width; ?1 := LargestObject.Right − SmallestObject.Right; ?2 := LargestObject.Right − SmallestObject.X; ?3 := leastFrequentColour; ?4 := SmallestObject.Width-1; ?5 := colourOf(LargestObject)`——颠倒的双色方块，语义正确。
- **2dc579da**：`Canvas(?0x?0, bg ?1) { Place(Rect(0,0,0,0), ?2, at (?3,?4)) }`，`?0 := Region(UniqueContentWithObjects)@UniqueMostFrequentColor.Width; ?1 := background@UniqueMostFrequentColor; ?2 := leastFrequentColour; ?3 := SmallestObject.X − Region(…).X; ?4 := SmallestObject.Y − Region(…).Y`——"裁出含点的象限"的正确形式（修正 `Mod2` 帧检查前，`?3` 曾被 `SmallestObject.X mod 2` 占先）。
- **5582e5ca**：`Canvas(3x3, no residual) { Place(Rect(0,0,2,2), ?0, at (0,0)) }`，`?0 := background@UniqueMostFrequentColor`（众数填充）。
- **543a7ed5**：`Canvas(input size, bg = input background) ∪ Map([KeepSource(source colour); ShellAround(1, colour 3); FillInterior(colour 4)], InputObjects@UniformBorderColor)`，每个 case 3 个源对象、顺序不变、逐格精确；heldout 未测（ARC 训练文件无 test）。

## 4. regression26（E3.1 的 26 道旧解，300 s）

`E5_Full` 26/26 train-exact，26/26 与 `E5_FrozenE4` **同程序、同 exactness**（旧程序优先的规则成立）；配对墙钟 78.6 s → 87.0 s（1.11×）。E5 在其中 11 题额外给出 `InputProgramTrainExact` 备选（8 个绑定骨架：1caeab9d、23b5c85d、25ff71a9、2dc579da、5521c0d9、5582e5ca、681b3aeb、a79310a0；3 个 Map：9565186b `KeepSource[colour 5]`、b1948b0a `Filter(colour==7)`、c8f0f002 `Filter(colour≠7)` 配常量背景）；E4 的 13 个 Verified 骨架中 8 个可全绑定，5 个 `InputFeatureUnavailable`（1f85a75f、5168d44c、aabf363d、d9fac9be、05f2a901 的 Trivial 骨架）；11 题无骨架。

## 5. 对六个研究问题的回答

1. **E4 的输出骨架能否被输入侧类型化表达式绑定？** 能，但只对一部分：Quick40 的 9 个 Verified 骨架中 4 个全部 Hole 可绑定（都成为 train-exact 程序），regression26 的 13 个中 8 个；不可绑定的 Hole 需要的特征（逐行均匀性、图案类别、第 k 个对象的属性、多对象关系）不在本轮有限语法中，并被如实报为 `InputFeatureUnavailable`（Quick40 共 5 题、regression26 共 5 题）。没有一个绑定是靠 case 索引或查表完成的（隔离检查 40/40，程序 JSON 不含观测值）。
2. **帧与"最具体表示优先"是否必要？** 帧：去掉"计数不配坐标"的规则后，2dc579da 的 x 被 `X mod 2` 占先（训练精确、语义错误）——帧不是装饰。常量优先：`E5_ConstantFirstOff` 在 Quick40 上 train-exact 数不变（11/40），但机制族 ConstantColourFirst 的 heldout 预测 3/3 出错，且 Quick40 的绑定 Hole 从 19/32 变成 107/120（把 10×10 画布绑定到 `CanvasW` 之类的巧合特征）。MinimalLift 作为见证链（Quick40 32 个 lift 事件，regression26 94 个，每步前缀渲染精确）不改变结果（`E5_NoMinimalLift` 逐题相同）。
3. **E5-B 一层 Map 是否覆盖 E4 无法表示的可变数量输出？** 覆盖一部分：Quick40 新增 543a7ed5（审计预判"外壳重叠"被推翻），regression26 上 3 道旧解有 Map 备选，机制三族 9/9；但 Quick40 的 30 个 `RepresentationUnavailable` 中只有 1 个被 Map 拟合，20–22 题 Map 预算（3000 程序）耗尽——组件预检查（丢弃与训练输出矛盾的 (source, component)，543a7ed5 上 888 个）是让正确程序排到 #2628 的关键，但剩余候选空间（30 万）说明一层 Map 的"常量色 × 组件 × 源"仍需更强的输入侧剪枝。重叠拒绝有效：MapOverlapInvalid 的失败分布含 `RenderInvalid(overlap)`，没有"后画者胜"。
4. **E5 先行会不会伤害旧求解器？** 不会：`E5_Full` 在 Quick40 失去 0 题、37/40 同程序，regression26 26/26 同程序；配对墙钟 +7%（Quick40）/ +11%（regression26），其中 E4 归纳（Shape 备选枚举）占绝大部分，E5 绑定与渲染只有毫秒级。`E5_FrozenE4` 没有任何绑定记录。
5. **预检查是否只省工不改结果？** 是：`E5_NoInputPrecheck` 的 Quick40 / regression26 / 机制结果逐题相同，评估次数 422414 → 30420（13.9×）；唯一差别是 OutputOnlyNotInputExecutable 在没有预检查时触到 20000 次的 Hole 预算（`BudgetTruncated` 而不是穷尽），即预检查让"有限语法已穷尽"的判断成为可能。
6. **E5 的 train-exact 可信吗？** 全部 40 个程序经 Python 独立求值器从输入重放成功、三类篡改/扰动全部通过；但 §3 指出 bb43febb 的两个绑定（`?1`、`?2`）是训练上成立的巧合，备选列表里才有语义正确的表达式——**首个拟合候选 ≠ 正确泛化**。本轮按设计采用首个拟合并记录备选（`hbAlternatives`），不做任何基于 heldout 的选择；候选间的歧义度（同一 Hole 的拟合备选数）应成为 E6 的排序/MDL 输入。

## 6. 未完成与限制

- `OracleProgramExecutable` 列是人工审计，不是测量；Quick40 其它 Verified 骨架未逐题审计。
- E5-B Map 的覆盖受 `KeepSource | FillBBox | ShellAround | FillInterior` 与一层 Filter 限制；按排名重着色、对象间关系、非线性 Repeat、多色源对象未实现（报 `NoFitInBoundedGrammar / BudgetTruncated`，不近似）。
- E4 并列角色分配只在 `irAlternatives` 中暴露（本轮改动，`irBest` 与 E4 计数之外的行为不变）；`bcSkeletonAlternatives=6` 覆盖机制族所需，更大的歧义集合会被截断。
- 机制族的期望只对 `E5_OutputFirstOnly` 冻结；`E5_Full` 在 3 族上由旧求解器先解（L），消融配置按设计偏离。
- `full400 = not_run`；本报告的所有数字按 /40、/26、/45 口径，不外推。
