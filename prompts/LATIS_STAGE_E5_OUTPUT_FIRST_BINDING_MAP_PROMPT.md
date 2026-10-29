# LATIS Stage E5 编码任务：Output-first 输入绑定、最小必要抽象与类型化集合构造

> **交给编码模型执行。语言：简体中文。** 请在已有 Haskell LATIS 工程中实现、测试并提交真实代码；不要只给设计方案。先审计现有代码，再按照 E5-A → E5-B 两个里程碑实施，不得把未完成的第二阶段冒充完成。
>
> **最高目标：** 将 Stage E4 的 `OutputSkeletonArtifact` 从“训练输出的可重构共同骨架”变成真正的、仅凭新输入网格即可执行的 `I → O` 程序；并在此基础上以受控的 `Map/Filter` 语法处理输出对象数量变化。
>
> **资源约束：** 默认只运行冻结的 **Quick40** + 既有 **regression26** + 专项机制测试；**禁止默认 Full400**。完整 400 题只在显式 `--full400` 的里程碑命令下运行，且不得把历史 `26/400` 或 E4 的结构 Verified 冒充本轮新结果。

---

## 0. 已知实验事实与不可跳过的边界

请首先阅读、核对这些项目内文件，并以仓库实际代码为准：

- `LATIS_STAGE_E4.md`、`LATIS_STAGE_E4_AUDIT.md`、`LATIS_STAGE_E4_REPORT.md`；
- `LATIS_STAGE_E31.md`、`LATIS_STAGE_E31_AUDIT.md`、`LATIS_STAGE_E31_REPORT.md`；
- Stage A/B 的 Typed Feature / `Referent` / VSA / Witness 相关代码；
- `Synthesis.Collection.Output.{Template,Scene,Induce}`，`Synthesis.Collection.Front`，`ARC.ArcTrainOnly`，相关 runner 和 trace。

已知事实（不是 E5 新成果）：

1. E4 仅做输出侧结构归纳，`InputBindingStatus=NotAttempted`，`prediction_ready=false`；E4 的 Verified **绝非** ARC train-exact。E4 Quick40：9/40 个输出骨架 Verified（3 题 60s timeout）；regression26：13/26 有 Verified 骨架；老求解器仍保留原 26 道 train-exact。
2. E4 的骨架包括 `SceneT/CollectionT/ObjectT/ShapeT`，`ILit/IHole/IOff`、`CLit/CHole`、`BgLit/BgHole/BgNone`、`TSingle/TRepeat`。`OutputSkeletonArtifact` 含 Hole 逐训练输出观测值、角色匹配、约束、Witness；这些观测值在 E5 **仅供训练拟合**，不得在运行时读取。
3. E4 的输出对象仍主要来自**单色四连通分量**；不同数量的输出对象只支持等差同形 `Repeat`，`543a7ed5` 因输出 Shell 数量 7/6 且位置不规则，缺少集合式 `Map`；`e50d258f` 仍缺 `CountColor/ArgMax`，与 `Map` 不应混为一个问题。
4. E4 报告中已有输出骨架、但旧求解器未解出的 Quick40 例子：`25d8a9c8`（2 Hole）、`27a28665`（1 个颜色 Hole）、`6773b310`、`b94a9452`、`bb43febb`；这些是**诊断对象**，不是保证 E5 可解的任务。
5. E3.1 的 Selector 输入侧预检查证明可安全跳过大量无效候选；旧 Size-first/Content-first/Region 路径在 E5 默认配置中必须可回归。Stage B 的标量 `Referent` 是标量语法，不应伪装成可以直接容纳 `SceneT` 的统一 VSA。
6. E4 的 Shape 备选枚举比 anti-unification 昂贵得多；E5 不得无条件为全部任务重复昂贵枚举。E4 当前在旧 `Front` 末尾作为 sidecar，**若旧搜索超时，会阻止 E5 的独立验证**，必须解决调度入口问题。
7. E4 的背景 `BgNone` 表示当前对象覆盖全部画布，而非证明背景不存在或具有任意指定颜色；不要把未观测颜色当作可供预测的自由常量。
8. E4 目前**尚未实现**用户提出的 `PosView`/`RelationView` 双路搜索，也未实现多色 Object 父节点、任意深度 Region 搜索。E5 不能假定这些已存在，更不能把它们偷偷作为新阶段的前提条件。

**架构边界：** E5-A（Hole 输入绑定）是本阶段的优先必交付目标；E5-B（输入对象集合驱动的 `Map/Filter` 构造）必须有独立机制实验、Oracle 诊断和明确状态。若 E5-B 受现有提取器/预算限制，须如实报 `partially_implemented` / `representation_unavailable`，不得以 E5-A 成功取代其验收。

---

## 1. 核心形式语义：从输出观测到输入可执行的构造程序

训练数据为 `T = [(I_1,O_1),...,(I_n,O_n)]`（仅官方 ARC-AGI-1 training pairs）。

E4 提供在全部输出上验证的骨架：

\[
\forall j,\quad \operatorname{Render}(Q,\theta_j^{O})=O_j.
\]

E5-A 必须合成一个**不接收输出**的绑定程序 `B`，使得：

\[
B:I\to\mathrm{Bindings},\qquad
\forall j,\quad \operatorname{Render}(Q,B(I_j))=O_j.
\]

