# TASK-18：主题与专有名词提示

状态：未开始。参考：[正式方案](../development-spec.md) §§4.2.1、11.1、16 A28。

前置／并行条件：集成人契约 commit 已合入；与 TASK-16、TASK-17 并行。

## 文件所有权

- `LiveSubtitle/Features/`
- `LiveSubtitle/Storage/`
- `LiveSubtitle/Speech/`
- `LiveSubtitleTests/Features/`
- `LiveSubtitleTests/Storage/`
- `LiveSubtitleTests/Speech/`

只写以上范围；不修改 Contracts 和 App 装配。

## 接口

- 消费：`AppPreferences.topicHint`、`SessionConfig.topicHint`、`topicHintCharacterLimit`。
- 产出：设置界面单行输入（≤200 字、可一键清空）；偏好存取；Speech 在 SDK 支持时把它作为识别上下文词表。
- 先用本机 iOS 27 SDK 核实 SpeechAnalyzer 的上下文 API（例如 `AnalysisContext.contextualStrings`）是否适用于 SpeechTranscriber；不可用就只做 AI 提示词，并在交接里写明。

## 验收

- [ ] testHintPersistsAndClears：保存后重启仍在，清空后不再发送。
- [ ] testHintLimit200：超过 200 个用户可见字符被拒绝或截断并提示。
- [ ] testHintAppliedNextSession：运行中修改不影响当前会话，下次开始生效。
- [ ] testSpeechContextWhenSupported：SDK 支持时词表传给识别器；不支持时有明确的“未应用”记录，不假装生效。

## 执行步骤

- [ ] 读取 AGENTS.md、project-constraints、architecture 和上述正式方案章节；确认前置契约 commit 已合入。
- [ ] 从同一已冻结契约的 main 创建独立 worktree／分支，记录任务与基线 commit。
- [ ] 对业务逻辑先写上述具名行为测试，运行确认因缺少行为失败。
- [ ] 只在本任务范围实现最小交付，不代写其他任务；公共契约缺口通过交接提出。
- [ ] 完成验收并执行检查：`./scripts/verify.sh`；`./scripts/test.sh '<simulator-UDID>' -only-testing:LiveSubtitleTests`。提交前执行当前全套测试。
- [ ] 完成独立 commit；按 HANDOFF.md 记录命令结果、未验证项和契约请求，由集成人审查合并。

补充：主题提示是非秘密偏好，不进 Keychain；本地翻译模式不使用它发起任何网络请求。

提交建议：`feat(features): 主题与专有名词提示`。验收未通过时保留未完成状态，不把任务清单勾为成功。
