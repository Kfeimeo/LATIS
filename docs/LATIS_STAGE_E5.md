# LATIS Stage E5：Output-first Binding 与一层 Map（把 E4 骨架绑定到输入）

本轮对应 `../prompts/LATIS_STAGE_E5_OUTPUT_FIRST_BINDING_MAP_PROMPT.md`。实施前审计见 [audit/LATIS_STAGE_E5_AUDIT.md](audit/LATIS_STAGE_E5_AUDIT.md)，实测见 [LATIS_STAGE_E5_REPORT.md](../reports/stage_e5/LATIS_STAGE_E5_REPORT.md)。E4 给出共享骨架 `Q` 和每个训练输出的参数 `θ_j^O`（`Render(Q, θ_j^O) = O_j`）。E5 为 `Q` 的**每个独立 Hole** `h` 合成一个只读输入的类型化表达式 `f_h : InputGrid → Either Error value`，要求 `f_h(I_j) = θ_j^O(h)` 对全部训练 case 成立，并冻结 `BoundOutputProgram { Q, f }`；`runBoundOutputProgram :: BoundOutputProgram -> Grid -> Either String Grid` **只有一个输入网格参数**，程序本体不含任何观测值、case 索引或训练网格。E5-B 为 E4 无法表示的"可变数量集合"输出提供一层 `Map/Filter` 构造。

## 1. 输入侧上下文（`Synthesis.Collection.Output.InputCtx`）

`inputCtx :: Grid -> InputCtx`：画布宽高、颜色频率表、四个视图（`Legacy`、`UniformBorderColor`、`UniqueMostFrequentColor`、`NoBackground`）各自的对象列表（单色 4 连通；颜色、bbox x/y/w/h、面积、mask；按阅读序）、视图背景色（`Maybe`）、惰性构造的深度 1 Region 树（`treeFor defaultPartitionBudget`）。唯一对象选择器 `OnlyObject | LargestObject | SmallestObject | ObjectOfColour c` 在不唯一 / 并列 / 为空时返回**结构化失败**，从不给默认值。

## 2. 类型化输入表达式（`Synthesis.Collection.Output.Binding`）

```
IntX  ::= Const n | CanvasW | CanvasH | ObjectCount view | ColourCount
        | Obj view sel attr                     attr ∈ {X, Y, Right, Bottom, Width, Height, Area}
        | Region view selector rattr            selector = E3 的 7 类 RegionSelector（resolveSelector 结构化判定）；rattr ∈ {X, Y, Width, Height, Objects}
        | Add IntX k (|k| ≤ 3) | Sub IntX IntX | Mod2 IntX
ColX  ::= Const c | ObjColour view sel | Background view | MostFrequent | LeastFrequent
```

**帧**（由 Hole 的结构角色 `hiRole` 推出）：`FX / FY / FLenX / FLenY / FCount / FColour`。规则：x 与 y 永不相配；`X` 与 `LenX` 相容（位置差是长度，位置加长度是位置）；`Count`（含 `Mod2`）只能绑定计数或长度，**不能**绑定坐标；颜色只配颜色。`Sub` 的帧由两操作数推出（`X−X=LenX`、`X−LenX=X`、`Count−Count=Count`，x/y 混合无帧 → 不生成）。

**候选顺序**（`bcConstantFirst=True`）：常量（仅当观测列全相等；E4 已把这类槽字面化，所以此层通常为空）→ 原子（按成本：Canvas/Count 2，对象/Region 属性 3，带颜色参数 4）→ `Add ±k`、`Mod2` → `Sub`。成本表冻结。**Selector 预检查**（`bcInputPrecheck`）：某 (view, selector) 在任一训练输入上不唯一，则它的全部属性候选一次性跳过（计 `prechecked_invalid`，不计评估）。每个 Hole 的候选评估上限 `bcCandidateBudget=20000`（一次评估 = 全部训练输入），超限记 `BudgetTruncated`。第一个在全部 case 上等于观测列的候选被采用，再多保留 `bcAlternativeBindings=2` 个拟合备选供诊断。`IOff` 槽与共用 Hole 只绑定一次（它们由基 Hole 推出）。

**冲突检测**：两个训练输入完全相同而某 Hole 观测值不同 → `BindingConflict`（不存在只读输入的函数）。

**MinimalLift 链**（`bcMinimalLift`）：对每个 Hole 找首个与 case 0 取值不同的 case，作为该槽从字面量提升为 Hole 的反例；按 case 顺序生成 `LiftWitness{case, hole, role, old literal, new value, preserved literal slots, prefix renders, cost delta}`，前缀模板（尚未提升的槽冻结为 case 0 字面）在已见 case 上重渲染作为见证。`E5_NoMinimalLift` 不记录链（绑定结果不变——链是见证而不是搜索策略）。