只有当每个需要的 Hole 都由常量或输入侧表达式绑定、全部约束通过、完整渲染逐格等于每个训练输出，并且对新输入的调用路径完全不接触训练/测试输出时，才能产生：

```text
InputExecutableProgram {
    view/scene selection : InputOnly,
    skeleton : SceneT,
    binders : Map[TypedHole, InputExpr],
    render : InputGrid -> Either Error Grid,
    witnesses : InputBindingWitness + ConstructionWitness
}
```

必须严格区分三个状态：

- `OutputStructureVerified`：E4 的共享骨架重建训练输出；**仅输出观察**。
- `InputBindingsComplete`：每个独立 Hole 有输入表达式或固定字面，类型/作用域/跨案例约束通过；仍需完整渲染验证。
- `InputProgramTrainExact`：只把输入 `I_j` 交给候选程序独立执行，输出逐格等于所有 `O_j`，且有可重放 Witness。只有此状态可计为 E5 的新 train-exact。

`StructureVerifiedSubset`、`BudgetTruncated`、`UnboundHole`、`InputFeatureUnavailable`、`BindingConflict`、`RenderInvalid`、`RenderedNoFit` 必须分别报告。不能把预算耗尽写成 DSL 不可表达。

### 1.1 独立 Hole 与派生 Hole

- E4 的 `IHole h` / `CHole h` 为独立绑定变量。`IOff h d` 是从 `h` 派生的关系，不另合成一个独立绑定。
- E4 的同一 `IHole` 可以被画布边长、外框界限等多个结构槽引用：E5 必须**只合成一次**，对全部引用保持相等。
- 同色 Hole 跨对象共享也只需合成一次；不能给每个引用按训练输出分别重新赋值。
- 如 `IOff h (-1)`，应证明整数偏移操作类型正确且不越界；局部帧/绝对帧不能静默混用。
- 渲染时绝不能使用 E4 中缓存的 `observedValues[j]` 作为兜底。

---

## 2. “最 exact 优先”的最小必要抽象：作为搜索优先级，而非删除法则

用户要求：**先偏好最具体、常数尽可能保留的表示；当它不能同时解释其他训练 IO pair 时，才有根据地提升抽象层级。**

### 2.1 实现一个可独立测试的 `MinimalLift` 机制

以具体 `Shell(Red,5,1)` 为例：

```text
case 1: Shell(Red,  5,1) --> exact
case 2: Shell(Blue, 5,1) --> conflict(Color)
minimal lift: Shell(C, 5,1)
case 3: Shell(Green,7,1) --> conflict(Side)
minimal lift: Shell(C,N,1)
Thickness=1 始终为字面，不可无证据提升为 Hole
```

实现约束：

1. 从最便宜的**精确具体解释**出发，逐训练输出验证；一次仅解除当前反例必需的等式/字面约束。优先保持 AST 操作子（`Rect/Union/Diff/Place/...`）与已成立的偏移关系。
2. 抽象的“更一般”定义为允许的具体实例集合扩大；变量化颜色、变量化尺寸、改变 Scene View/对象角色是不同轴上的变化。不能假设存在唯一线性抽象级别。
3. 对每次 `Lift` 保存 `LiftWitness {case, conflicting_path, old_constraint, new_hole_or_relation, preserved_constraints, cost_delta}`；独立回放反例确实否定旧约束、新解释覆盖目前全部训练案例。
4. 必须保留**有界的替代解释前沿**：在局部最便宜 AST 不能跨 case 泛化时仍尝试 E4 的其他 AST；不得恢复 `FirstSceneOnly` 的错误行为。可使用按成本/约束数分层的 beam 或 VSA 式 DAG，但区分数学上证明的等价与训练一致。
5. 先试跨 case 不变的字面；仅在值确有变化时为该槽创建 Hole。对于**全案例相同的输出颜色/尺寸**，固定字面是合法输出程序常量。即使存在等值输入 Feature，也应优先低成本的常量候选，但**可以保留少量更具输入依赖性的替代绑定**供诊断和消融，不能假称常量必然在未知输入上正确。
6. 对若干解释都能拟合全部训练输出的情况，使用明确、冻结的成本排序，不依赖某一 case 的对象 ID 或顺序来任意选择。必须分列结构成本、Hole 数/约束、输入绑定成本、View 成本、对象角色匹配成本。

**重要：** E4 已有一次性的列式 `anti-unification`（相同常数保留为字面）。不要声称仅复用这段逻辑就实现了“反例驱动 MinimalLift”；必须展示逐案例升级链和 Witness。必要时把 E4 的既有输出骨架作为初始候选并增加 `MinimalLift` 对照模式，而不是破坏 E4 的冻结行为。

---

## 3. E5-A：输入侧类型化 Feature / Referent 绑定

### 3.1 先审计现有 Feature，再定义有限的 Binding DSL

在 `LATIS_STAGE_E5_AUDIT.md` 中逐条核实 Stage A/B 的 Typed Expr、Stage C 对象提取、E3 Region Selector、E4 Hole 的实际签名与复用点。不得虚构“已支持”的运算。

建议第一版的**有限**输入绑定语法（实际构造子名称遵循 Haskell 工程现有类型）：

