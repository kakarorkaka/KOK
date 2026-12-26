//
//  EngineSettingsView.swift
//  KoK
//
//  引擎设置界面：服务商列表 + 详情。
//
//  与旧版的区别：
//  - 两层结构：服务商（凭据）→ 模型（勾选），API Key 只填一次
//  - 主视图沿用设置页的纸面分组；写透式自动保存，没有「保存」按钮
//  - 「译 / 聊」两个小标签直接标明该模型用于哪个用途，取代原先混乱的多种状态
//  - 接口地址、协议等实现细节收进「高级」
//

import SwiftUI

// MARK: - Tab: 引擎

struct EngineSettingsTab: View {
    @ObservedObject var manager = EngineManager.shared
    @State private var selectedProviderId: UUID? = EngineManager.shared.providers.first?.id
    @State private var showingAdd = false
    @State private var providerToDelete: Provider?
    @State private var showingProviderManager = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
    private var selectedProvider: Provider? {
        guard let id = selectedProviderId else { return nil }
        return manager.providers.first { $0.id == id }
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsPageHeader(title: "服务", subtitle: "翻译和对话用哪个服务")
                .padding(.horizontal, KOKSettings.pagePadding + KOKSettings.rowPaddingH)
                .padding(.top, 38)
                .padding(.bottom, 4)
                .frame(maxWidth: KOKSettings.contentMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)

            if showingProviderManager {
                providerManagerView
            } else {
                serviceOverview
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.clear)
        .kokAnimation(KOKMotion.state, value: showingProviderManager)
        .onAppear {
            if selectedProviderId == nil { selectProvider(manager.providers.first?.id) }
        }
        .onChange(of: manager.providers.count) { _, _ in
            if selectedProvider == nil { selectProvider(manager.providers.first?.id) }
        }
        .sheet(isPresented: $showingAdd) {
            AddProviderSheet { provider in
                manager.addProvider(provider)
                selectProvider(provider.id)
            }
        }
        .alert(
            "删除服务商「\(providerToDelete?.name ?? "")」？",
            isPresented: Binding(get: { providerToDelete != nil }, set: { if !$0 { providerToDelete = nil } }),
            presenting: providerToDelete
        ) { provider in
            Button("删除", role: .destructive) {
                manager.deleteProvider(id: provider.id)
                selectProvider(manager.providers.first?.id)
            }
            Button("取消", role: .cancel) {}
        } message: { provider in
            Text("会连同 \(provider.models.count) 个模型一起移除，且不可撤销；正在使用它的用途会改用其它可用模型。")
        }
    }

    // MARK: 默认首页：只回答「现在用哪个服务」

    private var serviceOverview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                BuiltinQuotaBanner { showingProviderManager = true }

                SettingsSectionHeader("当前使用", hint: "大多数情况下不用改")
                SettingsCard {
                    VStack(spacing: 0) {
                        serviceRow("翻译", engine: manager.selectedEngine, chatOnly: false)
                        SettingsRowDivider()
                        serviceRow("对话", engine: manager.selectedChatEngine, chatOnly: true)
                    }
                }
                SettingsNote("KoK 内置服务已经可用，不需要额外配置。只有要换用自己的服务时，才需要继续管理。")

