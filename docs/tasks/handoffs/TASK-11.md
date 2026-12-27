# TASK-11 交接

- 基线 commit：`cb1cd6580350b0d8960aa1963410e04461732864`（`origin/main`）。
- 任务分支 / commit：`worktree-task-11-presentation`；实现、测试与本交接见本交接所属提交及后续审查修正提交。
- 前置报告：`docs/reports/g0-device-report.md` 仍标记 G0 未完成；本任务按明确指派使用固定 Contracts 和任务内 doubles 独立实现，不据此宣称完整链路或真机能力通过。
- 状态：待审查。

## 改动

- `LiveSubtitle/Presentation/SubtitleLayout.swift`：CoreText 按实际尺寸换行；译文突出、双语保留次要原文、仅译文不显示原文。空间不足优先保留最新段，不为塞入旧段无限缩字；覆盖中文长句、组合 emoji、显式换行和零尺寸。
- `SubtitleRenderer.swift`：实现 `@MainActor SubtitleRenderer: SubtitleRendering`。显示段数、样式和 PiP 尺寸变化只重排当前快照；最多 10 fps，待绘工作只有最新快照，未变化内容及重复快照约 1 秒心跳，视频 PTS 严格单调。renderer 由 PiP 绑定活动 sessionID，停止后或新会话中的迟到旧快照直接拒收。clear 取消旧工作并串行 flush；渲染失败显式上报，心跳不强持有 renderer。
- 生产帧使用自有 BGRA pixel buffer；Sendable 布局输入由单个 actor 构建器串行完成 CoreText 布局和像素／sample 创建，再将 `CMReadySampleBuffer` 交给 MainActor 的 iOS 27 Receiver `enqueueImmediately`。计算期间的新快照只保留最新一份，旧计算按 workID 丢弃。没有 `@unchecked Sendable`、媒体落盘或旧 enqueue 样板。
- Receiver 仅在首帧或 flush 后恢复时建立一次时间轴，后续帧不再把 synchronizer 时间重设为零。
- `PiPCoordinator.swift`：实现 `@MainActor PiPCoordinator: PiPControlling`。分别检查 supported／possible，处理异步启动失败、显式关闭、恢复界面、同会话重新启动和系统替换；旧 adapter 回调按对象及 generation 隔离，错误 sessionID 的 stop 不影响新会话。
- AVKit 适配器实现完整 sample-buffer playback delegate，使用 `isPictureInPictureSuspended` 及 stopped 回调识别替换；render-size 回调只更新布局。失败、关闭和替换均停止 PiP 并清理字幕帧，由既有 Session 消费事件结束采集和翻译。
- `LiveSubtitleTests/Presentation/`：五项任务卡具名验收及十一项边界检查，共 16 项同源行为测试；fake clock 不做真实等待，系统 adapter、帧输出与串行构建器 doubles 均在本任务测试目录。

## 类型与装配

- `SubtitleRenderer()`：MainActor 生产构造；`renderer.displayLayer` 是交给 PiP 的同一显示层。TASK-13 将 renderer 同时作为 `SubtitleRendering` 和 PiP 构造依赖。
- `PiPCoordinator(renderer: SubtitleRenderer)`：MainActor 生产构造，内部连接 renderer 的失败回调和 displayLayer。
- `SubtitleRenderer(output:clock:builder:renderSize:)`、`PiPCoordinator(renderer:systemFactory:)` 为模块内部测试注入点，不要求 TASK-13 使用。
- `activate(sessionID:)`／`deactivate(sessionID:)` 由 PiPCoordinator 绑定和解绑当前会话；`updateRenderSize(_:)` 由系统适配器调用；`waitForClear()` 用于 PiP stop 等待串行清理。公共 Contracts 无变化。

## 流、上限与取消

- 渲染只有一个待绘 snapshot 和一个可取消调度任务；新快照覆盖旧待绘工作，不按中间版本排队视频帧。布局和像素由单个 actor 构建器串行执行，计算中到达的新输入不会启动额外构建器。新内容在旧 flush 完成后才能入队，避免清帧串代。
- PiP 事件内部队列最多 16 项，AsyncStream 显式使用 `.bufferingOldest(1)`；yield dropped 时保留原事件并重试。同类非终态回调合并，队列饱和时优先交付终态；terminal 事件在剩余事件排空后结束流，主动 stop 立即失效并结束。
- renderer／PiP adapter／事件输出回调均避免强引用循环；旧 session 停止和晚到回调不能关闭新 output。
- 字幕文字仅用于内存布局和像素帧；没有正文日志、网络、历史、导出或持久化。

## 验证

| 命令或设备步骤 | 环境 / 用例数 | 结果 | 未通过原因 |
| --- | --- | --- | --- |
| 修改前 `./scripts/verify.sh` | 基线 `cb1cd65` | 退出码 0 | 仅基线编译检查 |
| TASK-11 RED→GREEN | Swift 6 完整并发、warnings-as-errors | 布局、renderer、PiP 分别因缺少实现失败；审查新增时间轴、重复快照、旧会话准入和串行构建器用例也先失败后通过；iOS sample 隔离和 NSObject 初始化编译错误修正后通过 | 保留红绿证据 |
| `TASK11_HOST_CHECK` 同源行为检查 | 16 项 | 全部通过；另连续 100 轮全部通过 | 不执行真实 AVKit／设备行为 |
| 同一 host checks，`-sanitize=address` | 16 项 | 全部通过，退出码 0 | 不包含真实媒体对象 |
| 同一 host checks，`-sanitize=thread` | 16 项 | 全部通过，退出码 0 | 不包含真实媒体对象 |
| 既有 TASK-04／06／10 host checks | 21 + 28 + 16 项 | 全部通过；TASK-04 在一次并行负载运行中出现 consumerCancellation 失败，随后单独复跑及连续 20 轮均通过 | 未修改该模块，保留此次波动记录 |
| 既有 G0 host checks | 13 项 | 全部通过 | 不替代 G0 真机链路 |
| 最终 `./scripts/verify.sh` | Xcode / SDK 27.2 | 退出码 0；文档、plist、iOS Debug、Release、generic simulator App 与测试 bundle 编译通过 | 不执行行为测试 |
| `./scripts/test.sh '<simulator-UDID>' -only-testing:LiveSubtitleTests` | `simctl list devices available` 为空 | 未执行 | 无可用 iOS 27 模拟器；不以测试 bundle 编译代替测试执行 |
| 真机 `xcodebuild ... test -only-testing:` 两个 Presentation 套件 | iOS 27.2 / Xcode 27.2；2 suites／16 tests | 16 项实际执行通过，0 跳过 | 测试 target 行为证据，不等同真实 PiP 界面验收 |
| 真机 `xcodebuild ... -parallel-testing-enabled NO -only-testing:LiveSubtitleTests test` | 同一设备；20 suites／161 tests | 161 项实际执行通过，0 失败、0 跳过 | 默认并行下 Cloud `testProvisionalThrottle` 曾失败，单项及禁用并行后的全量均通过 |
| 任务卡逐项验收 | 固定 snapshot、fake clock、系统 doubles 及真机测试 target | 五项具名验收均有主机及真机行为证据，另有十一项边界回归 | 真实设备 PiP 界面与 Chrome 链路未验证 |

主机复现命令：

```sh
swiftc -swift-version 6 -strict-concurrency=complete -warnings-as-errors \
  -module-cache-path build/task11/module-cache -D TASK11_HOST_CHECK \
  LiveSubtitle/Contracts/Models/*.swift LiveSubtitle/Contracts/Ports/*.swift \
  LiveSubtitle/Contracts/RuntimePolicy.swift LiveSubtitle/Presentation/*.swift \
  LiveSubtitleTests/Presentation/*.swift -o build/task11/task11-host-checks
./build/task11/task11-host-checks
```

## 独立审查与修复