```haskell
InputExpr a ::=
    Constant (Value a)
  | CanvasWidth | CanvasHeight
  | InputColourCount | ObjectCount | ColourCount ColourExpr
  | UniqueObject InputView ObjectSelector |> Area/Width/Height/PosX/PosY/Colour/Bounds
  | UniqueRegion InputView RegionSelector |> Width/Height/CountObjects/PosX/PosY/ColourIfUniform
  | AddOffset (InputExpr Int) SmallConstant
  | Sub (InputExpr Int) (InputExpr Int)
  | Mod2 (InputExpr Int)
  | If (InputPredicate) (InputExpr a) (InputExpr a)  -- 最后层、受严格预算
```

这是一份**目标清单，不要求无条件全部添加**；先用实际已有原语能表达的最小闭包，缺项必须给出 `FeatureUnavailable` 与对应机制失败，不允许临时为 ARC task ID 添加特殊选择器。

输入表达式约束：

- `Int`、`Colour`、`Bool`、`XCoord`、`YCoord`、`LengthX`、`LengthY`、`Gap` / `Frame` 尽可能以 wrapper/refinement 表达；不得进行 `XCoord` 与 `YCoord` 的数值比较。宽高属于长度，可进行有定义的长度比较。
- `Colour` 不能与位置整数自动强制转换；颜色常量必须是合法调色板值。
- 尺寸须为正、坐标/界限须满足 Shape/Canvas 约束；错误通过 `Either` 返回，不得隐式裁剪或取模回绕。
- Input Object / Region 的选择必须有明确的输入侧唯一性或集合语义，不按对象列表第 `i` 个固定指代；不能因为一个训练案例碰巧唯一就忽视其他案例。
- 现有 `Region` 搜索实际主要支持**深度 1**、7 类 Selector；本阶段如没有新增可核验的递归路径，不得假设子节点任意深度可选。
- `Set[Object]` 与 `List[Object]` 必须分型；若使用 `sortBy`/选第 k 个，排序依据须显式输入可计算、有 Witness，并说明为何跨案例稳定；没有依据不允许按光栅索引偷做角色匹配。
- 位置可以先用既有绝对坐标 Feature；将来 `RelationView` 可作为独立替代入口，**本阶段不应暗中混合未实现的两类视图**。

### 3.2 训练绑定求解

对 E4 骨架的某独立 Hole `h : τ`，E4 的训练观察列为：

\[
y_h=[\theta_1^O(h),\ldots,\theta_n^O(h)] .
\]

对候选输入表达式 `f : InputGrid -> Either Error τ`，只在所有适用训练 case 上满足以下条件时接受：

\[
\forall j,\quad f(I_j)=y_h[j].
\]

注意此处 E4 输出观测用于**拟合监督目标**，这是合法的；`f` 的计算路径必须严格只读输入。跨 Hole 的 `IOff`、同 Hole 共享、颜色等式、画布关系在候选绑定时增量传播，不得先独立拟合每个 Hole 再无检查地拼接。

建议：

- 先尝试 `Constant`（只有全部训练观察值一致才可用）；随后尝试输入的直接原子 Feature；再尝试 +/− 小常数、差值、`mod 2`、最后受控条件分支。
- 不在单个 Feature Goal 深挖：按 `bindingDepth` / cost 分层，在不同 Hole、不同输入 View、不同候选 OutputSkeleton 之间公平轮转（quantum/deferred/resumed），优先搜索**宽度**而非一条错误的 AST 深链。
- 基于 E3.1 的输入侧 Selector 预检查预先剔除必然非唯一/空的指称；保留 `Unknown -> execute` 回退。
- 使用精确签名 `(type, view, normalized_expr, input_source, dependency_scope, budget_version)` 做缓存；同一训练列的不同表达式可以共享评估结果，但**不得因为在训练上取值相等就把不同内涵候选删除**。
- 若采用 Stage B 的 `Referent` / VSA，只复用已有标量类型/规范化/Witness 机制；不要把输出结构 Hole 与 VSA Union 混为一类，也不要将 `PendingDependency` 边当作证明成立的泛化边。
- 相互依赖的 Hole 按约束图共同解；若结构约束已将 `width/height` 共享为同一个 Hole，绝不为其分别绑定互不相同的输入表达式。

### 3.3 抽象指称与输入绑定的区别

必须区分：

```text
OutputReferent  : 每个训练 O 上观察到的共同构造角色、变量与约束
InputReferent   : 对任何输入 Grid 可执行的类型化 Feature/Selector 表达式
BindingWitness  : 对训练 case，InputReferent 的值满足 OutputReferent 的观测约束
```

不能出现 `HoleBinding = Lookup(case_id, observed_output_value)`、`Lookup(full_input_grid, target_grid)` 或运行时读取训练输出的闭包。对于多个等价训练绑定，可以保留有界备选，记录各候选的类型、输入依赖、长度、成本、证据，但不伪称已被训练样例证明为全域等价。

### 3.4 独立运行的程序表示

至少定义：

```haskell
data BoundOutputProgram = BoundOutputProgram
  { bopSkeleton  :: SceneTemplate
  , bopBindings  :: Map TypedHole SomeInputExpr
  , bopInputView :: InputViewSpec
  , bopProvenance :: ProgramProvenance
  }

runBoundOutputProgram :: BoundOutputProgram -> Grid -> Either OutputError Grid
```

