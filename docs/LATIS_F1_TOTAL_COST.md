# F1：多解释与总成本搜索

本轮提供 opt-in 配置 `F1_TotalCostOnly` / `f1TotalCostCfg`。已有 `F1_Full`、`F1_FullOnly` 等配置仍使用历史调度器，既有实验文件不修改。本轮不声称跨 F0/F1/E5/旧引擎的全局最优，也不声称 ARC 泛化或耗时改善。

## 表示与解释

新模式不按训练值删除集合、唯一对象、整数或 Shape 表达式。形状库只去除完全相同的结构；不同结构保存自己的推导，组合直接引用不可变的子表达式，观察桶共享求值向量。没有添加固定 semantic-alias cap。`observational_aliases_retained` 记录已保留的额外观察等价代表，`oe_merged` 在新模式为 0。

这不是完整 e-graph，也未导出通用 VSA 序列化协议。它是在现有 typed bank 上保存共享的构造推导，并由惰性成本层逐步展开组合。

新增可执行的 `ExplicitInterp` 策略：

* `BBoxDifference`：将对象解释为包围盒减去补集，提供 Minuend/Subtrahend。
* `SmallestLeftFactor` / `LargestLeftFactor`：在合法非平凡 Kronecker 分解中，按左因子的 `(面积, 宽, 高)` 选择最小/最大分解，提供 LeftFactor/RightFactor。

同一个对象和策略的两个投影始终来自同一个分解。策略写入程序 JSON 的 `interpretation_policy`；运行时仅使用输入，不保存训练例编号或 AST 列表下标。不存在满足策略的分解时执行失败。旧 `Interp` 的“所有最简 AST 节点一致，否则歧义”语义保留。

这里只提供上述三个明确的策略，不枚举所有非最简 AST，也未实现任意结构约束的解释策略合成。Shape 归纳仍使用原先的叶数、工作量和并列数限制。

## 目标与计费

`C(H) = description_cost + structural_penalty`。

`description_cost` 是 `f1Cost` 的共享单位节点编码。显式解释被编码为一个可共享的 `Explain(policy, object)` 子项，各节点观察引用它。`structural_penalty` 保留既有“训练绑定上解释叶数的最大值”定义；同一对象及显式策略只计一次，不能因为同时访问左右因子而收费两遍。旧节点引用仍使用原计费以保持历史模式。

这个目标是共享描述成本加结构正则项，不冒充严格的比特级 MDL。JSON 同时报告两部分和总成本，原 `cost_program_shared` / `cost_shape` 键保留。

## 调度与下界

队列有两类工作：

1. `(骨架, 下一形状层)` 生成器：键为该层及所有后续层的完成成本下界。
2. 已生成的完整候选：键为精确 `C(H)`。

只有完整候选的成本不大于所有生成器的下界时，才检查该候选。完整候选检查按实际总成本非递减；生成器的下界不是最终得分。

共享编码满足：`sharedCost(T) = 1 + Σ arity(n)`，其中求和遍历不同的非叶子子项。生成器下界为：

`形状层成本 + 骨架中绝不可能出现在 ShapeE 内的不同非叶子节点的 arity 总和`。

Scene、Pos、Blank、With/MapEach、颜色与位置访问节点不会与 ShapeE 中的节点共享；对象、集合和整数可能共享，故不额外收费。形状层已包含解释惩罚。这个下界允许骨架与形状共享对象/选择器，并由独立小语法测试验证。扩充 ShapeE 语法或改变编码时，必须重新检查排他节点集合。

组合的共享成本严格大于每个操作数的成本，因此形状层可完整定稿后再展开父层。新模式保留训练上看起来冗余的 Union/Diff/Mul、空结果和重复 FrameOf。AsInput 下不再对中间形状做包围盒尺寸剪枝：Diff 后可能变小；完整程序仍严格检查越界。

找到成本 U 的解后，继续处理全部下界 ≤ U 的工作。frontier 为空，或最小下界 > U，且没有任何截断，才标记最优。`fcAlternatives` 仅限制展示的解数（至少保留最优解），不终止搜索；省略数在 `fits_omitted_from_display` 中记录。

## 保证范围与截断

最优性仅针对声明的生成宇宙：

* 自动生成的合法视图、谓词；唯一对象前 12 个；按成本生成的前 `fcMaxScopes` 个作用域。
* 整数原子使用前 3 个非空集合，SetMask 使用前 12 个，PartMask 使用前 4 个；其他原子和位置按 F1 的生成规则。
* Union/Diff 操作数具有相同 ShapeKind 和逐绑定帧签名；Mul 的帧不超过 30。
* 形状共享成本加解释惩罚 ≤ `fcMaxShapeCost`；单 Paint 层；原有类型/激活约束。

这些前缀是显式的语法边界，不是“已搜索全部 F1 DSL”的证明。`searchF1WithUniverse` 可指定有限的作用域及原子集合，供小规模独立穷举和诊断使用；不提供参考解程序。

结果分开报告拟合与搜索状态：

