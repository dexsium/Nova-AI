import SwiftUI
import Charts
import AVFoundation
import UniformTypeIdentifiers
import LocalAuthentication
import UserNotifications

@main struct NovaAIApp: App {
    @UIApplicationDelegateAdaptor(PushDelegate.self) var pushDelegate
    @StateObject private var state=NovaState()
    @AppStorage("appearance") private var appearance="system"
    var body: some Scene {
        WindowGroup { RootView().environmentObject(state).preferredColorScheme(appearance=="dark" ? .dark : appearance=="light" ? .light : nil) }
    }
}
struct RootView:View {
    @EnvironmentObject var state:NovaState
    @Environment(\.scenePhase) var phase
    @AppStorage("faceID") private var faceID=false
    @State private var unlocked=false
    @State private var historyOpen = false
    @State private var selection = 0
    @State private var historyRevision = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body:some View {
        Group {
            if faceID && !unlocked { VStack(spacing:20){Image(systemName:"lock.shield").font(.system(size:54));Text("Nova AI защищена").font(.title2.bold());Button("Разблокировать",action:unlock).buttonStyle(.borderedProminent)} }
            else if state.current==nil { PairView() }
            else {
                ZStack(alignment: .leading) {
                    TabView(selection: $selection) {
                        ChatView(history: $historyOpen, historyRevision: historyRevision).tabItem {Label("Чаты",systemImage:"bubble.left.and.bubble.right")}.tag(0)
                        ProjectsView().tabItem {Label("Проекты",systemImage:"folder")}.tag(1)
                        JobsView().tabItem {Label("Задания",systemImage:"list.bullet.rectangle")}.tag(2)
                        ComputerView().tabItem {Label("Компьютер",systemImage:"desktopcomputer")}.tag(3)
                        SettingsView().tabItem {Label("Настройки",systemImage:"gearshape")}.tag(4)
                    }.tint(NovaPalette.accent)
                    .accessibilityHidden(historyOpen)
                    if historyOpen {
                        Color.black.opacity(0.46).ignoresSafeArea()
                            .onTapGesture { historyOpen = false }
                            .accessibilityHidden(true)
                            .transition(.opacity).zIndex(1)
                        GeometryReader { geo in
                            HistoryView(choose: { chat in
                                historyOpen = false
                                selection = 0
                                historyRevision += 1
                                Task { await state.open(chat) }
                            }, newChat: {
                                historyOpen = false
                                selection = 0
                                historyRevision += 1
                                state.newChat()
                            }, close: {
                                historyOpen = false
                            }, openSettings: {
                                historyOpen = false
                                selection = 4
                            })
                            .frame(width: min(geo.size.width * 0.88, 400), height: geo.size.height)
                            .background { NovaPalette.canvas.ignoresSafeArea(edges: [.top, .bottom]) }
                            .overlay(alignment: .trailing) { Rectangle().fill(NovaPalette.line).frame(width: 1).ignoresSafeArea(edges: [.top, .bottom]) }
                            .shadow(color: .black.opacity(0.22), radius: 18, x: 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .transition(reduceMotion ? .opacity : .move(edge: .leading))
                        .zIndex(2)
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.26), value: historyOpen)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for:Notification.Name("NovaPushToken"))){_ in Task{await state.registerPush()}}
        .onReceive(NotificationCenter.default.publisher(for:Notification.Name("NovaPushJob"))){_ in Task{await state.openPushJob()}}
        .onChange(of:phase){_,value in if value == .active {Task{await state.refresh()}};if value == .background && faceID {unlocked=false}}
        .alert("Nova AI",isPresented:Binding(get:{!state.error.isEmpty},set:{if !$0 {state.error=""}})){Button("Хорошо"){state.error=""}} message:{Text(state.error)}
    }
    private func unlock(){let context=LAContext();context.evaluatePolicy(.deviceOwnerAuthentication,localizedReason:"Открыть Nova AI"){success,_ in DispatchQueue.main.async{unlocked=success}}}
}
struct PairView:View {
    @EnvironmentObject var state:NovaState
    @State private var address=""
    @State private var invitation=""
    @State private var pasted=""
    @State private var scanning=false
    private enum PairField: Hashable { case address, invitation, pasted }
    @FocusState private var pairFocused: PairField?
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:22){
                    Image(systemName:"sparkles.rectangle.stack").font(.system(size:58,weight:.thin)).foregroundStyle(NovaPalette.accent)
                    Text("Ваш ИИ,\nваш компьютер").font(.system(.largeTitle,design:.rounded,weight:.bold))
                    Text("Подключите Nova AI Host, чтобы общаться с локальной моделью и управлять проектами.").foregroundStyle(.secondary)
                    Button {pairFocused=nil;scanning=true} label:{Label("Сканировать QR-код",systemImage:"qrcode.viewfinder").frame(maxWidth:.infinity)}.buttonStyle(.borderedProminent).tint(NovaPalette.accent)
                    TextField("HTTPS-адрес Host",text:$address).focused($pairFocused, equals: .address).textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().padding(12).background(.thinMaterial,in:RoundedRectangle(cornerRadius:12))
                    SecureField("Одноразовое приглашение",text:$invitation).focused($pairFocused, equals: .invitation).padding(12).background(.thinMaterial,in:RoundedRectangle(cornerRadius:12))
                    Button("Подключить"){pairFocused=nil;Task{await state.pair(address:address,invitation:invitation)}}.buttonStyle(.bordered).disabled(address.isEmpty || invitation.isEmpty || state.busy)
                    TextField("Или вставьте JSON приглашения",text:$pasted,axis:.vertical).focused($pairFocused, equals: .pasted).padding(12).background(.thinMaterial,in:RoundedRectangle(cornerRadius:12))
                    Button("Импортировать приглашение"){pairFocused=nil;parse(pasted)}.disabled(pasted.isEmpty)
                    if state.busy{ProgressView()}
                }.padding(24)
            }.scrollDismissesKeyboard(.immediately).navigationTitle("Nova AI").toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Готово") { pairFocused=nil } } }.sheet(isPresented:$scanning){QRScanner{value in scanning=false;parse(value)}}
        }
    }
    private func parse(_ value:String){do{let invite=try JSONDecoder().decode(Invitation.self,from:Data(value.utf8));Task{await state.pair(invite)}}catch{state.error="Некорректное приглашение"}}
}
struct QRScanner:UIViewControllerRepresentable {
    let result:(String)->Void
    func makeUIViewController(context:Context)->QRController{let c=QRController();c.result=result;return c}
    func updateUIViewController(_ uiViewController:QRController,context:Context){}
}
final class QRController:UIViewController,AVCaptureMetadataOutputObjectsDelegate {
    var result:((String)->Void)?
    let session=AVCaptureSession()
    override func viewDidLoad(){super.viewDidLoad();view.backgroundColor = .black
        guard let camera=AVCaptureDevice.default(for:.video),let input=try? AVCaptureDeviceInput(device:camera),session.canAddInput(input) else{return}
        session.addInput(input);let output=AVCaptureMetadataOutput();guard session.canAddOutput(output) else{return};session.addOutput(output);output.setMetadataObjectsDelegate(self,queue:.main);output.metadataObjectTypes=[.qr]
        let layer=AVCaptureVideoPreviewLayer(session:session);layer.videoGravity = .resizeAspectFill;layer.frame=view.bounds;view.layer.addSublayer(layer)
        session.startRunning()
    }
    override func viewDidDisappear(_ animated:Bool){super.viewDidDisappear(animated);session.stopRunning()}
    func metadataOutput(_ output:AVCaptureMetadataOutput,didOutput metadataObjects:[AVMetadataObject],from connection:AVCaptureConnection){if let code=metadataObjects.first as? AVMetadataMachineReadableCodeObject,let value=code.stringValue,let result{self.result=nil;session.stopRunning();result(value)}}
}
// Nova AI visual language: neutral surfaces, indigo accent, native typography.
enum NovaPalette {
    static let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.71, green: 0.72, blue: 1, alpha: 1) : UIColor(red: 0.31, green: 0.32, blue: 0.65, alpha: 1)
    })
    static let canvas = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.065, green: 0.069, blue: 0.082, alpha: 1) : UIColor(red: 0.98, green: 0.98, blue: 0.99, alpha: 1)
    })
    static let surface = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.13, green: 0.14, blue: 0.17, alpha: 1) : .white
    })
    static let line = Color.primary.opacity(0.10)
}
private struct NovaMark: View {
    var size: CGFloat = 40
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28)
                .fill(NovaPalette.accent.opacity(0.15))
            Image(systemName: "sparkle")
                .font(.system(size: size * 0.51, weight: .semibold))
                .foregroundStyle(NovaPalette.accent)
        }.frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