**函数签名必须只有一个 `Grid` 参数，没有输出 Grid、训练案例 index、E4 `observedValues` 或 E4 `Bindings` 参数。**

所有对象像素来源、Canvas 尺寸、背景、坐标系的最终解释继续交给 E4 `renderScene` 精确重建；不能回退为输出 Blob、逐像素自由 Hole 或偷偷读取训练目标来补洞。

### 3.5 最小独立闭环（必须先交付）

在机制测试中证明下列完整链条：

```text
Train pairs
  -> E4 cross-output Scene Skeleton + observed Hole columns
  -> Typed input-side binding search
  -> BoundOutputProgram
  -> execute(input-only) for all train inputs
  -> exact output + witnesses
  -> execute(heldout input-only) before scorer sees heldout target
```

至少覆盖：

- 颜色从唯一输入对象取得，输出是固定 1×1；
- 输出尺寸由输入画布尺寸或 Object Bounds 得到；
- Shell 的外框维度由输入 Feature 决定，厚度保留常量 1；
- 背景颜色由合法的输入 Feature/固定常量确定，`BgNone` 不被猜测成任意背景；
- `IOff` 与共享 Hole 的约束传播（错误绑定必须被拒绝）；
- 反例驱动 `Colour` 常数→Hole，`Side` 常数→Hole，而 `Thickness=1` 不提升；
- 对称输出角色出现多个结构解释时有界保留，而不按对象编号强行对应。

至少设计一种**输出骨架能够重构训练 O，但任何给定 Binding DSL 候选都无法从输入决定 Hole**的负控制，并明确输出：`StructureVerified / InputBindingUnavailable / prediction_ready=false`。

---

## 4. E5-B：输入集合驱动的 `Map/Filter` 构造（独立里程碑）

E4 的典型失败是输出 Object 数量随案例变化，但位置不形成固定线性 Repeat。**不能通过提高 `obMaxObjects` 或枚举对象排列来解决这个语义缺口。**

### 4.1 有界集合构造语法

在 E5-A 的 InputExecutableProgram 稳定后，引入很小的类型化高阶语法：

```text
SourceSet       ::= InputObjects(view)
                  | ObjectsIn(UniqueRegion(view,selector))
                  | Filter(input_only_predicate, SourceSet)

OutputCollection ::= Map(source_object -> ConstructObject(source_object, params), SourceSet)
                   | ExistingSingle / ExistingRepeat

ConstructObject ::= Place(Rect / Shell / existing ShapeAST,
                          PaintExpr, position_expr)
```

约束：

1. 仅允许**一层 `Map`，可选一层 `Filter`**；禁止无限嵌套、任意递归和逐对象的任意 pixel grid 模板。先实现 `Map`，若 `Filter` 暂不可达，单独标 `partially_implemented`。
2. `SourceSet` 是输入 Scene 的**无序 Object 集**。`Map` 对每个来源 Object 运行同一个 Typed 构造 Lambda，输出数量可随输入改变。没有要求所有训练案例的对象个数相同，也没有输入-输出的第 `i` 个对象位置对应。
3. 可以读取当前源对象的 Shape/Bounds/Color/Position 作为 lambda 参数；必要时可读取 Scene 常量或已经选中的上下文对象，但必须通过显式 typed referent，而非任意环境变量。
4. 多个输出对象可以用 `Map` 生成；生成像素在输出画布里必须满足已有 E4 的非重叠渲染语义。允许一个源对象生成一个受控的多组件构造（例如一个 Shell 与一个内部填充部分），但必须有明确的容器/子对象结构与渲染 Witness。
5. `Filter` 谓词只能读取输入侧属性（颜色/面积/是否 Shell/大小关系/局部 Region 所属等实际已有的特征），不得通过观察输出侧哪几个对象“被选中”来运行时过滤。
6. 优先使用 `Rect/Diff` 解释 Shell，形状参数相对各源对象的 Bounds；禁止硬编码具体题目颜色、具体对象数、布局或 case-index 分支。
7. 所有候选必须通过完整训练网格精确验证；只在机制证明其可枚举/可运行之后，才将其接入正常盲搜索。

### 4.2 输出侧角色不要求固定集合大小

E5-B 的关键不是强迫 E4 把 `[7,6]` 个输出对象逐项反统一。应允许另一条合成路径：

```text
Train IO
  -> input-side SourceSet / Filter hypothesis
  -> one shared per-element ConstructObject lambda
  -> map over each training input's selected source objects
  -> independently render & fit corresponding full target grid
```

训练目标可以用于选择/拟合这个共同 lambda，但运行时每个对象的角色与数量**必须从输入侧 SourceSet 决定**。E4 的输出结构可提供动作/Shape 候选、成本先验或构造 Witness，但**不得作为新输入的输出对象列表**。

必须保留按来源 Object 的每 case provenance，以及 `SourceSet` 选择唯一性/包含关系/过滤证明；对象集合若在输入 View 中不可取得，则报告 `SourceSetUnavailable`，不能偷换成训练 O 的对象集。

### 4.3 指定真实任务审计

