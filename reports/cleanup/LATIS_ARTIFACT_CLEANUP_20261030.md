# 已报告阶段的磁盘清理（2026-10-30）

按用户要求，已删除 **74,281 个文件**，合计 **74.43 GiB**，并移除 **14,452 个空目录**。失败 0，跳过 0。

清理范围仅限本仓库的 `results/` 和 `build/`。只处理已有阶段报告的结果，以及可重建的编译/测试产物；使用逐文件 LiteralPath 删除，未做递归删除。

已保留源码、全部报告、汇总 CSV/JSON、训练数据副本、成功任务记录、结果目录中的冻结二进制和源码快照。`build/cabal-store`、`build/cabal-packages` 也保留。

**最新正式批次 `results/stage_e51/e51-20261030-final2/` 完整保留**：972 份正式记录、984 个索引文件均在，冻结 solver 的 SHA256 未变。

删除内容包括旧阶段失败搜索的逐题原始记录、详细搜索诊断、事件日志、进程输出，以及 build 下的 exe/o/hi 等编译缓存。历史失败原始详情已不完整；旧报告中的全量原始记录重算或日志重建命令不再保证可用。请使用保留的全量汇总，不要将剩余成功记录当作完整实验集重算分母。

| 范围 | 删除文件数 | GiB |
|---|---:|---:|
| stage_d_plus | 10,154 | 23.110 |
| stage_e31 | 10,616 | 17.876 |
| stage_e2_e3 | 9,435 | 14.600 |
| build | 15,131 | 6.970 |
| stage_e51 | 3,174 | 4.814 |
| stage_e01 | 4,747 | 3.173 |
| stage_e5 | 1,785 | 1.793 |
| stage_e4 | 903 | 1.099 |
| content_first | 2,428 | 0.330 |
| stage_b | 3,600 | 0.315 |
| stage_c | 4,745 | 0.221 |
| stage_d | 7,206 | 0.077 |
| trace_io | 357 | 0.049 |

清理计划与逐文件路径：[deletion_plan.json](../../results/cleanup_20261030/deletion_plan.json)。执行结果：[cleanup_result.json](../../results/cleanup_20261030/cleanup_result.json)。保留内容核验：[verification.json](../../results/cleanup_20261030/verification.json)。