private struct NovaIconButton: View {
    let icon: String
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}
private struct NovaActivity: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let detail: String
    let active: Bool
    var body: some View {
        HStack(spacing: 12) {
            NovaMark(size: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if active {
                TimelineView(.animation(minimumInterval: 0.18, paused: reduceMotion)) { context in
                    let step = Int(context.date.timeIntervalSinceReferenceDate * 5) % 3
                    HStack(spacing: 4) {
                        ForEach(0..<3) { index in
                            Circle().fill(NovaPalette.accent)
                                .frame(width: 6, height: 6)
                                .opacity(reduceMotion || step == index ? 1 : 0.25)
                                .scaleEffect(reduceMotion || step == index ? 1 : 0.78)
                        }
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: step)
                    .accessibilityHidden(true)
                }
            }
        }
        .padding(12)
        .background(NovaPalette.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(NovaPalette.line) }
        .accessibilityElement(children: .combine)
    }
}
struct ChatView: View {
    @EnvironmentObject var state: NovaState
    @State private var prompt = ""
    @Binding var history: Bool
    let historyRevision: Int
    @State private var importer = false
    @State private var modelPicker = false
    @State private var greeting = NovaGreeting.next()
    @FocusState private var composerFocused: Bool
    private struct Mode: Identifiable { let id: String; let title: String; let icon: String; init(_ id: String, _ title: String, _ icon: String) { self.id = id; self.title = title; self.icon = icon } }
    private let modes = [Mode("chat", "Чат", "bubble"), Mode("code", "Код", "chevron.left.forwardslash.chevron.right"), Mode("analysis", "Анализ", "chart.bar.xaxis"), Mode("audit", "Аудит", "checkmark.shield"), Mode("plan", "План", "list.bullet")]
    private var running: Bool { state.activeJob.map { !$0.terminal } ?? false }
    private var canSend: Bool {
        !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !state.busy && state.connected && !state.model.isEmpty && (state.mode == "chat" || state.project != nil)
    }
    private var connection: String {
        state.connected ? "Подключен" : "Нет соединения"
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header.simultaneousGesture(TapGesture().onEnded { composerFocused = false })
                transcript
                composer
            }
            .background(NovaPalette.canvas)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(composerFocused ? .hidden : .visible, for: .tabBar)
            .sheet(isPresented: $modelPicker) { ReasoningPicker().presentationDetents([.large]) }
            .fileImporter(isPresented: $importer, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { for url in urls { state.addFile(url) } }
            }
            .onAppear { if state.messages.isEmpty { greeting = NovaGreeting.next(excluding: greeting) } }
            .onDisappear { composerFocused = false }
            .onChange(of: state.activeChat) { _, _ in composerFocused = false }
            .onChange(of: historyRevision) { _, _ in
                composerFocused = false
                prompt = ""
                greeting = NovaGreeting.next(excluding: greeting)
            }
        }
    }
    private func startNewChat() {
        composerFocused = false
        prompt = ""
        greeting = NovaGreeting.next(excluding: greeting)
        state.newChat()
    }
    private var header: some View {
        HStack(spacing: 10) {
            NovaIconButton(icon: "sidebar.left", title: "История чатов") {
                composerFocused = false
                history = true
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Nova AI").font(.system(size: 20, weight: .semibold))
                HStack(spacing: 5) {
                    Circle().fill(state.connected ? Color.green : Color.orange).frame(width: 7, height: 7)
                    Text(connection).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            NovaIconButton(icon: "square.and.pencil", title: "Новый чат") {
                startNewChat()
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(NovaPalette.line).frame(height: 1) }
    }
    private var transcript: some View {
        ScrollViewReader { proxy in
            GeometryReader { geo in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        if state.messages.isEmpty && state.events.isEmpty && state.activeJob == nil && !state.busy {
                            welcome.frame(minHeight: max(210, geo.size.height - 44))
                        }
                        ForEach(state.messages) { message in
                            MessageView(message: message).simultaneousGesture(TapGesture().onEnded { composerFocused = false })
                        }
                        if state.busy && !running { NovaActivity(title: "Отправляю запрос…", detail: "Ожидаю подтверждения от Host", active: true) }
                        if let job = state.activeJob {
                            if !job.terminal {
                                NovaActivity(title: activityTitle(job), detail: activityDetail(job), active: state.connected && liveStatus(job) != "waiting" && !state.approvals.contains(where: { $0.job == job.id }) && state.events.last?.kind != "error")
                                let content = state.events.filter { $0.kind == "content" }.map { $0.text }.joined()
                                if !content.isEmpty {
                                    NovaMessageText(content: content).simultaneousGesture(TapGesture().onEnded { composerFocused = false })
                                }
                            }
                            if state.events.contains(where: { $0.kind != "content" }) {
                                DisclosureGroup {
                                    AgentLog(events: state.events, showContent: false)
                                } label: {
                                    Label("Ход работы", systemImage: "list.bullet.rectangle")
                                        .font(.subheadline.weight(.medium))
                                }
                                .padding(14).background(NovaPalette.surface, in: RoundedRectangle(cornerRadius: 16))
                                .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(NovaPalette.line) }
                            }
                            if job.terminal {
                                Label(statusTitle(job.status), systemImage: job.status == "completed" ? "checkmark.circle" : "info.circle")
                                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            }
                        }
                        ForEach(state.approvals) { approval in ApprovalView(approval: approval) }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(maxWidth: 700)
                    .padding(.horizontal, 20).padding(.vertical, 20)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .scrollDismissesKeyboard(.immediately)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { composerFocused = false })
                .onChange(of: state.messages.count) { _, _ in
                    if !composerFocused { proxy.scrollTo("end", anchor: .bottom) }
                }
                .onChange(of: state.events.count) { _, count in
                    if !composerFocused && count % 8 == 0 { proxy.scrollTo("end", anchor: .bottom) }
                }
                .onChange(of: state.activeChat) { _, _ in
                    proxy.scrollTo("end", anchor: .bottom)
                }
            }
        }
    }
    private func liveStatus(_ job: Job) -> String {
        state.events.last(where: { $0.kind == "status" })?.payload["status"]?.string ?? job.status
    }
    private func activityTitle(_ job: Job) -> String {
        if !state.connected { return "Связь прервана" }
        if liveStatus(job) == "waiting" || state.approvals.contains(where: { $0.job == job.id }) { return "Ожидаю разрешения" }
        if liveStatus(job) == "queued" { return "В очереди" }
        guard let last = state.events.last else { return "Ожидаю модель…" }
        switch last.kind {
        case "reasoning_content": return "Думаю…"
        case "content": return "Пишу ответ…"
        case "tool_start": return "Выполняю инструмент…"
        case "tool_result": return "Обрабатываю результат…"
        case "plan": return "Составляю план…"
        case "approval": return "Ожидаю разрешения"
        case "summary": return "Подвожу итог…"
        case "status": return liveStatus(job) == "running" ? "Ожидаю модель…" : statusTitle(liveStatus(job))
        case "error": return "Host сообщил об ошибке"
        default: return "Задача выполняется…"
        }
    }
    private func activityDetail(_ job: Job) -> String {
        if !state.connected { return "Пытаюсь восстановить соединение с Host" }
        if liveStatus(job) == "waiting" || state.approvals.contains(where: { $0.job == job.id }) { return "Проверьте запрос на подтверждение ниже" }
        if let event = state.events.last {
            return "Последнее событие: " + Date(timeIntervalSince1970: event.created).formatted(date: .omitted, time: .standard)
        }
        return "Запрос принят Host"
    }
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(greeting)
                .font(.title3.weight(.medium))
                .fixedSize(horizontal: false, vertical: true).onTapGesture { composerFocused = false }
            VStack(spacing: 8) {
                suggestion("Написать код", icon: "chevron.left.forwardslash.chevron.right", draft: "Помоги написать код: ")
                suggestion("Разобраться в задаче", icon: "lightbulb", draft: "Помоги разобраться в задаче: ")
            }.padding(.top, 8)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func suggestion(_ title: String, icon: String, draft: String) -> some View {
        Button {
            prompt = draft
            composerFocused = false
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(NovaPalette.accent).frame(width: 24)
                Text(title).font(.subheadline.weight(.medium))
                Spacer()
                Image(systemName: "arrow.up.left").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(14).background(NovaPalette.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(NovaPalette.line) }
        }.buttonStyle(.plain)
    }
    private var modelMenu: some View {
        Button {
            composerFocused = false
            modelPicker = true
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "brain")
                    .foregroundStyle(NovaPalette.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ReasoningLevel.title(state.reasoningEffort)).font(.caption.weight(.semibold))
                    Text(state.model.isEmpty ? "Выбрать модель" : state.model)
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(NovaPalette.canvas, in: RoundedRectangle(cornerRadius: 13))
        }.buttonStyle(.plain)
        .accessibilityLabel("Модель и уровень рассуждения")
    }
    private var modeMenu: some View {
        Menu {
            Section("Инструменты проекта") {
                ForEach(modes) { item in
                    Button { state.mode = item.id; if item.id == "chat" { state.project = nil } } label: {
                        Label(item.id == "chat" ? "Без проекта" : item.title, systemImage: state.mode == item.id ? "checkmark" : item.icon)
                    }
                }
            }
        } label: {
            Image(systemName: state.mode == "chat" ? "slider.horizontal.3" : (modes.first(where: { $0.id == state.mode })?.icon ?? "folder"))
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(state.mode == "chat" ? Color.primary : NovaPalette.accent)
                .frame(width: 38, height: 44)
        }.accessibilityLabel("Инструменты проекта")
    }
    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if state.mode != "chat" {
                Picker((modes.first(where: { $0.id == state.mode })?.title ?? "Проект") + " · проект", selection: $state.project) {
                    Text("Выберите проект").tag(String?.none)
                    ForEach(state.projects) { Text($0.name).tag(Optional($0.id)) }
                }.pickerStyle(.menu).font(.subheadline)
                .simultaneousGesture(TapGesture().onEnded { composerFocused = false })
            }
            if !state.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(state.attachments) { attachment in
                            Button { state.attachments.removeAll { $0.id == attachment.id } } label: {
                                Label(attachment.name, systemImage: "xmark.circle.fill")
                                    .font(.caption).lineLimit(1).padding(8)
                                    .background(NovaPalette.canvas, in: Capsule())
                            }.buttonStyle(.plain)
                        }
                    }
                }.simultaneousGesture(TapGesture().onEnded { composerFocused = false })
            }
            TextField("Спроси что угодно", text: $prompt, axis: .vertical)
                .font(.body).lineLimit(1...6)
                .focused($composerFocused)
                .padding(.horizontal, 5).padding(.top, 5)
                .accessibilityIdentifier("nova.composer")
            HStack(spacing: 7) {
                NovaIconButton(icon: "paperclip", title: "Прикрепить файл") {
                    composerFocused = false
                    importer = true
                }
                modeMenu
                modelMenu.layoutPriority(-1)
                Spacer(minLength: 0)
                if composerFocused {
                    NovaIconButton(icon: "keyboard.chevron.compact.down", title: "Скрыть клавиатуру") {
                        composerFocused = false
                    }.accessibilityIdentifier("nova.hideKeyboard")
                }
                Button {
                    if let job = state.activeJob, !job.terminal {
                        composerFocused = false
                        Task { await state.stop(job.id) }
                    } else if canSend {
                        let text = prompt
                        composerFocused = false
                        prompt = ""
                        Task { await state.send(text) }
                    }
                } label: {
                    Image(systemName: running ? "stop.fill" : "arrow.up")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color(uiColor: .systemBackground))
                        .frame(width: 42, height: 42)
                        .background(Color.primary.opacity(running || canSend ? 1 : 0.22), in: Circle())
                }.buttonStyle(.plain)
                .disabled(!running && !canSend)
                .accessibilityLabel(running ? "Остановить" : "Отправить")
            }.simultaneousGesture(TapGesture().onEnded { composerFocused = false })
        }
        .padding(11)
        .background { RoundedRectangle(cornerRadius: 23).fill(NovaPalette.surface).onTapGesture { composerFocused = false } }
        .overlay { RoundedRectangle(cornerRadius: 23).strokeBorder(composerFocused ? NovaPalette.accent.opacity(0.50) : NovaPalette.line).allowsHitTesting(false) }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}