- `543a7ed5`：已知 E4 输出侧可提取 Shell，但对象数 7/6 无规则重复。目标是审计是否能用 `Map` 逐输入对象构造 Shell/内部填充。分开记录：`SourceSetExtractable`、`PerObjectLambdaExpressible`、`Canvas/BackgroundExpressible`、`OracleExecution`、`BlindEnumerable`、`BlindReached`、`BlindTrainExact`。**不得假定一定可解**；若该题所需边框/填孔或输入对象分组不在语法内，写出具体不可表达点，不得为这道题创建特殊函数。
- `e50d258f`：记录其 Region 分隔已经可构造，但仍缺 `CountColor/ArgMax`；不能因 E5-B 没解而错误归因于 Map，也不要在 E5 偷偷实现 E6 整套统计排序语言。
- `25d8a9c8`、`27a28665`、`b94a9452`：优先作为 E5-A 的输入 Hole Binding 诊断，不因盲搜索没有 Fit 就声称没有共同输出结构。

---

## 5. 接入现有求解器：三条路径并列，且 E5 不能被旧路径超时阻塞

当前路径大致是：

```text
Size-first -> Content-first -> Region -> E4 output-only sidecar
```

这导致某些任务旧路径耗尽 60 s 后，E4/E5 根本不能运行。E5 必须提供**独立入口**及**受控集成入口**：

1. `E5_OutputFirstOnly`：直接运行输出结构归纳 + 绑定/构造搜索，不先消耗 Size-first/Content-first/Region 的预算；用于机制、Oracle 和诊断。
2. `E5_Integrated`：保留原有三条求解路径，E5 为第四个候选家族；用分层公平调度或明确的独立保底预算，确保 E5 能在旧路径超时之前获得真实曝光。可以通过两个独立预算/阶段组合起步，不要求一轮内重写整个 Front，但必须证明 E5 在指定困难任务上真的进入搜索。
3. `E5_BindingOnly`：允许读取 E4 Verified 的骨架但只做 E5-A；`E5_MapEnabled` 才枚举 E5-B；`E5_NoMinimalLift`、`E5_ConstantFirstOff`、`E5_NoInputPrecheck` 等用于机制消融。
4. 对旧解采取兼容优先：有原有精确解时，默认不替换原程序；可单独记录 E5 的备选解、预测和成本。不能因新增搜索改变旧路径的数学语义或泄漏测试输出。
5. 正式计数要包含 `e5_structure_work`、`e5_binding_candidate_count`、`e5_binding_evaluations`、`e5_map_candidates`、`e5_prechecked_invalid`、`e5_render_attempts`、`e5_first_fit_candidate_index`、`e5_execution_budget_cut`、真实 CPU/GC/内存；旧 `search_work` 与 E5 专属工作量同时报告，不能把 E5 sidecar 计算当作免费。

对于输入输出尺寸变化的任务，可以记录 `size_mismatch` 作为 RelationView 未来优先级信号，**不得在没有真实 RelationView 实现时声称已经完成相对位置图搜索**。

---

## 6. Witness、身份、独立重放、防目标泄漏

### 6.1 分层 Witness

至少包含：

- `OutputSkeletonWitness`：引用 E4 冻结的结构重构证明，标识 E4 结果来自哪些训练输出、哪种视图与角色分配。
- `MinimalLiftWitness`：某条具体约束在哪个训练案例被反驳、为什么只解除这一约束、保留了什么。
- `InputBindingWitness`：每个独立 Hole 的类型、`InputExpr` AST、每 case 的**输入计算值**与训练输出观察值之对比、来源 Selector/Scene、依赖、失败或成功原因。
- `BoundProgramWitness`：最终程序的结构、输入端参数值、渲染像素 provenance、全部训练输出逐格一致性。
- `CollectionMapWitness`：输入 SourceSet 的成员及选择依据、每源 Object 到生成 Object 的关系、对象个数、位置和颜色、渲染冲突检查。
- `SearchSchedulerWitness`：各家族获得预算、候选曝光、暂停/恢复，证明 E5 没有被旧搜索入口饿死。

### 6.2 独立验证

独立 Python（或第二个不共用求值核心的 Haskell 解释器）至少能够：

- 对每个产出的 `BoundOutputProgram` **仅输入 Grid**，重新执行 `InputExpr` + E4 Shape/Scene 构造，独立逐格比较全部训练 O。
- 将训练输出观测参数在保存的 E4 Artifact 中篡改/删除，证明已冻结的 `BoundOutputProgram` 对相同输入仍给出相同预测（即运行时不依赖 E4 `observedValues`）。结构骨架若本身也被改动则属于另一种测试，必须分开。
- 对训练输入中的某些可控特征做语义有效的扰动，检查 `InputExpr` 真实依赖输入、不会退化为按 case ID 查表；无需假定扰动后的未知目标是什么。
- 对 `Map` 输出对象重排输入枚举顺序，结果不变（像素相同）；同成本对象配对无法唯一确定时保留歧义，不以索引消歧。
- 拒绝错误 Hole 类型、错误 Frame、错误偏移关系、越界形状、像素重叠及不完全填充。
- 验证 Stage E4 Output-only 的 `Verified` 在 E5 关闭/无输入绑定时不能增加任何 train-exact。

### 6.3 数据隔离

