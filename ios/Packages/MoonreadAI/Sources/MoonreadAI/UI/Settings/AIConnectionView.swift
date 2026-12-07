import MoonreadCoreBindings
import MoonreadDesign
import SwiftUI

struct AIConnectionView: View {
    @Environment(AIService.self) private var ai
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    let connectionID: String
    var startsEditingModels = false
    var startsLogin = false
    @State private var startedLogin = false
    @State private var editingModels = false
    @State private var confirmingRemoval = false
    @State private var removing = false
    @State private var removalFailed = false
    @State private var editingKey = false
    @State private var modelQuery = ""
    @State private var addingModel = false
    @State private var manualModel = ""
    @State private var manualContext = ""
    @State private var manualOutput = ""
    @State private var manualError = false
    @State private var apiKey = ""
    @State private var savingKey = false
    @State private var browser: AILoginBrowserPage?
    @State private var renaming = false
    @State private var name = ""
    @State private var authorizationCode = ""
    @State private var showingChatGPTWelcome = false
    @State private var usageVisit = UUID()
    private var connection: AIConnection? { ai.providers.connections.first { $0.id == connectionID } }
    private var authorizationURL: URL? {
        if case .browser(let request) = ai.providers.loginState(connectionID) { return request.url }
        return nil
    }
    var body: some View {
        ScrollView {
            if ai.availability.isAvailable, let connection {
                let connected = ai.providers.isLoggedIn(connection)
                let state = ai.providers.connectionState(connection)
                VStack(alignment: .leading, spacing: 24) {
                    identity(connection, connected: connected, state: state)
                    accountCard(connection, connected: connected, state: state)
                    AIConnectionUsageSection(
                        presentation: ai.usage.presentation(for: connection),
                        accent: theme.accent, surface: theme.surface, ink: theme.ink, secondary: theme.secondary
                    ) {
                        ai.usage.refresh(connectionID)
                    }
                    sharingCard
                    removalSection
                    if connected || !connection.models.isEmpty || ai.providers.modelError(connection.id) != nil {
                        modelSettings(connection, allowsAddingModel: connection.authMethod == .apiKey && connected)
                    }
                }
                .padding([.horizontal, .top], 20).padding(.bottom, 24)
                .frame(maxWidth: 600).frame(maxWidth: .infinity, alignment: .top)
            }
        }.themedPage().navigationTitle("AI 连接").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { Text("AI 连接").font(.headline).foregroundStyle(Color(uiColor: theme.ink)) }
            }
            .alert("移除这个连接？", isPresented: $confirmingRemoval) {
                Button("移除连接", role: .destructive) {
                    removing = true
                    Task {
                        if await ai.removeConnection(connectionID) { dismiss() } else { removalFailed = true }
                        removing = false
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("移除配置和本机凭证，保留已有对话。")
            }
            .alert("修改连接名称", isPresented: $renaming) {
                TextField("名称", text: $name)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    if let index = ai.providers.connections.firstIndex(where: { $0.id == connectionID }),
                        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    {
                        ai.providers.connections[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        ai.providers.saveConnections()
                    }
                }
            }
            .sheet(isPresented: $addingModel) {
                NavigationStack {
                    Form {
                        Section {
                            TextField("模型 ID", text: $manualModel).textInputAutocapitalization(.never).autocorrectionDisabled()
                            VStack(alignment: .leading, spacing: 8) {
                                TextField("上下文容量（tokens，必填）", text: $manualContext).keyboardType(.numberPad)
                                if manualError {
                                    Label("请填写有效容量，最大输出不能超过上下文容量。", systemImage: "exclamationmark.circle")
                                        .font(.footnote).foregroundStyle(Color(uiColor: theme.destructive))
                                }
                            }
                            TextField("最大输出（tokens，选填）", text: $manualOutput).keyboardType(.numberPad)
                        } footer: {
                            Text("最大输出不能超过上下文容量。")
                        }
                        .listRowBackground(Color(uiColor: theme.surface)).listRowSeparatorTint(Color(uiColor: theme.separator))
                    }.themedPage().navigationTitle("添加模型")
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { SystemToolbarButton("取消", role: .cancel) { addingModel = false } }
                            ToolbarItem(placement: .confirmationAction) {
                                SystemToolbarButton("保存", role: .confirm) {
                                    manualError = !ai.providers.addManualModel(
                                        connectionID: connectionID, id: manualModel, context: manualContext, output: manualOutput)
                                    if !manualError { addingModel = false }
                                }.disabled(manualModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || manualContext.isEmpty)
                            }
                        }
                }
            }
            .task {
                guard startsLogin, !startedLogin else { return }
                startedLogin = true
                guard let connection, connection.authMethod != .apiKey else { return }
                ai.providers.login(connectionID)
            }
            .onChange(of: addingModel) { _, presented in
                if !presented {
                    manualModel = ""
                    manualContext = ""
                    manualOutput = ""
                    manualError = false
                }
            }
            .background {
                if let browser {
                    AIWebAuthenticationBrowser(url: browser.url) { error in
                        if self.browser?.url == browser.url { self.browser = nil }
                        ai.providers.browserPresentationFailed(connectionID, url: browser.url, error: error)
                    }.id(browser.id).frame(width: 0, height: 0)
                }
            }
            .onChange(of: authorizationURL) { _, url in
                if let url, connection?.authMethod == .chatGPT {
                    browser = AILoginBrowserPage(url: url)
                } else if url == nil {
                    browser = nil
                }
            }
            .onChange(of: ai.providers.showingChatGPTWelcome) { _, value in showingChatGPTWelcome = value }
            .onAppear {
                showingChatGPTWelcome = ai.providers.showingChatGPTWelcome
                ai.usage.enterDetail(connectionID, visit: usageVisit)
            }
            .onDisappear { ai.usage.leaveDetail(connectionID, visit: usageVisit) }
            .alert("正在使用你的 ChatGPT 套餐", isPresented: $showingChatGPTWelcome) {
                Button("知道了") { ai.providers.acknowledgeChatGPTWelcome() }
            } message: {
                Text("此连接的 AI 请求使用你的 ChatGPT 套餐，用量与权限由 ChatGPT 管理。")
            }

    }
    private func identity(_ connection: AIConnection, connected: Bool, state: AIConnectionState) -> some View {
        let method = connection.authMethod == .apiKey ? "API Key" : String(localized: "账户登录")
        let trimmedName = connection.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let service = connection.serviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle = Text(verbatim: trimmedName == service ? method : "\(connection.serviceName) · \(method)")
            .font(.subheadline).foregroundStyle(Color(uiColor: theme.secondary))
        let status = connectionBadge(connection, connected: connected, state: state)
        return HStack(spacing: 14) {
            AIProviderIcon(providerID: connection.catalogID, accent: theme.accent).frame(width: 52, height: 52)
                .background(Color(uiColor: theme.surface), in: .rect(cornerRadius: 16))
                .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color(uiColor: theme.separator), lineWidth: 1) }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: connection.name).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        subtitle.fixedSize()
                        status.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        subtitle
                        status
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                name = connection.name
                renaming = true
            } label: {
                Label("修改连接名称", systemImage: "pencil").labelStyle(.iconOnly)
                    .foregroundStyle(Color(uiColor: theme.accent))
                    .frame(width: 24, height: 34).contentShape(.rect)
            }
            .buttonStyle(.bordered).tint(Color(uiColor: theme.accent)).controlSize(.small)
            .buttonBorderShape(.roundedRectangle(radius: 12))
            .frame(minWidth: LayoutTokens.hit, minHeight: LayoutTokens.hit)
            .accessibilityIdentifier("renameAIConnection")
        }
    }

    private func connectionBadge(_ connection: AIConnection, connected: Bool, state: AIConnectionState) -> some View {
        let tone: (LocalizedStringKey, UIColor)
        if connection.authMethod == .apiKey {
            tone = connected ? ("已配置", theme.accent) : ("未配置", theme.secondary)
        } else {
            tone =
                switch state {
                case .authorizing: ("正在授权", theme.accent)
                case .browser: ("等待授权", theme.accent)
                case .planPermissionRequired: ("需重新授权", theme.warning)
                case .needsLogin, .expired: ("授权已过期", theme.destructive)
                case .loginFailed: ("连接失败", theme.destructive)
                case .connected, .signedOut, .loadingModels, .modelsFailed:
                    connected ? ("已登录", theme.accent) : ("未登录", theme.secondary)
                }
        }
        return badge(tone.0, tone.1).accessibilityIdentifier("aiConnectionStatus")
    }

    private func badge(_ title: LocalizedStringKey, _ color: UIColor) -> some View {
        HStack(spacing: 5) {
            Circle().frame(width: 6, height: 6).accessibilityHidden(true)
            Text(title)
        }
        .font(.caption.weight(.semibold)).foregroundStyle(Color(uiColor: color))
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Color(uiColor: color).opacity(0.14), in: .capsule)
    }

    private func taskCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14, content: content)
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: theme.surface), in: .rect(cornerRadius: 20))
    }

    private var sharingCard: some View {
        let granted = ai.sharing.hasGrant(for: connectionID)
        let title = Text("数据共享许可").font(.headline).accessibilityAddTraits(.isHeader)
        let status = badge(granted ? "已授权" : "尚未授权", granted ? theme.accent : theme.secondary)
            .accessibilityIdentifier("aiDataSharingStatus")
        return taskCard {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    title.fixedSize()
                    Spacer(minLength: 0)
                    status.fixedSize()
                }
                VStack(alignment: .leading, spacing: 8) {
                    title
                    status
                }
            }
            secondary(
                granted ? "撤销会停止此连接的内容任务，下次发送前会重新询问。" : "首次向此连接发送内容前会询问许可。")
            if granted {
                Button(role: .destructive) {
                    ai.sharing.revoke(connectionID)
                } label: {
                    Text("撤销许可").frame(maxWidth: .infinity).foregroundStyle(Color(uiColor: theme.destructive))
                }
                .buttonStyle(.bordered).controlSize(.large).tint(Color(uiColor: theme.destructive))
                .accessibilityIdentifier("revokeAIDataSharing")
            }
        }
    }

    private var removalSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button(role: .destructive) {
                confirmingRemoval = true
            } label: {
                Label("移除连接", systemImage: "trash").frame(maxWidth: .infinity).foregroundStyle(Color(uiColor: theme.destructive))
            }
            .buttonStyle(.bordered).controlSize(.large).tint(Color(uiColor: theme.destructive))
            .disabled(removing || savingKey).accessibilityIdentifier("removeAIConnection")
            Text("移除配置和本机凭证，保留已有对话。").font(.footnote).foregroundStyle(Color(uiColor: theme.secondary))
            if removalFailed {
                Text("无法移除连接，请重试。").font(.footnote).foregroundStyle(Color(uiColor: theme.destructive))
            }
        }
    }

    private func accountCard(_ connection: AIConnection, connected: Bool, state: AIConnectionState) -> some View {
        taskCard {
            Text(connection.authMethod == .apiKey ? "凭证" : "账户").font(.headline).accessibilityAddTraits(.isHeader)
            if connection.authMethod == .apiKey {
                keyContent(connection, connected: connected)
            } else {
                accountContent(connection, connected: connected, state: state)
            }
        }
    }

    @ViewBuilder private func keyContent(_ connection: AIConnection, connected: Bool) -> some View {
        if connected && !editingKey {
            secondary("API Key 已安全保存在本机钥匙串中。")
            secondaryAction("更换 API Key", symbol: "key") { editingKey = true }
                .disabled(savingKey || ai.providers.loginConnectionID != nil)
                .accessibilityIdentifier("replaceAICredential")
        } else {
            if case .linkOnly(.kimiAccount(let url)) = AIUsageAdapter.capability(for: connection) {
                secondary("Kimi 会员可在 Kimi Code 控制台创建 API Key，然后粘贴到这里。会员权益与工具使用范围以 Kimi 的说明为准；月读不提供 Kimi 账户登录。")
                    .accessibilityIdentifier("kimiMembershipKeyGuide")
                externalLink("打开 Kimi Code 控制台", to: url).accessibilityIdentifier("kimiKeyConsoleLink")
            }
            SecureField("API Key", text: $apiKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                .disabled(savingKey).accessibilityIdentifier("aiAPIKeyDraft")
                .padding(12).background(Color(uiColor: theme.input), in: .rect(cornerRadius: 12))
            if let error = ai.providers.credentialErrors[connectionID] {
                Text(verbatim: error).font(.footnote).foregroundStyle(Color(uiColor: theme.destructive))
                    .accessibilityIdentifier("aiAPIKeyWriteError")
            }
            primary("保存 API Key") {
                savingKey = true
                Task {
                    let saved = await ai.providers.saveAPIKey(apiKey, for: connectionID)
                    savingKey = false
                    if saved {
                        apiKey = ""
                        editingKey = false
                    }
                }
            }.disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || savingKey)
                .accessibilityIdentifier("saveAIAPIKey")
            if savingKey { ProgressView().tint(Color(uiColor: theme.accent)) }
            if connected {
                secondaryAction("取消", role: .cancel) {
                    editingKey = false
                    apiKey = ""
                }.disabled(savingKey)
            }
        }
    }

    @ViewBuilder private func accountContent(_ connection: AIConnection, connected: Bool, state: AIConnectionState) -> some View {
        switch state {
        case .signedOut, .connected, .loadingModels, .modelsFailed:
            if connected {
                if case .linkOnly(.chatGPT(let url)) = AIUsageAdapter.capability(for: connection),
                    ai.providers.isUsingChatGPTPlan(connection)
                {
                    Label("正在使用 ChatGPT 套餐", systemImage: "checkmark.shield")
                        .font(.subheadline).foregroundStyle(Color(uiColor: theme.secondary))
                    externalLink("管理 ChatGPT 用量", to: url)
                } else {
                    secondary("账户会话有效，可正常拉取模型并发起请求。")
                }
                secondaryAction("重新登录", symbol: "person.crop.circle.badge.checkmark") { ai.providers.login(connectionID) }
                    .disabled(ai.providers.loginConnectionID != nil).accessibilityIdentifier("replaceAICredential")
            } else {
                secondary("登录账户后即可读取可用模型，并用于阅读问答与工具任务。")
                loginAction(connection.authMethod == .chatGPT ? "使用 ChatGPT 继续" : "登录账户")
                    .accessibilityIdentifier("loginAIConnection")
            }
        case .planPermissionRequired:
            problem("未允许使用 ChatGPT 套餐", detail: Text("你没有允许月读使用 ChatGPT 套餐，请重新授权以继续使用。"), tone: theme.warning)
                .accessibilityIdentifier("aiConnectionError")
            loginAction("重新授权").accessibilityIdentifier("reauthorizeChatGPTPlan")
        case .needsLogin, .expired:
            problem("授权已过期", detail: Text("请重新登录并完成授权。已有对话会保留。"), tone: theme.destructive)
                .accessibilityIdentifier("aiConnectionError")
            loginAction("重新登录").accessibilityIdentifier("loginAIConnection")
            if ai.providers.loginConnectionID != nil { secondary("另一连接正在授权，请先完成或取消该次登录。") }
        case .authorizing:
            VStack(alignment: .leading, spacing: 12) {
                authorizationProgress("正在准备授权…", detail: "正在建立登录会话，请稍候")
                cancelLogin
            }.accessibilityIdentifier("aiAuthorizing")
        case .browser(let request):
            if connection.authMethod == .openrouter {
                secondary("在登录页完成授权后，将页面提供的授权码粘贴到下方。")
                secondaryAction("打开登录页", symbol: "arrow.up.right") { browser = AILoginBrowserPage(url: request.url) }
                TextField("粘贴授权码", text: $authorizationCode)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(12).background(Color(uiColor: theme.input), in: .rect(cornerRadius: 12))
                    .accessibilityIdentifier("aiAuthorizationCode")
                primary("完成授权") {
                    let code = authorizationCode
                    authorizationCode = ""
                    ai.providers.submitAuthorizationCode(code, connectionID: connectionID)
                }.disabled(authorizationCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                authorizationProgress("等待浏览器完成授权…", detail: "如未自动跳转，可手动重新打开登录页")
                primary("打开登录页") { browser = AILoginBrowserPage(url: request.url) }
            }
            cancelLogin
        case .loginFailed(let error):
            problem("连接暂时失败", detail: Text(verbatim: error), tone: theme.destructive)
                .accessibilityIdentifier("aiConnectionError")
            loginAction("重试登录")
        }
    }

    private var cancelLogin: some View {
        secondaryAction("取消登录", role: .cancel) {
            authorizationCode = ""
            ai.providers.cancelLogin(connectionID)
        }
    }

    private func authorizationProgress(_ title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
        HStack(spacing: 12) {
            ProgressView().tint(Color(uiColor: theme.accent)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.footnote).foregroundStyle(Color(uiColor: theme.secondary))
            }
        }.accessibilityElement(children: .combine)
    }

    private func problem(_ title: LocalizedStringKey, detail: Text, tone: UIColor) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: "exclamationmark.circle").font(.subheadline.weight(.semibold))
                .foregroundStyle(Color(uiColor: tone))
            detail.font(.footnote).foregroundStyle(Color(uiColor: theme.secondary))
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: tone).opacity(0.10), in: .rect(cornerRadius: 14))
    }

    private func secondary(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.subheadline).foregroundStyle(Color(uiColor: theme.secondary))
    }

    private func externalLink(_ title: LocalizedStringKey, to url: URL) -> some View {
        Link(destination: url) {
            Label(title, systemImage: "arrow.up.right").font(.subheadline)
                .foregroundStyle(Color(uiColor: theme.accent)).frame(minHeight: LayoutTokens.hit).contentShape(.rect)
        }
    }

    private func loginAction(_ title: LocalizedStringKey) -> some View {
        primary(title) { ai.providers.login(connectionID) }.disabled(ai.providers.loginConnectionID != nil)
    }

    private func primary(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).fontWeight(.semibold).frame(maxWidth: .infinity) }
            .buttonStyle(ThemedProminentButtonStyle()).controlSize(.large)
    }

    private func secondaryAction(
        _ title: LocalizedStringKey, symbol: String? = nil, role: ButtonRole? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(role: role, action: action) {
            Group {
                if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
            }.fontWeight(.semibold).frame(maxWidth: .infinity).foregroundStyle(Color(uiColor: theme.accent))
        }.buttonStyle(ThemedSecondaryButtonStyle()).controlSize(.large)
    }

    private func modelSettings(_ connection: AIConnection, allowsAddingModel: Bool) -> some View {
        let models = AIModelSearch.filter(
            connection.models.map { ai.providers.model($0.id, in: connection) ?? $0 }, query: modelQuery, connection: connection,
            ai.providers)
        let enabled = connection.models.filter { ai.providers.isEnabled(modelID: $0.id, in: connection) }.count
        let searching = editingModels || connection.models.count > 12
        let refreshing = ai.providers.isRefreshing(connectionID)
        let modelError = ai.providers.modelError(connection.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("模型").font(.headline).accessibilityAddTraits(.isHeader)
                Text(verbatim: "\(enabled.formatted()) / \(connection.models.count.formatted())")
                    .foregroundStyle(Color(uiColor: theme.secondary))
                    .accessibilityLabel(Text("已启用 \(enabled) 个，共 \(connection.models.count) 个"))
                Spacer()
                if editingModels {
                    Menu {
                        let ids = models.map(\.id)
                        Button(
                            modelQuery.isEmpty ? String(localized: "启用全部") : String(localized: "启用 \(ids.count) 个结果"),
                            systemImage: "checkmark.circle"
                        ) {
                            ai.providers.setModels(ids, enabled: true, connectionID: connectionID)
                        }
                        Button(
                            modelQuery.isEmpty ? String(localized: "停用全部") : String(localized: "停用 \(ids.count) 个结果"), systemImage: "circle"
                        ) {
                            ai.providers.setModels(ids, enabled: false, connectionID: connectionID)
                        }
                    } label: {
                        Text("全部").foregroundStyle(Color(uiColor: theme.accent))
                    }.disabled(models.isEmpty).frame(minHeight: 44).accessibilityIdentifier("bulkAIModels")
                    Button("完成") { editingModels = false }.fontWeight(.semibold)
                        .foregroundStyle(Color(uiColor: theme.accent)).frame(minHeight: 44)
                        .accessibilityIdentifier("finishEditingAIModels")
                } else {
                    if refreshing {
                        ProgressView().tint(Color(uiColor: theme.accent)).accessibilityLabel("正在载入模型…").frame(width: 44, height: 44)
                    } else {
                        Button("刷新可用模型", systemImage: "arrow.clockwise") { Task { await ai.providers.refreshModels(connectionID) } }
                            .labelStyle(.iconOnly).foregroundStyle(Color(uiColor: theme.accent))
                            .frame(width: 44, height: 44).accessibilityIdentifier("refreshAIModels")
                    }
                    if !connection.models.isEmpty {
                        Button("编辑") { editingModels = true }.foregroundStyle(Color(uiColor: theme.accent))
                            .frame(minHeight: 44).accessibilityIdentifier("editAIModels")
                    }
                }
            }.buttonStyle(.borderless).tint(Color(uiColor: theme.accent))
            Text(verbatim: ai.providers.directorySummary(connection)).font(.footnote).foregroundStyle(Color(uiColor: theme.secondary))
            if !connection.modelID.isEmpty, !connection.models.contains(where: { $0.id == connection.modelID }) {
                Text("原先选择的型号已不在当前目录中，请重新选择。")
                    .font(.footnote).foregroundStyle(Color(uiColor: theme.secondary))
            }
            if let modelError {
                taskCard {
                    problem("模型目录刷新失败", detail: Text(verbatim: modelError), tone: theme.destructive)
                    secondaryAction("重新加载模型", symbol: "arrow.clockwise") { Task { await ai.providers.refreshModels(connectionID) } }
                        .disabled(refreshing)
                }.accessibilityIdentifier("aiConnectionError")
            }
            if searching {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color(uiColor: theme.secondary)).accessibilityHidden(true)
                    TextField("搜索模型", text: $modelQuery).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("searchAIConnectionModels")
                }.padding(14).background(Color(uiColor: theme.surface), in: .rect(cornerRadius: 14))
            }
            LazyVStack(spacing: 0) {
                if connection.models.isEmpty {
                    if refreshing {
                        ProgressView("正在载入模型…").padding(20)
                    } else {
                        ContentUnavailableView("当前目录未列出模型", systemImage: "sparkles")
                    }
                } else if models.isEmpty {
                    Text("没有匹配的模型").foregroundStyle(Color(uiColor: theme.secondary)).padding(20)
                }
                ForEach(models) { model in
                    if model.id != models.first?.id { ThemedDivider().padding(.horizontal, 18) }
                    modelRow(model, connection: connection)
                }
                if allowsAddingModel && !editingModels {
                    ThemedDivider().padding(.horizontal, 18)
                    Button {
                        addingModel = true
                    } label: {
                        Label("添加模型", systemImage: "plus").fontWeight(.semibold).foregroundStyle(Color(uiColor: theme.accent))
                            .frame(maxWidth: .infinity, minHeight: LayoutTokens.hit, alignment: .leading)
                            .padding(.horizontal, 18).contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityIdentifier("addAIConnectionModel")
                }
            }.frame(maxWidth: .infinity).background(Color(uiColor: theme.surface), in: .rect(cornerRadius: 20))
            if editingModels {
                Text("停用后不再提供给新的选择，已有选择不受影响。").font(.footnote).foregroundStyle(Color(uiColor: theme.secondary))
            } else if let notice = ai.providers.modelNotices[connection.id] {
                Text(verbatim: notice).font(.footnote).foregroundStyle(Color(uiColor: theme.secondary))
                    .accessibilityIdentifier("aiModelCatalogNotice")
            }
        }
        .onAppear { if startsEditingModels && !connection.models.isEmpty { editingModels = true } }
    }
    @ViewBuilder private func modelRow(_ model: AIModelOption, connection: AIConnection) -> some View {
        let disabled = !ai.providers.isEnabled(modelID: model.id, in: connection)
        let isDefault = ai.providers.defaultTextConnectionID == connection.id && connection.modelID == model.id
        if editingModels {
            Toggle(
                isOn: Binding(
                    get: { ai.providers.isEnabled(modelID: model.id, in: connection) },
                    set: { ai.providers.setModels([model.id], enabled: $0, connectionID: connection.id) })
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: model.name)
                    if isDefault { Text("默认对话").font(.caption).foregroundStyle(Color(uiColor: theme.secondary)) }
                }
            }.tint(Color(uiColor: theme.accent)).padding(.horizontal, 18).padding(.vertical, 10).frame(minHeight: 44)
                .accessibilityIdentifier("aiModelEnabled-\(connection.id)-\(model.id)")
        } else {
            NavigationLink {
                AIModelDetailView(connectionID: connection.id, modelID: model.id)
                    .environment(ai)
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: model.name)
                        if model.isListed == false {
                            Text("此连接的目录未列出该型号").font(.caption).foregroundStyle(Color(uiColor: theme.secondary))
                        } else if let resolved = ai.providers.model(model.id, in: connection),
                            resolved.capabilities?.text == nil && resolved.capabilities?.imageOutput == nil
                        {
                            Text("能力资料尚未补齐").font(.caption).foregroundStyle(Color(uiColor: theme.secondary))
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(Color(uiColor: disabled ? theme.secondary : theme.ink))
                    if disabled { Text("未启用").font(.caption).foregroundStyle(Color(uiColor: theme.secondary)) }
                    if isDefault {
                        Image(systemName: "checkmark").foregroundStyle(Color(uiColor: theme.accent)).accessibilityLabel("默认文本模型")
                    }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color(uiColor: theme.secondary))
                }.padding(.horizontal, 18).padding(.vertical, 16).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("aiConnectionModel-\(connection.id)-\(model.id)")
        }
    }
}
private struct AILoginBrowserPage: Identifiable {
    let url: URL
    var id: URL { url }
}