- fresh reviewer 初审为 No：1 项 Critical 为每帧重设 synchronizer 时间轴；3 项 Important 为重复快照持续重绘、旧会话快照缺少准入、布局／像素同步占用 MainActor。四项均新增失败测试后修复，最终 16 项同源检查、100 轮重复运行、ASan／TSan、完整工程检查及真机 161 项测试通过。
- 暂缓 Minor：慢消费者下 PiP 事件输出会以 `Task.yield` 重试 dropped，内存有界但可能产生调度轮询；后续应改为消费进展显式唤醒。
- 暂缓 Minor：空间严重不足且带状态行时，partial group 的 8 点组间距可能侵入状态行或底部留白；需补短高度布局用例并统一 fitting／positioning 高度计算。
- 设备判断：保留 supported／possible 一次性前置检查，若真机证明 possible 依赖首帧，可能导致启动失败，需在 TASK-14 调整为观察或等待机制。
- 设备判断：恢复请求目前立即 `completion(true)`，若 TASK-13 还需要额外 UI 恢复工作，可能过早完成系统握手，需在联调时核对。
- 设备判断：replaced 同时依赖 suspended KVO 和 didStop 时的状态；若真实回调时序不同，可能误分类关闭／替换，必须保留真机验收。

## 契约请求

- 无。未修改 Contracts、Config、App 装配、工程、scheme、脚本或其他任务实现。

## 未验证与已知问题

- G0 仍未完成；未验证真实 iPhone 上 PiP 启动、恢复、替换、拖动、缩放、Chrome 播放器冲突、后台持续显示或完整停止链路。`isPictureInPictureSuspended` 的真实系统时序必须由 TASK-14 核对。
- 没有模拟器测试 target 执行证据；已有真机 20 suites／161 tests 全部通过的测试 target 证据。真实 Receiver／AVKit 界面、Chrome 采音和完整 G0 仍只有 SDK 编译及固定输入测试证据，未做人工场景验收。
- 默认并行的全量真机运行中，既有 Cloud `testProvisionalThrottle` 出现两次 `throttling dropped final completion`，单独复跑及 Cloud 主机测试通过；使用 `-parallel-testing-enabled NO` 后全量 161 项通过。该跨 suite 并行波动未在本任务修改，集成人后续应核查测试隔离。
- TASK-13 需在 start 抛出或收到 failed／closed／replaced 时沿用 Session 停止协议；恢复界面后再次离开 App 时，可对同一 sessionID 调用 start，保留当前字幕并更换旧 PiP adapter。
- 不把本任务的固定输入、编译和 sanitizer 结果写成 Chrome、双 PiP 或十五分钟后台能力通过。

---

# TASK-11 A+B 固定主译文与灰色草稿修订交接

- 基线 commit：`4293ea5`（`main`）。
- 任务分支 / commit：`codex/pip-focus-ab`；实现提交 `8054de0`，本交接随该分支后续交接提交。
- 前置报告：本文件上方原 TASK-11 交接；G0 仍未完成，本轮不以安装、启动或模拟器结果替代真机 PiP 验收。
- 状态：待审查；真机 A+B 视觉验收待用户完成。

## 改动

- `LiveSubtitle/Presentation/SubtitleLayout.swift`：改为固定分区布局。中部白色主译文槽的起始位置、字号、行高和最大行数只由尺寸与字体度量决定；主译文只取源时间顺序中最新且 `stability == .final`、翻译 `isFinal == true` 的段。草稿、状态、历史段和长文本变化不移动或清空已定稿主译文。
- provisional 段、AI 流式未定稿译文、pending/failed 段只进入主译文下方的灰色小字区；不显示“更新中”，不显示“本地”。AI 定稿后原位替换主译文，且不会重复留在草稿区；本地最终译文仍保留“本地 · ”标记。
- final 段修订时保留上一份已定稿译文作为主译文，新版本在灰色草稿区显示，待新版本 final 后原位替换。旧句迟到 final 不会抢回最新主译文。
- 双语原文固定在主译文上方；仅译文模式不显示原文。历史段按源时间顺序放在上方，`displayCount` 优先保留主译文与草稿，剩余名额才给历史段；空间不足时历史区优先保留译文并省略次要原文，避免挤动固定主译文。
- `LiveSubtitleTests/Presentation/SubtitleLayoutTests.swift`：新增固定主译文、首句草稿、迟到旧 final、AI 流式草稿、final 修订与本地标记、双语原文位置、`displayCount`、长草稿与状态区不重叠等回归；同步更新旧“更新中”断言。
- 未修改 renderer、PiP、Session、Scheduling、Contracts、Config、AI 请求或超时逻辑。

## 类型与装配

- `SubtitleLayoutInput`、`SubtitleLayout` 保持 Presentation 内部类型；无公共 Contracts 类型、initializer 或协议遵守变化。
- `SubtitleLayoutInput` 仅增加内部 segment kind 与灰色草稿角色；不要求 TASK-13 或 App 装配修改。

## 流、上限与取消

- 本轮没有新增异步流、网络调用或持久化。布局只处理既有 `SubtitleSnapshot` 的 Sendable 自有值；字幕文本不落盘、不上传、不写日志。
- 主译文、草稿、历史区和状态区均有固定高度或行数上限；历史段数量仍受 `displayCount` 与 `RuntimePolicy.retainedSegmentLimit` 约束。

## 验证

| 命令或设备步骤 | 环境 / 用例数 | 结果 | 未通过原因 |
| --- | --- | --- | --- |
| `./scripts/verify.sh` | 最新实现提交；文档、plist、工程、device-debug、device-release、simulator-tests 构建 | 全部通过；`Framework validation complete; behavioral tests and G0 were not run.` | 构建证据，不代替行为测试或 G0 |
| 同源 host checks（`TASK11_HOST_CHECK`） | Swift 6 严格并发、warnings-as-errors | 通过；`TASK-11 host checks passed; no SDK/device behavior tested.` | 不执行真实 AVKit／设备行为 |
| `./scripts/test.sh '<simulator-UDID>' -only-testing:LiveSubtitleTests/SubtitleLayoutTests` | iOS 27.3 模拟器 / iPhone 17；22 项 | 22 项通过 | 模拟器布局证据，不证明真机 PiP |
| `./scripts/test.sh '<simulator-UDID>' -only-testing:LiveSubtitleTests` | iOS 27.3 模拟器 / iPhone 17；31 suites / 255 tests | 255 项通过 | 模拟器行为证据，不代替真机链路 |
| 自动开发签名真机 Debug 构建 | 已连接 iPhone 17 Pro；当前工作树 | 构建成功；签名校验通过 | 构建与签名证据 |
| `xcrun devicectl device install app` / `process launch` | 同一已连接设备；本轮构建包 | 安装成功并启动成功 | 仅安装启动证据，不是 G0 或 A+B 真机视觉验收 |
| 任务卡逐项验收 | 固定 snapshot、主机与模拟器布局测试 | 固定主译文、灰色草稿、迟到旧 final、AI 流式、修订、双语原文、显示段数与长草稿回归均有通过证据 | 真实 iPhone PiP 界面与 Chrome 链路未验证 |

## 契约请求

- 无公共 Contracts 变化。
- 请集成人在合并时同步正式设计文档：`docs/development-spec.md` §4.3 的 `displayCount` 优先级、§9.3 的 final 修订保留旧主译文与“不显示更新中”、§9.3.2 的 provisional／AI 流式草稿规则、§12.1 的固定主译文／下方草稿／上方原文布局，以及 `TASK-17` 中旧的“更新中”措辞。主工作区已有未提交文档修改，本分支未覆盖或提交这些文件。

## 未验证与已知问题

- 真实 iPhone PiP 上的 A+B 视觉验收（固定焦点、灰色草稿、长句、缩放、恢复、拖动）待用户验证。
- G0 完整链路、真实 AI 服务、Chrome 播放器冲突和后台持续显示仍未验证；本轮未请求真实服务。
- 模拟器测试不能证明真机 PiP 的系统行为；安装和启动成功也不能写成 G0 通过。
- 本分支的正式文档仍是基线版本，旧的“更新中”设计措辞需由集成人按上面的文档请求同步。

---

# TASK-11 A+B 慢速三阶段滚动动画交接

- 基线 commit：`4293ea5`（`main`）。
- 任务分支 / commit：`codex/pip-focus-ab`；前置实现 `8054de0`、交接 `879f43e`，本轮慢速动画随本分支后续提交。
- 前置报告：本文件上方“TASK-11 A+B 固定主译文与灰色草稿修订交接”。
- 状态：待审查；已安装并启动到已连接 iPhone，真实 PiP 上的慢速动画视觉验收待用户完成。