| 字段 | 含义 |
|---|---|
| `status=F1TrainExact` | 当前程序在训练上逐格精确 |
| `search_status=OptimalInDeclaredUniverse` | 没有截断，已排除所有更便宜的完成 |
| `search_status=Exhausted` | 有界宇宙耗尽，未找到解 |
| `search_status=Truncated` | 工作、检查、验证或 bank/组合预算截断，可能已有精确解 |
| `frontier_lower_bound` | 覆盖尚未检查候选与尚未展开层的下界；bank 丢失分支时为 null |
| `cost_gap` | 有效下界下的成本差；证明最优时为 0，否则可能为 null |

任何 bank 截断都会取消最优性声明，即使被截断部分可能并不影响当前解。这是保守的证书策略。此版没有磁盘续搜/跨进程恢复；搜索内未展开层保持在 frontier。

## 验证与运行

```powershell
python scripts/check_f1_total_cost.py
```

该命令构建并运行原 F1 测试与新成本测试，将日志、JSON 重放样例、源码哈希和验证汇总保存到 `results/f1_total_cost/validation/`。独立 Python 解释器重放导出程序及对象逆序执行，并拒绝未知解释策略。小语法 oracle 通过闭包枚举语法，再用完整解释器验证，独立于 bank、队列和输出剪枝；比较最小成本和所有同成本程序。

2026-11-02 本地验证：原有 34 项测试通过；新增 14 项测试通过；18 个导出程序通过独立 Python 重放及逆序重放；5 个有限语法任务的最小成本与全部并列解和穷举 oracle 一致。证据在上述目录的 `summary.json`、`replay_fixtures.json` 和测试日志中。

使用主程序：

```powershell
build/latis-f1-totalcost.exe arc-train-only-stage --stage stage-d-F1_TotalCostOnly --task TRAIN_ONLY.json --out results/f1_total_cost/single --timeout-ms 60000
```

主程序的构建方式与现有 F1 相同；本轮构建产物另存为 `build/latis-f1-totalcost.exe`。新的配置不加入原冻结 FORMAL 默认矩阵，可通过 `run_stage_f1.py --configs` 显式选择。

保留更多解释可能更早遇到组合或内存预算。当前验收关注代价顺序与证书正确性；未运行 Full400，也未将这次改造解释为已测得的搜索加速。

## 关系指称接入（2026-11-03）

配置 `F1_RelationalOnly` / `f1ReferentCfg` 在总成本搜索中启用显式对象参数查询 `ORelated role anchor`。方向角色包括 `RightMate`、`LeftMate`、`AboveMate`、`BelowMate`，要求同色、方向上的包围盒严格分离、垂直于该方向的投影相交。`SmallestContainer` 选择严格包含 anchor 包围盒、且包围盒面积最小的对象。这里的包含指包围盒包含。

查询在 anchor 自己的视图内执行，并排除 anchor 本身。方向角色必须恰好有一个候选。包含者允许多个候选，但最小面积必须唯一。缺失、并列或无绑定参数均返回错误。解释器支持嵌套查询，自动搜索的有限语法生成一层 `ORelated role OVar`。

返回值沿用类型化 `ObjE`，局部掩码的帧为 `KObj reference`。JSON 记录显式 anchor、角色、`cardinality=Unique` 和 `frame=SelectedObjectBBox`。对象、形状、颜色、坐标及解释节点都通过同一个输入环境读取缓存的查询结果。缓存以当前输入的视图、角色、对象身份为键，其生命周期为一次输入环境。

搜索首先在所有训练输入与当前作用域绑定上检查查询的定义域和唯一性。通过后，生成对应的局部/画布掩码、差集解释节点、颜色和位置表达式。现有帧签名索引、画布必要条件、输出必画像素覆盖与完整渲染验证继续约束这些候选。JSON 的 `relational_queries_offered` 与 `relational_queries_rejected_on_inputs` 分别记录作用域级查询数和输入预检查拒绝数。这个统计依据输入适用性，不把训练一致解释为跨输入语义证明。

实现复用了 F1 对象表达式和已有解释策略。Stage B 的标量 Referent 图尚未迁移到该接口；通用集合返回查询、关系谓词合成、跨任务自动抽取查询定义仍需后续实现。

验证命令为 `python scripts/check_f1_total_cost.py --referents --out results/f1_referents/validation`。它运行原有 34 项 F1 测试、14 项总成本测试和 13 项关系指称测试，独立 Python 解释器额外重放 4 个关系程序并检查对象逆序。正常 CLI 接入测试找到 `ObjMask(RightMate(x))` 程序，成本 15，并在声明宇宙内证明最优。测试输出位于 `results/f1_referents/`。

单题入口如下。

```powershell
build/latis-f1-referents.exe arc-train-only-stage --stage stage-d-F1_RelationalOnly --task TRAIN_ONLY.json --out results/f1_referents/single --timeout-ms 15000
```

## 后续扩展

观测等价类、几何变换代数、多层场景和泛化选择是在本模式之上的 opt-in 扩展，见 `docs/LATIS_F1_NEXT.md`。本文描述的 `f1TotalCostCfg` / `f1ReferentCfg` 行为和声明 universe 不因这些扩展而改变。