private struct NovaMessageText: View {
    let content: String
    var body: some View { NovaRenderedMessage(content: content) }
}
struct MessageView: View {
    let message: Message
    private var isUser: Bool { message.role == "user" }
    var body: some View {
        if isUser {
            HStack(alignment: .top) {
                Spacer(minLength: 38)
                Text(message.content)
                    .font(.body).lineSpacing(4).textSelection(.enabled)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(NovaPalette.surface, in: RoundedRectangle(cornerRadius: 20))
                    .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(NovaPalette.line) }
                    .contextMenu { Button { UIPasteboard.general.string = message.content } label: { Label("Копировать", systemImage: "doc.on.doc") } }
            }
        } else {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 8) { NovaMark(size: 28); Text("Nova AI").font(.subheadline.weight(.semibold)) }
                NovaMessageText(content: message.content)
                HStack(spacing: 18) {
                    Button { UIPasteboard.general.string = message.content } label: { Image(systemName: "doc.on.doc") }
                        .accessibilityLabel("Копировать ответ")
                    ShareLink(item: message.content) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Поделиться ответом")
                }.font(.system(size: 15)).foregroundStyle(.secondary).buttonStyle(.plain)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
private enum NovaGreeting {
    static let lines = [
        "Большие идеи начинаются с простого вопроса.",
        "Что сегодня стоит узнать?",
        "Любопытство — начало любого открытия.",
        "Давай разберёмся в том, что важно.",
        "Хорошая идея ждёт своего вопроса.",
        "Маленький шаг может изменить многое.",
        "От вопроса до решения — один разговор.",
        "Сегодня отличный день, чтобы создать что-то новое.",
        "Сложное становится проще, когда делишь его на части."
    ]
    static func next(excluding previous: String? = nil) -> String {
        lines.filter { $0 != previous }.randomElement() ?? lines[0]
    }
}
private enum ReasoningLevel: String, CaseIterable, Identifiable {
    case auto, low, medium, high
    var id: String { rawValue }
    var name: String {
        switch self { case .auto: "Авто"; case .low: "Быстро"; case .medium: "Сбалансированно"; case .high: "Глубоко" }
    }
    var detail: String {
        switch self {
        case .auto: "Настройки модели по умолчанию"
        case .low: "Для простых вопросов"
        case .medium: "Для задач с несколькими шагами"
        case .high: "Для сложных задач и программирования"
        }
    }
    var icon: String {
        switch self { case .auto: "sparkle"; case .low: "bolt"; case .medium: "brain"; case .high: "brain.head.profile" }
    }
    static func title(_ value: String) -> String { Self(rawValue: value)?.name ?? "Авто" }
}
private struct ReasoningPicker: View {
    @EnvironmentObject var state: NovaState
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("Модель") {
                    if state.models.isEmpty {
                        Text("Нет доступных моделей").foregroundStyle(.secondary)
                    }
                    ForEach(state.models) { model in
                        Button {
                            state.model = model.id
                        } label: {
                            HStack {
                                Image(systemName: "cpu").foregroundStyle(NovaPalette.accent)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(model.id).font(.subheadline.weight(.medium))
                                    if let context = model.context_length ?? model.max_model_len {
                                        Text("Контекст: \(context) токенов").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if state.model == model.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(NovaPalette.accent) }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                Section {
                    ForEach(ReasoningLevel.allCases) { level in
                        Button {
                            state.reasoningEffort = level.rawValue
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: level.icon).frame(width: 26).foregroundStyle(NovaPalette.accent)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(level.name).font(.body.weight(.medium))
                                    Text(level.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if state.reasoningEffort == level.rawValue { Image(systemName: "checkmark.circle.fill").foregroundStyle(NovaPalette.accent) }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                } header: { Text("Уровень рассуждения") }
                footer: { Text("Действие уровня зависит от поддержки выбранной модели и версии Strata. «Авто» не переопределяет настройки сервера.") }
            }
            .scrollContentBackground(.hidden).background(NovaPalette.canvas)
            .navigationTitle("Модель и рассуждение")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
    }
}
struct HistoryView: View {
    @EnvironmentObject var state: NovaState
    @State private var query = ""
    @State private var archived = false
    @State private var rename: Chat?
    @State private var title = ""
    @FocusState private var searchFocused: Bool
    let choose: (Chat) -> Void
    let newChat: () -> Void
    let close: () -> Void
    let openSettings: () -> Void
    private var filtered: [Chat] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return state.chats.filter {
            ($0.archived == 1) == archived && (term.isEmpty || $0.title.localizedCaseInsensitiveContains(term))
        }.sorted { $0.updated > $1.updated }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(archived ? "Архив" : "Диалоги").font(.title2.weight(.semibold))
                Spacer()
                NovaIconButton(icon: "sidebar.left", title: "Закрыть историю") { searchFocused = false; close() }
            }
            .padding(.leading, 20).padding(.trailing, 10).padding(.vertical, 8)
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Поиск диалогов", text: $query)
                    .font(.subheadline)
                    .focused($searchFocused)
                    .submitLabel(.search)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).accessibilityLabel("Очистить поиск")
                }
            }
            .padding(12)
            .background(NovaPalette.surface, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 16).padding(.bottom, 8)
            Button {
                searchFocused = false
                archived.toggle()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: archived ? "bubble.left.and.bubble.right" : "archivebox")
                        .foregroundStyle(NovaPalette.accent).frame(width: 20)
                    Text(archived ? "Все диалоги" : "Архив").font(.subheadline.weight(.medium))
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                }.padding(.horizontal, 20).frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
            List {
                let pinned = filtered.filter { $0.pinned == 1 }
                let recent = filtered.filter { $0.pinned != 1 }
                if !pinned.isEmpty {
                    Section {
                        ForEach(pinned) { chat in row(chat) }
                    } header: {
                        Text("Закреплённые").font(.caption.weight(.medium)).foregroundStyle(.secondary).textCase(nil)
                    }
                }
                if !recent.isEmpty {
                    Section {
                        ForEach(recent) { chat in row(chat) }
                    } header: {
                        Text(archived ? "В архиве" : "Недавние").font(.caption.weight(.medium)).foregroundStyle(.secondary).textCase(nil)
                    }
                }
                if filtered.isEmpty {
                    Text(query.isEmpty ? (archived ? "Архив пуст" : "Пока нет диалогов") : "Ничего не найдено")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 48)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .refreshable { await state.refresh() }
            Divider().overlay(NovaPalette.line)
            HStack(spacing: 12) {
                Button {
                    searchFocused = false
                    newChat()
                } label: {
                    Label("Новый диалог", systemImage: "square.and.pencil")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .foregroundStyle(NovaPalette.canvas)
                        .background(NovaPalette.accent, in: RoundedRectangle(cornerRadius: 14))
                }.buttonStyle(.plain)
                NovaIconButton(icon: "gearshape", title: "Настройки") {
                    searchFocused = false
                    openSettings()
                }
            }.padding(.horizontal, 16).padding(.vertical, 12)
        }
        .background(NovaPalette.canvas)
        .alert("Переименовать диалог", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } })) {
            TextField("Название", text: $title)
            Button("Сохранить") {
                if let chat = rename, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Task { await state.updateChat(chat.id, fields: ["title": title]) }
                }
                rename = nil
            }
            Button("Отмена", role: .cancel) { rename = nil }
        }
        .accessibilityAction(.escape) { close() }
    }
    private func row(_ chat: Chat) -> some View {
        let active = state.activeChat == chat.id
        return Button {
            searchFocused = false
            choose(chat)
        } label: {
            HStack(spacing: 8) {
                if chat.pinned == 1 {
                    Image(systemName: "pin.fill").font(.caption).foregroundStyle(NovaPalette.accent)
                }
                Text(chat.title.isEmpty ? "Новый диалог" : chat.title)
                    .font(.subheadline.weight(active ? .semibold : .regular)).lineLimit(2)
                Spacer(minLength: 0)
                if active { Circle().fill(NovaPalette.accent).frame(width: 6, height: 6) }
            }
            .padding(.horizontal, 12).padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(active ? NovaPalette.accent.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 12))
        .listRowBackground(Color.clear).listRowSeparator(.hidden)
        .swipeActions { Button(chat.archived == 1 ? "Вернуть" : "Архив") { Task { await state.updateChat(chat.id, fields: ["archived": chat.archived == 0]) } }.tint(.gray) }
        .swipeActions(edge: .leading) { Button(chat.pinned == 1 ? "Открепить" : "Закрепить") { Task { await state.updateChat(chat.id, fields: ["pinned": chat.pinned == 0]) } }.tint(NovaPalette.accent) }
        .contextMenu {
            Button { rename = chat; title = chat.title } label: { Label("Переименовать", systemImage: "pencil") }
            Button { Task { await state.updateChat(chat.id, fields: ["pinned": chat.pinned == 0]) } } label: { Label(chat.pinned == 1 ? "Открепить" : "Закрепить", systemImage: "pin") }
            Button { Task { await state.updateChat(chat.id, fields: ["archived": chat.archived == 0]) } } label: { Label(chat.archived == 1 ? "Вернуть" : "В архив", systemImage: "archivebox") }
        }
    }
}
func statusTitle(_ s:String)->String{["queued":"В очереди","running":"Выполняется","waiting":"Ожидает подтверждения","completed":"Завершено","needs_review":"Нужна проверка","failed":"Ошибка","cancelled":"Остановлено","interrupted":"Прервано","length":"Лимит ответа"][s] ?? s}
struct AgentLog:View {
    let events:[AgentEvent]
    var showContent=true
    var body:some View{
        let content=events.filter{$0.kind=="content"}.map{$0.text}.joined()
        VStack(alignment:.leading,spacing:8){
            if showContent && !content.isEmpty {Text(content).textSelection(.enabled)}
            ForEach(events.filter{$0.kind != "content" && $0.kind != "reasoning_content"}){event in
                DisclosureGroup {Text(event.text).font(.caption.monospaced()).textSelection(.enabled)} label:{Label(["tool_start":"Инструмент","tool_result":"Результат","skill":"Навык","plan":"План","statistics":"Статистика","approval":"Подтверждение","summary":"Проверки","status":"Статус","error":"Ошибка"][event.kind] ?? event.kind,systemImage:"terminal").font(.subheadline)}
            }
            let reasoning=events.filter{$0.kind=="reasoning_content"}.map{$0.text}.joined()
            if !reasoning.isEmpty {DisclosureGroup("Дополнительные данные модели"){Text(reasoning).font(.caption).textSelection(.enabled)}}
        }.padding(12).background(NovaPalette.surface,in:RoundedRectangle(cornerRadius:16)).overlay { RoundedRectangle(cornerRadius:16).strokeBorder(NovaPalette.line) }
    }
}
struct ApprovalView:View {
    @EnvironmentObject var state:NovaState
    let approval:Approval
    var body:some View{VStack(alignment:.leading,spacing:8){Label("Требуется разрешение",systemImage:"exclamationmark.shield").font(.headline);Text(approval.action.formatted).font(.caption.monospaced()).textSelection(.enabled);HStack{Button("Отклонить",role:.destructive){Task{await state.resolve(approval.id,false)}};Spacer();Button("Разрешить"){Task{await state.resolve(approval.id,true)}}.buttonStyle(.borderedProminent)}}.padding().background(.orange.opacity(0.12),in:RoundedRectangle(cornerRadius:16))}
}
struct ProjectsView:View {
    @EnvironmentObject var state:NovaState
    var body:some View{NavigationStack{List(state.projects){project in NavigationLink{ProjectDetail(project:project)}label:{VStack(alignment:.leading,spacing:5){Label(project.name,systemImage:"folder.fill").font(.headline);Text(project.path).font(.caption).foregroundStyle(.secondary);Text(["read_only":"Только чтение","confirm":"С подтверждением","autonomous":"Автономный"][project.mode] ?? project.mode).font(.caption)}}}.overlay{if state.projects.isEmpty {ContentUnavailableView("Нет проектов",systemImage:"folder",description:Text("Добавьте рабочую папку в Nova AI Host."))}}.scrollContentBackground(.hidden).background(NovaPalette.canvas).navigationTitle("Проекты").refreshable{await state.refresh()}}}
}
struct ProjectDetail:View {
    @EnvironmentObject var state:NovaState
    let project:Project
    @State private var files:[String]=[]
    @State private var query=""
    var body:some View{List{Section{Button("Выбрать для программирования"){state.project=project.id;state.mode="code"}};Section("Файлы"){ForEach(files.filter{query.isEmpty || $0.localizedCaseInsensitiveContains(query)},id:\.self){path in NavigationLink(path){FileView(project:project.id,path:path)}}}}.scrollDismissesKeyboard(.immediately).navigationTitle(project.name).searchable(text:$query).task{do{files=try await state.files(project.id)}catch{state.error=error.localizedDescription}}}
}
struct FileView:View {
    @EnvironmentObject var state:NovaState
    let project:String;let path:String
    @State private var text=""
    var body:some View{ScrollView([.horizontal,.vertical]){Text(text).font(.system(.caption,design:.monospaced)).textSelection(.enabled).padding()}.navigationTitle(path.components(separatedBy:"/").last ?? path).task{do{text=try await state.file(project,path)}catch{state.error=error.localizedDescription}}}
}
struct JobsView:View {
    @EnvironmentObject var state:NovaState
    var body:some View{NavigationStack{List{ForEach(state.jobs){job in NavigationLink{JobDetail(job:job)}label:{VStack(alignment:.leading,spacing:5){Text(job.prompt).lineLimit(2).font(.headline);Text(statusTitle(job.status)).font(.caption).foregroundStyle(.secondary);Text(Date(timeIntervalSince1970:job.created),style:.relative).font(.caption2)}}}}.scrollContentBackground(.hidden).background(NovaPalette.canvas).navigationTitle("Задания").refreshable{await state.refresh()}.task{await state.refresh()}}}
}
struct JobDetail:View {
    @EnvironmentObject var state:NovaState
    let job:Job
    var body:some View{ScrollView{VStack(alignment:.leading,spacing:16){Text(job.prompt).font(.headline);Text(statusTitle(state.activeJob?.id==job.id ? state.activeJob?.status ?? job.status:job.status));if let result=job.result {Text(result).textSelection(.enabled)}
        if state.activeJob?.id==job.id {AgentLog(events:state.events);ForEach(state.approvals.filter{$0.job==job.id}){ApprovalView(approval:$0)}}
        if !job.terminal {Button("Остановить",role:.destructive){Task{await state.stop(job.id)}}}
    }.padding()}.navigationTitle("Задание").task{state.watch(job)}}
}
struct ComputerView: View {
    @EnvironmentObject var state: NovaState
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    if let m = state.metrics {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "desktopcomputer").font(.system(size: 32, weight: .light)).foregroundStyle(NovaPalette.accent)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(m.computer).font(.title2.bold())
                                Text(m.os).font(.caption).foregroundStyle(.secondary)
                                Text("Host работает " + uptime(m.uptime)).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }.padding(.bottom, 5)
                        resourceCard("Процессор",icon:"cpu") {
                            if let cpu = m.cpu { Text(cpu).font(.subheadline).foregroundStyle(.secondary) }
                            percentBar("Загрузка CPU",m.cpu_percent)
                            if let temp = m.cpu_temperature { valueRow("Температура",value: format(temp," °C")) }
                        }
                        resourceCard("Оперативная память",icon:"memorychip") {
                            memoryBar(total:m.ram_total.map{$0/1073741824},used:m.ram_used.map{$0/1073741824},unit:" ГБ")
                        }
                        if m.gpu.isEmpty {
                            resourceCard("Видеокарты", icon:"rectangle.on.rectangle") { Text("Данные GPU недоступны").foregroundStyle(.secondary).font(.subheadline) }
                        }
                        ForEach(Array(m.gpu.enumerated()), id: \.offset) { index, gpu in
                            resourceCard("GPU \(index + 1)", icon:"rectangle.on.rectangle") {
                                Text(gpu.name).font(.subheadline.weight(.semibold))
                                percentBar("Загрузка GPU",gpu.utilization)
                                Divider()
                                Text("Видеопамять (VRAM)").font(.subheadline.weight(.medium))
                                memoryBar(total:gpu.vram_total.map{$0/1024},used:gpu.vram_used.map{$0/1024},unit:" ГБ")
                                Divider()
                                valueRow("Температура",value:format(gpu.temperature," °C"))
                                valueRow("Потребление",value:format(gpu.power_w," Вт"))
                                valueRow("Частота",value:format(gpu.clock_mhz," МГц"))
                                if index == 0 && !state.gpuHistory.isEmpty {
                                    Text("Загрузка за последние минуты").font(.caption).foregroundStyle(.secondary)
                                    Chart(Array(state.gpuHistory.enumerated()),id:\.offset) { item in
                                        LineMark(x:.value("Отсчёт",item.offset),y:.value("GPU",item.element))
                                            .foregroundStyle(NovaPalette.accent)
                                        AreaMark(x:.value("Отсчёт",item.offset),y:.value("GPU",item.element))
                                            .foregroundStyle(NovaPalette.accent.opacity(0.13))
                                    }.chartYScale(domain:0...100).chartXAxis(.hidden).frame(height:105)
                                }
                            }
                        }
                        if let disks = m.disks, !disks.isEmpty {
                            resourceCard("Накопители",icon:"internaldrive") {
                                ForEach(Array(disks.enumerated()),id:\.offset) { index,disk in
                                    if index > 0 { Divider() }
                                    Text(disk.name).font(.subheadline.weight(.medium))
                                    memoryBar(total:disk.total/1073741824,used:disk.used/1073741824,unit:" ГБ")
                                }
                            }
                        }
                    } else { ProgressView("Получение показателей").frame(maxWidth:.infinity).padding(.top,40) }
                }.padding(16).frame(maxWidth:700).frame(maxWidth:.infinity)
            }.background(NovaPalette.canvas).navigationTitle("Компьютер")
                .refreshable { await state.monitor() }
                .task {
                    while !Task.isCancelled {
                        await state.monitor()
                        try? await Task.sleep(for:.seconds(8))
                    }
                }
        }
    }
    private func resourceCard<Content:View>(_ title:String,icon:String,@ViewBuilder content:()->Content)->some View {
        VStack(alignment:.leading,spacing:12) {
            Label(title,systemImage:icon).font(.headline).foregroundStyle(NovaPalette.accent)
            content()
        }.padding(16).frame(maxWidth:.infinity,alignment:.leading)
            .background(NovaPalette.surface,in:RoundedRectangle(cornerRadius:20))
            .overlay { RoundedRectangle(cornerRadius:20).strokeBorder(NovaPalette.line).allowsHitTesting(false) }
    }
    private func format(_ value:Double?,_ unit:String)->String {
        guard let value,value.isFinite else{return "—"}
        return value.formatted(.number.precision(.fractionLength(0...1))) + unit
    }
    private func uptime(_ seconds:Int)->String {
        let minutes=max(0,seconds)/60
        return "\(minutes/60) ч \(minutes%60) мин"
    }
    private func valueRow(_ label:String,value:String)->some View {
        HStack { Text(label).foregroundStyle(.secondary);Spacer();Text(value).monospacedDigit().fontWeight(.medium) }.font(.subheadline)
    }
    private func percentBar(_ label:String,_ value:Double?)->some View {
        VStack(spacing:8) {
            valueRow(label,value:format(value," %"))
            if let value,value.isFinite {
                ProgressView(value:min(100,max(0,value)),total:100).tint(NovaPalette.accent)
            }
        }
    }
    private func memoryBar(total:Double?,used:Double?,unit:String)->some View {
        VStack(alignment:.leading,spacing:9) {
            if let total,let used,total.isFinite,used.isFinite,total>0 {
                let active=min(total,max(0,used))
                let free=max(0,total-active)
                HStack(alignment:.firstTextBaseline) {
                    Text(format(active,unit)).font(.title3.weight(.semibold)).monospacedDigit()
                    Text("из " + format(total,unit)).font(.subheadline).foregroundStyle(.secondary)
                    Spacer(minLength:4)
                    Text(format(active/total*100," %")).font(.caption.weight(.medium)).monospacedDigit()
                }
                ProgressView(value:active,total:total).tint(NovaPalette.accent)
                HStack {
                    VStack(alignment:.leading,spacing:3) {
                        Label("Занято",systemImage:"circle.fill").font(.caption).foregroundStyle(NovaPalette.accent)
                        Text(format(active,unit)).font(.subheadline.weight(.medium)).monospacedDigit()
                    }
                    Spacer()
                    VStack(alignment:.trailing,spacing:3) {
                        Text("Свободно").font(.caption).foregroundStyle(.secondary)
                        Text(format(free,unit)).font(.subheadline.weight(.medium)).monospacedDigit()
                    }
                }
                valueRow("Всего",value:format(total,unit))
            } else {
                valueRow("Всего",value:format(total,unit));valueRow("Занято",value:format(used,unit))
                valueRow("Свободно",value:"Нет данных")
            }
        }
    }
}
struct SettingsView:View {
    @EnvironmentObject var state:NovaState
    @AppStorage("appearance") private var appearance="system"
    @AppStorage("faceID") private var faceID=false
    @State private var pair=false
    var body:some View{NavigationStack{List{
        Section("Компьютеры"){ForEach(state.endpoints){ep in Button{state.select(ep)}label:{Label(ep.address,systemImage:state.current==ep ? "checkmark.circle.fill":"desktopcomputer")}};Button("Добавить компьютер"){pair=true};Button("Отключить текущий",role:.destructive){state.disconnect()}}
        Section("Модели"){ForEach(state.models){m in Button{state.model=m.id}label:{VStack(alignment:.leading){Text(m.id);if let n=m.context_length ?? m.max_model_len{Text("Контекст: \(n)").font(.caption).foregroundStyle(.secondary)}}}};Text("Загрузка и остановка модели управляются в Strata.").font(.caption).foregroundStyle(.secondary)}
        Section("Генерация"){LabeledContent("Температура",value:String(format:"%.1f",state.temperature));Slider(value:$state.temperature,in:0...2,step:0.1);Stepper("Лимит: \(state.maxTokens) токенов",value:$state.maxTokens,in:512...32768,step:512)}
        Section("Внешний вид"){Picker("Тема",selection:$appearance){Text("Системная").tag("system");Text("Тёмная").tag("dark");Text("Светлая").tag("light")};Toggle("Биометрическая защита",isOn:$faceID)}
        Section("Уведомления"){Button("Разрешить уведомления"){Task{if (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound,.badge])) == true {UIApplication.shared.registerForRemoteNotifications()}}}}
        Section("Навыки"){ForEach(state.skills,id:\.self){Text($0)}}
        Section("Устройства"){ForEach(state.devices){d in HStack{Text(d.name);Spacer();if d.revoked==0{Button("Отозвать",role:.destructive){Task{await state.revoke(d.id)}}}else{Text("Отозвано").foregroundStyle(.secondary)}}}}
        Section("О приложении"){Text("Nova AI \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")");Button("Проверить соединение"){Task{await state.refresh();await state.settings()}}}
    }.scrollContentBackground(.hidden).background(NovaPalette.canvas).navigationTitle("Настройки").task{await state.settings()}.sheet(isPresented:$pair){PairView()}}}
}