                SettingsSectionHeader("其他服务", hint: "可选")
                SettingsCard {
                    SettingsRow("管理其他服务", subtitle: "添加或管理自定义服务") {
                        Button("管理…") { showingProviderManager = true }
                            .buttonStyle(KOKSubtleButtonStyle())
                            .accessibilityLabel("管理其他服务")
                    }
                }
            }
            .padding(.horizontal, KOKSettings.pagePadding)
            .padding(.top, 8)
            .padding(.bottom, 30)
            .frame(maxWidth: KOKSettings.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .environment(\.kokSettingsFlat, true)
        }
        .transition(.opacity)
    }

    private func serviceRow(_ title: String, engine: EngineConfig?, chatOnly: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
                Text(engine?.name ?? "未选择")
                    .font(KOKType.control)
                    .foregroundStyle(engine == nil ? KOKColor.inkMuted : KOKColor.ink)
                if let engine, let provider = manager.provider(containingModel: engine.id) {
                    Text(provider.isBuiltIn ? "\(provider.name) · 免配置" : provider.name)
                        .font(KOKType.caption)
                        .foregroundStyle(KOKColor.inkSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 12)

            Menu("更换") {
                ForEach(manager.engineGroups(chatOnly: chatOnly)) { group in
                    Section(group.providerName) {
                        ForEach(group.engines) { option in
                            Button {
                                if chatOnly {
                                    manager.selectChatEngine(id: option.id)
                                } else {
                                    manager.selectEngine(id: option.id)
                                }
                            } label: {
                                Text(option.name)
                            }
                        }
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .tint(KOKAccent.strong)
            .fixedSize()
            .help("选择用于\(title)的服务")
            .accessibilityLabel("更换\(title)服务")
        }
        .padding(.horizontal, KOKSettings.rowPaddingH)
        .padding(.vertical, KOKSettings.rowPaddingV)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 低频：管理服务商与凭据

    private var providerManagerView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button {
                    showingProviderManager = false
                } label: {
                    Label("返回当前服务", systemImage: "chevron.left")
                }
                .buttonStyle(KOKLinkButtonStyle())
                Spacer()
            }
            .padding(.horizontal, KOKSettings.pagePadding + KOKSettings.rowPaddingH)
            .padding(.top, 10)

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    SettingsSectionHeader("服务商", hint: "\(manager.providers.count) 个")
                    providerList
                }
                .frame(width: 190)
                .frame(maxHeight: .infinity, alignment: .top)

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            Color.clear.frame(height: 0).id("provider-detail-top")
                            if let provider = selectedProvider {
                                if provider.isBuiltIn {
                                    BuiltinProviderDetailView(provider: provider)
                                        .id(provider.id)
                                        .transition(.opacity)
                                } else {
                                    ProviderDetailView(provider: provider)
                                        .id(provider.id)
                                        .transition(.opacity)
                                }
                            } else {
                                emptyDetail
                            }
                        }
                        .padding(.bottom, 22)
                    }
                    .onChange(of: selectedProviderId) { _, _ in
                        proxy.scrollTo("provider-detail-top", anchor: .top)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .kokAnimation(KOKMotion.surface, value: selectedProviderId)
            }
            .padding(.horizontal, KOKSettings.pagePadding)
            .padding(.top, 4)
            .padding(.bottom, 22)
            .frame(maxWidth: KOKSettings.managerContentMaxWidth, maxHeight: .infinity, alignment: .topLeading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .environment(\.kokSettingsFlat, true)
        .transition(.opacity)
    }
    
    // MARK: 左侧：服务商列表
    
    private var providerList: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 2) {
                    if manager.providers.isEmpty {
                        Text("还没有服务商")
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 10)
                    } else {
                        ForEach(manager.providers) { provider in
                            ProviderRow(
                                provider: provider,
                                isSelected: selectedProviderId == provider.id
                            ) {
                                selectProvider(provider.id)
                            }
                        }
                    }
                }
                .padding(6)
            }

            SettingsRowDivider()

            HStack(spacing: 4) {
                Button {
                    showingAdd = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(IconButtonStyle())
                .help("添加服务商")
                .accessibilityLabel("添加服务商")
                
                Button {
                    providerToDelete = selectedProvider
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(IconButtonStyle())
                .disabled(selectedProvider == nil || selectedProvider?.isBuiltIn == true)
                .opacity((selectedProvider == nil || selectedProvider?.isBuiltIn == true) ? 0.4 : 1)
                .help("删除服务商")
                .accessibilityLabel("删除服务商")
                
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .settingsCard()
    }

    private func selectProvider(_ id: UUID?) {
        guard id != selectedProviderId else { return }
        // 首次进入直接用目标状态填上，不从「未选择」的占位态开始做过渡。
        if selectedProviderId == nil {
            selectedProviderId = id
            return
        }
        withAnimation(reduceMotion ? nil : KOKMotion.state) {
            selectedProviderId = id
        }
    }
    
    private var emptyDetail: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 70)
            Image(systemName: "server.rack")
                .font(.system(size: 32, weight: .medium))
                .foregroundStyle(KOKColor.inkMuted.opacity(0.55))
            Text("还没有配置服务商")
                .font(KOKType.title)
                .foregroundStyle(KOKColor.ink)
            Text("填一把 API Key，勾选要用的模型即可。")
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.inkSecondary)
                .multilineTextAlignment(.center)
            Button("添加服务商") { showingAdd = true }
                .buttonStyle(KOKPrimaryButtonStyle())
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

// MARK: - 服务商列表行

private struct ProviderRow: View {
    let provider: Provider
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false
    
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Circle()
                    .fill(provider.isEnabled ? KOKColor.success : KOKColor.inkMuted.opacity(0.4))
                    .frame(width: 7, height: 7)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(provider.name)
                            .font(KOKType.control)
                            .foregroundStyle(KOKColor.ink)
                            .lineLimit(1)