**最具体表示优先的消融**（`E5_ConstantFirstOff`）：把骨架的**每个字面槽**提升为新 Hole（观测列 = 常量），并把常量候选排到输入特征之后；于是训练上恰好等于常量的输入特征会被优先采用（`ConstantColourFirst` 家族演示它在 heldout 上出错）。

**状态**：`InputProgramTrainExact`（全部独立 Hole 绑定且 `Render(Q, B(I_j)) = O_j` ∀j）/ `InputFeatureUnavailable` / `BindingConflict` / `BudgetTruncated` / `RenderInvalid` / `RenderedNoFit` / `OutputStructureUnavailable`（E4 无骨架）/ `UnboundHole` / `NotAttempted`。`InputBindingsComplete` 保留为中间状态名（绑定齐但渲染未核）。

E4 的备选骨架（`irAlternatives`，含**同成本的其它角色分配**——E4 本轮改为按 (规范形, 观测列) 去重，使并列分配得以暴露，`irBest` 不变）按序尝试，上限 `bcSkeletonAlternatives=3`；首个 `InputProgramTrainExact` 胜出。

## 3. E5-B 一层 Map / Filter（`Synthesis.Collection.Output.MapConstruct`）

```
Output = Canvas(canvas, background) ∪ Map(components, Filter(pred, InputObjects view))
pred       ::= all | colour == c | colour ≠ c | area ≥ n
component  ::= KeepSource colour | FillBBox k colour | ShellAround k colour | FillInterior colour     colour ∈ {source colour, const c}
canvas     ::= AsInput | Fixed w h          background ::= AsInput（视图背景）| Fixed c
```

组件列表取 `{KeepSource, ShellAround k, FillInterior}` 的非空子集或单独 `FillBBox k`。每个候选在每个输入上实例化为**全字面**的 `SceneT`（mask → 行段的 DisjointUnion；Shell → `TDiff`），经 E4 的 `renderScene` 渲染：对象重叠、出画布即 `RenderInvalid`，不做"后画者胜"。渲染是不相交像素集的并，与源对象顺序无关（Witness 用倒序重渲染核对 `order_invariant`）。**组件预检查**（拟合时，用训练对）：某 (source, component) 为任一 case 的任一源对象画出的像素与训练输出不符或出界，则它不可能出现在任何精确程序中，整体丢弃（`prechecked_components`）。候选按冻结成本排序（source 1 / Filter 3；组件 2，+1 厚度，+1 常量色；canvas 1 / 2；background 1 / 2），上限 `bcMapBudget=3000` 个程序；`MapSourceUnavailable`（没有任一视图使所有输入都有对象）/ `NoFitInBoundedGrammar` / `BudgetTruncated`。`CollectionMapWitness`：每 case 源对象数、每对象放置的组件数、精确性、顺序不变性。

**未覆盖**（如实标注，不近似）：对象间关系、非线性 Repeat、多色源对象、按排名重着色、每对象不同的组件、集合统计（`CountColor/ArgMax`，E6）。

## 4. 冻结程序与执行

`BoundOutputProgram { body = SkeletonBody Q (hole→IntX) (hole→ColX) | MapBody MapProgram, skeleton_id, provenance }`。`runBoundOutputProgram p I`：`inputCtx I` → 逐 Hole 求值（任一 `Left` 即失败）→ `renderScene`；或 `runMapProgram`。`Program.progBound :: Maybe BoundOutputProgram`，`runProgram` 先查它（再 `progRegion`，再旧路径）；`runProgramEvidence` 走"网格重编码"见证路径。`program_kind ∈ {bound_output_skeleton, input_object_map}`。JSON（`boundProgramJSON`）含 `inputs_only=true` 与说明；独立核验脚本会检查其中没有观测值、case 索引、训练网格。

## 5. 接入与公平调度（`Front.main`）

`Config.outputBinding :: BindConfig`（默认 `bindOff`）。`outputBindingGate` 在 `sizeStep` 之后、旧对象路径之前运行：调用一次 `induceOutputSkeleton`（E4 sidecar 复用该记录，不重算），`bindTask`（E5-A，然后 E5-B），把 `e4_*`/`e5_*` 计数与 `outputBindingRun` 记入 Graph，`operator_applications += 评估×case 数 + 预检跳过 + Map 渲染`。
- `E5_OutputFirstOnly / E5_BindingOnly`（`bcOutputFirstOnly`）：E5 之后不进入旧路径，结果即 E5 的程序或失败。
- `E5_Full`：E5 先行（有界预算），随后旧路径（Size-first → Content-first → Region）**语义与预算不变**；两者都有解时**保留旧程序**（E5 程序留在记录里），只有旧路径失败时采用 E5 的 `InputProgramTrainExact` 程序（计 `e5_selected_after_old_failure`）。
- `E5_FrozenE4`（= `E4_Off` = `E31_Full`，别名 `E5_EfficientOldBaseline`）：绑定路径不运行，`outputBindingRun = Nothing`。

