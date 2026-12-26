# Stage F1：固定 Shape 代数 + 类型化 Scene 程序 + 统一成本搜索（设计与实现）

本文记录 F1 实际实现的类型、语义、成本、搜索、类型细化/特殊激活、接入方式与不支持项，均以源码为准。任务书见 [prompts/LATIS_STAGE_F1_SHAPE_ALGEBRA_TYPED_CONSTRUCTION_PROMPT.md](../prompts/LATIS_STAGE_F1_SHAPE_ALGEBRA_TYPED_CONSTRUCTION_PROMPT.md)，接入审计见 [LATIS_STAGE_F1_AUDIT.md](LATIS_STAGE_F1_AUDIT.md)，实验见 [报告](../reports/stage_f1/LATIS_STAGE_F1_REPORT.md)。

## 1. 模块

| 模块 | 内容 |
|---|---|
| `Construct.ShapeAlg` | Shape 代数 AST、语义、叶子成本、最简 AST 归纳（含并列）、节点解析、按需非最简解释 |
| `Construct.F1Lang` | Mono4/Mono8 视图、类型化表达式、解释器 `runF1`、共享定义成本、文本/JSON |
| `Construct.F1Search` | 骨架生成与安全前缀拒绝、按帧签名索引的 Shape 库、全局成本队列、验证、指标、JSON |
| `Construct.Program` | `Constructor` 新增 `SceneF1`；`runConstructProgram` 分派到 `runF1Program` |
| `Construct.Search` | `ConstructConfig.ccF1 :: F1Config`（`f1Off` 时 F0 逐位不变） |
| `Front` | `Graph.f1Run`；`f1Gate`：F0 族失败后、E5/旧路径之前运行；`F1_Shape` 旁路在 F0 之前运行 |
| `ARC.F1Mechanism` | 17 个机制族 × 种子（1–3 开发，4–6 隔离评估），冻结期望 |
| `test/F1Main.hs` | 34 项单测；`test/F1Probe.hs` 为开发探针（只跑 F1） |
| `scripts/run_stage_f1.py` / `report_stage_f1.py` / `verify_stage_f1.py` | 运行、报告、独立 Python 解释器验证 |

## 2. Shape 代数（`ShapeAlg`）

```
S ::= Rect x y w h | Diag x y n (DownRight|DownLeft) | Union S S | Diff S S | Mul S S
```

* `Rect`：轴对齐实心矩形；`Diag`：n≥2 的斜条，**只在 Mono8 对象的归纳中作为叶子**（`icDiag`），程序中的 `Diag` 构造也只对 Mono8 作用域生成。
* `Union`：集合并，允许重叠；`Diff`：集合差。
* `Mul a b`：非交换块替换乘法——a 的每个格子替换为 b 的一份拷贝，b 的帧取其包围盒：`{(ax0+(i-ax0)*wb+u, ay0+(j-ay0)*hb+v)}`。`Mul a b ≠ Mul b a`（单测验证）。
* `Intersection` 不是算子：只在已有 `Union(leaf, leaf)` 节点上观察两叶的交（节点 `UnionOverlap`）。
* **Shape 成本 = 叶子数**（算子不计费）。

**最简 AST 归纳**（`induceMask`）在一个**声明的有界范式宇宙**内穷举所有最少叶子 AST（保留并列，最多 12 个）：

| 范式 | 内容 |
|---|---|
| leaf | 掩码为实心矩形（Mono8 下或为斜条） |
| cover | k 个极大矩形/极大斜条之并（迭代加深的精确最小集合覆盖） |
| diff | `Diff(Rect bbox, X)`，X 为 bbox 内补集的归纳 AST |
| mul | 包围盒的每个非平凡 Kronecker 分解（所有非空块相同且填满其框） |
| components | 4 连通分量各自 AST 之并 |

叶子上限 4；超过为 `AboveBudget`；工作预算（每节点 1+格数/16，4000）截断为 `BoundedBest`/`WorkTruncated`；格数 >300 的掩码不归纳（`TooLarge`，声明的界，不是最小性声明）。搜索为分支定界：子掩码只寻找能使总叶数不超过当前最优的 AST，备忘录记录每个结果的搜索上界。**最小性只对该宇宙成立，不声称是整个代数上的最小**。

**节点**：`Subtrahend`/`Minuend`（Diff 根）、`LeftFactor`/`RightFactor`（Mul 根，因子在自身归一化帧中）、`UnionOverlap`。节点在**所有**最简 AST 上解析：无 AST 具有该形 → `NodeUnavailable`；并列 AST 给出不同值 → `AmbiguousNode`（运行时错误，不猜）。