## 改动

- `LiveSubtitle/Presentation/SubtitleLayout.swift`：为布局输入补充主译文与历史语义签名，新增 `SubtitleMotionKind`（`confirmation`、`revision`、`historyOnly`）和 `SubtitleLayoutMotion`。动画按语义译文块插值位置、字号、灰度与透明度，而不是按行号拼接，保留换行与三阶段内容身份。
- 新确认结果：旧焦点移入历史并缩小变灰，待确认译文从草稿区升至白色大字号焦点，历史整体上移，最旧历史淡出；新确认的历史块从下方淡入。状态行不参与滚动。
- 同句修订：旧焦点向上淡出，新版本从下方升入焦点，不重复插入历史。迟到旧句确认只在历史区淡入，不抢占当前焦点。
- 草稿内容更新、状态变化、`displayCount` 与显示模式变化不启动焦点滚动；尺寸变化会结束当前动画并按新尺寸重排。
- `LiveSubtitle/Presentation/SubtitleRenderer.swift`：确认与同句修订使用 1500 ms 慢速滚动，迟到历史确认使用 420 ms 淡入；动画帧继续遵守 `RuntimePolicy.maximumRenderFPS`（当前 10 fps，最多约 15 帧），完成后恢复 1 秒心跳。PTS 保持单调。
- 连续确认合并到最新目标：首帧尚未输出时直接以最新快照为目标；动画已输出后再次确认时，从最近一次实际入队的布局继续到新目标，不跳回旧位置。旧构建结果按 workID 丢弃；`clear`、`deactivate`、尺寸变化和失败路径均终止动画状态。
- `LiveSubtitleTests/Presentation/SubtitleLayoutTests.swift`：新增 7 项行为测试，覆盖三阶段连续滚动、同句修订不重复历史、迟到历史确认不抢焦点、1500 ms／10 fps 有界慢速动画、草稿修订不启动动画、动画中再次确认无缝续接、`clear` 取消动画；`SubtitleLayoutTests` 由 22 项增至 29 项。
- 未修改 PiP、Session、Scheduling、AI、公共 Contracts、Config、Xcode 工程或 App 装配。

## 类型与装配

- 新增和调整的 `SubtitleMotionKind`、`SubtitleLayoutMotion`、`SubtitleLayoutInput` 签名与 `SubtitleLayout.Line` 颜色／透明度字段均为 Presentation 内部类型，无公共 Contracts 或 App 装配变化。
- `SubtitleFrameBuilding` 的动画路径显式接收 `SubtitleLayoutMotion?`，不再通过默认扩展静默忽略动画；测试注入接口继续位于模块内部。

## 流、上限与取消

- 仍只有单个待绘快照和单个可取消渲染任务；动画不按确认次数排队视频帧，连续确认只更新最新目标。
- 10 fps 节流同时约束动画、静态重绘与心跳；渲染计算期间的新快照只保留最新一份。clear／deactivate 递增 workID 并 flush，晚到帧和旧会话快照不能重新进入显示层。
- 动画只处理内存中的 `Sendable` 布局值；字幕正文不落盘、不上传、不写日志。

## 验证

| 命令或设备步骤 | 环境 / 用例数 | 结果 | 未通过原因 |
| --- | --- | --- | --- |
| `TASK11_HOST_CHECK` 同源行为检查 | Swift 6 严格并发、warnings-as-errors | 最终实现通过；迭代期间连续 20 轮通过 | 不执行真实 AVKit／设备行为 |
| `./scripts/verify.sh` | 最终实现；文档、plist、device-debug、device-release、simulator-tests 构建 | 退出码 0，全部构建通过 | 构建证据，不代替行为测试或 G0 |
| `./scripts/test.sh '<simulator-UDID>' -only-testing:LiveSubtitleTests/SubtitleLayoutTests` | iOS 27.3 模拟器 / iPhone 17；29 项 | 29 项通过 | 模拟器布局证据，不证明真机 PiP 观感 |
| `./scripts/test.sh '<simulator-UDID>' -parallel-testing-enabled NO -only-testing:LiveSubtitleTests CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-` | iOS 27.3 模拟器 / iPhone 17；31 suites / 262 tests | 262 项全部通过 | 模拟器行为证据，不代替真机链路 |
| 自动开发签名真机 Debug 构建 | 已连接 iPhone 17 Pro；本轮工作树 | 构建成功；`codesign --verify --deep --strict` 通过 | 构建与签名证据 |
| `xcrun devicectl device install app` / `process launch` | 同一已连接设备；本轮构建包 | 安装成功并启动成功 | 仅安装启动证据，不是 G0 或真实 PiP 视觉验收 |
| 任务卡逐项验收 | 固定 snapshot、fake clock 与 7 项新增动画回归 | 三阶段滚动、修订、迟到历史、慢速有界、无动画边界、连续确认和 clear 均有通过证据 | 真实 iPhone PiP 动画丝滑度与不闪屏观感未验证 |

## 契约请求

- 无公共 Contracts 变化，无需集成人修改 App 装配。
- 请集成人同步正式设计文档：`docs/development-spec.md` §9.3／§12.1 中确认与修订的 1500 ms 三阶段上滚、迟到历史确认的 420 ms 淡入、10 fps 上限、草稿／状态不触发滚动，以及连续确认合并和取消规则。本分支未覆盖正式文档。

## 未验证与已知问题

- 真实 iPhone PiP 上的慢速动画丝滑度、是否仍有闪屏感、连续确认时的视觉连续性、同句修订、迟到历史、拖动、缩放和恢复行为待用户真机确认。
- 当前渲染策略上限为 10 fps，慢速动画约 15 帧；测试证明节奏有界且位置连续，不能替代真机视觉流畅度验收。
- G0 完整链路、真实 AI 服务、Chrome 播放器冲突和后台持续显示仍未验证；安装与启动成功不能写成 G0 或真实 PiP 验收通过。

---

# TASK-11 真机卡顿与确认队列修复交接

- 基线 commit：`4293ea5`（`main`）。
- 任务分支 / commit：`codex/pip-focus-ab`；前置提交 `6318868`，本轮修复随本分支后续提交。
- 前置报告：本文件上方“TASK-11 A+B 慢速三阶段滚动动画交接”。
- 状态：待审查；已覆盖安装到已连接 iPhone，真机视觉与连续确认观感待用户确认。

## 改动

- 真机卡顿的根因有三处：原 `cubic-bezier(.22,.8,.2,1)` 在 10 fps 下首帧就推进约 25% 位移，造成明显跳步；下一帧从上一帧绘制完成时刻重新加 100 ms，绘制耗时被累计进帧间隔，实际帧率低于 10 fps；动画每帧重新计算目标文本换行和字体度量。
- `LiveSubtitle/Presentation/SubtitleLayout.swift`：动画缓动改为 10 fps 下更平滑的 ease-in-out（`cubic-bezier(.37,0,.63,1)`），单帧最大位移由约 25% 降到约 11%；保留 1500 ms 确认／修订、420 ms 迟到历史动画和 10 fps 上限。新增可复用目标布局的插值入口。
- `LiveSubtitle/Presentation/SubtitleRenderer.swift`：下一帧改按上一帧的调度时刻加 100 ms 计算，绘制耗时不再把动画帧率拖低；`SubtitleFrameBuilder` 按输入与尺寸缓存目标布局，避免每帧重新换行；`clear` 在 flush 后丢弃缓存，避免停止后保留字幕文本。
- 确认焦点改为按源顺序排队：当前确认先完成升入焦点，下一段确认再开始，不再把连续确认直接合并到最新目标。一次快照中出现多段新 final 时也逐段经过中间焦点；迟到旧句仍只进历史，不抢焦点；当前焦点被移除或替换时静态替换到最新状态。
- `LiveSubtitleTests/Presentation/SubtitleLayoutTests.swift`：新增帧间隔不被绘制耗时拖慢、单帧位移上限、快照突发多段确认逐段聚焦、动画中确认先到焦点再处理下一段等回归；`SubtitleLayoutTests` 由 29 项增至 31 项。
- 未修改 Session、Scheduling、AI、公共 Contracts、Config、Xcode 工程或 App 装配。

