# LATIS Stage E5.1 实验报告

<!-- artifact-cleanup-20261030 -->
> 2026-10-30 清理说明：本报告的最新正式 final2 原始工件保持完整；较早开发批次、失败搜索详情及缓存已清理。详见[清理记录](../cleanup/LATIS_ARTIFACT_CLEANUP_20261030.md)。

日期：2026-10-30。正式工件：`results/stage_e51/e51-20261030-final2/`。`main`、`dev`、`precheck` 是开发记录，不能混入正式分母。正式结果由 `scripts/report_stage_e51.py` 从逐题 JSON 重算；完整覆盖检查在 `summary_complete.json`，表格在 `tables_e51.md`。正式数字统一采用修正后的 final2 冻结批次。此前 final 批次完整保留，用于追溯严格算术检查及全局 trace 预算标记修正，不混入正式分母。

## 1. bb43febb：训练共指与结构解释

旧 ?1 的列为 `[2,1]`，同时出现在 `object0/y`、`object1/y`（+1）、`object2/shape/minuend/rect/3`（+1）、`object2/shape/subtrahend/rect/3`（0）、`object3/shape/rect/3`（-1）。这些跨角色使用只证明 CaseAgreement，不能证明 Y 位置就是另一对象的高度。旧 ?0 也同时影响框宽、位置和另一个对象的尺寸；旧 ?2 同时影响外框和内填充对象的宽度；?3/?4 的跨对象位置偏移同样属于受控兼容解释。

新候选把这些角色拆为独立根，并将根重新定位到各组第一个实际槽值：例如旧 `?0-4` 所在的位置槽直接绑定 X，避免拆分平白要求输入 DSL 新增 `X+4`。同一个 Shell 的内外边界保持厚度偏移，显式 Square 模板保留跨轴长度约束。这里的结构证据是限定构造语言内的参数关系，不是从两个训练例证明未知输出必然服从这种关系。

该题新版选择了 14 个独立根的拆分骨架，逐格重放全部训练输出；旧 5 根骨架仍在兼容前沿。`diagnostic_costs/bb43febb.json` 保存完整旧/新 Hole 血缘、观测、备选和重放。不能据此断言官方未知 test 泛化正确。

## 2. 两个训练等价的 Input Referent

在同一个旧骨架及同一其它绑定中，Haskell `jointCost` 实测成本为：

| 项 | LargestObject@Legacy.Right-2 | SmallestObject@Legacy.Width-1 |
|---|---:|---:|
| Scene 语法 | 75 | 75 |
| 唯一 InputExpr DAG | 17 | 17 |
| 不同 Selector | 2 | 2 |
| 未证明帧转换 | 12 | 0 |
| 跨角色读取 | 6 | 0 |
| 未证明共指 | 72 | 72 |
| 总计 | **184** | **166** |

两者都由输入独立执行并训练精确。自身宽度表达式优先的依据是尺寸来源和位置锚点的依赖，而非训练签名去重。新版选中的拆分程序成本为 Scene 85 + DAG 31 + Selector 2 = **118**；这是另一个候选宇宙，不能与旧宇宙宣称 AST 接受集合相等。完整分数和两个可执行程序见上述诊断 JSON。

冻结权重后的合成歧义族，结构 Prior 与关闭 Prior 的联合搜索均为 **3/3 heldout 正确**。关闭 Prior 的稳定 AST tie-break 也选中了自身宽度，因而本实验没有证明软权重提高首选率。保留这一负结果；不再根据 heldout 修改权重。

权重冻结后另补充了跨帧共指家族的输入绑定 heldout 扩展，明确列为**探索性补充**，不混入预先冻结的 42 个机制实例：三种颜色 seed 的训练中，一个对象 Y 与另一对象高度偶合；heldout 只移动前者。FrozenE5、Full、NoStructuralPrior 均训练精确，但均为 **0/3 heldout 正确**。Full 确实拆开了两个根，却选了 `Smallest.Height-1` 与 `Smallest.Bottom-2`，使位置依赖另一个对象；正确的 `Largest.Y` 与当前选择在 DAG/Selector 总成本上打平。这个负例说明，拆分 Hole 和类型合法性并不足以保证正确输入来源，当前 DAG 共享和角色 Prior 仍有盲点。完整冻结程序、独立重放和首个错误像素保存在 `observed_codenotation_extension/` 与 `observed_codenotation_verification.json`。没有根据这组 heldout 回调权重。