                        if !provider.hasAPIKey {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(KOKColor.warning)
                                .help("还没有填 API Key")
                        }
                    }
                    Text(provider.summary)
                        .font(KOKType.caption)
                        .foregroundStyle(KOKColor.inkSecondary)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected
                    ? KOKAccent.base.opacity(0.11)
                    : (hovering ? KOKColor.hoverFill : Color.clear),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { if hovering != $0 { hovering = $0 } }
        .kokAnimation(KOKMotion.feedback, value: hovering)
        .kokAnimation(KOKMotion.state, value: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - 右侧：服务商详情

private struct ProviderDetailView: View {
    let provider: Provider
    @ObservedObject var manager = EngineManager.shared
    
    @State private var nameDraft = ""
    @State private var keyDraft = ""
    @State private var urlDraft = ""
    @State private var noteDraft = ""
    @State private var websiteDraft = ""
    @State private var showingAddModel = false
    @State private var showingFetchModels = false
    @State private var editingModel: ProviderModel?
    @State private var modelToDelete: ProviderModel?
    @State private var testState: TestState = .idle
    @State private var testToken = UUID()
    @State private var testTask: Task<Void, Never>?
    @State private var isAdvancedExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
    private enum TestState: Hashable {
        case idle, running
        case ok(String)
        case failed(String)
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // ── 凭据 ──────────────────────────────────────────
            SettingsSectionHeader("凭据")
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsFieldRow("名称") {
                        SettingsTextField(text: $nameDraft)
                            .accessibilityLabel("名称")
                            .onChange(of: nameDraft) { _, value in
                                guard value != provider.name else { return }
                                mutate { $0.name = value }
                            }
                    }

                    SettingsRowDivider()

                    SettingsFieldRow("API Key") {
                        HStack(spacing: 8) {
                            // 占位符保持为空：标签已经说明是什么，长提示会把窄输入框挤到换行
                            SettingsTextField(text: $keyDraft, isSecure: true)
                                .frame(maxWidth: .infinity)
                                .layoutPriority(1)
                                .accessibilityLabel("API Key")
                                .onChange(of: keyDraft) { _, value in
                                    guard value != provider.apiKey else { return }
                                    mutate { $0.apiKey = value }
                                    invalidateTest()
                                }

                            Button("测试") { runTest() }
                                .buttonStyle(KOKSubtleButtonStyle())
                                .fixedSize()
                                .disabled(testState == .running || !canTest)
                                .help(testMissingReason ?? "发一条测试请求，验证 Key 和模型可用")
                        }
                    }

                    if let reason = testMissingReason {
                        SettingsRowDivider()
                        SettingsRawRow {
                            Label(reason, systemImage: "info.circle")
                                .font(KOKType.caption)
                                .foregroundStyle(KOKColor.inkMuted)
                        }
                    }

                    if testState != .idle {
                        SettingsRowDivider()
                        SettingsRawRow {
                            testResultRow
                                .id(testState)
                                .transition(.opacity)
                        }
                        .kokAnimation(KOKMotion.state, value: testState)
                    }
                }
            }
            SettingsNote(provider.type == .deepL
                 ? "Key 形如 xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx:fx。"
                 : "所有模型共用这把 Key。")

            // ── 备注与链接 ─────────────────────────────────────
            SettingsSectionHeader("备注与链接")
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsFieldRow("备注") {
                        SettingsTextField(text: $noteDraft)
                            .accessibilityLabel("备注")
                            .onChange(of: noteDraft) { _, value in
                                guard value != provider.note else { return }
                                mutate { $0.note = value }
                            }
                    }

                    SettingsRowDivider()

                    SettingsFieldRow("官网 / 控制台") {
                        HStack(spacing: 8) {
                            SettingsTextField(text: $websiteDraft)
                                .frame(maxWidth: .infinity)
                                .layoutPriority(1)
                                .accessibilityLabel("官网 / 控制台")
                                .onChange(of: websiteDraft) { _, value in
                                    guard value != provider.website else { return }
                                    mutate { $0.website = value }
                                }

                            Button("打开") { openWebsite() }
                                .buttonStyle(KOKSubtleButtonStyle())
                                .fixedSize()
                                .disabled(websiteURL == nil)
                        }
                    }
                }
            }
            SettingsNote("备注会显示在左侧列表上。")

            // ── 模型 ──────────────────────────────────────────
            if provider.type != .deepL {
                SettingsSectionHeader("模型")
                SettingsCard {
                    VStack(spacing: 0) {
                        if provider.models.isEmpty {
                            SettingsRawRow {
                                Text("还没有模型。")
                                    .font(KOKType.caption)
                                    .foregroundStyle(KOKColor.inkMuted)
                            }
                        } else {
                            ForEach(Array(provider.models.enumerated()), id: \.element.id) { index, model in
                                if index > 0 {
                                    SettingsRowDivider()
                                }
                                ModelRow(
                                    model: model,
                                    isTranslationDefault: manager.isTranslationDefault(model.id),
                                    isChatDefault: manager.isChatDefault(model.id),
                                    supportsChat: provider.type.supportsChat,
                                    onToggle: { enabled in
                                        var updated = model
                                        updated.isEnabled = enabled
                                        manager.updateModel(updated, in: provider.id)
                                    },
                                    onUseForTranslation: { manager.selectEngine(id: model.id) },
                                    onUseForChat: { manager.selectChatEngine(id: model.id) },
                                    onEdit: { editingModel = model },
                                    onDelete: { modelToDelete = model }
                                )
                            }
                        }

                        SettingsRowDivider()

                        SettingsRawRow {
                            HStack(spacing: 12) {
                                Button {
                                    showingFetchModels = true
                                } label: {
                                    Label("从服务商获取", systemImage: "arrow.down.circle")
                                }
                                .buttonStyle(KOKLinkButtonStyle())
                                .disabled(!provider.hasAPIKey)
                                .help(provider.hasAPIKey ? "调用模型列表接口，自动发现可用模型" : "请先填写 API Key")

                                Button {
                                    showingAddModel = true
                                } label: {
                                    Label("手动添加", systemImage: "plus")
                                }
                                .buttonStyle(KOKLinkButtonStyle())
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                SettingsNote("只有勾选的模型会出现在服务选择里；「译」「聊」设为对应用途的默认。")
            }

            // ── 高级 ──────────────────────────────────────────
            SettingsCard {
                VStack(spacing: 0) {
                    Button {
                        withAnimation(reduceMotion ? nil : KOKMotion.layout) {
                            isAdvancedExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(KOKColor.inkSecondary)
                                .rotationEffect(.degrees(isAdvancedExpanded ? 90 : 0))
                                .kokAnimation(KOKMotion.state, value: isAdvancedExpanded)
                            Text("高级")
                                .font(KOKType.control)
                                .foregroundStyle(KOKColor.ink)
                            Spacer(minLength: 8)
                            Text("接口地址与协议")
                                .font(KOKType.caption)
                                .foregroundStyle(KOKColor.inkMuted)
                        }
                        .padding(.horizontal, KOKSettings.rowPaddingH)
                        .padding(.vertical, KOKSettings.rowPaddingV)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("高级")
                    .accessibilityValue(isAdvancedExpanded ? "已展开" : "已折叠")

                    if isAdvancedExpanded {
                        SettingsRowDivider()
                        SettingsFieldRow("接口地址") {
                            SettingsTextField(text: $urlDraft)
                                .accessibilityLabel("接口地址")
                                .onChange(of: urlDraft) { _, value in
                                    guard value != provider.apiURL else { return }
                                    mutate { $0.apiURL = value }
                                    invalidateTest()
                                }
                        }

                        SettingsRowDivider()

                        SettingsRow("协议") {
                            Picker("", selection: Binding(
                                get: { provider.type },
                                set: { newType in mutate { $0.type = newType } }
                            )) {
                                ForEach(EngineConfig.EngineType.allCases, id: \.self) { type in
                                    Text(type.friendlyName).tag(type)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .fixedSize()
                            .accessibilityLabel("协议")
                        }

                        if provider.type == .gemini {
                            SettingsRowDivider()
                            SettingsRawRow {
                                Text("地址里的 {{MODEL}} 会被替换成所选模型 ID。")
                                    .font(KOKType.caption)
                                    .foregroundStyle(KOKColor.inkMuted)
                            }
                        }
                    }
                }
            }
            .padding(.top, 16)

            // ── 状态 ──────────────────────────────────────────
            SettingsSectionHeader("状态")
            SettingsCard {
                SettingsToggleRow(
                    "启用此服务商",
                    subtitle: "关闭后，其下所有模型都不可用。",
                    isOn: Binding(
                        get: { provider.isEnabled },
                        set: { value in mutate { $0.isEnabled = value } }
                    )
                )
            }
        }
        .onAppear { syncDrafts() }
        .onChange(of: provider.id) { _, _ in
            syncDrafts()
            invalidateTest()
        }
        .onChange(of: provider.models) { _, _ in
            invalidateTest()
        }
        .onDisappear {
            testTask?.cancel()
            testTask = nil
        }
        .sheet(isPresented: $showingAddModel) {
            ModelEditorSheet(model: nil) { model in
                manager.addModels([model], to: provider.id)
            }
            .environment(\.kokSettingsFlat, false)
        }
        .sheet(isPresented: $showingFetchModels) {
            FetchModelsSheet(provider: provider) { discovered in
                let existing = Set(provider.models.map(\.modelName))
                let fresh = discovered.filter { !existing.contains($0.id) }
                manager.addModels(
                    fresh.map { ProviderModel(id: UUID(), name: $0.name, modelName: $0.id, isEnabled: true) },
                    to: provider.id
                )
            }
            .environment(\.kokSettingsFlat, false)
        }
        .sheet(item: $editingModel) { model in
            ModelEditorSheet(model: model) { updated in
                manager.updateModel(updated, in: provider.id)
            }
            .environment(\.kokSettingsFlat, false)
        }
        .alert(
            "删除模型「\(modelToDelete?.name ?? "")」？",
            isPresented: Binding(
                get: { modelToDelete != nil },
                set: { if !$0 { modelToDelete = nil } }
            ),
            presenting: modelToDelete
        ) { model in
            Button("删除", role: .destructive) {
                manager.deleteModel(id: model.id)
                modelToDelete = nil
            }
            Button("取消", role: .cancel) { modelToDelete = nil }
        } message: { _ in
            Text("会从服务商里移除这个模型；正在使用它的用途会改用其它可用模型。")
        }
    }
    
    @ViewBuilder
    private var testResultRow: some View {
        switch testState {
        case .idle:
            EmptyView()
        case .running:
            HStack(spacing: 6) {
                ProgressView().scaleEffect(0.5)
                Text("正在测试…").font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
            }
        case .ok(let message):
            Label(message, systemImage: "checkmark.circle.fill")
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.success)
                .lineLimit(2)
        case .failed(let message):
            Label(message, systemImage: "xmark.circle.fill")
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.danger)
                .lineLimit(3)
        }
    }
    
    // MARK: 辅助
    
    private func mutate(_ change: (inout Provider) -> Void) {
        var updated = provider
        change(&updated)
        manager.updateProvider(updated)
    }
    
    private func syncDrafts() {
        nameDraft = provider.name
        keyDraft = provider.apiKey
        urlDraft = provider.apiURL
        noteDraft = provider.note
        websiteDraft = provider.website
    }
    
    /// 只有填了合法 http(s) 地址才能「打开」
    private var websiteURL: URL? {
        let trimmed = provider.website.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil
        else { return nil }
        return url
    }
    
    private func openWebsite() {
        guard let url = websiteURL else { return }
        NSWorkspace.shared.open(url)
    }
    
    /// 校验能不能发起测试：得有 Key，且（非 DeepL 时）至少有一个启用的模型
    private var canTest: Bool {
        guard !keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return provider.type == .deepL || !provider.enabledModels.isEmpty
    }
    
    /// 还缺什么才能测试。按钮灰着时必须说清楚，否则用户会反复点、以为按钮坏了。
    private var testMissingReason: String? {
        if keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "测试需要先填 API Key"
        }
        if provider.type != .deepL && provider.enabledModels.isEmpty {
            return "测试需要至少启用一个模型（先「从服务商获取」或「手动添加」）"
        }
        return nil
    }
    
    private func runTest() {
        let model = provider.enabledModels.first
        if provider.type != .deepL, model == nil { return }
        
        testTask?.cancel()
        let token = UUID()
        testToken = token
        testState = .running
        
        testTask = Task { @MainActor in
            let outcome = await EngineTester.test(
                name: provider.name,
                type: provider.type,
                apiURL: provider.apiURL,
                apiKey: provider.apiKey,
                modelName: model?.modelName ?? "",
                modelDisplayName: model?.name ?? "默认模型"
            )
            guard !Task.isCancelled, testToken == token else { return }
            testState = outcome.succeeded ? .ok(outcome.message) : .failed(outcome.message)
        }
    }

    /// 任何会改变「测试对象」的编辑都作废旧测试，防止旧结果漂到新配置上。
    private func invalidateTest() {
        testTask?.cancel()
        testTask = nil
        testToken = UUID()
        if testState != .idle { testState = .idle }
    }
}

// MARK: - 模型行

private struct ModelRow: View {
    let model: ProviderModel
    let isTranslationDefault: Bool
    let isChatDefault: Bool
    let supportsChat: Bool
    
    let onToggle: (Bool) -> Void
    let onUseForTranslation: () -> Void
    let onUseForChat: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    
    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { model.isEnabled }, set: onToggle))
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel("启用 \(model.name)")
            
            VStack(alignment: .leading, spacing: 2) {
                Text(model.name)
                    .font(KOKType.control)
                    .foregroundStyle(model.isEnabled ? KOKColor.ink : KOKColor.inkMuted)
                if model.modelName != model.name {
                    Text(model.modelName)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(KOKColor.inkSecondary)
                }
            }
            
            Spacer(minLength: 8)
            
            chip("译", active: isTranslationDefault, help: "设为翻译默认") {
                onUseForTranslation()
            }
            if supportsChat {
                chip("聊", active: isChatDefault, help: "设为对话默认") {
                    onUseForChat()
                }
            }
            
            Menu {
                Button("编辑…", action: onEdit)
                Divider()
                Button("删除", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 22)
            .help("更多")
            .accessibilityLabel("\(model.name) 的更多操作")
        }
        .padding(.horizontal, KOKSettings.rowPaddingH)
        .padding(.vertical, KOKSettings.rowPaddingV)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
    
    private func chip(_ title: String, active: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 22, height: 20)
                .background(active ? KOKAccent.base : KOKColor.surfaceSubtle)
                .foregroundStyle(active ? KOKAccent.onAccent : KOKColor.inkSecondary)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(active ? Color.clear : KOKColor.hairline, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .help(help)
        // 选中态只靠底色表达，读屏听不出哪个是当前默认：补上 isSelected 和「当前」。
        .accessibilityLabel(active ? "\(help)，当前" : help)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

// MARK: - 模型编辑弹窗

private struct ModelEditorSheet: View {
    let model: ProviderModel?
    let onSave: (ProviderModel) -> Void
    
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var modelName = ""
    
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model == nil ? "添加模型" : "编辑模型")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(KOKColor.ink)
                .accessibilityAddTraits(.isHeader)
            
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsFieldRow("显示名") {
                        SettingsTextField(placeholder: "如：混元 T1", text: $name)
                            .accessibilityLabel("显示名")
                    }
                    SettingsRowDivider()
                    SettingsFieldRow("模型 ID") {
                        SettingsTextField(placeholder: "如：hunyuan-t1", text: $modelName)
                            .accessibilityLabel("模型 ID")
                    }
                }
            }
            
            SettingsNote("会原样发给接口，需与服务商文档一致。")
            
            HStack(spacing: 8) {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(KOKSubtleButtonStyle())
                Button(model == nil ? "添加" : "保存") {
                    let result = ProviderModel(
                        id: model?.id ?? UUID(),
                        name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                        modelName: modelName.trimmingCharacters(in: .whitespacesAndNewlines),
                        isEnabled: model?.isEnabled ?? true
                    )
                    onSave(result)
                    dismiss()
                }
                .buttonStyle(KOKPrimaryButtonStyle())
                .disabled(name.isEmpty || modelName.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
        .background(KOKColor.windowFallback)
        .onAppear {
            name = model?.name ?? ""
            modelName = model?.modelName ?? ""
        }
    }
}

