import SwiftUI

struct SetupView: View {
    @StateObject private var viewModel: SetupViewModel

    init(viewModel: SetupViewModel) {
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("语言") {
                    Picker("源语言", selection: sourceBinding) {
                        ForEach(viewModel.availableSourceLanguages, id: \.self) { language in
                            Text(languageLabel(language, candidates: viewModel.sourceLanguageCandidates)).tag(language)
                        }
                    }
                    Picker("目标语言", selection: targetBinding) {
                        ForEach(viewModel.availableTargetLanguages, id: \.self) { language in
                            Text(languageLabel(language, candidates: viewModel.targetLanguageCandidates)).tag(language)
                        }
                    }
                }

                Section("翻译模式") {
                    Picker("模式", selection: modeBinding) {
                        Text("本地翻译").tag(RequestedMode.local)
                        Text("AI 翻译").tag(RequestedMode.ai)
                    }
                    .pickerStyle(.segmented)
                    if viewModel.requestedMode == .ai {
                        Text("AI 仅在定稿后发送当前段、最多 \(RuntimePolicy.aiContextSegmentLimit) 段近期原文及 AI 译文（共 \(RuntimePolicy.aiContextCharacterLimit) 字以内）和可选主题。音频留在设备上。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("主题与专有名词（可选）") {
                    HStack {
                        TextField("例如 F1，Verstappen，Red Bull", text: Binding(
                            get: { viewModel.topicHint }, set: { viewModel.updateTopicHint($0) }
                        ))
                        .autocorrectionDisabled()
                        if !viewModel.topicHint.isEmpty {
                            Button("清空") { viewModel.updateTopicHint("") }
                                .buttonStyle(.borderless)
                        }
                    }
                    if viewModel.hintTruncated {
                        Text("已截取前 \(RuntimePolicy.topicHintCharacterLimit) 个字").foregroundStyle(.orange)
                    }
                    Text("\(viewModel.topicHint.count)/\(RuntimePolicy.topicHintCharacterLimit) · 保存在本机，下次开始生效。AI 模式会发送给所选服务，请勿填写密钥或敏感信息。")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Section("本地资源") {
                    LabeledContent("语音识别", value: viewModel.assetStatus.recognition.featureDisplayName)
                    LabeledContent("本地备用翻译", value: viewModel.assetStatus.localTranslation.featureDisplayName)
                    if viewModel.isPreparing {
                        HStack {
                            ProgressView()
                            Text("正在准备，没有准确进度时请稍候")
                                .font(.footnote)
                        }
                        Button("取消准备", role: .cancel) {
                            viewModel.cancelPreparation()
                        }
                    }
                }

                Section {
                    Text("共享整个屏幕后，请关闭系统共享面板返回本 App，等字幕小窗出现后再打开视频。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("开始翻译") {
                        viewModel.start()
                    }
                    .disabled(viewModel.isPreparing)
                    Button("停止翻译", role: .destructive) {
                        Task { await viewModel.stop() }
                    }
                    NavigationLink("字幕设置") {
                        SubtitleSettingsView(display: viewModel.display) { display in
                            Task {
                                await viewModel.updateDisplay(
                                    count: display.displayCount,
                                    style: display.displayStyle
                                )
                            }
                        }
                    }
                }

                Section("当前状态") {
                    Text(viewModel.statusText)
                    if let timing = viewModel.sessionStatus?.aiTiming {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("最近一次 AI 翻译 · 总计 \(timing.totalMS) 毫秒")
                            Text("排队 \(timing.queueMS) 毫秒")
                            if let request = timing.requestMS {
                                Text("请求耗时 \(request) 毫秒")
                                if let first = timing.firstTextMS {
                                    Text("首个译文 \(first) 毫秒（从请求开始）")
                                } else {
                                    Text("未收到译文")
                                }
                            } else {
                                Text("排队期间已超时，未发出请求")
                            }
                        }
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                    if viewModel.sessionStatus?.effectiveMode == .localFallback {
                        Button("恢复 AI") {
                            Task { await viewModel.restoreAI() }
                        }
                    }
                }
            }
            .navigationTitle("实时字幕")
            .task { await viewModel.load() }
        }
    }

    private func languageLabel(_ language: LanguageIdentifier, candidates: [LanguageIdentifier]) -> String {
        guard !candidates.contains(language) else { return language.featureDisplayName }
        let notice = viewModel.hasLoadedCapabilities ? "当前不可用" : "待检查"
        return "\(language.featureDisplayName)（\(notice)）"
    }

    private var sourceBinding: Binding<LanguageIdentifier> {
        Binding(
            get: { viewModel.sourceLanguage },
            set: { language in Task { await viewModel.selectSourceLanguage(language) } }
        )
    }

    private var targetBinding: Binding<LanguageIdentifier> {
        Binding(
            get: { viewModel.targetLanguage },
            set: { language in Task { await viewModel.selectTargetLanguage(language) } }
        )
    }

    private var modeBinding: Binding<RequestedMode> {
        Binding(
            get: { viewModel.requestedMode },
            set: { mode in Task { await viewModel.selectMode(mode) } }
        )
    }
}

private extension LanguageIdentifier {
    var featureDisplayName: String {
        switch rawValue {
        case "en": return "英语"
        case "en-US": return "英语（美国）"
        case "zh-Hans": return "简体中文"
        case "zh-Hant": return "繁体中文"
        default: return Locale.current.localizedString(forIdentifier: rawValue) ?? rawValue
        }
    }
}

private extension AssetState {
    var featureDisplayName: String {
        switch self {
        case .unsupported: return "不支持"
        case .missing: return "需要准备"
        case .preparing: return "正在准备"
        case .ready: return "已就绪"
        }
    }
}