## 3. MinimalLift 的真实状态

**NotImplemented**：真正增量、反例驱动的抽象前沿尚未实现。当前仍用 E4 一次性全列反统一，`liftChain` 只是事后 Witness。`E51_IncrementalLiftOnly` 是明确标记不支持的 FrozenE5 别名；`LiftWitnessOnly` 是负对照；`EagerAntiUnify` 只关闭 Full 的事后日志，不能作为增量算法效果的证据。P2 惰性 Shape 与惰性 Map 枚举也未实现。

## 4. Map 安全剪枝与固定宇宙

旧预检已在 Filter 后执行，不存在审计前怀疑的“所有未过滤对象都必须满足条件”问题。新预检保持旧完整 Map AST 宇宙和成本排序不变，只拒绝必画像素的越界、错色和重叠；不因当前图缺像素而剪枝。缓存只在单次 task 拟合中存活，键包含精确的 Source/Filter AST 和组件列表；画布由语法限定为各训练目标尺寸，背景不能改变必画像素。

完整小宇宙差分（每个种子保留全部 Source/Filter，组件数 ≤2，AsInput 画布和固定 0 背景）由 Haskell 枚举，再由独立 Python renderer 重算：

| Seed | 完整 AST | 接受 AST | 新必要条件拒绝 | 旧预检 × 新剪枝四组合 |
|---|---:|---:|---:|---|
| 1 | 2496 | 14 | 2057 | 接受集合逐 AST 相等 |
| 2 | 2496 | 14 | 2057 | 接受集合逐 AST 相等 |
| 3 | 2184 | 10 | 1791 | 接受集合逐 AST 相等 |

这不是整个无界语法的实测全枚举。一般安全性来自无覆盖/无擦除 renderer 的必要条件证明；ARC 正式运行只声称固定预算前缀的结果。每个被新剪候选仍消耗一个完整程序预算单位，保证 on/off 在同一个固定前缀比较。保存的前 16 个拒绝 Witness 是样本，不能冒充所有被剪 AST；小宇宙则保存全部。

`543a7ed5` 的正确 Map 保持为 `KeepSource; ShellAround(1,3); FillInterior(4)`。宇宙大小仍为 **18136**，首个拟合仍位于 **零基 #2628**。该题新预检没有再拒绝候选，训练 case renderer 调用仍为 **3002**，并因收集更多备选达到 3000 个完整程序预算而标记截断。不能在这道题上声称渲染提速；新增缓存/预检开销必须包含在 CPU 中。

## 5. 实验覆盖与正式结果

新增机制为 14 家族 × 3 seeds = **42/42** 通过；覆盖错帧、跨角色偶合、Shell/Square、不同内涵绑定、必要跨对象依赖、常数、角色歧义、Filter、可组合前缀、重叠、不同 View、预算截断和完整 Map 差分。真正增量 MinimalLift 的两个建议家族没有实现，不列入通过数。

既有 E5 的 15 家族 × 3 seeds 在新版搜索下 **45/45** 保持预期的可解性与 heldout 判定，其中正例 **33/33** 精确。负例 BackgroundUnobserved 在新版可报告 BudgetTruncated，未冒充语法穷尽。原 Binding 单元套件及 E4 Output 的全部 14 家族已通过；Region 套件状态以最终 validation 日志为准。Stage B 长套件 **not_run**，其 NF/VSA 未修改。

