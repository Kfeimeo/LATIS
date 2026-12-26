# F1 扩展：观测等价类、几何变换代数、多层场景、泛化选择

本文说明四项 opt-in 扩展的语义、保证范围和已知限制。所有新行为都由 `F1Config` 的新字段打开；`f1Off`、`f1ConstructCfg`、`f1FullCfg`、`f1TotalCostCfg`、`f1ReferentCfg` 的行为不变，既有实验文件不修改。

**本轮只实现代码并跑了单元/机制测试，没有跑 ARC 实验。** 下文任何关于“能多解多少任务”的说法都不成立，需求里引用的统计（400 题里前四个集合的 mask 数、18 题整图几何、32 题单层颜色必要条件不满足）没有在本轮复测。

## 开关一览

| 字段 | 默认 | 含义 |
| --- | --- | --- |
| `fcGeometry` | `False` | `Transform(D4)` / `Translate` / `Concat` / `Intersect` 形状算子 |
| `fcClasses` | `False` | 观测等价类（仅总成本模式）：类优先的前缀、按类共享求值与目标检查 |
| `fcClassMembers` | `1` | `1`：槽位数与冻结前缀相同，类优先轮转；`m>1`：前 n 个类各保留至多 m 个结构解释 |
| `fcLayers` | `1` | `2`：单层无解时做残差驱动的两层搜索 |
| `fcLayerBranches` / `fcLayerPartials` | `6` / `48` | 继续搜索第二层的第一层解释类数 / 收集的第一层部分解数 |
| `fcCostSlack` | `0` | 总成本模式在 `最优 + slack` 的成本窗口内继续搜索，为选择保留候选 |
| `fcSelect` / `fcSelectLoo` | `False` | F1 gate 用 `F1Select` 对保留候选重排 /（另加）留一验证 |

预置配置：`f1GeometryCfg`、`f1ClassCfg`、`f1LayeredCfg`（各开一项，基于 `f1ReferentCfg`）和 `f1NextCfg`（四项全开）。`StageDEvaluate` 里对应 `F1_GeometryOnly`、`F1_ClassesOnly`、`F1_LayeredOnly`、`F1_SlackOnly`、`F1_NextOnly`，都不属于任何冻结矩阵。

## 1. 观测等价类（`fcClasses`）

总成本模式为了保住“共享子表达式计费”的精确性，不按观测值删除别名：同一个值的不同结构在不同上下文里成本不同（与骨架或另一操作数共享子项时更便宜），所以不存在只看类就能安全丢弃的结构。这一点没有改变。改变的是别名花掉的工作：

* **类**：同一 bank 内 `(ShapeKind, 各训练例各绑定的值向量)` 相同的表达式属于同一类，`Entry.enClass` 记录类号。每个结构仍有自己的条目、成本和推导。
* **组合只求值一次**：`(算子, 左类, 右类)` 的值、帧合法性结论缓存在 `bkComboMemo`。同一对类的其他结构组合直接取缓存，只做各自的成本计算。工作量只在缓存未命中时计入。
* **目标只检查一次**：`(目标, 类)` 是否满足缓存在 `bkSat`，自顶向下的目标查询和回填检查都走它。
* **类优先的有界前缀**：`SetMask`（12 槽）、`PartMask`（4 槽）、整数用集合（3 槽）、唯一对象（12 槽）、作用域（`fcMaxScopes`）原来按枚举顺序截取，现在先给每个观测类一个槽，再轮转补第二个解释。键分别是：各训练例的像素并集、`(对象数, 颜色数)`、被选对象的像素、各绑定的像素与连通性。

结果里 `frClassEvals` / `frClassHits` 报告类级求值与复用次数；`frClassPrefix` 报告每个前缀覆盖的 `(类数, 结构数)`，并同时给出冻结的位置前缀（`*_frozen_prefix`）覆盖的类数，便于直接对比“前四个集合只有 1–3 个不同 mask”这类情况。

**保证范围。** 固定 universe 下（`searchF1WithUniverse`），开/关 `fcClasses` 得到相同的 fits、成本和最优证书（有测试）。自动 universe 下，类优先前缀选出的是**另一个同样大小的声明 universe**，最优证书针对这个 universe，不能与冻结前缀的结果逐项对比成本。

**不是什么。** 这不是完整 e-graph / VSA：bank 里仍是每个结构一个条目，`fcBankBudget` 仍按结构计数，组合枚举仍按结构展开（展开的只是成本计算）。“类内只保留代表元、根部再惰性展开别名”会破坏精确最优证书（被推迟的别名在更大的形状里可能因共享而更便宜），本轮没有做。

## 2. 几何变换代数（`fcGeometry`）