- 官方 ARC task 的任何 test output **不得**进入载入、结构归纳、绑定目标、候选排序、Cost、日志推断或验证。继续保留 `test=[]` 守卫。
- 机制 `heldout` 的目标只在**候选程序冻结并对 heldout input 生成预测之后**由评分器读取；设计接口隔离，严禁传 `heldout output` 给 Search/Induce/Bind。
- `train O` 仅能用于结构归纳、Hole 观察及拟合检验，不能成为 `runBoundOutputProgram` 的参数或隐藏闭包。
- 候选中不允许 `CaseIdSwitch`、完整 `GridLookup`、任意每像素自由参数、逐输入 hash → 目标 grid 表、从输出模板直接复制全幅网格；这些须有负控制和反记忆化成本检查。
- 若训练中仅一对 IO，常数程序可能与输出偶合；可拟合但必须明确报告低证据量，不许当作证明普适。建议额外做 leave-one-train-pair-out **仅用于诊断**，不得把留出的输出用于该折的合成。

---

## 7. 机制实验与真实任务检查

### 7.1 专项机制家族（至少 12 家族 × 3 seeds，冻结生成器）

每族训练至少 3 对、heldout 至少 1 对。至少包括：

| 家族 | 目标与关键反例 |
|---|---|
| `ConstantColourFirst` | 全训练输出颜色固定，优先字面且仍保留可解释输入绑定备选 |
| `ColourHoleInputBinding` | 输出颜色变化，来自输入唯一对象；只用输出观察参数的伪解必须失败 |
| `SizeFromInputCanvas` | 输出边长随输入宽高变化，绑定一致 |
| `SizeFromInputObjectBounds` | 输出尺寸来自选中对象 Bounds，不依赖输出 Bounds |
| `ShellInputBoundGeometry` | 外框尺寸从输入得出、内框 `IOff`、厚度 1 不应被变量化 |
| `SharedHoleCoupling` | 宽高共用 Hole；分别绑定相互冲突的表达式必须拒绝 |
| `MinimalLiftOnlyNecessary` | 红→蓝色触发颜色 Hole，5→7 触发尺寸 Hole；厚度固定 |
| `AlternativeOutputASTNeeded` | 最廉价输出 AST 不可绑定，备用 Shape AST 可得到可执行程序 |
| `BackgroundUnobservedNegative` | 无余像素时不得凭空猜测背景颜色作为必须绑定的参数 |
| `InputIndistinguishableOutputsNegative` | 相同训练输入要求不同输出且确定性构造不可满足，必须报绑定冲突（除非能证明不同上下文） |
| `SetMapVariableCountNonlinear` | 每个输入 Object 映射一个输出 Object，数量随输入任意改变、位置非等差，不允许固定 `Repeat` 假解 |
| `FilterMapInputOnly` | 只映射满足输入侧谓词的对象；换序不影响结果 |
| `CrossCaseObjectPermutation` | 输入 Object 顺序变化，仍可构造正确输出；不依赖索引 |
| `MapOverlapInvalid` | 两个输出构造冲突重叠，严格拒绝或显式证明分层（第一版优先拒绝） |
| `OutputOnlyNotInputExecutable` | E4 结构 Verified，但缺乏允许的输入特征绑定；`prediction_ready=false` |

机制生成器要避免 Frozen/E4 旧求解器偶然通过而污染“新能力”判断；如果发生，**保留并记录**，重新设计机制时明示版本/原因，不能隐瞒旧解。

对所有正例分别记录：`E4_structure_verified`、`E5_binding_complete`、`E5_program_train_exact`、`heldout_input_prediction_exact`、首个 Fit 的候选/执行数/Wall/CPU。负例要区分输入不可辨识、语法不支持和预算截断。

### 7.2 真实 ARC 诊断（train-only）

必须至少检查这些任务：

| Task | 预期审计问题 |
|---|---|
| `25d8a9c8` | E4 的 2 Hole 能否绑定到输入？若不能，缺哪项 Feature？ |
| `27a28665` | 单一 Colour Hole 是否可从输入可靠绑定？ |
| `b94a9452` | 6 Hole + 外框/内框关系是否减少绑定搜索空间？ |
| `bb43febb` | Shell 结构中的常数和变量是否合理分离？ |
| `543a7ed5` | 是否能用 InputObjects → Map 构造多个 Shell/填充？失败细分步骤 |
| `e50d258f` | 显式保持 `CountColor/ArgMax` 缺口，不误报 Map 不可解为 Feature 深度问题 |
| `2dc579da` | 旧 Region 解继续保留；E5 可作为备选，但不得取代旧程序或误读输出 Hole |

要求逐题输出：`OutputSkeletonExists`、`BindingGoalCount`、`InputFeatureCoverage`、`MapSourceAvailable`、`OracleProgramExecutable`、`Enumerable`、`Reached`、`TrainExact`、`BudgetCut`、`FailureStage`。**Oracle 人工程序验证与盲搜索找到是不同指标**；不能直接将 Oracle 结果计入 solve。

---

## 8. 测试制度：Quick40 为默认，增量与可复算优先

### 8.1 固定抽样和分层

**直接复用 E4** 的 `manifests/e4_quick40.json`（task-id sha256 `a9f7e7652d354b40ae81c4405e6222c77bb703514a2ef780ebe351f6274b4ac4`）；不要根据 E5 结果换题、重抽或只报有利子集。需要新增诊断集时使用**单独命名、固定清单**，不得将它冒充 Quick40。

