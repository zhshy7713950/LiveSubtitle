# TASK-19：跨 App 兼容矩阵

状态：未开始。参考：[正式方案](../development-spec.md) §§1.1、16 A25、16.2。

前置／并行条件：TASK-13 完成，真实 iOS 27 设备、各类 App 的非敏感素材可用；可与 TASK-14 并行。

## 文件所有权

- `docs/reports/app-compat-report.md`（新建）
- `docs/tasks/handoffs/TASK-19.md`

不改任何源码；发现缺陷时在交接里转交对应任务。

## 接口

- 消费：正式 App、方案 §16.2 矩阵。
- 产出：每个 App 一行记录：App 名称及版本、有效非静音音频、原文、译文、PiP 共存、后台持续 5 分钟，结论只能是 支持／系统限制／失败。

## 验收

- [ ] 覆盖 §16.2 每个类别至少一个 App；DRM 流媒体和通话类按实测记录，不按预期填写。
- [ ] “有 buffer”“有原文”“有译文”“PiP 持续刷新”分别记录，不合并成“能运行”。
- [ ] 对方 App 自带 PiP 的冲突场景（A20）单独记录。
- [ ] 报告不含字幕正文、账号信息或设备标识。

## 执行步骤

- [ ] 读取 AGENTS.md、project-constraints、architecture 和上述正式方案章节；确认前置契约 commit 已合入。
- [ ] 从同一已冻结契约的 main 创建独立 worktree／分支，记录任务与基线 commit。
- [ ] 对业务逻辑先写上述具名行为测试，运行确认因缺少行为失败。
- [ ] 只在本任务范围实现最小交付，不代写其他任务；公共契约缺口通过交接提出。
- [ ] 完成验收并执行检查：`./scripts/verify.sh`；`./scripts/test.sh '<simulator-UDID>' -only-testing:LiveSubtitleTests`。提交前执行当前全套测试。
- [ ] 完成独立 commit；按 HANDOFF.md 记录命令结果、未验证项和契约请求，由集成人审查合并。

补充：没有执行的 App 写 not-run，不写通过；系统限制不尝试绕过。

提交建议：`docs(validation): 跨 App 兼容矩阵`。验收未通过时保留未完成状态，不把任务清单勾为成功。