语言（`F1Lang`，版本 `F1-lang-v2`）新增：

```
ShapeE ::= ... | Transform D4 ShapeE | Translate IntE IntE ShapeE
              | Concat Axis ShapeE ShapeE | Intersect ShapeE ShapeE
IntE   ::= ... | Neg IntE
D4     ::= Id | FlipX | FlipY | Rot180 | Transpose | Rot90 | Rot270 | AntiTranspose
```

* `Transform d A`：`d` 作用于 A 的帧和格点；四分之一转和两种转置交换帧的宽高，结果的 kind 变为 `KFree`，镜像与半转保持 kind。`Rot90` 为顺时针。
* `Translate dx dy A`：在同一帧内平移；任何格点移出帧是 `LayoutError`（不截断、不回绕）。需求里的 `VecE` 以两个 `IntE` 实现。
* `Concat ax A B`：沿轴拼接帧，另一方向的尺寸必须相等，总尺寸不超过 30。n 元列表写成右结合的二元嵌套。
* `Intersect A B`：同帧求交。

成本树标签为 `Transform<元素>`、`Translate`、`Concat<轴>`、`Intersect`、`Neg`，与原有节点一样单位计费并共享子项，所以 `Concat(A, FlipX(A))` 为 `cost(A) + 3`。`completionLowerBound` 使用的骨架专属标签集合不含这些新标签，下界仍可采纳。

**范式（`shapeNormalTop` / `normalizeShape`）。** 搜索只生成范式，用的都是精确恒等式：`Transform Id A = A`；嵌套 Transform 按群乘法合并（`Rot90∘Rot90 = Rot180`、`FlipX∘FlipX = Id`）；`T(FrameOf A) = FrameOf(T A)`；`T(Rect w h)` 与 `T(Diag n dir)` 化回原子；`op (T A) (T B) = T (op A B)` 对 Union / Diff / Intersect / Mul 提取公共变换；Intersect 的交换与幂等；同轴 Concat 右结合；Translate 的零向量与嵌套。Transform 没有推过 Concat 和 Translate（会交换操作数或改变向量，留作以后）。

**搜索。** 自底向上（成本 ≤ 4 的子 bank）枚举一元 Transform、同帧 Intersect、两轴两序的 Concat、对 `KCanvas` 形状的 Translate；自顶向下对目标做逆推：

* Transform：目标帧精确时，操作数的 required / forbidden 是目标在 `d⁻¹` 下的原像；否则只传递（可能交换过的）帧约束，靠构造后的整体检查保证正确。操作数目标带 `tcNoTransform`，不再向下尝试 Transform。四分之一转不能满足非 `KFree` 的 kind 要求。
* Intersect：两个操作数都必须包含 required。
* Concat：左操作数不得落入 forbidden；选定左操作数后，目标在其范围内的 required 必须已被覆盖，剩余部分平移回原点成为右操作数的目标，帧由剩余尺寸确定。
* Translate：目标按每个绑定的向量平移回去。向量取自声明的小集合：四个单位步，以及（有绑定对象时）`±Width(x)`、`±Height(x)`。

每个候选最终都用目标本身检查，所以逆推只影响剪枝强度，不影响正确性。

## 3. 多层场景（`fcLayers = 2`）

```
F1Scene = { canvas, base, layers = [Paint scope ShapeE ColE (CoordE, CoordE)] }
```

* **语义**：各层在同一画布和底色上绘制。本版本层是**无序**的：任何格点被两次绘制且颜色不同都是 `RenderError`（层内两个绑定之间、两层之间一视同仁），同色重叠允许。因此交换层序不改变结果。单层场景与原 `F1Program` 走同一个解释器，输出、成本、文本完全相同。
* **成本**：各层的 scope / shape / colour / position 直接挂在 `Scene` 节点下（不加包装节点），跨层共享子项，所以选择器和形状定义可以共用而只付引用成本。
* **搜索（`searchF1Layered`）**：先跑单层搜索，有解就返回它。否则
  1. 第一层：用同一套骨架/形状机制搜索“部分解”——只要求覆盖输出中**属于本层绘制颜色**的 required 格点，且绘制的每个格点都与输出一致；
  2. 按“在各训练例上实际绘制的格点”把部分解分组，每组取成本最低的结构，按成本取前 `fcLayerBranches` 组；
  3. 对每组，在相同画布和底色下搜索第二层，required 为去掉第一层已解释格点后的残差；
  4. 两层场景用场景解释器在每个训练输入上联合验证；总成本 = 场景共享成本 + 两层的解释惩罚。