计数 `e5_attempted e5_status_code e5_train_exact e5_structure_work e5_skeletons_tried e5_holes_total e5_holes_bound e5_binding_candidate_count e5_binding_evaluations e5_prechecked_invalid e5_first_fit_candidate_index e5_render_attempts e5_render_exact e5_map_candidates e5_map_rendered e5_map_exact e5_lift_events e5_execution_budget_cut e5_conflicts e5_program_kind e5_selected_after_old_failure`；记录字段 `output_binding`（`bindResultJSON`）；trace 查看器新标签 "Output-first Binding"（Hole 绑定表、构造 Witness、MinimalLift 链、Map Witness；自检计数 `e5_cards`）。

## 6. 数据隔离

`frontSearch` 只收训练对；`ArcTrainOnly/TraceIO` 拒绝含 test 的任务文件（`test=[]` 守卫不变）。绑定目标 `θ_j^O` 来自 `Skeleton.skBindings`（训练输出观测），只在拟合时读取；候选评估、预检查、Map 组件预检查只用训练对；冻结程序不含任何观测值。机制任务的 heldout 输出只在 `runProgram p heldoutInput` 之后由评分比较读取（`heldout_prediction_exact`）。E5 语法没有 case 索引、没有查表构造子；常量只能是训练上**全部相等**的观测值（E4 字面）或输出中出现的颜色（Map 的常量色，等同 E4 字面）。

## 7. 机制家族（`ARC.BindingMechanism`，15 族 × 3 seeds，训练 3 对 + heldout 1 对，输入携带信息）

| 家族 | 期望（E5_OutputFirstOnly） |
|---|---|
| ConstantColourFirst | TrainExact（骨架）；颜色槽是字面；heldout（输入对象改色）预测仍为 4 |
| ColourHoleInputBinding | TrainExact；颜色 Hole 绑定到输入颜色特征；heldout ✓ |
| SizeFromInputCanvas | TrainExact；画布 Hole = `CanvasW/H`；heldout ✓ |
| SizeFromInputObjectBounds | TrainExact；尺寸 Hole = `LargestObject` 的 bbox 属性；heldout ✓ |
| ShellInputBoundGeometry | TrainExact；`TDiff` 骨架的 ≥2 个 Hole 绑定到 `OnlyObject`；heldout ✓ |
| SharedHoleCoupling | TrainExact；恰好 1 个整数 Hole（偏移关系复用）；heldout ✓ |
| MinimalLiftOnlyNecessary | TrainExact；lift 链按 case 顺序、首个 lift 在 case 1，每步前缀渲染精确 |
| AlternativeOutputASTNeeded | TrainExact 且 `skeleton_index > 0`（首个角色分配不可绑定，并列分配可绑定） |
| BackgroundUnobservedNegative | `InputFeatureUnavailable`，无程序，无预测 |
| InputIndistinguishableOutputsNegative | `BindingConflict` |
| SetMapVariableCountNonlinear | TrainExact（Map：`KeepSource; ShellAround 1`），骨架绑定 `OutputStructureUnavailable`；heldout ✓ |
| FilterMapInputOnly | TrainExact（Map，`Filter(colour==2)`）；heldout ✓ |
| CrossCaseObjectPermutation | TrainExact（Map，`KeepSource; FillInterior`），Witness `order_invariant`；heldout ✓ |
| MapOverlapInvalid | `InputFeatureUnavailable`（骨架位置 Hole 无唯一选择器）且 Map 失败分布含 `RenderInvalid(overlap)`，无程序 |
| OutputOnlyNotInputExecutable | `InputFeatureUnavailable`（E4 Verified，噪声输入），无程序 |

`E5_FrozenE4` 在同一矩阵上报告旧求解器的 train_exact / heldout，用于对照，不定义成功。

## 8. 测试制度
`scripts/run_stage_e5.{ps1,sh,py}` 默认：Binding + Output + Region 单元套件 → 机制矩阵（7 配置）→ prepare → **Quick40**（复用 `manifests/e4_quick40.json`，60 s，`E5_FrozenE4 / E5_OutputFirstOnly / E5_Full`）→ Quick40 消融（`E5_BindingOnly / E5_NoMinimalLift / E5_ConstantFirstOff / E5_NoInputPrecheck`）→ regression26（300 s，`E5_FrozenE4` vs `E5_Full`；不得失去任何旧解，且旧解程序保持）→ report / verify（`verify_stage_e5.py`：Python 独立实现输入特征求值 + 骨架渲染 + Map 渲染，逐格重放每个 `InputProgramTrainExact` 程序；观测列 +1 篡改、输入互换、输入扰动、Map 顺序不变性、隔离检查、机制期望）→ trace。`full400` 只在显式开关下运行；结果按 `/40`、`/26` 报告，不外推到 `/400`。