## AI 模式出现“本地”的排查结论

- 这不是模式选择被覆盖：`RuntimePolicy.aiProvisionalRequestLimit = 0`，provisional 段不会请求 AI，而是先用本地翻译；`RuntimePolicy.aiFinalRequestLimit = 1`，每段 final 最多请求一次 AI，同一段后续 final 修订由本地更新，`TranslationScheduler.allowsAI` 会保留实际 provider。
- `SubtitleLayoutInput.marked` 只在 `effectiveMode == .ai` 且该段 `provider == .local` 时添加“本地 ·”前缀，表示这是 AI 全局模式下的单段本地结果。突然说一大段话会增加同段 final 修订次数，因此更容易触发该路径；AI final 尚未返回时也可能暂时显示上一份本地草稿。
- 若 AI 全局故障，`effectiveMode` 会变为 `.localFallback`，字幕状态行显示“AI 不可用，已切换本地”，设置页给出失败原因和“恢复 AI”；这与单段“本地 ·”标记不是同一条路径。
- 本轮未修改该策略。若产品希望同一段每次 final 修订都重新请求 AI，需要集成人调整 `RuntimePolicy.aiFinalRequestLimit`、正式方案 §10.1 与调度测试；不能只在 Presentation 层改标记冒充 AI。

## 验证

| 命令或设备步骤 | 环境 / 用例数 | 结果 | 未通过原因 |
| --- | --- | --- | --- |
| `TASK11_HOST_CHECK` 同源行为检查 | Swift 6 严格并发、warnings-as-errors | 最终实现通过 | 不执行真实 AVKit／设备行为 |
| `./scripts/test.sh '<simulator-UDID>' -only-testing:LiveSubtitleTests/SubtitleLayoutTests` | iOS 27.3 模拟器 / iPhone 17；31 项 | 31 项通过 | 模拟器布局证据，不证明真机观感 |
| `./scripts/test.sh '<simulator-UDID>' -parallel-testing-enabled NO -only-testing:LiveSubtitleTests CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-` | iOS 27.3 模拟器 / iPhone 17；31 suites / 264 tests | 264 项全部通过 | 模拟器行为证据，不代替真机链路 |
| `./scripts/verify.sh` | 文档、plist、工程、device-debug、device-release、simulator-tests | 退出码 0，全部通过 | 构建证据，不代替行为测试或 G0 |
| 自动开发签名真机 Debug 构建 | 已连接 iPhone 17 Pro | 构建成功；`codesign --verify --deep --strict` 通过 | 构建与签名证据 |
| `xcrun devicectl device install app` | 同一设备；本轮构建包 | 覆盖安装成功 | 安装证据 |
| `xcrun devicectl device process launch` | 同一设备；解锁后启动本轮构建包 | 启动成功 | 仅安装启动证据，不是 G0 或真实 PiP 视觉验收 |

## 契约请求

- 无公共 Contracts 变化，无需集成人修改 App 装配。
- 请集成人同步正式设计文档：§12.1 补充 10 fps 下使用平滑 ease-in-out、按调度时刻维持帧间隔、确认按源顺序逐段聚焦且不跳过中间焦点；§10.1 的“本地 ·”单段标记规则保持现状。

## 未验证与已知问题

- 真实 iPhone PiP 上新的滚动观感、单帧步进是否仍显卡顿、突发多段 final 是否逐段经过焦点，待用户真机确认。
- 当前仍受 `RuntimePolicy.maximumRenderFPS = 10` 限制；本轮改善的是每帧位移分布、帧间隔稳定性和布局缓存，不把帧率提高写成已实现。
- 真实 AI 服务下的“本地 ·”出现场景、全局回退原因、G0、Chrome 播放器冲突和后台持续显示仍未验证。

---

# TASK-11 去除字幕“本地 ·”来源前缀交接

- 基线 commit：`3023420`。
- 任务分支 / commit：`codex/pip-focus-ab`；本轮修改随本分支后续提交。
- 前置报告：本文件上方“TASK-11 真机卡顿与确认队列修复交接”。
- 状态：待审查；已覆盖安装并启动到已连接 iPhone。

## 改动

- 用户明确决定：字幕正文不再显示翻译来源前缀，即使 AI 全局模式下某一段实际由本地翻译或本地修订，也不展示“本地 ·”。
- `LiveSubtitle/Presentation/SubtitleLayout.swift`：删除 `SubtitleLayoutInput.marked`；`.translated` 与 `.updating` 直接展示译文，不再读取 `effectiveMode` 或 `provider` 拼接可见前缀。内部 `CaptionSegment` 仍保留实际 provider，翻译调度和全局故障回退语义不变。
- AI 全局故障时的状态行“AI 不可用，已切换本地”仍保留；本轮只移除字幕正文里的“本地 ·”来源标记。
- `LiveSubtitleTests/Presentation/SubtitleLayoutTests.swift`：将本地标记测试改为验证 `.local` 与 `.ai` 都不添加可见前缀；最终修订测试验证仍保留上一份主译文且正文为“修订译文”。
- 未修改 Session、Scheduling、AI、公共 Contracts、Config、Xcode 工程或 App 装配。

## 卡顿判断

- 代码路径中的确定性上限是 `RuntimePolicy.maximumRenderFPS = 10`，即目标帧间隔 100 ms；1500 ms 确认滚动最多约 15 帧，单凭该上限就无法达到 30/60 fps 的连续观感。
- 当前每帧仍需创建并锁定 `CVPixelBuffer`、创建 `CGContext`、逐行重建 `CTLine` 并绘制、创建 `CMSampleBuffer`，最后交给 `AVSampleBufferDisplayLayer`；目标布局换行已缓存，但像素栅格化与 CoreText 行对象没有缓存。
- 连续 final 按源顺序逐段等待 1500 ms 动画完成，突发多段确认会形成顺序队列；该策略避免跳过中间焦点，但会放大滞后和“卡住”的体感。
- 尚未采集真机上的单帧构建耗时、实际入队间隔、显示层丢帧或背压，因此不能把上述代码成本写成已实测的精确占比。

## 验证

| 命令或设备步骤 | 环境 / 用例数 | 结果 | 未通过原因 |
| --- | --- | --- | --- |
| `TASK11_HOST_CHECK` 同源行为检查 | Swift 6 严格并发、warnings-as-errors | 通过 | 不执行真实 AVKit／设备行为 |
| `./scripts/test.sh '<simulator-UDID>' -parallel-testing-enabled NO -only-testing:LiveSubtitleTests CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-` | iOS 27.3 模拟器 / iPhone 17；31 suites / 264 tests | 264 项全部通过 | 模拟器行为证据，不代替真机观感 |
| `./scripts/verify.sh` | 文档、plist、工程、device-debug、device-release、simulator-tests | 退出码 0，全部通过 | 构建证据，不代替行为测试或 G0 |
| 自动开发签名真机 Debug 构建 | 已连接 iPhone 17 Pro | 构建成功；`codesign --verify --deep --strict` 通过 | 构建与签名证据 |
| `xcrun devicectl device install app` | 同一已连接设备；本轮构建包 | 覆盖安装成功 | 安装证据 |
| `xcrun devicectl device process launch` | 同一设备；本轮构建包 | 启动成功 | 仅安装启动证据，不是 G0 或真实 PiP 视觉验收 |

## 契约请求

- 无公共 Contracts 变化，无需集成人修改 App 装配。
- 请集成人同步正式方案 §10.1，删除“单段本地更新使用轻量本地标记”的展示要求；本文件上方关于保留“本地 ·”的旧交接说明由本次用户决定覆盖。
- 若后续按性能建议提高动画帧率，`RuntimePolicy.maximumRenderFPS` 属公共 Contracts，需集成人先修改参数与正式方案；本分支未越权修改。

## 未验证与已知问题

- 字幕“本地 ·”去除后的真机视觉结果待用户确认。
- 真实 iPhone PiP 的滚动卡顿、单帧构建耗时、实际显示帧率和连续确认积压仍未通过真机指标验证。
- G0 完整链路、真实 AI 服务、Chrome 播放器冲突和后台持续显示仍未验证。