// MARK: - 添加服务商弹窗

struct AddProviderSheet: View {
    let onAdd: (Provider) -> Void
    
    @Environment(\.dismiss) private var dismiss

    init(initialTemplate: ProviderCatalog.Template? = nil, onAdd: @escaping (Provider) -> Void) {
        self.onAdd = onAdd
        _template = State(initialValue: initialTemplate)
    }
    
    /// 不给默认值：原先默认选中列表第一项（腾讯云 Token Plan），
    /// 不选服务商直接粘 Key，会把 OpenAI / DeepSeek 的 Key 发到腾讯云地址上。
    @State private var template: ProviderCatalog.Template?
    @State private var name = ""
    @State private var apiURL = ""
    @State private var apiKey = ""
    /// 当前候选模型列表：初始来自预设，可被「获取模型」替换/扩充
    @State private var models: [ProviderCatalog.ModelTemplate] = []
    @State private var selectedModels: Set<String> = []
    @State private var fetchState: FetchState = .idle
    @State private var testState: TestState = .idle
    @State private var fetchToken = UUID()
    @State private var testToken = UUID()
    
    private enum FetchState: Equatable {
        case idle
        case running
        case ok(String)
        case failed(String)
    }
    
    private enum TestState: Equatable {
        case idle
        case running
        case ok(String)
        case failed(String)
    }
    