* **状态**：`frSearchStatus = "LayeredResidualHeuristic"`，`frOptimal = False`，不提供成本最优证书。工作预算在单层、第一层、各第二层之间按份额划分。结果通过 `frScene` / `frSceneFits` 返回，`Program.SceneF1Layers` 和 F1 gate 负责执行。

**限制。** 至多两层；第一层必须解释完它自己颜色的全部格点，所以“两层同色、各画一部分”的分解搜不到；不允许异色覆盖，所以“先画大块再被小块盖住”表达不了；只在单层无解或截断时才尝试，不会用两层去替换一个更贵的单层解。

## 4. 泛化偏好与候选选择（`F1Select`）

搜索仍按 `C(H)` 排序；选择模块在**多个训练精确的候选**之间用成本看不到的证据重排。候选来自 `frFits` 和 `frSceneFits`；`fcCostSlack` 让总成本搜索在 `最优 + slack` 的窗口内继续，证书不变（下界需超过 `最优 + slack ≥ 最优`）。

特征（`candidateFeatures`，全部随决策一起输出）：

| 维度 | 特征 |
| --- | --- |
| 程序描述成本 | `cfCost` |
| 输入适用条件 | 查询输入上是否可执行；从语法读出的条件列表，其中约束尺寸的计入 `cfSizeConditions`（画布可 n 等分、取中心需奇数、拼接的另一方向等长等） |
| 参数依赖 | `cfLiteralInts`（绝对值 ≥ 2 的数字常数与 Part 划分）、`cfCoincidentLiterals`（在每个训练绑定上都等于被绑定对象宽或高的常数）、`cfDerivedVarying` / `cfDerivedConstant`（输入派生参数在训练绑定上是否真的变化） |
| 训练样本间结构一致性 | `cfUnsupportedOps`（在任何训练绑定上都不改变值的算子）、`cfUnevenOps`（只在部分训练例上起作用）、`cfVacuousLayers` |
| 不同解释的预测一致性 | 按查询输入上的预测输出分组；组的票数是组内**不同结构族**的个数 |
| 留一训练验证 | `leaveOneOut`：每折在其余样本上重新搜索，记录该折选出的程序是否预测被留出的样本，以及每个候选在多少折里仍被保留 |

* **结构族（`familyOf`）**：抹去背景/连通性视图假设、节点解释标志，并做几何范式归一和层排序。只在这些假设上不同的程序算同一族，只投一票——这是对“结构相近的程序重复投票”的控制。常数、算子、选择器、颜色、位置属于族。
* **排序**是字典序：查询输入上的执行错误数 → 留一支持度 → 预测组的族票数 → 惩罚后成本 → 成本 → 搜索顺序。惩罚后成本 = `C(H)` + 各特征计数 × `SelectWeights`。
* **权重是声明的先验（`defaultSelectWeights`），没有在任何数据上拟合或调过。** 是否合适需要实验判断。
* **查询输入只读输入**，不读任何查询输出。F1 gate（`fcSelect`）拿不到查询输入，只用训练证据（惩罚后成本，加可选的留一）；按预测分组投票需要调用方把查询输入传给 `selectF1`。
* `selectionJSON` / `looJSON` 输出完整排序、分组和特征。

## 验证

* `test/F1NextMain.hs`（cabal `f1-next-tests`）：D4 群律与打包表示、解释器语义、范式保持指称、逆推约束、整图镜像与 2×2 镜像平铺的搜索、类共享的等价性、两层场景与残差搜索、选择特征/分组/留一/成本窗口。这些是小型手写任务上的机制检查，不是评测。
* `scripts/check_f1_next.py`：构建并运行上述测试，导出回放用例（场景 JSON、输入、Haskell 的输出或错误），再用 `scripts/verify_stage_f1.py` 的独立 Python 解释器回放并比较。该解释器已扩展支持新算子、`Neg` 和多层场景；D4 的坐标表在 Python 里独立写了一份。
* 既有 `f1-tests` / `f1-cost-tests` / `f1-referent-tests` 不变并通过。唯一的测试文件改动是 `test/F1Main.hs` 里按位置构造的 `TaskConstraint` 多了新字段 `tcNoTransform`（`False`）。

```
ghc -O1 -isrc -itest -XGHC2021 -o f1-next-tests test/F1NextMain.hs && ./f1-next-tests
python3 scripts/check_f1_next.py --out results/f1-next-check
```

## 尚未做的

* 没有在 ARC 训练集上运行任何新配置；新开关对求解数、工作量、留出准确率的影响未知。
* 没有测量类共享节省的实际工作量，也没有测量类优先前缀在 400 题上多覆盖多少类。
* 两层搜索的预算份额、`fcLayerBranches`、选择权重都是未经实验的初始值。
* `scripts/check_f1_total_cost.py` 的既有流程未针对新配置扩展。