---

# TASK-11 PiP 高度自适应与翻译上移体验交接

- 基线 commit：`4e03921`。
- 任务分支 / commit：`codex/pip-focus-ab`；本轮修改尚未提交。
- 前置报告：本文件上方“TASK-11 底部当前段与上方历史交互交接”；G0 仍未完成。
- 状态：待审查；真机 PiP 视觉效果与真实 AI 延迟待复测。

## 改动

- 用户反馈 PiP 放大后没有展示更多历史，缩小时译文会一闪而过，且 AI 翻译希望更低延迟、当前结果看清后再自然上移为历史。本轮把布局改为按可用高度分配，并让最新可见段优先获得翻译调度。
- `LiveSubtitle/Presentation/SubtitleLayout.swift`：删除固定“两条历史译文／一条历史原文”的硬编码上限，改为按 PiP 实际可用高度驱动。当前译文仍固定在底部、完整换行；当前原文使用剩余空间；历史按源时间从新到旧贪心填充可用高度。空间充足时同时展示历史译文与原文；空间不足时先省略历史原文，再仅在边界处截断最旧历史；大窗口可展示更多历史，小窗口优先保留当前段和最近历史，不再因固定行数导致译文快速消失。
- 同一布局在高度不足以容纳“当前译文 + 当前原文 + 至少一条历史译文”时，以二分搜索把字号从 `1.0` 平滑缩到 `0.5`，当前译文最低 `8.5`，原文／历史译文最低 `7.2`，历史原文最低 `7.0`；优先保证当前段可读并尽量保留最近历史。
- `SubtitleLayout` 仍为状态行预留高度，即使状态暂时不显示也不改变底部当前位置；当前译文新增按可用高度计算的 `currentMaxLines`，极端长句在最小字号下也不会越过状态行或窗口顶部，仅在最后一行显示省略号。
- `LiveSubtitle/Presentation/SubtitleRenderer.swift`：同一段的修订直接原位替换，不产生重复历史或滚动动画；本地草稿被 AI 最终译文替换时不重复显示、不闪跳；新段到来时触发 `.confirmation` 上移动画（1000 ms），旧当前段平滑上移进入历史；仅历史更新使用 `.historyOnly`（300 ms）。动画帧率继续使用 `RuntimePolicy.maximumAnimationRenderFPS = 30`，静态保持 10 fps。
- `LiveSubtitle/Translation/Scheduling/TranslationScheduler.swift`：并发槽释放时优先启动队列中最新的可运行任务（`queue.popLast(where:)`），降低当前可见句子的 AI 翻译等待；队列容量、AI 并发 2、本地并发 1、同段只保留最新版本、溢出丢弃最旧待处理任务、deadline 与回退语义均保持不变。
- 新增／更新回归：`SubtitleLayoutTests` 增加大窗口利用历史空间、紧凑窗口保留当前与最近历史、缩放过程保留当前与历史、AI 最终替换不重复不滚动、极小窗口长译文截断不越界等检查；`TranslationSchedulerTests` 增加 `checkNewestQueuedFinalStartsFirst`，验证新 final 在旧排队 final 前启动。

## 类型与装配

- 无公共 `Contracts`、`Config`、Xcode 工程或 App 装配变化。
- 仍只消费既有 `SubtitleSnapshot`／布局输入；Presentation 内部布局结构不新增跨模块 API。
- 翻译调度只调整队列取任务顺序，不改变 `TranslationScheduling` 协议、translator 接口或公共模型。

## 流、上限与取消

- 仍使用既有有界事件通道、最近十段存储、`displayCount` 与 `RuntimePolicy.retainedSegmentLimit`；没有新增异步流、网络、持久化或日志。
- 布局历史数量仍受可用高度和既有段上限约束；字号缩放下限为 `0.5`，不会无限缩小；当前段在极小窗口下按行数截断，避免覆盖状态行或越出 PiP。
- 翻译队列仍最多保留 4 个未开始任务，溢出继续优先丢弃最旧待处理段；取消、代次／版本校验、deadline、故障回退和旧会话回调语义不变。

## 验证

| 命令或设备步骤 | 环境 / 用例数 | 结果 | 未通过原因 |
| --- | --- | --- | --- |
| `TASK11_HOST_CHECK` | Swift 6 严格并发、warnings-as-errors；Presentation 全套 | 全部通过 | 不执行真实 AVKit／设备行为 |
| 同一 host checks，`-sanitize=address` / `-sanitize=thread` | TASK-11 全套 | 均通过 | 不包含真实媒体对象 |
| `TASK10_HOST_CHECK` | Swift 6 严格并发、warnings-as-errors；19 项 | 全部通过 | 不执行 iOS SDK／真实 AI 服务 |
| 同一 TASK-10 host checks，`-sanitize=address` / `-sanitize=thread` | 19 项 | 均通过 | 不包含真实网络请求 |
| `TASK06_HOST_CHECK` | Swift 6 严格并发、warnings-as-errors；41 项 | 全部通过 | 不执行 iOS SDK／设备行为 |
| 新增 `checkTinyWindowClampsOverflowingCurrentTranslation` | 先临时还原无限行数实现 | 先失败（当前译文越界／覆盖状态行），恢复 clamp 后通过 | 保留 RED→GREEN 证据 |
| `./scripts/verify.sh` | 文档、plist、工程、device-debug、device-release、simulator-tests | 退出码 0，全部通过（沙箱外运行，Swift 宏插件需要系统服务） | 构建证据，不代替行为测试或 G0 |
| `./scripts/test.sh 56236763-272E-4BFD-815B-DF3F8DC23799 -parallel-testing-enabled NO -only-testing:LiveSubtitleTests CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-` | iPhone 17 模拟器，iOS 27.3；31 suites / 284 tests | 284 项全部通过 | 模拟器行为证据，不代替真机 PiP 与真实 AI 验收 |

## 契约请求

- 无公共 `Contracts` 变化。
- 请集成人同步正式方案 §12.1：PiP 历史按可用高度自适应，空间不足时按 0.5～1.0 缩放字号并设置最低可读字号；大窗口展示更多历史，小窗口保留当前段和最近历史；极小窗口不得让当前译文覆盖状态行或越出窗口。
- 请集成人同步正式方案 §10.1：并发槽释放时优先执行最新可运行待翻译任务，队列溢出仍丢弃最旧待处理段。

## 未验证与已知问题

- 本轮没有完成真机 PiP 视觉验收；实际浮窗放大／缩小、长句连续到达、AI 最终替换本地草稿时的观感仍需用户真机复测。
- 未连接真实 AI 服务，未验证真实网络延迟、P95 首译文耗时或服务故障回退；主机与模拟器测试只证明固定夹具下的布局、调度和动画逻辑。
- 极端长译文在最小字号下仍可能受窗口高度限制，仅在最后一行省略；这是为保持状态行和窗口边界不越界而保留的兜底行为。
- 本轮修改未提交、未推送；主工作区有他人未提交改动，本轮未触碰。G0 完整链路、Chrome 播放器冲突和后台持续显示仍未验证。

---

# TASK-11 动画 30 fps、帧耗时埋点与焦点换行交接

- 基线 commit：`a41c3aa`。
- 任务分支 / commit：`codex/pip-focus-ab`；本轮修改随本分支后续提交。
- 前置报告：本文件上方“TASK-11 去除字幕‘本地 ·’来源前缀交接”。
- 状态：待审查；已覆盖安装并启动到已连接 iPhone，已采集到用户复现的 confirmation 动画帧耗时样本。

## 改动