    private var isCustom: Bool { template?.id == ProviderCatalog.custom.id }
    
    private var canFetch: Bool {
        template != nil
            && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !apiURL.isEmpty
    }
    
    private var pickedModels: [ProviderCatalog.ModelTemplate] {
        models.filter { selectedModels.contains($0.id) }
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("添加服务商")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(KOKColor.ink)
                    .accessibilityAddTraits(.isHeader)
                Text("选一个预设模板，填好 Key 后测试连接。")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkSecondary)
            }
            
            SettingsCard {
                VStack(spacing: 0) {
                    // 预设选择（按类别分组）
                    SettingsFieldRow("服务商") {
                        Picker("", selection: $template) {
                            Text("请选择服务商").tag(Optional<ProviderCatalog.Template>.none)
                            ForEach(ProviderCatalog.grouped) { group in
                                Section(group.category.rawValue) {
                                    ForEach(group.templates) { item in
                                        Label(item.name, systemImage: item.symbol).tag(Optional(item))
                                    }
                                }
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel("服务商")
                        .onChange(of: template) { _, newValue in
                            apply(template: newValue)
                        }
                    }

                    SettingsRowDivider()

                    SettingsFieldRow("名称") {
                        SettingsTextField(placeholder: "给这个服务商起个名", text: $name)
                            .accessibilityLabel("名称")
                    }

                    SettingsRowDivider()

                    SettingsFieldRow("API Key") {
                        SettingsTextField(
                            placeholder: template?.keyPlaceholder ?? "先选服务商，再填它的 API Key",
                            text: $apiKey,
                            isSecure: true
                        )
                        .accessibilityLabel("API Key")
                        .onChange(of: apiKey) { _, _ in
                            invalidateAsyncStatus()
                        }
                    }

                    if isCustom {
                        SettingsRowDivider()
                        SettingsFieldRow("接口地址") {
                            SettingsTextField(placeholder: "https://.../chat/completions", text: $apiURL)
                                .accessibilityLabel("接口地址")
                                .onChange(of: apiURL) { _, _ in
                                    invalidateAsyncStatus()
                                }
                        }
                    } else if let template {
                        // 选中后只读显示将要调用的地址：别让用户把 Key 发到不知情的地方
                        SettingsRowDivider()
                        SettingsFieldRow("接口地址") {
                            Text(template.apiURL)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(KOKColor.inkSecondary)
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        if let note = template.note {
                            SettingsRowDivider()
                            SettingsRawRow {
                                Text(note)
                                    .font(KOKType.caption)
                                    .foregroundStyle(KOKColor.inkSecondary)
                            }
                        }
                    } else {
                        SettingsRowDivider()
                        SettingsRawRow {
                            Text("先选一个服务商，再填 Key。")
                                .font(KOKType.caption)
                                .foregroundStyle(KOKColor.inkMuted)
                        }
                    }
                }
            }
            
            HStack(spacing: 8) {
                Button("测试连接") { runTest() }
                    .buttonStyle(KOKSubtleButtonStyle())
                    .disabled(!canTestConnection || testState == .running)
                    .help(canTestConnection
                          ? "发一条测试请求，验证 Key 和模型可用"
                          : "先选服务商、填 API Key，并至少勾一个模型")
                
                testStatusRow
                Spacer(minLength: 0)
            }
            
            // 按钮灰着时必须有一行看得见的说明（macOS 上 disabled 控件通常不响应 hover，
            // tooltip 很可能根本不显示），并且要说清缺的是 Key 还是模型
            if let reason = testMissingReason {
                Label(reason, systemImage: "info.circle")
                    .font(KOKType.caption)
                    .foregroundStyle(KOKColor.inkMuted)
            }
            
            // 模型：可以先用预设列表，也可以直接从服务商拉取
            SettingsSectionHeader(
                "模型",
                hint: models.isEmpty ? nil : "已选 \(selectedModels.count)/\(models.count)"
            )
            SettingsCard {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        if !models.isEmpty {
                            Button(selectedModels.count == models.count ? "取消全选" : "全选") {
                                if selectedModels.count == models.count {
                                    selectedModels.removeAll()
                                } else {
                                    selectedModels = Set(models.map(\.id))
                                }
                            }
                            .buttonStyle(KOKLinkButtonStyle())
                        }

                        Button {
                            fetchModels()
                        } label: {
                            Label("获取模型", systemImage: "arrow.down.circle")
                        }
                        .buttonStyle(KOKLinkButtonStyle())
                        .disabled(!canFetch || fetchState == .running)
                        .help(canFetch ? "调用模型列表接口，自动发现可用模型" : "请先填写 API Key 和接口地址")

                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, KOKSettings.rowPaddingH)
                    .padding(.vertical, KOKSettings.rowPaddingV)

                    SettingsRowDivider()

                    if models.isEmpty {
                        SettingsRawRow {
                            Text("点「获取模型」自动拉取，或稍后手动填写。")
                                .font(KOKType.caption)
                                .foregroundStyle(KOKColor.inkMuted)
                        }
                    } else {
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(Array(models.enumerated()), id: \.element.id) { index, item in
                                    if index > 0 {
                                        SettingsRowDivider()
                                    }
                                    SettingsCheckRow(
                                        title: item.name,
                                        detail: item.id,
                                        isOn: Binding(
                                        get: { selectedModels.contains(item.id) },
                                        set: { isOn in
                                            if isOn {
                                                selectedModels.insert(item.id)
                                            } else {
                                                selectedModels.remove(item.id)
                                            }
                                        }
                                    ))
                                }
                            }
                        }
                        .frame(height: min(132, CGFloat(models.count) * 28 + 4))
                    }
                }
            }
            
            fetchStatusRow

            HStack(spacing: 8) {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(KOKSubtleButtonStyle())
                Button("添加") { add() }
                    .buttonStyle(KOKPrimaryButtonStyle())
                    .disabled(!canAdd)
            }
        }
        .padding(20)
        .frame(width: 470)
        .background(KOKColor.windowFallback)
        .onAppear { apply(template: template) }
    }
    
    @ViewBuilder
    private var fetchStatusRow: some View {
        switch fetchState {
        case .idle:
            EmptyView()
        case .running:
            HStack(spacing: 6) {
                ProgressView().scaleEffect(0.5)
                Text("正在获取模型…").font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
            }
        case .ok(let message):
            Label(message, systemImage: "checkmark.circle.fill")
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.success)
                .lineLimit(2)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.warning)
                .lineLimit(3)
        }
    }
    
    private func apply(template newTemplate: ProviderCatalog.Template?) {
        invalidateAsyncStatus()
        // 切模板必须丢掉上一个服务商的 Key，避免把 A 的凭据发给 B。
        apiKey = ""
        guard let newTemplate else {
            name = ""
            apiURL = ""
            models = []
            selectedModels = []
            return
        }
        
        name = newTemplate.category == .custom ? "" : newTemplate.name
        apiURL = newTemplate.apiURL
        models = newTemplate.models
        selectedModels = Set(newTemplate.models.map(\.id))
    }
    
    @ViewBuilder
    private var testStatusRow: some View {
        switch testState {
        case .idle:
            EmptyView()
        case .running:
            HStack(spacing: 6) {
                ProgressView().scaleEffect(0.5)
                Text("正在测试…").font(KOKType.caption).foregroundStyle(KOKColor.inkSecondary)
            }
        case .ok(let message):
            Label(message, systemImage: "checkmark.circle.fill")
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.success)
                .lineLimit(2)
        case .failed(let message):
            Label(message, systemImage: "xmark.circle.fill")
                .font(KOKType.caption)
                .foregroundStyle(KOKColor.danger)
                .lineLimit(3)
        }
    }
    
    private var canTestConnection: Bool { testMissingReason == nil }
    
    /// 「测试连接」还缺什么：与详情页一致，说清缺的是服务商 / Key / 接口地址 / 模型
    private var testMissingReason: String? {
        guard let template else { return "先选一个服务商" }
        if apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "测试需要先填 API Key" }
        if isCustom && apiURL.isEmpty { return "测试需要先填接口地址" }
        if template.type != .deepL && pickedModels.isEmpty { return "测试需要至少勾选一个模型" }
        return nil
    }
    
    /// 添加之前就能验证 Key：不必先加进去、等第一次翻译失败才发现填错了
    private func runTest() {
        guard let template, canTestConnection else { return }
        let model = pickedModels.first
        
        testToken = UUID()
        let token = testToken
        testState = .running
        Task {
            let outcome = await EngineTester.test(
                name: name.isEmpty ? template.name : name,
                type: template.type,
                apiURL: apiURL,
                apiKey: apiKey,
                modelName: model?.id ?? "",
                modelDisplayName: model?.name ?? "默认模型"
            )
            guard testToken == token else { return }
            testState = outcome.succeeded ? .ok(outcome.message) : .failed(outcome.message)
        }
    }
    
    /// 用「临时的 Provider」去调模型列表接口，拉回来的结果合并进候选列表
    private func fetchModels() {
        guard let template else { return }
        let draft = Provider(
            id: UUID(),
            name: name.isEmpty ? template.name : name,
            type: template.type,
            apiURL: apiURL,
            apiKey: apiKey,
            isEnabled: true,
            models: []
        )
        
        fetchToken = UUID()
        let token = fetchToken
        fetchState = .running
        
        Task {
            do {
                let discovered = try await ModelDiscovery.fetchModels(for: draft)
                guard fetchToken == token else { return }
                let existing = Set(models.map(\.id))
                let fresh = discovered.filter { !existing.contains($0.id) }
                models = (models + fresh).sorted { $0.id < $1.id }
                selectedModels.formUnion(fresh.map(\.id))
                fetchState = .ok(fresh.isEmpty
                    ? "获取到 \(discovered.count) 个模型，都已在列表中"
                    : "获取到 \(discovered.count) 个模型，新增 \(fresh.count) 个并已勾选")
            } catch {
                guard fetchToken == token else { return }
                fetchState = .failed(error.localizedDescription)
            }
        }
    }

    private func invalidateAsyncStatus() {
        fetchToken = UUID()
        testToken = UUID()
        fetchState = .idle
        testState = .idle
    }
    
    private var canAdd: Bool {
        guard template != nil else { return false }
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if isCustom { return !apiURL.isEmpty }
        return true
    }
    
    private func toggle(_ id: String) {
        if selectedModels.contains(id) {
            selectedModels.remove(id)
        } else {
            selectedModels.insert(id)
        }
    }
    
    private func add() {
        guard let template else { return }
        let picked = pickedModels.map { ProviderModel(id: UUID(), name: $0.name, modelName: $0.id, isEnabled: true) }
        
        onAdd(Provider(
            id: UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            type: template.type,
            apiURL: apiURL,
            apiKey: apiKey,
            isEnabled: true,
            models: picked
        ))
        dismiss()
    }
}