补充的 9 配置 × 45 实例消融矩阵也已完成独立 Python 重放：FrozenE5、StructuralHolesOnly、JointReferentsOnly、MapPruneOnly、Full、NoStructuralPrior、NoMapSafePrune、EagerAntiUnify、LiftWitnessOnly 每组均为训练正例 33/45、heldout 正例 33/33、预期判定 45/45。这里采用真实配置的 `BindConfig` 投影，直接运行 `bindTask`，**绕过旧求解器**；不能把这项机制测试写成整个集成 Front 的消融性能。405 个程序都先落盘冻结，再由 heldout 输入执行，最后评分；原始矩阵和独立核验见 `mechanism_ablations/` 与 `mechanism_ablation_verification.json`。

正式 Quick40、regression26、Full400 各用独立目录和分母。所有正式组共用最终冻结二进制；Full400 的 FrozenE5 与 Full 采用同样的 60 s/task、确定性搜索上限、4 workers、输入顺序和 RTS 资源配置。regression26 独立采用 300 s/task。未完成 400 记录的配置不能报告 `/400`。Full400_NoStructuralPrior 若不执行会明确写 not_run。

<!-- MEASURED_TABLES -->

| Phase | Config | Coverage | Train exact | Wall sum (s) | CPU sum (s) | Map case renders |
|---|---|---:|---:|---:|---:|---:|
| tasks_full400_60s | E51_FrozenE5 | 400/400 | 41/400 | 1788.86 | 1633.27 | 821800 |
| tasks_full400_60s | E51_Full | 400/400 | 41/400 | 1816.64 | 1660.00 | 820622 |
| tasks_quick40_60s | E51_FrozenE5 | 40/40 | 11/40 | 390.35 | 195.64 | 64092 |
| tasks_quick40_60s | E51_Full | 40/40 | 11/40 | 395.58 | 200.86 | 64068 |
| tasks_quick40_60s | E51_NoStructuralPrior | 40/40 | 11/40 | 396.05 | 201.22 | 64068 |
| tasks_regression26_300s | E51_FrozenE5 | 26/26 | 26/26 | 83.34 | 81.39 | 29045 |
| tasks_regression26_300s | E51_Full | 26/26 | 26/26 | 86.96 | 84.70 | 28666 |

正式 Full400 两组成功集合交集 **41** 题，新增 **0**、丢失 **0**。新增 ID：`[]`；丢失 ID：`[]`。变化的训练程序：`3befdf3e, 445eab21, 4522001f, 694f12f3, 6f8cd79b, a61f2674, b94a9452, bb43febb, d0f5fe59`。

两组超时 ID 均为 `264363fd, 484b58aa`；Map 预算截断分别为 245 / 245 题，包含可能已经找到精确程序但仍在收集备选的情况。绑定任一支路被截断分别为 0 / 14 题；不能把未访问前沿当作不存在。`Full400_NoStructuralPrior = not_run`，仅有 Quick40 与机制集的对应消融。

配对非超时 398 题：CPU **1633.27 → 1660.00 s (+1.64%)**；墙钟合计 **1668.86 → 1696.64 s (+1.66%)**。表中的 CPU、分配、阶段计时和候选数统计覆盖 398/400 个有完整记录的非超时题；超时丢失的计数不得按 0 消耗解释。墙钟列覆盖全部 400 题，driver 墙钟另在 CSV 中记录。

| Full400 非超时记录的统计 | FrozenE5 | E51_Full |
|---|---:|---:|
| GC CPU / s | 266.438 | 275.750 |
| Mutator CPU / s | 1366.828 | 1384.250 |
| 累计分配 / 十进制 TB | 3.973 | 4.043 |
| Shape 备选 / s | 128.172 | 127.012 |
| 整个绑定阶段 / s | 137.729 | 163.090 |
| 新增 Map 必要条件 / s | 0.000 | 0.762 |
| Map case renderer / s | 5.228 | 5.005 |
| 绑定候选访问 | 1062417 | 6026689 |
| 联合部分状态 | 0 | 277502 |
| 联合完整程序验证 | 0 | 1180 |
| Map 完整候选宇宙之和 | 6848440 | 6848440 |
| Map 完整程序预算消耗 | 817764 | 817764 |
| Map case render 调用 | 821800 | 820622 |
| Map 安全拒绝 | 0 | 1178 |
| Map 缓存命中 | 0 | 645270 |
| 最大 RTS live / MiB | 441.33 | 429.77 |

