# Stage F1 接入审计（改动前调用链与改动点）

基线：提交 `4a947de7`（F0 final3 源码 + F0 设计文档）。F0 正式批次 `results/stage_f0/f0-20261030-final3`：`F0_Integrated` = `F0_FrozenE51` = 41/400。

## 1. 改动前的调用链（F0）

```
ArcTrainOnly.runStage (stage-d-<Config>)
  -> Front.frontSearch SafeOnline cfg pairs
       ... Size / shape audit (所有配置共有)
       constructGate            -- F0：Pack / Place 族（Construct.Search.searchConstruct）
         Right p (Integrated)   -> 采用，E5/旧路径不进入
       outputBindingGate        -- E5 / E5.1
       sizeFirstPaths -> contentFirstGate -> regionGate   -- 旧路径
  -> Front.runProgram p grid    -- progConstruct 存在时 runConstructProgram 优先
  -> ArcTrainOnly 记录：construct（constructResultJSON）、program_kind
```

## 2. F1 的改动点

| 位置 | 改动 | 关闭时的行为 |
|---|---|---|
| `Construct.Predicate` | 新增 `ModalColour`、`RarestColour`（含求值/成本/文本） | F0 谓词宇宙未加入二者，F0 逐位不变 |
| `Construct.Program` | `Constructor` 新增 `SceneF1`；`runConstructProgram`、`programKind/Family/Text/CostParts/JSON` 增加分支；`runConstructEnv` 对 `SceneF1` 返回 `NotImplemented`（F1 有自己的解释器） | F0 程序从不含 `SceneF1` |
| `Construct.Search` | `ConstructConfig` 末尾新增 `ccF1 :: F1Config`（`constructOff` 中为 `f1Off`） | `f1Off` 时 F1 不运行 |
| `Front` | `Graph.f1Run`（seedGraph 位置构造 +1 个 `Nothing`）；`f1Gate`；F1_Shape 旁路在 `constructGate` 之前；F1 搜索在 F0 失败后、`outputBindingGate` 之前；`fcOnly` 时不进入 E5/旧路径 | `fcMode=F1Off` 时 `f1Gate` 不调用，原调用链不变 |
| `ARC.StageDEvaluate` | 新增 `F1_*` 配置（`F1_Base` = `F0_Integrated`） | 旧配置不变 |
| `ARC.ContentFirstEvaluate` / `ArcTrainOnly` | 记录新增 `f1` 字段（`f1ResultJSON`） | 其余字段不变 |
| `app/Main.hs` | 新命令 `f1-mechanism` | — |
| `latis.cabal` | 注册 4 个新模块与 `f1-tests` | — |

`Front.Program` 记录（13 个位置字段）未改动：F1 程序经 `progConstruct = Just (ConstructProgram (SceneF1 p))` 携带，`runProgram` 已有的分派即可执行。

## 3. 不变性检查（计划，结果见报告）

* `F1_Base` 在同一新二进制中与 F0 冻结记录逐题比较（train_exact 与程序种类）。
* 冻结的 F0 机制集（15 族 × 种子 1–6）在 `F1_Base` 与 `F1_Full` 下的训练/heldout 精确数应与 F0_Integrated 相同。
* 单测：F0 `Place` 与等价 F1 程序的差分；`SceneF1` 经 `runConstructProgram` 分派。