// MARK: - 获取模型弹窗（已有服务商）

/// 调用服务商的模型列表接口，勾选后追加为模型。
/// 参考 CC Switch 的「获取模型」，失败时按状态码给可操作的提示。
struct FetchModelsSheet: View {
    let provider: Provider
    let onAdd: ([ProviderCatalog.ModelTemplate]) -> Void
    
    @Environment(\.dismiss) private var dismiss
    
    @State private var state: LoadState = .loading
    @State private var candidates: [ProviderCatalog.ModelTemplate] = []
    @State private var selected: Set<String> = []
    
    private enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("获取模型 · \(provider.name)")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(KOKColor.ink)
                .accessibilityAddTraits(.isHeader)
            
            switch state {
            case .loading:
                SettingsCard {
                    HStack(spacing: 8) {
                        ProgressView().scaleEffect(0.6)
                        Text("正在调用模型列表接口…")
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkSecondary)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
                }
                
            case .failed(let message):
                SettingsCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.warning)
                        Text("关掉后用「手动添加」。")
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkMuted)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
                }
                
            case .loaded:
                if candidates.isEmpty {
                    SettingsCard {
                        Text("返回的模型都已在列表里。")
                            .font(KOKType.caption)
                            .foregroundStyle(KOKColor.inkSecondary)
                            .padding(14)
                            .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
                    }
                } else {
                    SettingsSectionHeader(
                        "发现 \(candidates.count) 个新模型",
                        hint: "已选 \(selected.count)/\(candidates.count)",
                        actionTitle: selected.count == candidates.count ? "取消全选" : "全选"
                    ) {
                        if selected.count == candidates.count {
                            selected.removeAll()
                        } else {
                            selected = Set(candidates.map(\.id))
                        }
                    }
                    
                    SettingsCard {
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(Array(candidates.enumerated()), id: \.element.id) { index, item in
                                    if index > 0 {
                                        SettingsRowDivider()
                                    }
                                    SettingsCheckRow(
                                        title: item.name,
                                        detail: item.id,
                                        isOn: Binding(
                                            get: { selected.contains(item.id) },
                                            set: { isOn in
                                                if isOn {
                                                    selected.insert(item.id)
                                                } else {
                                                    selected.remove(item.id)
                                                }
                                            }
                                        )
                                    )
                                }
                            }
                        }
                        .frame(height: min(220, CGFloat(candidates.count) * 28 + 4))
                    }
                }
            }
            
            HStack(spacing: 8) {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(KOKSubtleButtonStyle())
                if case .loaded = state, !candidates.isEmpty {
                    Button("添加 \(selected.count) 个") {
                        onAdd(candidates.filter { selected.contains($0.id) })
                        dismiss()
                    }
                    .buttonStyle(KOKPrimaryButtonStyle())
                    .disabled(selected.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 470)
        .background(KOKColor.windowFallback)
        .task { await load() }
    }
    
    private func load() async {
        do {
            let discovered = try await ModelDiscovery.fetchModels(for: provider)
            let existing = Set(provider.models.map(\.modelName))
            candidates = discovered.filter { !existing.contains($0.id) }
            selected = Set(candidates.map(\.id))
            state = .loaded
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}