阶段计时为完成的 timedForce 区域，可能嵌套；不能相加当总 CPU，不能用相减法伪造旧搜索总时间。旧搜索整体计时和精确 signature evaluator 调用数仍未单独埋点。单轮观测不等于稳定加速；本轮没有训练成功率增益，Map 减少的渲染量很小，而联合绑定增加了实际成本。

三道新增题 `543a7ed5`、`b94a9452`、`bb43febb` 均在 Full400 统一预算内保持训练精确。`543a7ed5` 固定 Map 宇宙首解仍为零基 #2628。CSV 的 `first_solution_work` 是继承的阶段模型计数，包含备选收集；不能当作实际首次拟合那一刻的精确工作量。结构工作量单列 `structure_work`。

独立验证：**972/972 份正式记录无失败**（其中独立执行 263 个主程序训练 case、127 个完整备选程序，重算 5205 个前沿表达式的全部训练签名与 363 个剪枝反例样本），包括输入程序重放、拆分槽位/偏移重算、结构证明、预算记账、剪枝反例和 6 个恶意程序拒绝测试。旧语言程序仍采用执行网格核对，其限制不因总通过数消失。完整 Region 套件通过，日志位于 validation/Region-tests.log；该套件在前一冻结版本运行，后续改动仅作用于 E5 strict/trace，Region 核心及其关闭 E5 的入口未改动。

<!-- END_MEASURED_TABLES -->

## 6. 成本、可靠性和限制

成本数据从逐题 RTS CPU、分配、GC、墙钟和 phase_timings 重算。逐题 CSV/JSON 与上表列出 timeout、预算截断、共同成功、增解/丢解 ID、程序变化及有明确单位的搜索位置。`binding_evaluated` 的真实单位是候选访问，包括严格帧拒绝；精确的签名求值器调用次数尚未单独埋点，不把这一数值冒充 signature_evaluated。`joint_complete_programs_validated` 区分完整程序与部分状态；Map rendered 仍是训练 case 渲染调用。

已观察到明显成本：`bb43febb` 的绑定候选访问由 **757 → 80600**，`b94a9452` 由 **4556 → 65904**。这是保留多解释和联合前沿的实际代价，不能隐藏。`b94a9452` 的最终选择可以来自受控兼容骨架；Square 仍可表达，但不能把兼容支路的所有旧共指都描述为已有结构证明。

Python 验证器独立重放保存的 BoundOutputProgram、拆分观测及偏移、Map 剪枝样本和上述完整小宇宙；篡改观测不会改变冻结程序，非法 Frame 与 case_index/target/observed 注入会被拒绝。对于最终选择的旧求解器程序，目前仅逐格核验已保存的执行网格，**未实现覆盖所有旧语言的独立 AST 解释器**。这项限制明确列在 verification_e51.json，不能把网格核对叫作独立程序执行。增量 Lift 的独立最小性验证也不声称已经完成。

## 7. E6 后续

首先降低联合绑定的重复表达式求值和多骨架成本，补齐精确签名/Selector 缓存记账与分阶段时间，再实现真正的逐反例最小抽象前沿和严格 Frame 转换 Witness。补充输入对象与输出角色之间的来源证据，并专门检查 DAG/Selector 复用优惠压过正确几何来源的情况；它只能是可审计的 Prior，不能把训练一致变成因果证明。应继续寻找能区分当前结构 Prior 与稳定 AST tie-break 的机制族，报告正负结果。

`e50d258f` 所需的 `CountColor/ArgMaxUnique` 仍未实现；`25d8a9c8` 的逐行均匀性及 `27a28665` 的图案分类同样没有因搜索排序而获得表达能力。这些应属于明确的未来 DSL/Feature 工作，不能混作本轮优化成功。