- 用户明确批准将确认／修订动画提升到 30 fps，并在真机采集帧耗时。为此经用户授权修改公共 `RuntimePolicy`，新增 `maximumAnimationRenderFPS = 30`；原 `maximumRenderFPS = 10` 继续约束静态重绘与 1 秒心跳，不把静止画面也提高到 30 fps。
- `LiveSubtitle/Presentation/SubtitleRenderer.swift`：动画期间按 30 fps 调度下一帧，静态重绘继续按 10 fps；`SubtitleFrame` 保存实际 `frameRate`，视频样本 duration 与当前帧类型一致；PTS 继续严格单调。帧调度仍按上一帧计划时刻加间隔，构建耗时不会累计拖低帧率，且计算中只保留最新快照。
- 新增 `LiveSubtitle/Presentation/SubtitleFrameTiming.swift`：每帧记录 `buildNanoseconds`、`enqueueNanoseconds`、`intervalNanoseconds` 和 `scheduledLagNanoseconds`，并附带静态／确认／修订／迟到历史类型。指标只含数值和枚举，不含字幕正文、源文、密钥或会话标识。
- 默认通过 `OSSignposter`（subsystem `com.zhshy7713950.LiveSubtitle`，category `SubtitleFrameTiming`，事件 `subtitle_frame`）输出，供 Instruments 采集；调试启动参数 `--frame-metrics` 还会把 `SUBTITLE_FRAME_METRIC ...` 写到标准输出。普通启动不写控制台，不落盘。
- `buildNanoseconds` 覆盖布局缓存查询、动画布局插值、CoreText 栅格化和样本缓冲创建；`enqueueNanoseconds` 覆盖显示层入队；`intervalNanoseconds` 是相邻成功入队间隔；`scheduledLagNanoseconds` 是实际开始构建相对计划时刻的滞后。这些指标不包含 AVKit 真正显示到屏幕的时间、GPU 合成或系统丢帧，不能替代 Instruments／显示链路证据。
- `LiveSubtitle/Presentation/SubtitleLayout.swift`：删除焦点最多 2 行的固定限制。焦点译文按实际宽度完整换行，不再用省略号截断；需要更多行时优先占用垂直空间，并固定为下方待确认区预留一行空间，空间不足时依次压缩原文与历史区域。
- 焦点文本超过全部可用高度时才逐步缩小字号，最低到 10.8 或原字号的 72%（取较大值）；不会重新引入省略号。极端到物理空间仍放不下的文本仍可能越界，正常分段长度与本次小屏回归覆盖范围内完整可见。
- `LiveSubtitleTests/Presentation/SubtitleLayoutTests.swift`：新增小屏焦点多行回归，验证 320×180 下焦点至少 3 行、正文逐字保留、无省略号、不压状态行、可见草稿不压焦点；新增帧耗时与 30 fps 回归，验证构建／入队／帧间隔／调度滞后均有数值，动画样本 30 fps、静态样本 10 fps。
- 动画节奏、连续确认、突发确认和 clear 回归均改为 30 fps 步进；`SubtitleLayoutTests` 由 31 项增至 33 项。

## 验证

| 命令或设备步骤 | 环境 / 用例数 | 结果 | 未通过原因 |
| --- | --- | --- | --- |
| `TASK11_HOST_CHECK` 同源行为检查 | Swift 6 严格并发、warnings-as-errors；33 项 | 通过；连续 5 轮通过 | 不执行真实 AVKit／设备行为 |
| `./scripts/test.sh '<simulator-UDID>' -parallel-testing-enabled NO -only-testing:LiveSubtitleTests CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-` | iOS 27.3 模拟器 / iPhone 17；31 suites / 266 tests | 266 项全部通过 | 模拟器行为证据，不代替真机观感 |
| `./scripts/verify.sh` | 文档、plist、工程、device-debug、device-release、simulator-tests | 退出码 0，全部通过 | 构建证据，不代替行为测试或 G0 |
| 自动开发签名真机 Debug 构建 | 已连接 iPhone 17 Pro；`DEVELOPMENT_TEAM` 使用现有本地配置 | 构建成功；`codesign --verify --deep --strict` 通过 | 构建与签名证据 |
| `xcrun devicectl device install app` | 同一已连接设备；本轮构建包 | 覆盖安装成功 | 安装证据 |
| `xcrun devicectl device process launch --console ... -- --frame-metrics` | 同一设备；帧耗时控制台采集 | 启动成功 | 仅安装启动证据 |
| 真机 `--frame-metrics` 控制台抽样 | iPhone 17 Pro；用户复现的 confirmation 动画 | 构建约 0.4–8.3 ms（多数 4–7 ms），入队约 0.1–2.2 ms；后续入队间隔多数 31–36 ms、少量 26–45 ms；调度滞后多数 0.2–2.3 ms、偶发约 7.1 ms；静态切动画的首帧间隔约 58–65 ms | 仅应用侧指标，不包含 AVKit 真正显示、GPU 合成或系统丢帧 |

## 契约请求

- 本轮经用户明确批准修改了 `LiveSubtitle/Contracts/RuntimePolicy.swift`：新增 `maximumAnimationRenderFPS = 30`。请集成人确认并保留该公共参数。
- 请集成人同步正式方案 `docs/development-spec.md` §12.1：静止刷新／心跳保持 10 fps，1500 ms 确认与修订动画使用 30 fps；说明帧耗时指标只覆盖构建与入队，不冒充 AVKit 显示耗时。
- 请同步焦点可读性规则：焦点译文不得因行数上限显示省略号，应优先换行并占用所需垂直空间。

## 未验证与已知问题

- 真机 confirmation 动画的应用侧构建与入队抽样已确认远低于 33 ms 帧预算；实际观感、修订／迟到历史动画和连续确认是否仍积压待用户确认。
- 尚未记录 AVKit 实际显示帧率、屏幕呈现延迟和系统丢帧；`--frame-metrics` 只提供应用侧构建、入队和入队间隔。
- 极端超长焦点在最小字号下仍超过物理可用高度时没有分页或滚动兜底；当前不截断为省略号，该边界不在本轮小屏回归范围内。
- G0 完整链路、真实 AI 服务、Chrome 播放器冲突和后台持续显示仍未验证。

---

# TASK-11 长句确认丢失修复交接

- 基线 commit：`d0b9cdc`。
- 任务分支 / commit：`codex/pip-focus-ab`；实现提交 `bdd4210`，本交接随后续文档提交。
- 前置报告：本文件上方“TASK-11 动画 30 fps、帧耗时埋点与焦点换行交接”；G0 仍未完成。
- 状态：待审查；已覆盖安装并启动到已连接 iPhone，真实长句语音场景待用户确认。

## 改动

- 用户报告长句仍会永久消失。根因位于 TASK-06 所有的 Captions 链路，本轮为直接修复该真机缺陷跨任务修改 `CaptionSegmenter` 与 Captions 测试；未修改公共 Contracts、Translation、App 装配或 Presentation 行为。
- `CaptionSegmenter.coordinateFinal` 原先在发现已关闭 provisional 与 incoming final 重叠后，直接把整个 `event.text` 合成一个 final 并提前返回，绕过 80 字拆分；超过 `RuntimePolicy.sourceCharacterLimit = 120` 后被 `TranslationScheduler.submit` 静默拒绝，因而既不进入焦点也不进入历史。
- 同一长 final 的正常拆段路径原先也把前缀标为 provisional，只有末尾短段为 final；这会让长句前部长期停留在草稿区，无法逐段经过焦点并进入历史。
- `LiveSubtitle/Captions/CaptionSegmenter.swift`：新增 final 专用有界拆分，按约 80 字和已有标点边界切成短段；音频范围与已关闭 provisional 完全一致的块复用原 segmentID，并把 sourceRevision 递增到旧版本之后；无法复用的旧 provisional 显式 remove。拆分后的每一块都保持 `.final`，正文按顺序拼接不丢失、不重复。
- `closePrefix` 现在从当前识别结果继承 final 语义：final 结果拆出的所有块均为 final，且不再登记为待协调 provisional；非 final 长文本拆出的前缀仍登记 provisional，后续 final 可继续协调。
- 缺少可靠字符／音频分界、无法安全拆分时仍按既有协议移除失配 provisional 并发出 discontinuity，不猜测音频范围。
- `LiveSubtitleTests/Captions/CaptionSegmenterTests.swift`：既有 250 字 final 用例改为断言所有拆块均为 final；新增“先关闭两个 80 字 provisional，再收到 200 字 final”回归，断言输出为 `[80, 80, 40]`、全文无丢失、全部 final、前两块复用原 ID 且修订号递增。
- Captions 主机检查由 31 项增至 32 项。

## 类型与装配

