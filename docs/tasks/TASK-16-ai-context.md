# TASK-16：AI 有界上下文与新提示词

状态：未开始。参考：[正式方案](../development-spec.md) §§9.3.1、11.1、16 A26。

前置／并行条件：集成人契约 commit 已合入；与 TASK-17、TASK-18 并行。

**契约前置（集成人先提交一个契约 commit，供 TASK-16/17/18 共用）**：`TranslationJob.context: [TranslationContextEntry]`（`sourceText`、`translatedText: String?`）；`TranslationJob.topicHint: String?`；`SessionConfig.topicHint`；`AppPreferences.topicHint`（Codable 用 `decodeIfPresent` 兼容旧数据）；RuntimePolicy 新增 `aiContextSegmentLimit = 3`、`aiContextCharacterLimit = 600`、`aiContextSilenceReset = .seconds(5)`、`topicHintCharacterLimit = 200`，并把 `aiProvisionalRequestLimit` 改为 0。

## 文件所有权

- `LiveSubtitle/Translation/Scheduling/`
- `LiveSubtitle/Translation/Cloud/`
- `LiveSubtitleTests/Translation/Scheduling/`
- `LiveSubtitleTests/Translation/Cloud/`

只写以上范围；不修改 Contracts、Config、工程。需要的契约字段见上，缺口通过交接提出。

## 接口

- 消费：契约 commit 中新增的 `TranslationJob.context`、`topicHint` 与 RuntimePolicy 参数。
- Scheduling 产出：创建 AI job 时冻结上下文快照；上下文环形缓冲由 Scheduling 持有，按 identity 隔离。
- Cloud 产出：请求体 user 内容按 `<glossary>`、`<context>`、`<current>` 组织，system 使用方案 §11.1 的新提示词；只读 job 内快照，不读全局状态。

## 验收

- [ ] testContextBoundedBySegmentsAndCharacters：最多 3 段、合计 600 用户可见字符，超出先丢最旧。
- [ ] testContextResetsOnSilenceDiscontinuityAndEpoch：静音超过 5 秒、discontinuity、engineEpoch／cloudConfigRevision 变化、停止后均清空。
- [ ] testContextUsesOnlyFinalAIText：只含 final 段；译文只用 AI 定稿，不用本地译文。
- [ ] testPromptPlacesContextAndHintInUserOnly：上下文与主题提示只出现在 user，不进 system；仍只发 model/messages/stream。
- [ ] testNoContextTagsWhenEmpty：没有上下文或主题时省略对应标签。
- [ ] 同步更新既有 testRequestContract 的期望，不放宽其他断言。

## 执行步骤

- [ ] 读取 AGENTS.md、project-constraints、architecture 和上述正式方案章节；确认前置契约 commit 已合入。
- [ ] 从同一已冻结契约的 main 创建独立 worktree／分支，记录任务与基线 commit。
- [ ] 对业务逻辑先写上述具名行为测试，运行确认因缺少行为失败。
- [ ] 只在本任务范围实现最小交付，不代写其他任务；公共契约缺口通过交接提出。
- [ ] 完成验收并执行检查：`./scripts/verify.sh`；`./scripts/test.sh '<simulator-UDID>' -only-testing:LiveSubtitleTests`。提交前执行当前全套测试。
- [ ] 完成独立 commit；按 HANDOFF.md 记录命令结果、未验证项和契约请求，由集成人审查合并。

补充：不新增落盘或日志；上下文随段淘汰（`retainOnly`）。固定响应测试不默认消耗 API 额度。

提交建议：`feat(cloud): AI 有界上下文与提示词`。验收未通过时保留未完成状态，不把任务清单勾为成功。