- 默认：`Quick40`，在每任务 **60s** 预算下跑 2–3 个必要配置；对 E4 已知 60s 边缘任务（如 `0dfd9992`、`264363fd`、`484b58aa`）分别标 `timeout`，不要将其算成 `representation_unavailable`。需要时针对特定任务补跑 300s，不要默认把所有任务拉满。
- 默认同时运行**全部 26 道历史 train-exact 回归**，允许单独复用旧结果做纯语义回归，但新配置的实际解必须由冻结二进制重新执行、逐格核验。
- 各机制家族至少 3 seeds；`Map/Filter` 的 positive/negative 及输入输出隔离测试是强制项。
- 正式 `Full400` 只在 `--full400` 明确开启时运行；未运行写 `full400=not_run`。不能把 Quick40 的新增解外推到 400 题。更不要默认运行 400×多配置矩阵。

### 8.2 建议配置（同一冻结二进制）

```text
E5_FrozenE4          -- E4/E3.1 旧程序，E5 关闭；冻结兼容基线
E5_OutputFirstOnly   -- 只运行 E4 输出结构 + E5-A 绑定，不先执行旧求解路径
E5_BindingOnly       -- 旧路径 + E5-A；禁用 Map
E5_Full              -- 旧路径 + E5-A + 有界 Map/Filter + 公平调度
E5_NoMinimalLift     -- 对照一次性 anti-unification，候选覆盖需核验
E5_ConstantFirstOff  -- 对照最具体表示优先的效率变化
E5_NoInputPrecheck   -- 对照 selector 提前证明带来的安全跳过
```

日常 Quick40 优先 `FrozenE4 / OutputFirstOnly / Full` 3 组。机制矩阵可跑全部消融，资源紧张时先做小宇宙差分。E4 当前遗留的 `E31_Full` 和新建议 `Precheck=True, LazyMDL=True, MDL=False, RegionFirst=False` 未被证明在组合默认下完全相同：请**不要擅自改写冻结基线配置**；可另加 `E5_EfficientOldBaseline` 做独立对照。

### 8.3 必须计量真实成本

至少输出：

```text
old_train_exact / output_first_train_exact / total_train_exact
old26_retained / new_task_ids / lost_task_ids
output_skeleton_status / binding_status / map_status
num_independent_holes / num_hole_bindings / constant_bindings / input_feature_bindings
minimal_lifts / alternative_skeletons_considered
binding_candidate_generated / binding_candidate_executed / selector_precheck_skipped
map_source_sets / map_lambda_candidates / map_program_executed
first_fit_candidate_index / first_fit_execution_index / first_fit_seconds
output_first_wall_ms / shape_alts_ms / antiunify_ms / binding_ms / map_ms / render_ms
cpu_ns / gc_cpu_ns / allocated_bytes / peak_live_bytes
budget_cut_reason / timeout / unknown / no_fit / executable_fit
regression26 / quick40 / mechanism / full400_status
```

区分预算终止、完整穷尽、表示不可用、训练冲突和“暂未进入”的搜索分支。无证据不得报告性能/求解率结论。

---

## 9. 实施前审计、提交物与严格验收

### 9.1 必须按下列顺序开发

**(0) 审计与基线冻结** → **(1) E4 Artifact 的输入隔离解释器** → **(2) 有限 Typed InputExpr + Hole 约束** → **(3) 最具体表示优先 / MinimalLift + Witness** → **(4) E5-A OutputFirstOnly 机制闭环** → **(5) 集成公平调度** → **(6) E5-B 一层 Map/Filter、集合 Witness** → **(7) 机制 / Quick40 / regression26 / 消融** → **(8) 独立核验与报告**。

每一步都必须有可以单独运行的单元测试，不能一次性大改前端导致难以识别回归。E5-A 闭环必须在开始大规模 E5-B 语法扩张之前冻结一个可对照配置。

### 9.2 应交付的工件

在仓库中真实生成（路径可根据既有约定调整，但报告须列出实际路径）：

1. `docs/LATIS_STAGE_E5_AUDIT.md`：修改前真实函数和调用图、E4 Hole/Artifact 数据结构、输入 Feature 可用性、旧路径触发预算、数据泄漏面、已知 RepresentationUnavailable 与 E5-B 的范围。
2. `docs/LATIS_STAGE_E5.md`：正式语法、typed frames、最小抽象偏序、输入绑定成本、Map/Filter 集合语义、Candidate/Witness、调度与终止状态。
3. `docs/LATIS_STAGE_E5_REPORT.md`：机制 3-seed train/heldout、Quick40、26 解回归、E5-A 与 E5-B 分别的结果、成本消融、目标任务的 Oracle/Reachability/BlindFit 以及否定结果。
4. `Synthesis.Collection.Output.Binding`（或相当模块）：Typed input binder + verifier；`Synthesis.Collection.Output.MinimalLift`（或审计后选择复用位置）；`Synthesis.Collection.Output.Map`（可选模块但 E5-B 能力不可省略而不说明）。
5. E5 独立输入执行器：`runBoundOutputProgram :: BoundOutputProgram -> Grid -> Either ... Grid`；完整的 Program AST（允许持久化、重新加载），JSON 版本化及 E4 Artifact → E5 的显式转换。
6. `scripts/run_stage_e5.{py,ps1,sh}`、`scripts/report_stage_e5.py`、`scripts/verify_stage_e5.py`、机制生成器/测试与独立重放；默认 Quick40，显式 Full400。
7. `results/stage_e5/<run_id>/` 的 `solver.exe` hash、源码快照/git.diff、冻结数据 manifest、预算/配置、逐任务 JSON、候选曝光、E4 与 E5 Witness、逐格预测、事件日志、分阶段 CPU/内存、独立核验、`per_task.csv`、`metrics.json`、`report_digest.json`。
8. 单任务 Trace 新增“Output-first Binding”页：E4 骨架 / Hole 列 / candidate `InputExpr` / 最小抽象升级链 / InputBindingWitness / source set & map / 第一个失败条件 / 预算及首解。

