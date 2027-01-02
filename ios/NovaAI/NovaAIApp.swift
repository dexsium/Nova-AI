import SwiftUI
import Charts
import AVFoundation
import UniformTypeIdentifiers
import LocalAuthentication
import UserNotifications
import SafariServices
import PhotosUI
import Photos

@main struct NovaAIApp: App {
    @UIApplicationDelegateAdaptor(PushDelegate.self) var pushDelegate
    @StateObject private var state=NovaState()
    @AppStorage("appearance") private var appearance="system"
    var body: some Scene {
        WindowGroup { RootView().environmentObject(state).preferredColorScheme(appearance=="dark" ? .dark : appearance=="light" ? .light : nil) }
    }
}
struct NovaBrowserPage: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
    init?(url: URL) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        self.url = url
    }
}
private struct NovaBrowserView: UIViewControllerRepresentable {
    let page: NovaBrowserPage
    let close: () -> Void
    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let close: () -> Void
        init(close: @escaping () -> Void) { self.close = close }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
            close()
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(close: close) }
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: page.url)
        controller.dismissButtonStyle = .close
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
// Keep the drawer recognizer off selectable chat text.
enum NovaDrawerSwipe {
    static let edgeWidth:CGFloat = 14
    static func canBegin(at x:CGFloat, translation:CGSize) -> Bool {
        x >= 0 && x <= edgeWidth && translation.width > 0 && translation.width > abs(translation.height)*1.6
    }
    static func shouldOpen(at x:CGFloat, translation:CGSize, predicted:CGSize, width:CGFloat) -> Bool {
        canBegin(at:x,translation:translation) && translation.width > 45 &&
        (translation.width > width*0.28 || predicted.width > width*0.55)
    }
}
struct RootView:View {
    @EnvironmentObject var state:NovaState
    @Environment(\.scenePhase) var phase
    @AppStorage("faceID") private var faceID=false
    @State private var unlocked=false
    @State private var historyOpen = false
    @State private var browserPage: NovaBrowserPage?
    @State private var incomingRelayInvite: RelayInvitation?
    @GestureState(resetTransaction: Transaction(animation: .easeOut(duration: 0.22))) private var drawerOffset: CGFloat = 0
    @GestureState(resetTransaction: Transaction(animation: .easeOut(duration: 0.22))) private var openingOffset: CGFloat = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var selection = 0
    @State private var historyRevision = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body:some View {
        Group {
            if faceID && !unlocked { VStack(spacing:20){Image(systemName:"lock.shield").font(.system(size:54));Text("Nova AI защищена").font(.title2.bold());Button("Разблокировать",action:unlock).buttonStyle(.borderedProminent)} }
            else if state.current==nil { PairView() }
            else {
                GeometryReader { rootGeo in
                let width = max(1, rootGeo.size.width)
                let travel = historyOpen ? width + drawerOffset : openingOffset
                let progress = min(1, max(0, travel / width))
                // The chat stays in place. Its blur ramps up early, independently of the sliding list.
                let backdropProgress = progress * (2 - progress)
                ZStack(alignment: .leading) {
                    TabView(selection: $selection) {
                        ChatView(history: $historyOpen, historyRevision: historyRevision)
                            .tabItem {Label("Чаты",systemImage:"bubble.left.and.bubble.right")}.tag(0)
                        ProjectsView().tabItem {Label("Проекты",systemImage:"folder")}.tag(1)
                        ComputerView().tabItem {Label("Компьютер",systemImage:"desktopcomputer")}.tag(2)
                        SettingsView().tabItem {Label("Настройки",systemImage:"gearshape")}.tag(3)
                    }.tint(NovaPalette.accent)
                    .onChange(of: state.project) { _, project in if project != nil { selection = 0; historyRevision += 1 } }
                    .accessibilityHidden(historyOpen)
                    .allowsHitTesting(!historyOpen)
                    .blur(radius: reduceTransparency ? 0 : 22 * backdropProgress, opaque: true)
                    // Only touches initiated in the dedicated edge strip can open history.
                    if selection == 0 && !historyOpen {
                        Color.clear
                            .frame(width:NovaDrawerSwipe.edgeWidth)
                            .frame(maxHeight:.infinity)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance:18,coordinateSpace:.named("novaDrawer"))
                                    .updating($openingOffset) { value, offset, _ in
                                        guard NovaDrawerSwipe.canBegin(at:value.startLocation.x,translation:value.translation) else {return}
                                        offset=min(width,value.translation.width)
                                    }
                                    .onEnded { value in
                                        if NovaDrawerSwipe.shouldOpen(at:value.startLocation.x,translation:value.translation,predicted:value.predictedEndTranslation,width:width) {
                                            historyOpen=true
                                        }
                                    }
                            )
                            .accessibilityHidden(true)
                            .zIndex(0.5)
                    }
                    Group {
                        LinearGradient(
                            colors: [NovaPalette.canvas.opacity(reduceTransparency ? 1 : 0.82),
                                     NovaPalette.canvas.opacity(reduceTransparency ? 1 : 0.48)],
                            startPoint: .leading, endPoint: .trailing
                        )
                            .opacity(Double(backdropProgress))
                            .ignoresSafeArea()
                            .onTapGesture { historyOpen = false }
                            .accessibilityHidden(true)
                            .allowsHitTesting(historyOpen).zIndex(1)
                        GeometryReader { geo in
                            HistoryView(isOpen: historyOpen, choose: { chat in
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
                                selection = 3
                            })
                            .frame(width: geo.size.width, height: geo.size.height)
                            .contentShape(Rectangle())
                            .opacity(Double(min(1, progress * 1.8)))
                            .offset(x: reduceMotion ? 0 : (progress - 1) * width)
                            .simultaneousGesture(
                                DragGesture(minimumDistance: 18, coordinateSpace: .named("novaDrawer"))
                                    .updating($drawerOffset) { value, offset, _ in
                                        if value.translation.width < 0 && abs(value.translation.width) > abs(value.translation.height) * 1.4 {
                                            offset = max(-width, value.translation.width)
                                        }
                                    }
                                    .onEnded { value in
                                        if value.translation.width < -45 && abs(value.translation.width) > abs(value.translation.height) * 1.4 && (-value.translation.width > width * 0.28 || -value.predictedEndTranslation.width > width * 0.55) {
                                            historyOpen = false
                                        }
                                    }
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .allowsHitTesting(historyOpen)
                        .accessibilityHidden(!historyOpen)
                        .zIndex(2)
                    }
                }
                .coordinateSpace(name: "novaDrawer")
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.26), value: historyOpen)
                }
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let page = NovaBrowserPage(url: url) else { return .discarded }
            browserPage = page
            return .handled
        })
        .onOpenURL { url in
            guard url.scheme?.lowercased()=="novaai" else {return}
            do { incomingRelayInvite=try RelayInvitation.parse(url.absoluteString) }
            catch { state.error=error.localizedDescription }
        }
        .sheet(item:$incomingRelayInvite) { invite in PairView(initialInvite:invite) }
        .fullScreenCover(item: $browserPage) { page in
            NovaBrowserView(page: page, close: { browserPage = nil })
                .ignoresSafeArea()
        }
        .onReceive(NotificationCenter.default.publisher(for:Notification.Name("NovaPushToken"))){_ in Task{await state.registerPush()}}
        .onReceive(NotificationCenter.default.publisher(for:Notification.Name("NovaPushJob"))){_ in historyOpen=false;selection=0;Task{await state.openPushJob()}}
        .onChange(of:phase){_,value in if value == .active {Task{await state.refresh()}};if value == .background && faceID {browserPage=nil;unlocked=false}}
        .alert("Nova AI",isPresented:Binding(get:{!state.error.isEmpty},set:{if !$0 {state.error=""}})){Button("Хорошо"){state.error=""}} message:{Text(state.error)}
    }
    private func unlock(){let context=LAContext();context.evaluatePolicy(.deviceOwnerAuthentication,localizedReason:"Открыть Nova AI"){success,_ in DispatchQueue.main.async{unlocked=success}}}
}
struct PairView:View {
    @EnvironmentObject var state:NovaState
    @Environment(\.dismiss) private var dismiss
    var initialInvite:RelayInvitation? = nil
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
                    if let invite=initialInvite {
                        Text("Защищённое подключение Nova Relay").font(.headline)
                        Text(URL(string:invite.relay_url)?.host ?? "Nova Relay").font(.caption).foregroundStyle(.secondary)
                        Button("Подключить компьютер") {pairFocused=nil;Task{if await state.pairRelay(invite){dismiss()}}}.buttonStyle(.borderedProminent).disabled(state.busy)
                    }
                    Button {pairFocused=nil;scanning=true} label:{Label("Сканировать QR-код",systemImage:"qrcode.viewfinder").frame(maxWidth:.infinity)}.buttonStyle(.borderedProminent).tint(NovaPalette.accent)
                    TextField("HTTPS-адрес Host",text:$address).focused($pairFocused, equals: .address).textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().padding(12).background(.thinMaterial,in:RoundedRectangle(cornerRadius:12))
                    SecureField("Одноразовое приглашение",text:$invitation).focused($pairFocused, equals: .invitation).padding(12).background(.thinMaterial,in:RoundedRectangle(cornerRadius:12))
                    Button("Подключить"){pairFocused=nil;Task{if await state.pair(address:address,invitation:invitation){dismiss()}}}.buttonStyle(.bordered).disabled(address.isEmpty || invitation.isEmpty || state.busy)
                    TextField("Вставьте ссылку или JSON приглашения",text:$pasted,axis:.vertical).focused($pairFocused, equals: .pasted).padding(12).background(.thinMaterial,in:RoundedRectangle(cornerRadius:12))
                    Button("Импортировать приглашение"){pairFocused=nil;parse(pasted)}.disabled(pasted.isEmpty || state.busy)
                    if state.busy{ProgressView("Подключение к компьютеру…")}
                    if !state.pairingError.isEmpty { Text(state.pairingError).font(.footnote).foregroundStyle(.red).textSelection(.enabled) }
                }.padding(24)
            }.scrollDismissesKeyboard(.immediately).navigationTitle("Nova AI").toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Готово") { pairFocused=nil } } }.sheet(isPresented:$scanning){QRScanner{value in scanning=false;parse(value)}}
        }
    }
    private func parse(_ raw:String) {
        let value=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        state.pairingError=""
        do {
            if value.lowercased().hasPrefix("novaai:") || value.lowercased().hasPrefix("https:") || value.contains("relay_url") {
                let invite=try RelayInvitation.parse(value)
                Task {if await state.pairRelay(invite){dismiss()}}
            } else {
                let invite=try JSONDecoder().decode(Invitation.self,from:Data(value.utf8))
                Task {if await state.pair(invite){dismiss()}}
            }
        } catch {state.pairingError=(error as? APIError)?.message ?? "Некорректное приглашение. Вставьте ссылку целиком."}
    }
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
private struct NovaThinking: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
            let progress = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
            let center = -0.5 + progress * 2.0
            Text("Думаю")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(
                    LinearGradient(
                        colors: reduceMotion ? [Color.secondary, Color.secondary] :
                            [Color.secondary, Color.primary.opacity(0.90), Color.secondary],
                        startPoint: UnitPoint(x: center - 0.40, y: 0.5),
                        endPoint: UnitPoint(x: center + 0.40, y: 0.5)
                    )
                )
                .padding(.vertical, 4)
        }
        .accessibilityLabel("Думаю")
        .accessibilityIdentifier("nova.thinking")
    }
}
struct ChatView: View {
    @EnvironmentObject var state: NovaState
    @State private var prompt = ""
    @Binding var history: Bool
    let historyRevision: Int
    @State private var importer = false
    @State private var photoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var importingPhotos = false
    @State private var cameraPicker = false
    @State private var pluginPicker = false
    @State private var modelPicker = false
    @State private var greeting = NovaGreeting.next()
    @State private var autoFollow = true
    @State private var nearBottom = true
    @State private var userScrolling = false
    @State private var composerHeight: CGFloat = 120
    @State private var transcriptPosition = ScrollPosition(edge: .bottom)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @FocusState private var composerFocused: Bool
    private var running: Bool { state.activeJob.map { !$0.terminal } ?? false }
    private var hasImage: Bool { state.attachments.contains{$0.mime.hasPrefix("image/")} }
    private var canSend: Bool {
        (!prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasImage) && state.outgoingMessage == nil && !state.busy && !importingPhotos && state.connected && !state.model.isEmpty
    }
    private var connection: String {
        state.connected ? "Подключен" : (state.current?.relay_url != nil ? "Переподключение…" : "Нет соединения")
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header.simultaneousGesture(TapGesture().onEnded { composerFocused = false })
                // Keep the transcript behind the input so the material blurs the actual messages.
                ZStack(alignment: .bottom) {
                    transcript
                    composer
                        .onGeometryChange(for: CGFloat.self) { geometry in
                            geometry.size.height
                        } action: { height in
                            if abs(composerHeight - height) > 0.5 { composerHeight = height }
                        }
                }
            }
            .background(NovaPalette.canvas)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(composerFocused ? .hidden : .visible, for: .tabBar)
            .sheet(isPresented: $modelPicker) { ReasoningPicker().presentationDetents([.large]) }
            .fileImporter(isPresented: $importer, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { for url in urls { state.addFile(url) } }
                else if case .failure(let error) = result { state.error = error.localizedDescription }
            }
            .photosPicker(isPresented: $photoPicker, selection: $photoItems, maxSelectionCount: max(1, 4 - state.attachments.count), matching: .images)
            .onChange(of: photoItems) { _, selected in
                guard !selected.isEmpty, !importingPhotos else { return }
                let host = state.current?.id
                let chat = state.activeChat
                importingPhotos = true
                Task {
                    defer { photoItems = []; importingPhotos = false }
                    for item in selected {
                        guard state.current?.id == host, state.activeChat == chat else { return }
                        do {
                            guard let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                                state.error = "Не удалось открыть фотографию"; continue
                            }
                            guard state.current?.id == host, state.activeChat == chat else { return }
                            state.addImage(image, name: "Фото")
                        } catch { state.error = "Не удалось загрузить фотографию: " + error.localizedDescription }
                    }
                }
            }
            .fullScreenCover(isPresented: $cameraPicker) {
                NovaAttachmentCamera { image in
                    cameraPicker = false
                    if let image { state.addImage(image, name: "Камера") }
                }.ignoresSafeArea()
            }
            .sheet(isPresented: $pluginPicker) {
                NovaPluginPicker().environmentObject(state).presentationDetents([.medium, .large])
            }
            .onAppear { if state.messages.isEmpty { greeting = NovaGreeting.next(excluding: greeting) } }
            .onDisappear { composerFocused = false }
            .onChange(of: state.activeChat) { _, _ in composerFocused = false }
            .onChange(of: history) { _, opened in if opened { composerFocused = false } }
            .onChange(of: historyRevision) { _, _ in
                composerFocused = false
                prompt = ""
                greeting = NovaGreeting.next(excluding: greeting)
            }
        }
    }
    private func openAttachmentCamera() {
        composerFocused = false
        guard state.attachments.count < 4 else { state.error = "Можно прикрепить не более четырёх файлов"; return }
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { state.error = "Камера недоступна на этом устройстве"; return }
        Task {
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            let granted: Bool
            if status == .authorized { granted = true }
            else if status == .notDetermined { granted = await AVCaptureDevice.requestAccess(for: .video) }
            else { granted = false }
            if granted { cameraPicker = true }
            else { state.error = "Разрешите Nova AI использовать камеру в настройках iPhone." }
        }
    }
    private func startNewChat() {
        composerFocused = false
        prompt = ""
        greeting = NovaGreeting.next(excluding: greeting)
        nearBottom = true
        autoFollow = true
        state.newChat()
    }
    private var header: some View {
        ZStack {
            VStack(spacing: 4) {
                Text("Nova AI").font(.system(size: 20, weight: .semibold))
                HStack(spacing: 6) {
                    Circle().fill(state.connected ? Color.green : Color.orange).frame(width: 7, height: 7)
                    Text(connection).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            HStack {
                NovaIconButton(icon: "sidebar.left", title: "История чатов") {
                    composerFocused = false
                    history = true
                }
                Spacer()
                NovaIconButton(icon: "square.and.pencil", title: "Новый чат") { startNewChat() }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(NovaPalette.line).frame(height: 1) }
    }
    private var transcript: some View {
        GeometryReader { geo in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if state.messages.isEmpty && state.outgoingMessage == nil && state.events.isEmpty && state.activeJob == nil && !state.busy {
                        welcome.frame(minHeight: max(210, geo.size.height - composerHeight - 44))
                    }
                    ForEach(state.messages) { message in
                        if let job=state.activeJob, job.terminal, message.role=="assistant", (message.created ?? 0)>=job.created, message.id==state.messages.last?.id {
                            NovaActivityView(events:state.events,job:job)
                        }
                        MessageView(message: message).simultaneousGesture(TapGesture().onEnded { composerFocused = false })
                    }
                    if let pending=state.outgoingMessage {
                        MessageView(message:pending)
                        if state.outgoingFailure.isEmpty {
                            Label("Отправка…",systemImage:"arrow.up.circle").font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.trailing)
                        } else {
                            VStack(alignment:.trailing,spacing:8) {
                                Text(state.outgoingFailure).font(.caption).foregroundStyle(.secondary)
                                HStack {
                                    Button("Убрать"){state.discardOutgoing()}.buttonStyle(.bordered)
                                    Button("Повторить"){Task{await state.retryOutgoing()}}.buttonStyle(.borderedProminent)
                                }
                            }.frame(maxWidth:.infinity,alignment:.trailing)
                        }
                    }
                    if state.busy && !running && state.outgoingMessage == nil { NovaThinking() }
                    if let job = state.activeJob {
                        if !job.terminal {
                            NovaActivityView(events:state.events,job:job)
                            let content = state.liveContent
                            if !content.isEmpty {
                                NovaMessageText(content: content)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .simultaneousGesture(TapGesture().onEnded { composerFocused = false })
                            }
                            if let alert = activityAlert(job) {
                                Label(alert, systemImage: "exclamationmark.circle")
                                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                            } else if showThinking(job, content: content) && !state.events.contains(where: { $0.kind=="tool_start" || $0.kind=="tool_result" }) {
                                NovaThinking()
                            }
                        }
                        if job.terminal && job.status != "completed" {
                            Label(statusTitle(job.status), systemImage: "info.circle")
                                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(state.approvals) { approval in ApprovalView(approval: approval) }
                    // Reserve enough scrollable room for the last message to rest above the floating composer.
                    Color.clear.frame(height: max(1, composerHeight - 20))
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: 700)
                .padding(.horizontal, 20).padding(.vertical, 20)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .scrollPosition($transcriptPosition)
            .defaultScrollAnchor(autoFollow ? .bottom : nil, for: .sizeChanges)
            .scrollDismissesKeyboard(.immediately)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { composerFocused = false })
            .onChange(of: state.outgoingMessage != nil) { _,_ in
                if autoFollow && !userScrolling { transcriptPosition.scrollTo(edge: .bottom) }
            }
            .onChange(of: state.messages.count) { _, _ in
                if autoFollow && !userScrolling { transcriptPosition.scrollTo(edge: .bottom) }
            }
            .onScrollPhaseChange { _, phase in
                userScrolling = phase == .interacting || phase == .decelerating || phase == .tracking
                if userScrolling { autoFollow = false }
                else if phase == .idle && nearBottom { autoFollow = true }
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                let distance = geometry.contentSize.height + geometry.contentInsets.bottom
                    - geometry.contentOffset.y - geometry.containerSize.height
                return distance <= 70
            } action: { _, isNearBottom in
                nearBottom = isNearBottom
                if isNearBottom && !userScrolling { autoFollow = true }
            }
            .onChange(of: composerFocused) { _, focused in
                // Opening the input deliberately returns to the latest message. The native
                // bottom edge follows keyboard and composer size changes without a fixed delay.
                if focused {
                    userScrolling = false
                    autoFollow = true
                    transcriptPosition.scrollTo(edge: .bottom)
                }
            }
            .onChange(of: composerHeight) { _, _ in
                if autoFollow && !userScrolling { transcriptPosition.scrollTo(edge: .bottom) }
            }
            .onChange(of: geo.size.height) { _, _ in
                if autoFollow && !userScrolling { transcriptPosition.scrollTo(edge: .bottom) }
            }
            .onChange(of: state.liveContent.count) { _, _ in
                if autoFollow && !userScrolling { transcriptPosition.scrollTo(edge: .bottom) }
            }
            .onChange(of: state.activeJob?.id) { _, _ in
                autoFollow = true
                if !userScrolling { transcriptPosition.scrollTo(edge: .bottom) }
            }
            .onChange(of: state.activeChat) { _, _ in
                autoFollow = true
                nearBottom = true
                transcriptPosition.scrollTo(edge: .bottom)
            }
            .overlay(alignment: .bottom) {
                Group {
                    if !nearBottom && (!state.messages.isEmpty || !state.liveContent.isEmpty || state.activeJob != nil) {
                        Button {
                            composerFocused = false
                            userScrolling = false
                            autoFollow = true
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                                transcriptPosition.scrollTo(edge: .bottom)
                            }
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 44, height: 44)
                                .background(.regularMaterial, in: Circle())
                                .overlay { Circle().strokeBorder(NovaPalette.line) }
                                .shadow(color: .black.opacity(0.16), radius: 5, y: 2)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Перейти к концу диалога")
                        .accessibilityIdentifier("nova.scrollToBottom")
                        .padding(.bottom, composerHeight + 12)
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: nearBottom)
            }
        }
    }
    private func liveStatus(_ job: Job) -> String {
        state.events.last(where: { $0.kind == "status" })?.payload["status"]?.string ?? job.status
    }
    private func activityAlert(_ job: Job) -> String? {
        if !state.connected { return "Восстанавливаю соединение" }
        if liveStatus(job) == "waiting" || state.approvals.contains(where: { $0.job == job.id }) {
            return "Ожидаю разрешения"
        }
        if state.events.last?.kind == "error" { return "Не удалось выполнить запрос" }
        return nil
    }
    private func showThinking(_ job: Job, content: String) -> Bool {
        guard !["completed", "failed", "cancelled", "interrupted", "needs_review", "length"].contains(liveStatus(job)) else { return false }
        let last = state.events.last(where: { ["content", "reasoning_content", "tool_start", "tool_result", "plan"].contains($0.kind) })
        return content.isEmpty || last?.kind != "content"
    }
    private var welcome: some View {
        VStack(spacing: 17) {
            Text(greeting)
                .font(.title3.weight(.medium))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
        }.frame(maxWidth: .infinity)
    }
    private var modelMenu: some View {
        Button {
            composerFocused = false
            modelPicker = true
        } label: {
            HStack(spacing: 7) {
                Text(ReasoningLevel.title(state.reasoningEffort)).font(.subheadline.weight(.semibold))
                Image(systemName: "chevron.down").font(.caption.weight(.semibold))
            }
            .foregroundStyle(NovaPalette.accent)
            .padding(.horizontal, 14)
            .frame(minWidth: 84, minHeight: 44)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityIdentifier("nova.modelPicker")
        .accessibilityLabel("Модель и уровень рассуждения: " + ReasoningLevel.title(state.reasoningEffort))
    }
    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let selected = state.projects.first(where: { $0.id == state.project }) {
                HStack(spacing: 8) {
                    Label(selected.name, systemImage: "folder").font(.caption.weight(.medium)).lineLimit(1)
                    Spacer()
                    Button { state.project = nil } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).accessibilityLabel("Отключить проект")
                }.padding(.horizontal, 5)
            }
            if let plugin = state.selectedPlugin {
                HStack {
                    Label(plugin.title, systemImage: plugin.icon).font(.caption.weight(.medium)).foregroundStyle(NovaPalette.accent)
                    Button { state.selectedPlugin = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).accessibilityLabel("Убрать плагин")
                    Spacer()
                }.padding(.horizontal, 5)
            }
            if importingPhotos { ProgressView("Загрузка фото…").font(.caption) }
            if !state.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(state.attachments) { attachment in
                            if attachment.mime.hasPrefix("image/"),let image=UIImage(data:attachment.data) {
                                Image(uiImage:image).resizable().scaledToFill().frame(width:76,height:76)
                                    .clipShape(RoundedRectangle(cornerRadius:12))
                                    .overlay(alignment:.topTrailing) {
                                        Button {state.attachments.removeAll{$0.id==attachment.id}} label:{
                                            Image(systemName:"xmark.circle.fill").font(.title2).symbolRenderingMode(.palette).foregroundStyle(.white,.black.opacity(0.7))
                                        }.buttonStyle(.plain).accessibilityLabel("Удалить изображение")
                                    }
                            } else {
                                Button { state.attachments.removeAll { $0.id == attachment.id } } label: {
                                    Label(attachment.name, systemImage: "xmark.circle.fill")
                                        .font(.caption).lineLimit(1).padding(8)
                                        .background(NovaPalette.canvas, in: Capsule())
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }.simultaneousGesture(TapGesture().onEnded { composerFocused = false })
                if hasImage && prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                    Button {prompt="Проанализируй изображение. Опиши, что на нём видно."} label:{Label("Анализ изображения",systemImage:"viewfinder").font(.caption.weight(.medium))}
                        .buttonStyle(.bordered).tint(NovaPalette.accent).frame(maxWidth:.infinity,alignment:.leading)
                }
            }
            TextField("Спроси что угодно", text: $prompt, axis: .vertical)
                .font(.body).lineLimit(1...6)
                .focused($composerFocused)
                .padding(.horizontal, 5)
                .padding(.top, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { composerFocused = true })
                .accessibilityIdentifier("nova.composer")
            HStack(spacing: 7) {
                Menu {
                    Button { openAttachmentCamera() } label: { Label("Камера", systemImage: "camera") }
                        .disabled(state.attachments.count >= 4 || importingPhotos)
                    Button { composerFocused = false; photoPicker = true } label: { Label("Фото", systemImage: "photo.on.rectangle") }
                        .disabled(state.attachments.count >= 4 || importingPhotos)
                    Button { composerFocused = false; importer = true } label: { Label("Файлы", systemImage: "paperclip") }
                        .disabled(state.attachments.count >= 4 || importingPhotos)
                    Button { composerFocused = false; pluginPicker = true } label: { Label("Плагины", systemImage: "puzzlepiece.extension") }
                } label: {
                    Image(systemName: "paperclip").font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.primary).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .menuOrder(.fixed)
                .accessibilityLabel("Добавить вложение")
                .accessibilityIdentifier("nova.attachmentsMenu")
                Rectangle().fill(NovaPalette.line).frame(width: 1, height: 23)
                modelMenu
                Color.clear
                    .frame(height: 44)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { composerFocused = false }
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
                        let text = prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && hasImage ? "Проанализируй изображение. Опиши, что на нём видно, включая важные детали и текст." : prompt
                        composerFocused = false
                        autoFollow = true
                        prompt = ""
                        Task { await state.send(text) }
                    }
                } label: {
                    Image(systemName: running ? "stop.fill" : "arrow.up")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(NovaPalette.canvas)
                        .frame(width: 44, height: 44)
                        .background(NovaPalette.accent.opacity(running || canSend ? 1 : 0.65), in: Circle())
                }.buttonStyle(.plain)
                .disabled(!running && !canSend)
                .accessibilityLabel(running ? "Остановить" : "Отправить")
            }
        }
        .padding(11)
        .background {
            // Frosted material is clipped to the input itself; the surrounding chat stays unobscured.
            let shape = RoundedRectangle(cornerRadius: 23, style: .continuous)
            if reduceTransparency {
                shape.fill(NovaPalette.surface)
            } else {
                shape.fill(.ultraThinMaterial)
                    .shadow(color: .black.opacity(0.12), radius: 8, x: 0, y: 3)
            }
        }
        .overlay { RoundedRectangle(cornerRadius: 23, style: .continuous).strokeBorder(composerFocused ? NovaPalette.accent.opacity(0.50) : NovaPalette.line).allowsHitTesting(false) }
        .contentShape(RoundedRectangle(cornerRadius: 23, style: .continuous))
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}
private struct NovaAttachmentCamera: UIViewControllerRepresentable {
    let finish: (UIImage?) -> Void
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let finish: (UIImage?) -> Void
        init(finish: @escaping (UIImage?) -> Void) { self.finish = finish }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { finish(nil) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            finish(info[.originalImage] as? UIImage)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier]
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
}
private struct NovaPluginPicker: View {
    @EnvironmentObject var state: NovaState
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Button {
                    state.selectedPlugin = nil; dismiss()
                } label: {
                    HStack { Label("Автоматически", systemImage: "sparkles"); Spacer(); if state.selectedPlugin == nil { Image(systemName: "checkmark") } }
                }
                ForEach(state.availablePlugins) { plugin in
                    Button {
                        state.selectedPlugin = plugin; dismiss()
                    } label: {
                        HStack(alignment: .center) {
                            Image(systemName: plugin.icon).foregroundStyle(NovaPalette.accent).frame(width: 32)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(plugin.title).foregroundStyle(.primary)
                                Text(plugin.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if state.selectedPlugin == plugin { Image(systemName: "checkmark") }
                        }
                    }
                }
                if state.availablePlugins.isEmpty {
                    Text("Host не сообщил о доступных плагинах. Обновите Host и проверьте настройки интернета.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Плагины")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
        }
        .task { await state.refresh() }
    }
}
private struct NovaMessageText: View {
    let content: String
    var body: some View { NovaRenderedMessage(content: content) }
}
struct MessageView: View {
    let message: Message
    @State private var selectedImage: MessageImage?
    private var isUser: Bool { message.role == "user" }
    var body: some View {
        if isUser {
            HStack(alignment: .top, spacing: 0) {
                Spacer(minLength: 60)
                VStack(alignment:.trailing,spacing:8) {
                    ForEach(message.images ?? []) { photo in
                        if let image=UIImage(data:photo.data) {
                            Button {selectedImage=photo} label:{
                                Image(uiImage:image).resizable().scaledToFit().frame(maxWidth:280,maxHeight:320)
                                    .clipShape(RoundedRectangle(cornerRadius:16))
                            }.buttonStyle(.plain).accessibilityLabel("Открыть изображение")
                        }
                    }
                    if !message.content.isEmpty {
                        Text(message.content)
                            .font(.body).lineSpacing(4)
                            .multilineTextAlignment(.leading).textSelection(.enabled)
                            .padding(.horizontal, 16).padding(.vertical, 12)
                            .background(NovaPalette.surface, in: RoundedRectangle(cornerRadius: 20))
                            .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(NovaPalette.line) }
                            .contextMenu { Button { UIPasteboard.general.string = message.content } label: { Label("Копировать", systemImage: "doc.on.doc") } }
                    }
                }.fullScreenCover(item:$selectedImage) { photo in NovaPhotoViewer(photo:photo) }
            }.frame(maxWidth: .infinity, alignment: .trailing)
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

struct NovaPhotoViewer: View {
    let photo: MessageImage
    @Environment(\.dismiss) private var dismiss
    @State private var saving=false
    @State private var result: String?
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image=UIImage(data:photo.data) {
                Image(uiImage:image).resizable().scaledToFit().padding(8)
            }
            VStack {
                HStack {
                    Button {dismiss()} label:{Image(systemName:"xmark").frame(width:46,height:46)}
                        .accessibilityLabel("Закрыть изображение")
                    Spacer()
                    Button {Task{await save()}} label:{
                        if saving {ProgressView().frame(width:46,height:46)}
                        else {Image(systemName:"arrow.down.to.line").frame(width:46,height:46)}
                    }.disabled(saving).accessibilityLabel("Скачать изображение")
                }.font(.title3.weight(.semibold)).foregroundStyle(.white).buttonStyle(.plain).padding(.horizontal,16).padding(.top,8)
                Spacer()
            }
        }.preferredColorScheme(.dark)
            .alert("Изображение",isPresented:Binding(get:{result != nil},set:{if !$0{result=nil}})) {Button("Хорошо"){result=nil}} message:{Text(result ?? "")}
    }
    @MainActor private func save() async {
        guard !saving else{return};saving=true;defer{saving=false}
        let permission=await PHPhotoLibrary.requestAuthorization(for:.addOnly)
        guard permission == .authorized || permission == .limited else{result="Разреши добавление фотографий в настройках iPhone.";return}
        do {
            let data=photo.data
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with:.photo,data:data,options:nil)
            }
            result="Изображение сохранено в Фото."
        } catch {result="Не удалось сохранить изображение: "+error.localizedDescription}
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
    @State private var searchPresented = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var rename: Chat?
    @State private var title = ""
    @FocusState private var searchFocused: Bool
    let isOpen: Bool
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
            navigation
                .padding(.horizontal, 28)
                .padding(.top, searchPresented || verticalSizeClass == .compact ? 12 : 44)
                .padding(.bottom, searchPresented ? 12 : 28)
            if searchPresented {
                searchField
                    .padding(.horizontal, 28)
                    .padding(.bottom, 12)
                    .transition(.opacity)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Text(archived ? "Архив" : "Диалоги")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 12)
                        .accessibilityAddTraits(.isHeader)
                    let pinned = filtered.filter { $0.pinned == 1 }
                    let recent = filtered.filter { $0.pinned != 1 }
                    if !pinned.isEmpty {
                        Text("Закреплённые")
                            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            .padding(.bottom, 4)
                        ForEach(pinned) { chat in row(chat) }
                        if !recent.isEmpty { Spacer(minLength: 12).frame(height: 12) }
                    }
                    ForEach(recent) { chat in row(chat) }
                    if filtered.isEmpty {
                        Text(query.isEmpty ? (archived ? "Архив пуст" : "Пока нет диалогов") : "Ничего не найдено")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .padding(.vertical, 12)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .refreshable { await state.refresh() }
            // No full-width background here: the original blurred chat is visible around the controls.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomControls
                    .padding(.horizontal, 28)
                    .padding(.top, 12)
                    .padding(.bottom, verticalSizeClass == .compact ? 8 : 20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
        .onChange(of: isOpen) { _, open in
            if !open { searchFocused = false; searchPresented = false; query = ""; archived = false }
        }
        .accessibilityAction(.escape) { close() }
    }
    private var navigation: some View {
        HStack(spacing: 20) {
            Button {
                searchFocused = false
                close()
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "house").font(.system(size: 21, weight: .regular)).frame(width: 24)
                    Text("Главная").font(.body).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.primary)
            Button {
                searchFocused = false
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { archived.toggle() }
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "archivebox").font(.system(size: 21, weight: .regular)).frame(width: 24)
                    Text("Архив").font(.body).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(archived ? NovaPalette.accent : Color.primary)
                .accessibilityAddTraits(archived ? .isSelected : [])
                .accessibilityHint(archived ? "Показать обычные диалоги" : "Показать архивные диалоги")
        }
    }
    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Поиск диалогов", text: $query)
                .font(.body).focused($searchFocused).submitLabel(.search)
                .task { if isOpen { searchFocused = true } }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain).accessibilityLabel("Очистить поиск")
            }
        }
        .padding(12)
        .background {
            if reduceTransparency { RoundedRectangle(cornerRadius: 16).fill(NovaPalette.surface) }
            else { RoundedRectangle(cornerRadius: 16).fill(.thinMaterial) }
        }
    }
    private var bottomControls: some View {
        HStack(spacing: 12) {
            Button {
                searchFocused = false
                newChat()
            } label: {
                Label("Новый диалог", systemImage: "pencil")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 46)
                    .foregroundStyle(NovaPalette.canvas)
                    .background(NovaPalette.accent, in: Capsule())
                    .contentShape(Capsule())
            }.buttonStyle(.plain)
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                Button {
                    if searchPresented { searchFocused = false; query = "" }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { searchPresented.toggle() }
                } label: {
                    Image(systemName: searchPresented ? "xmark" : "magnifyingglass")
                        .font(.system(size: 20, weight: .medium))
                        .frame(width: 44, height: 46).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(searchPresented ? "Закрыть поиск" : "Поиск диалогов")
                Button {
                    searchFocused = false
                    openSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 21, weight: .regular))
                        .frame(width: 44, height: 46).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Настройки")
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 4)
            .background {
                if reduceTransparency { Capsule().fill(NovaPalette.surface) }
                else { Capsule().fill(.regularMaterial) }
            }
            .overlay { Capsule().strokeBorder(NovaPalette.line).allowsHitTesting(false) }
        }
    }
    private func row(_ chat: Chat) -> some View {
        let active = state.activeChat == chat.id
        // Keep titles on one line even when a chat was named from a multiline prompt.
        let singleLineTitle = chat.title.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let displayTitle = singleLineTitle.isEmpty ? "Новый диалог" : singleLineTitle
        return Button {
            searchFocused = false
            choose(chat)
        } label: {
            HStack(spacing: 8) {
                if chat.pinned == 1 {
                    Image(systemName: "pin.fill").font(.caption).foregroundStyle(NovaPalette.accent)
                }
                Text(displayTitle)
                    .font(.body.weight(active ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                if !active && state.unreadChats.contains(chat.id) {
                    Circle().fill(NovaPalette.accent).frame(width: 6, height: 6)
                        .accessibilityLabel("Новый ответ")
                }
            }
            .padding(.horizontal, 2).padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .background(active ? NovaPalette.accent.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .contextMenu {
            Button { rename = chat; title = chat.title } label: { Label("Переименовать", systemImage: "pencil") }
            Button { Task { await state.updateChat(chat.id, fields: ["pinned": chat.pinned == 0]) } } label: { Label(chat.pinned == 1 ? "Открепить" : "Закрепить", systemImage: "pin") }
            Button { Task { await state.updateChat(chat.id, fields: ["archived": chat.archived == 0]) } } label: { Label(chat.archived == 1 ? "Вернуть" : "В архив", systemImage: "archivebox") }
        }
    }
}
func statusTitle(_ s:String)->String{["queued":"В очереди","running":"Выполняется","waiting":"Ожидает подтверждения","completed":"Завершено","needs_review":"Нужна проверка","failed":"Ошибка","cancelled":"Остановлено","interrupted":"Прервано","length":"Лимит ответа"][s] ?? s}
struct NovaActivityStep: Identifiable {
    let id:String
    let label:String
    let icon:String
    let working:Bool
    static func steps(_ events:[AgentEvent]) -> [Self] {
        var rows:[Self]=[]
        for event in events {
            let name=event.payload["name"]?.string ?? ""
            let id=event.payload["id"]?.string ?? String(event.seq)
            let titles:[String:(String,String,String)]=[
                "web_search":("Ищу информацию","Поиск выполнен","magnifyingglass"),
                "web_extract":("Читаю страницы","Страницы прочитаны","doc.text"),
                "image_search":("Ищу фотографии","Поиск фото завершён","photo"),
                "get_weather":("Проверяю погоду","Запрос погоды завершён","cloud.sun"),
                "locate_places":("Ищу места","Поиск мест завершён","map"),
                "read_file":("Читаю файл","Файл прочитан","doc.text"),
                "execute_python":("Выполняю вычисления Python","Вычисления завершены","function"),
                "remember_fact":("Сохраняю в память","Память обновлена","brain"),
                "deep_research":("Исследую тему","Исследование завершено","doc.text.magnifyingglass"),
                "list_files":("Просматриваю файлы","Файлы просмотрены","folder")
            ]
            let t=titles[name] ?? ("Выполняю действие","Действие завершено","gearshape")
            var step:Self?
            if event.kind=="tool_start" { step=Self(id:id,label:t.0,icon:t.2,working:true) }
            else if event.kind=="tool_result" {
                let success:Bool
                if case .bool(let ok)?=event.payload["ok"] { success=ok } else { success=false }
                step=Self(id:id,label:success ? t.1 : "Запрос не удался",icon:success ? t.2 : "exclamationmark.circle",working:false)
            }
            else if event.kind=="research_phase" {
                let phase=event.payload["phase"]?.string ?? ""
                if let i=rows.lastIndex(where:{$0.icon=="doc.text.magnifyingglass" && $0.working}) {
                    let label=["search":"Ищу независимые источники","read":"Читаю страницы","compare":"Сопоставляю данные"][phase] ?? "Исследую тему"
                    rows[i]=Self(id:rows[i].id,label:label,icon:rows[i].icon,working:true)
                }
            }
            if let step {
                if let i=rows.firstIndex(where:{$0.id==id}) {rows[i]=step} else {rows.append(step)}
            }
        }
        return rows
    }
}
struct NovaActivityView: View {
    let events:[AgentEvent]
    let job:Job
    @State private var expanded=false
    var body:some View {
        let steps=NovaActivityStep.steps(events)
        if !steps.isEmpty {
            DisclosureGroup(isExpanded:$expanded) {
                VStack(alignment:.leading,spacing:9) {
                    ForEach(steps) { step in
                        Label(step.label,systemImage:step.icon)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }.padding(.top,8)
            } label: {
                if job.terminal {
                    let seconds=max(0,Int(job.updated-job.created))
                    Label("Ход работы · "+(seconds>=60 ? "\(seconds/60) мин \(seconds%60) с" : "\(seconds) с"),systemImage:"clock")
                        .font(.subheadline)
                } else if let last=steps.last {
                    HStack(spacing:8) {
                        if last.working { ProgressView().controlSize(.small) }
                        else { Image(systemName:last.icon) }
                        Text(last.label).font(.subheadline)
                    }
                }
            }
            .foregroundStyle(.secondary)
            .tint(.secondary)
            .frame(maxWidth:.infinity,alignment:.leading)
        }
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
    var body:some View{List{Section{Button("Открыть чат проекта"){state.newChat();state.project=project.id}};Section("Файлы"){ForEach(files.filter{query.isEmpty || $0.localizedCaseInsensitiveContains(query)},id:\.self){path in NavigationLink(path){FileView(project:project.id,path:path)}}}}.scrollDismissesKeyboard(.immediately).navigationTitle(project.name).searchable(text:$query).task{do{files=try await state.files(project.id)}catch{state.error=error.localizedDescription}}}
}
struct FileView:View {
    @EnvironmentObject var state:NovaState
    let project:String;let path:String
    @State private var text=""
    var body:some View{ScrollView([.horizontal,.vertical]){Text(text).font(.system(.caption,design:.monospaced)).textSelection(.enabled).padding()}.navigationTitle(path.components(separatedBy:"/").last ?? path).task{do{text=try await state.file(project,path)}catch{state.error=error.localizedDescription}}}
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
                    } else if state.metricsError.isEmpty { ProgressView("Получение показателей").frame(maxWidth:.infinity).padding(.top,40) }
                    if !state.metricsError.isEmpty {
                        VStack(spacing:12) {
                            Label(state.metricsError,systemImage:"arrow.clockwise").font(.subheadline).foregroundStyle(.secondary)
                            Button("Повторить") { Task { await state.monitor() } }
                        }.frame(maxWidth:.infinity).padding(.vertical,20)
                    }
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
    @State private var confirmClearMemory=false
    @State private var remoteAddress = ""
    var body:some View{NavigationStack{List{
        Section("Компьютеры"){ForEach(state.endpoints){ep in Button{state.select(ep)}label:{Label(ep.address,systemImage:state.current==ep ? "checkmark.circle.fill":"desktopcomputer")}};Button("Добавить компьютер"){pair=true};Button("Отключить текущий",role:.destructive){state.disconnect()}}
        Section {
            if let ep=state.current, let relay=ep.relay_url {
                LabeledContent("Nova Relay",value:URL(string:relay)?.host ?? relay)
                Label(state.connected ? "Подключено" : "Ожидание компьютера",systemImage:state.connected ? "checkmark.circle" : "arrow.clockwise")
                if !state.connected && !state.connectionDetail.isEmpty {Text(state.connectionDetail).font(.caption).foregroundStyle(.secondary)}
            } else if let ep=state.current {
                LabeledContent("Локальная сеть",value:ep.address)
                TextField("https://IP:47901",text:$remoteAddress)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                Button("Сохранить удалённый адрес") {
                    state.configureRemote(remoteAddress)
                    Task { await state.refresh() }
                }.disabled(remoteAddress.isEmpty || state.busy || state.activeJob?.terminal == false)
            }
        } header: { Text("Удалённый доступ") } footer: {
            Text("При настроенном Relay приложение автоматически выбирает локальную сеть или защищённое удалённое соединение.")
        }
        Section("Модели"){ForEach(state.models){m in Button{state.model=m.id}label:{VStack(alignment:.leading){Text(m.id);if let n=m.context_length ?? m.max_model_len{Text("Контекст: \(n)").font(.caption).foregroundStyle(.secondary)}}}};Text("Загрузка и остановка модели управляются в Strata.").font(.caption).foregroundStyle(.secondary)}
        Section {
            if let memory=state.memory {
                Toggle("Память",isOn:Binding(get:{state.memory?.enabled ?? false},set:{value in Task{await state.setMemoryEnabled(value)}}))
                    .disabled(state.memoryBusy || !state.memoryError.isEmpty)
                if memory.entries.isEmpty { Text("Нет сохранённых фактов").foregroundStyle(.secondary) }
                ForEach(memory.entries) { entry in
                    HStack {
                        Text(entry.fact).fixedSize(horizontal:false,vertical:true)
                        Spacer()
                        Button(role:.destructive) { Task{await state.removeMemory(entry.id)} } label: { Image(systemName:"trash") }
                            .buttonStyle(.borderless).accessibilityLabel("Удалить запись").disabled(state.memoryBusy)
                    }
                }
                if !memory.entries.isEmpty {
                    Button("Очистить память",role:.destructive){confirmClearMemory=true}.disabled(state.memoryBusy)
                        .confirmationDialog("Удалить все сохранённые факты?",isPresented:$confirmClearMemory,titleVisibility:.visible) {
                            Button("Удалить все",role:.destructive){Task{await state.clearMemory()}}
                            Button("Отмена",role:.cancel){}
                        }
                }
            }
            if state.memoryBusy { ProgressView() }
            if !state.memoryError.isEmpty { Text(state.memoryError).font(.caption).foregroundStyle(.secondary) }
            if state.memory == nil || !state.memoryError.isEmpty {
                Button("Обновить память"){Task{await state.loadMemory()}}.disabled(state.memoryBusy || state.current == nil)
            }
        } header: { Text("Персонализация") } footer: {
            Text("Факты хранятся зашифрованными на сервере и сохраняются по вашей просьбе. Выключение отключает использование памяти, но не удаляет записи.")
        }
        Section {
            DisclosureGroup("Дополнительные параметры") {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("Вариативность ответов", value: String(format: "%.1f", state.temperature))
                    Slider(value: $state.temperature, in: 0...2, step: 0.1)
                        .accessibilityLabel("Вариативность ответов")
                    HStack { Text("Предсказуемее"); Spacer(); Text("Разнообразнее") }
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Меняет случайность выбора слов, а не точность фактов или глубину рассуждения.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 4)
                VStack(alignment: .leading, spacing: 8) {
                    Stepper("Максимум ответа: \(state.maxTokens) токенов", value: $state.maxTokens, in: 512...32768, step: 512)
                    Text("Токены — части слов. Это верхняя граница длины одного ответа, а не количество сообщений. Модель может остановиться раньше.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 4)
                Button("Сбросить параметры") { state.temperature = 0.7; state.maxTokens = 4096 }
            }
        } header: { Text("Ответы модели") } footer: { Text("Для обычного чата менять эти параметры не нужно.") }
        Section("Внешний вид"){Picker("Тема",selection:$appearance){Text("Системная").tag("system");Text("Тёмная").tag("dark");Text("Светлая").tag("light")};Toggle("Биометрическая защита",isOn:$faceID)}
        Section("Уведомления"){Button("Разрешить уведомления"){Task{if (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound,.badge])) == true {UIApplication.shared.registerForRemoteNotifications()}}}}
        Section("Навыки"){ForEach(state.skills,id:\.self){Text($0)}}
        Section("Устройства"){ForEach(state.devices){d in HStack{Text(d.name);Spacer();if d.revoked==0{Button("Отозвать",role:.destructive){Task{await state.revoke(d.id)}}}else{Text("Отозвано").foregroundStyle(.secondary)}}}}
        Section("О приложении"){Text("Nova AI \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")");Button("Проверить соединение"){Task{await state.refresh();await state.settings()}}}
    }.scrollContentBackground(.hidden).background(NovaPalette.canvas).navigationTitle("Настройки").task(id:state.current?.id){remoteAddress=state.current?.remote_address ?? "";await state.settings()}.onChange(of:state.current?.remote_address){_,address in remoteAddress=address ?? ""}.sheet(isPresented:$pair){PairView()}}}
}
