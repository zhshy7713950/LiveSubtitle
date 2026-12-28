# TASK-17：整句才交 AI

状态：未开始。参考：[正式方案](../development-spec.md) §§9.3.2、10.1、16 A27。

前置／并行条件：集成人契约 commit 已合入（`aiProvisionalRequestLimit = 0`）；与 TASK-16、TASK-18 并行。

## 文件所有权

- `LiveSubtitle/Translation/Scheduling/`
- `LiveSubtitle/Presentation/`（仅草稿外观与“本地”标记的显示规则）
- `LiveSubtitleTests/Translation/Scheduling/`
- `LiveSubtitleTests/Presentation/`

只写以上范围。与 TASK-16 同改 Scheduling，需分别提交、由集成人合并并重跑全量测试。

## 接口

- 消费：`CaptionStability`、`TranslationProvider`、RuntimePolicy。
- 产出：AI 模式下 provisional 段只走本地并以“更新中”草稿外观显示；final 后每段最多 1 次 AI 请求并替换草稿；“本地”标记只出现在最终是本地译文的段。

## 验收

- [ ] testProvisionalNeverCallsAI：provisional 段零 AI 请求，先显示本地草稿。
- [ ] testFinalCallsAIOnceAndReplacesDraft：final 后恰好 1 次 AI 请求，译文替换草稿。
- [ ] testLocalBadgeOnlyWhenFinalTextIsLocal：AI 成功的段不显示“本地”；AI 预算耗尽或回退的段显示。
- [ ] testFallbackStillWorksWithFinalOnly：final 请求出现有效超时或服务错误时仍触发回退；旧任务错误和主动取消不触发。

## 执行步骤

- [ ] 读取 AGENTS.md、project-constraints、architecture 和上述正式方案章节；确认前置契约 commit 已合入。
- [ ] 从同一已冻结契约的 main 创建独立 worktree／分支，记录任务与基线 commit。
- [ ] 对业务逻辑先写上述具名行为测试，运行确认因缺少行为失败。
- [ ] 只在本任务范围实现最小交付，不代写其他任务；公共契约缺口通过交接提出。
- [ ] 完成验收并执行检查：`./scripts/verify.sh`；`./scripts/test.sh '<simulator-UDID>' -only-testing:LiveSubtitleTests`。提交前执行当前全套测试。
- [ ] 完成独立 commit；按 HANDOFF.md 记录命令结果、未验证项和契约请求，由集成人审查合并。

补充：不修改分段器阈值（方案 §9.2）；若质量报告显示短段截断是主要错误来源，再另立任务。

提交建议：`feat(scheduling): 整句才交 AI`。验收未通过时保留未完成状态，不把任务清单勾为成功。