### 9.3 不可模糊的验收门槛

**E5-A 必须证明：**

- [ ] 至少一个机制正例从 E4 Skeleton 生成 **真正输入可执行**的程序，heldout 只见输入即可输出预测，且验证独立于 E4 观察参数。
- [ ] 类型化 `Colour`、`Int` Hole 有实际输入 Feature 绑定；相同 Hole 跨结构引用与 `IOff` 约束完整有效。
- [ ] “常数优先、最小必要抽象”具有可回放的逐 case Counterexample/Lift Witness；对照不开该策略可验证相同目标语法的候选覆盖或明确截断边界。
- [ ] 显式的输入不可辨识/未绑定 Hole 负例不计 train-exact，`prediction_ready` 不会因 E4 Verified 自动变 True。
- [ ] E5 OutputFirstOnly 可以**绕过旧路径的 60s 时间耗尽**独立运行，并有候选曝光/搜索成本。
- [ ] 旧 26 道解全部保留、逐像素重放无回归；无测试输出泄漏。

**E5-B 必须证明：**

- [ ] 正常枚举中存在以 `InputObjects/Filter` 为集合来源的共享 `Map` Lambda，可生成**不同输出对象数且非等差布局**，不依赖列表下标。
- [ ] `Set`/`List` 的边界、SourceSet provenance、跨案例 `Map` 的对象角色、输入限定的 Filter 和完整 Render Witness 均可独立核验。
- [ ] 机制的盲搜索真正访问并拟合至少一个这样的任务；跨案例对象枚举换序不改变输出。
- [ ] `543a7ed5` 具有明确的 Oracle 可表达性/可执行性/盲搜索可达性分解结论；如有缺失必须如实标出，不得硬编码。

**全局禁止：**

- 不允许把 E4 的输出骨架 Verified、用 O 值填 Hole 的 Render，算作 E5 已解决的 ARC 任务。
- 不允许暗用 ARC test / heldout output、目标网格或其像素作为新输入预测期的 Feature。
- 不允许将某一次训练输出的 Object ID/列表位置当作跨案例稳定角色。
- 不允许只因两个输入表达式在训练上取值相等就合并并删除不同内涵候选。
- 不允许任意逐像素自由模板、按 case ID/输入 hash 查输出、hardcode task ID 或具体 ARC 图案。
- 不允许只为 `543a7ed5`、`25d8a9c8` 等指定任务加特殊规则。
- 不允许 `BoundedBest`、`BudgetTruncated` 冒充数学全域最优或已穷尽证明。
- 不允许只报告候选执行下降、不报整体 CPU/内存和与原路径的资源差异。

### 9.4 报告必须回答的研究问题

1. **E4 的哪些真实共享输出骨架可以从输入 Feature 完整绑定？** 哪些 Hole 没有可用输入侧指称，是否因为类型、候选宇宙、View 或预算？
2. **最具体优先与反例驱动最小 Lift，是否降低寻找输入可执行程序的候选成本？** 哪些常数应保留，哪些结构需要解除约束？
3. **E5-A 能否不通过任何 I/O 对象对应，直接生成至少一个新的 train-exact 程序？** 若没找到，需按 `Skeleton → Feature → Binding → Execution → Fit` 分层报告，不得只写“无解”。
4. **E5-B 的 Map/Filter 是否能突破 E4 等差 Repeat 的对象数量限制？** 为什么（或为什么仍不能）在 `543a7ed5` 上合成可执行程序？
5. **E5 对现有求解器总墙钟和 SearchWork 的真实影响是什么？** 是否因 E4 Shape 备选枚举拖慢，能否通过缓存/按需搜索降低开销？
6. **是否保持全部旧 26 解并严格遵守 test/heldout 隔离？** Quick40 与 Full400 的覆盖范围是否如实标注？

---

## 最终执行指令

立即在仓库中**审计并实现 E5-A 的完整输入可执行闭环**，先以机制例证明输入 Hole 绑定、完整渲染和 heldout 输入预测，再在同一冻结语义上增量实现 E5-B 有界 `Map/Filter`。交付真实代码、测试、Quick40 与 regression26 结果、独立 Witness 重放和三份报告。

**如果 E5-B 受现有 Object 提取、集合语法或预算阻挡，允许停在被严格证实的 E5-A 结果，明确列出未完成项及下一轮最小工作；绝不声称完成 `Map/Filter` 或伪造 ARC 新解。**