- 无公共类型、协议、initializer 或 App 装配变化；仍消费既有 `TranscriptEvent`／`CaptionSegment`。
- 本轮跨任务范围仅限 `LiveSubtitle/Captions/CaptionSegmenter.swift` 与 `LiveSubtitleTests/Captions/` 中直接相关的测试及检查计数。

## 流、上限与取消

- 分段输出仍使用原有有界事件通道；没有新增异步流、网络、持久化或日志。
- 每个输出段仍不超过 80 字拆段阈值，因而低于 120 字翻译输入上限；单次 final 的拆块数量仍由原有事件通道和最近十段存储上限约束。
- 拆分或协调失败、旧 generation 失效和 reset 时继续沿用既有 remove／discontinuity／清理路径。

## 验证

| 命令或设备步骤 | 环境 / 用例数 | 结果 | 未通过原因 |
| --- | --- | --- | --- |
| 修改前 `TASK06_HOST_CHECK` | 基线 31 项 | 通过；新增 final 稳定性断言先失败，复现旧拆段只确认末段 | 保留 RED 证据 |
| `TASK06_HOST_CHECK` | Swift 6 严格并发、warnings-as-errors；32 项 | 全部通过；连续 50 轮通过 | 不执行 iOS SDK／设备行为 |
| 同一 host checks，`-sanitize=address` / `-sanitize=thread` | 各 32 项 | 均通过 | 不包含真实媒体对象 |
| `TASK10_HOST_CHECK` / `TASK11_HOST_CHECK` | 18 项 / Presentation 全套 | 均通过 | 主机逻辑回归，不替代设备行为 |
| `./scripts/test.sh '<simulator-UDID>' -parallel-testing-enabled NO -only-testing:LiveSubtitleTests/CaptionSegmenterTests CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-` | iOS 27.3 模拟器 / iPhone 17；14 项 | 14 项通过 | 模拟器行为证据 |
| `./scripts/test.sh '<simulator-UDID>' -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-` | 同一模拟器；31 suites / 267 tests | 267 项全部通过 | 模拟器行为证据，不代替真机语音链路 |
| `./scripts/verify.sh` | 文档、plist、工程、device-debug、device-release、simulator-tests | 退出码 0，全部通过 | 构建证据，不代替行为测试或 G0 |
| 自动开发签名真机 Debug 构建 | 已连接 iPhone 17 Pro | 构建成功 | 构建与签名证据 |
| `xcrun devicectl device install app` / `process launch` | 同一已连接设备；本轮构建包 | 覆盖安装并启动成功 | 仅安装启动证据，不是 G0 或真实长句验收 |

## 契约请求

- 无公共 Contracts 变化。
- 请集成人同步正式方案 §9.2／§10.1：由同一 final 拆出的所有短段都保持 final 语义并逐段进入确认流程；协调已关闭 provisional 时必须先按短段上限拆分，再复用可对应的段身份，不能合成超过单段输入上限的 final。

## 未验证与已知问题

- 已把修复包覆盖安装到真机，但尚未在真实 Chrome 语音下人工确认所有长句都完整显示；需要用户复测。
- 本轮只修复长句在 Captions 与翻译输入上限之间的丢失，不改变 AI 请求预算、翻译超时或 Presentation 动画节奏。
- G0 完整链路、真实 AI 服务、Chrome 播放器冲突和后台持续显示仍未验证。

---

# TASK-11 待确认队列与粗粒度长句保留交接

- 基线 commit：`36670cf`。
- 任务分支 / commit：`codex/pip-focus-ab`；本轮修改随本分支后续提交。
- 前置报告：本文件上方“TASK-11 长句确认丢失修复交接”；G0 仍未完成。
- 状态：待审查；已覆盖安装并启动到已连接 iPhone，真实长句语音场景待用户确认。

## 改动

- 用户继续反馈：前一段已在待确认区域展示，说到后一段时前段没有确认就消失，长句尤其明显。定位到两处独立原因，并一并修复。
- `LiveSubtitle/Presentation/SubtitleLayout.swift`：下方待确认区原先只取最新一个 `draft`，新草稿出现时旧草稿立即被布局排除；若旧段译文仍在等待，或旧段在新焦点之前，就会从画面消失。现在按源时间保留所有可显示的待确认段，不再因新草稿到来而排除旧段；旧待确认段即使位于新焦点之前，也继续留在下方待确认区，直到译文到达或确认。
- 待确认区按可用行数分配：每个选中段至少保留一行，剩余行优先给最新草稿；空间不足时同时保留最旧和最新待确认段，最旧段不会因新草稿到来被直接顶掉。焦点位置、字号和固定槽位不变，历史段数为待确认段让位。
- `LiveSubtitle/Captions/CaptionSegmenter.swift`：补充 final 延续、utterance 切换、空 final、粗粒度 spans 和长 final 尾段的保留路径。final 从已展示 provisional 之后开始时，先确认旧 provisional 再处理新内容；utterance 切换时先确认旧 utterance 的 closed provisional 和 active；空 final 复用原 segmentID 确认已有 provisional。
- 非 final 长文本遇到粗粒度 spans、无法安全建立字符／音频检查点时，不再清空状态并发送 discontinuity，而是保留整段可修订 provisional；final 到来后再拆分。final 拆分优先使用安全 span 边界；没有安全边界时按字符上限拆分，并在已知音频区间内确定性地插值出单调、不重叠的子区间，保证文本不丢失、排序不反转。
- final 拆分尽量复用已有 provisional 的 segmentID；接近 120 字上限的尾段不再强拆成极小残片（例如 250 字拆为 `[80, 80, 90]`），仍不超过 `sourceCharacterLimit = 120`。final 处理期间即使 normalizer 请求 discontinuity，也先输出已计算的 final 块，不再把整段 final 丢弃。
- `LiveSubtitleTests/Presentation/SubtitleLayoutTests.swift`：新增多个待确认草稿同时可见、旧待确认段不因新草稿或新焦点消失、确认后原位移入焦点且不重复的回归；同步调整“迟到旧确认”动画断言，验证旧待确认段从下方移动进历史而非凭空淡入。
- `LiveSubtitleTests/Captions/CaptionSegmenterTests.swift`：新增 final 延续确认旧预览、粗 span 复用 provisional 边界、final 延续确认 closed provisional、空 final 确认、utterance 切换确认、安全 span 边界拆分、粗粒度长 final 无丢失拆分，以及 `CaptionSegmenter → CaptionStore` 的粗粒度长句全链路回归；Captions 主机检查由 32 项增至 41 项。
- 本轮因用户直接报告 Captions 丢句，继续跨任务修改 `LiveSubtitle/Captions/` 与 `LiveSubtitleTests/Captions/`；未修改公共 Contracts、Translation、Session、App 装配、Config 或 Xcode 工程。

## 类型与装配

- 无公共类型、协议、initializer 或 App 装配变化。
- Presentation 仍只消费既有 `SubtitleSnapshot`；Captions 仍消费既有 `SpeechEvent` 并输出既有 `SegmentEvent`。
- 粗粒度时间戳回退只在 SDK 没有可靠字符／音频边界时用于 final 拆分，生成的子区间限定在原事件已知音频范围内；不会写入磁盘、日志或上传。

## 流、上限与取消

- 仍使用既有有界事件通道、最近十段存储和 source character 上限；没有新增异步流、网络或持久化。
- 待确认区显示数量仍受布局可用高度和既有十段保留上限约束；旧段被选中时至少保留一行，长文本可在待确认区截断，但不会因新草稿出现而被静默移除。
- final 拆块、discontinuity、reset、generation 失效和旧会话回调继续走既有清理路径；正文不落盘、不写日志。

## 验证