**按需非最简解释**（`onDemandNode`，仅在完整程序请求节点且无最简 AST 提供时调用一次）：`Subtrahend/Minuend` 解释为 `Diff(Rect bbox, bbox\mask)`（唯一）；因子要求恰好一个非平凡分解，多个即 `AmbiguousInterpretation`。解释的叶子数计入 C_Shape；请求与成功次数逐题记录。

## 3. 语言（`F1Lang`）

```
View    ::= F1View ViewId (Mono4 | Mono8)             四种背景假设 × 4/8 邻接（同时只用单色对象）
SetE    ::= Objects View | Filter Pred SetE            Pred = F0 谓词 ∪ {IsModalColour, IsRarestColour}
ObjE    ::= x | Unique (TheOnly|LargestArea|SmallestArea) SetE
IntE    ::= Lit n | Count SetE | NumColours SetE | Width ObjE | Height ObjE
ColE    ::= Lit c | ColourOf ObjE | ViewBg View
PartE   ::= Part axis n i                              n 等分（L = n·p + (n-1) 时需均匀分隔线；两种情形互斥）
ShapeE  ::= ObjMask ObjE | InCanvas ObjE | SetMask SetE | PartMask SetE PartE | Node NodeK ObjE Interp
          | Rect IntE IntE | Diag IntE Dir | FrameOf ShapeE | RowBand ObjE | ColBand ObjE
          | Union ShapeE ShapeE | Diff ShapeE ShapeE | Mul ShapeE ShapeE
CoordE  ::= Origin | Keep ObjE | MaxPt ObjE | Centre ObjE | After ObjE | Before ObjE
Program ::= Scene { canvas = AsInput | LayerFrame, base = KeepInput | Blank ColE,
                    Paint (Once | With x = ObjE | MapEach x in SetE) ShapeE ColE (CoordE, CoordE) }
```

* Shape 值 = (帧宽, 帧高, 帧内格子)。`ObjMask` 帧为对象包围盒；`InCanvas`/`SetMask`/带状为输入画布帧；`PartMask` 为部分帧；`Union/Diff` 要求两侧帧相等（类型规则）；`Mul` 帧相乘（≤30）。
* `Paint`：帧原点放在位置上；`MapEach` 的每个绑定独立绘制，集合无序——两个绑定以不同颜色画同一格为 `RenderError`（不取后写者）；画出画布为 `LayoutError`；底为输入（`KeepInput`，仅同尺寸画布）或空白画布，绘制覆盖底。`LayerFrame`：画布 = 被画形状的帧（各绑定相同），位置必须为原点。
* `With x = Unique(...)` 把被选对象**定义一次**，之后以单位成本引用 `x`。
* 冻结程序只含字面量与输入可求值表达式；JSON 键不含 target/output/observed/test/case_index。

**成本**：统一单位节点成本；重复子项（规模>1）首次全额、之后每次计 1（`f1Cost`，共享定义）；同时报告树成本。`Part` 与其字面字段计为一个节点（同 F0 的字面锚点）。**C(H) = f1Cost + C_Shape**，C_Shape 为节点引用的解释叶子数（训练绑定上的最大值，同一引用只计一次）。

## 4. 统一搜索（`F1Search`）

部分程序 q = (E, Γ, Φ)：E 为形状位置仍为类型化空位的 Scene AST；Γ 为作用域的类型环境（绑定对象、集合、唯一对象、绑定对象的 Shape-AST 事实）；Φ 为训练约束（输出尺寸、颜色、格子）。