| 命令或设备步骤 | 环境 / 用例数 | 结果 | 未通过原因 |
| --- | --- | --- | --- |
| 修改前 `TASK06_HOST_CHECK` | 新增粗粒度长 final 用例 | 先失败，复现整段 final 被丢弃 | 保留 RED 证据 |
| 修改前 `TASK11_HOST_CHECK` | 新增多个待确认段用例 | 先失败，复现前段草稿消失 | 保留 RED 证据 |
| `TASK06_HOST_CHECK` | Swift 6 严格并发、warnings-as-errors；41 项 | 全部通过 | 不执行 iOS SDK／设备行为 |
| `TASK11_HOST_CHECK` | Swift 6 严格并发、warnings-as-errors；Presentation 全套 | 全部通过 | 不执行真实 AVKit／设备行为 |
| 同一 host checks，`-sanitize=address` / `-sanitize=thread` | TASK-06 41 项 / TASK-11 全套 | 均通过 | 不包含真实媒体对象 |
| `./scripts/test.sh '<simulator-UDID>' -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-` | iOS 27.3 模拟器 / iPhone 17；31 suites / 277 tests | 277 项全部通过 | 模拟器行为证据，不代替真机语音链路 |
| `./scripts/verify.sh` | 文档、plist、工程、device-debug、device-release、simulator-tests | 退出码 0，全部通过 | 构建证据，不代替行为测试或 G0 |
| 自动开发签名真机 Debug 构建 | 已连接 iPhone 17 Pro | 构建成功 | 构建与签名证据 |
| `xcrun devicectl device install app` / `process launch` | 同一已连接设备；本轮构建包 | 覆盖安装并启动成功 | 仅安装启动证据，不是 G0 或真实长句验收 |

## 契约请求

- 无公共 Contracts 变化。
- 请集成人同步正式方案 §9.2：同一 utterance 的 final 延续、utterance 切换、空 final 和粗粒度时间戳都必须先保留已展示 provisional，再拆分或确认，不得静默 remove；粗粒度 final 可在已知音频区间内按字符比例生成单调子区间作为兜底。
- 请集成人同步正式方案 §12.1：下方待确认区可同时显示多个未确认段，按源时间排序；新草稿不得顶掉旧待确认段，空间不足时优先保留最旧和最新段，焦点槽位保持不动。

## 未验证与已知问题

- 已覆盖安装并启动到真机，但真实 Chrome 语音下的长句、连续多段和粗粒度时间戳场景仍需用户复测；本轮不能写成 G0 或真机语音链路通过。
- 粗粒度时间戳 fallback 生成的是基于原事件区间的近似子区间，只用于分段顺序和显示；没有伪造新的识别内容，也不替代真实 SDK 时序证据。
- 待确认区高度有限；极多待确认段无法全部同时显示时，布局优先保留最旧和最新段，中间段仍可能在视觉上暂不可见，但其字幕数据未被删除，确认后会按源顺序进入焦点／历史。
- G0 完整链路、真实 AI 服务、Chrome 播放器冲突和后台持续显示仍未验证。

---

# TASK-11 底部当前段与上方历史交互交接

- 基线 commit：`4e03921`。
- 任务分支 / commit：`codex/pip-focus-ab`；本轮修改尚未提交。
- 前置报告：本文件上方“TASK-11 待确认队列与粗粒度长句保留交接”；G0 仍未完成。
- 状态：待审查；已覆盖安装并启动到已连接 iPhone，真实 PiP 视觉效果待用户确认。

## 改动

- 用户确认新的交互：最下方显示最新当前段（包含尚未确认的译文），白色高亮、大字；它上方依次排列更早的历史段，按源时间从旧到新向上排列，灰白色小字；新结果到来时旧当前段平滑上移进入历史，向上动效比之前稍快。
- `LiveSubtitle/Presentation/SubtitleLayout.swift`：删除旧的固定主译文／草稿分区（`SegmentKind`、`committedSegmentIDs`、`focusing(on:)`、`.draft` 行角色）。最后一个可显示段作为底部当前段，使用 `.translation` 白色大字并完整换行（无省略号，必要时缩小字号）；更早段作为历史，按源时间排列，使用 `.historyTranslation` 灰白小字（双语时原文 `.historySource` 更小更灰）。
- 历史空间不足时优先保留最新历史：先压缩掉历史原文，再按需省略最旧历史；底部当前段不会被历史挤掉。`displayCount` 约束历史数量上限为 `displayCount - 1`。未确认段进入底部当前位，不再等待 committed 焦点过滤。
- 动画改为：旧当前译文进入历史时位置上移、字号缩小、灰度变灰；新当前译文从下方升起、由灰变白、透明度淡入；历史整体继续上移。同句译文内容变化不触发滚动；进入历史时若文本与历史目标不一致，使用旧块淡出、新块淡入的交叉过渡，避免重复和闪跳。
- `LiveSubtitle/Presentation/SubtitleRenderer.swift`：移除 `focusedSegmentID`、`currentDesiredInput`、`advanceFocusIfNeeded()` 的旧焦点队列，始终直接渲染最新 `SubtitleLayoutInput`，当前段可以是 provisional／pending。动画时长由 1500 ms／420 ms 调整为 1000 ms（confirmation）／300 ms（historyOnly）；继续使用 `RuntimePolicy.maximumAnimationRenderFPS = 30` 的动画帧率与既有帧耗时埋点，静态重绘／心跳保持 10 fps。
- `LiveSubtitleTests/Presentation/SubtitleLayoutTests.swift`：按新交互重写布局与动画断言，覆盖当前段固定在底部且未确认也占据底部、历史按源时间堆叠、长句完整换行不省略、突发多段最终全部进入历史且最新段在底部、动画中再次确认不跳帧、仅历史更新不移动当前段等；同步更新 Swift Testing 包装和主机检查入口。

## 类型与装配

- 无公共 Contracts、App 装配或 Xcode 工程变化。
- Presentation 内部 `SubtitleLayoutInput.Segment` 精简为 `segmentID/sourceText/translationText`；删除内部类型 `SegmentKind` 及旧焦点相关 API，仅供 Presentation 与测试使用。

## 流、上限与取消

- 仍使用既有有界事件通道、最近十段存储、`displayCount` 与 `RuntimePolicy.retainedSegmentLimit` 上限；没有新增异步流、网络或持久化。
- 新段出现时直接以最新输入重定位动画；动画中再次确认会从当前可见帧续接并重定位目标，不跳帧、不无界排队。
- 主动取消、clear、旧会话回调和超时路径保持既有行为。

## 验证

| 命令或设备步骤 | 环境 / 用例数 | 结果 | 未通过原因 |
| --- | --- | --- | --- |
| `TASK11_HOST_CHECK` | Swift 6 严格并发、warnings-as-errors；Presentation 全套 | 全部通过 | 不执行真实 AVKit／设备行为 |
| 同一 host checks，`-sanitize=address` / `-sanitize=thread` | TASK-11 全套 | 均通过 | 不包含真实媒体对象 |
| `TASK06_HOST_CHECK` | Swift 6 严格并发、warnings-as-errors；41 项 | 全部通过 | 不执行 iOS SDK／设备行为 |
| `./scripts/test.sh '<simulator-UDID>' -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-` | iOS 27.3 模拟器 / iPhone 17；31 suites / 278 tests | 278 项全部通过 | 模拟器行为证据，不代替真机语音链路 |
| `./scripts/verify.sh` | 文档、plist、工程、device-debug、device-release、simulator-tests | 退出码 0，全部通过（沙箱外运行，Swift 宏插件需要系统服务） | 构建证据，不代替行为测试或 G0 |
| 自动开发签名真机 Debug 构建 | 已连接 iPhone 17 Pro | 构建成功 | 构建与签名证据 |
| `xcrun devicectl device install app` / `process launch` | 同一已连接设备；本轮构建包 | 覆盖安装并启动成功 | 仅安装启动证据，不是 G0 或真实 PiP 验收 |

## 契约请求

- 无公共 Contracts 变化。
- 请集成人同步正式方案 §12.1：底部固定为最新当前段（含未确认译文），白色大字；更早段按源时间向上排列为灰白小字历史；确认／新段到来时旧当前段平滑上移进入历史，动画期间 30 fps。

## 未验证与已知问题

- 已覆盖安装并启动到真机，但真实 PiP 中三阶段上移动效、长句连续到达时的观感仍需用户复测。
- 本轮只调整 Presentation 布局与动画节奏，未改变 AI 请求预算、翻译超时、Captions 分段或 Session 调度。
- 当前 worktree 的改动未提交、未推送；主工作区有他人未提交改动，本轮未触碰。
- G0 完整链路、真实 AI 服务、Chrome 播放器冲突和后台持续显示仍未验证。