1. **集合与作用域**：合法视图（所有训练输入可用）× 谓词；集合按每 case 对象像素集去重（最便宜者代表一个桶）；唯一对象 ≤12；作用域 = `Once` ∪ `With u` ∪ `MapEach S`（S 各 case 非空且 ≤30 个绑定），取最便宜的 24 个（声明的界）。
2. **骨架**：(画布, 底, 作用域, 颜色, 位置)。安全前缀拒绝（输出必要条件 / 类型）：底无法解释的格子的输出颜色不属于任何绑定颜色（`BaseResidual`）；`LayerFrame` 配非原点位置；绑定上无定义的颜色/坐标。
3. **形状空位**：每个 (作用域, 画布模式) 一个**库**。原子（类型化生成，见 §5）在训练绑定上求值；组合 `Union/Diff`（同帧签名）、`Mul`（帧相乘）、`FrameOf`，按精确成本分层；组合成本严格大于两侧，故某层在定稿时完整。训练值相同（观察等价）只保留最便宜的代表并计数，不隐藏。`LayerFrame` 库只保留整除输出尺寸的帧（Union/Diff 保帧、Mul 乘帧，故 sound）；`AsInput` 库只保留格子包围盒不超过画布的形状。库值以紧凑 `IntSet`（y·64+x）存储；解释器仍用 `Set Coord`。
4. **全局队列**：项为 (骨架, 形状层)，优先级 = 骨架树成本 + 层；弹出时把对应库定稿到该层并展开其条目。骨架与形状共享同一子项时优先级是 C(H) 的上界（声明的近似；`With` 作用域已消除最常见的情况）。
5. **检查与验证**：逐绑定——画出格子在画布内且等于 O_j 该处颜色；底无法解释的每个格子都被覆盖。通过者由预测所用的同一解释器在所有训练输入上执行，逐格比较；只有全部相等才为拟合。检查通过而渲染不同计为 `verify:CheckPassedButRenderDiffers`（应为 0）。
6. **停止**：首个拟合后继续展开同优先级（至多 16 个备选），选 C(H) 最小者。预算：每题 2000 万绑定求值工作单位（组合按帧面积加权）、25 万次检查、800 次验证；每库 6 万组合、1.2 万条目；形状成本 ≤11 为语法界。
7. **状态**：`F1TrainExact`；`NoFitInBoundedGrammar`（队列在声明的有界语法内耗尽且未触及任何预算）；`BudgetTruncated`（任一预算截断，`truncation_reasons` 给出 `WorkBudget/BankBudget/CheckBudget/VerificationBudget`）；外层 60 s 超时记为 `Timeout`。三者绝不混同。

## 5. 类型细化与特殊激活

特征的可用性是类型化表达式的前置条件 Γ ⊢ Precondition(F)。`fcActivation` 决定特征是否存在于语言中；`fcRefinement` 决定是否只在 Γ 证明前置条件时生成（关闭则无条件生成，运行时失败计为类型拒绝）。

| 情况 | 实现 | 前置条件（Refinement 开） |
|---|---|---|
| 画布尺寸保持 → 绝对位置保持 | `Keep x`、`MaxPt/Centre/After/Before` | 画布为 `AsInput` |
| 奇数宽/高 → 唯一整数中心轴 | `Centre x` | 所有绑定该轴范围为奇数 |
| 单像素 → 合并四角与中心 | `MaxPt`、`Centre` 与 `Keep` 等价 | 所有绑定为 1×1 时只生成 `Keep`，合并数记入 `equivalent_features_merged` |
| Shape AST 有乘法节点 → 左右因子引用 | `LeftFactor/RightFactor` | 所有绑定的节点可解析（最简或按需） |
| 等长轴向投影 → 精确投影对齐 | `(Keep u, Keep x)` / `(Keep x, Keep u)` | `With` 主体与另一唯一对象在该轴范围等长（所有 case） |
| （原子层面）节点原子 | `Subtrahend/Minuend/UnionOverlap` | 所有绑定可解析 |

训练签名不是证明：单像素合并依据训练绑定，被合并者作为等价特征计数报告；其余前置条件为结构事实或运行时可检查的类型事实。ML/TSL 不参与；同成本层的候选顺序是确定性的生成顺序，留有排序接口但未使用。

## 6. 配置（`StageDEvaluate`，冻结）

| 配置 | 内容 |
|---|---|
| `F1_Base` | = `F0_Integrated`（同一二进制，F1 关闭） |
| `F1_Shape` | + Shape 代数旁路：每个输入对象（Mono4+Mono8）的最简 AST 统计，不改程序 |
| `F1_Construct` | 基本语言：Mono4、Rect 叶、Union/Diff/Mul、最简 AST 的 Subtrahend/Minuend、Keep 位置；无特殊激活、无细化 |
| `F1_Full` | + Mono8/Diag、特殊激活（中心/最大点/相邻坐标、因子与交节点、投影对齐、按需解释），由类型细化把关 |
| `F1_Full_NoMul` / `_NoMono8` / `_NoRefinement` | 各关闭一个机制 |
| `F1_FullOnly` / `F1_ConstructOnly` | 只运行 F1（无 F0、E5、旧路径），用于语言对比 |
| `F1_FullOnly_NoMul/NoMono8/NoRefinement` | 机制集用的只 F1 消融 |

集成策略（运行前冻结）：F0 族先运行（不变）；失败后运行 F1；F1 训练精确即采用，E5/旧路径不进入（`f1_old_paths_skipped=1`）；否则旧路径在同一 60 s 内继续。

## 7. 不支持（明确）

多绘制层（每个程序一个 `Paint` 层，一种颜色表达式）；F1 内的排序/Pack（F0 Pack 保留）；多色对象/区域对象；对象间包含关系；整数除法与区域相对的重复次数；比包围盒更大的瓦片帧；`Intersection` 作为算子；完整程序的语义偏序；ML/TSL 排序。
