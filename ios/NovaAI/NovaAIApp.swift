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
    var body:some View {
        Group {
            if faceID && !unlocked { VStack(spacing:20){Image(systemName:"lock.shield").font(.system(size:54));Text("Nova AI защищена").font(.title2.bold());Button("Разблокировать",action:unlock).buttonStyle(.borderedProminent)} }
            else if state.current==nil { PairView() }
            else {
                TabView {
                    ChatView().tabItem {Label("Чаты",systemImage:"bubble.left.and.bubble.right")}
                    ProjectsView().tabItem {Label("Проекты",systemImage:"folder")}
                    JobsView().tabItem {Label("Задания",systemImage:"list.bullet.rectangle")}
                    ComputerView().tabItem {Label("Компьютер",systemImage:"desktopcomputer")}
                    SettingsView().tabItem {Label("Настройки",systemImage:"gearshape")}
                }.tint(.cyan)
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
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:22){
                    Image(systemName:"sparkles.rectangle.stack").font(.system(size:58,weight:.thin)).foregroundStyle(.cyan)
                    Text("Ваш ИИ,\nваш компьютер").font(.system(.largeTitle,design:.rounded,weight:.bold))
                    Text("Подключите Nova AI Host, чтобы общаться с локальной моделью и управлять проектами.").foregroundStyle(.secondary)
                    Button {scanning=true} label:{Label("Сканировать QR-код",systemImage:"qrcode.viewfinder").frame(maxWidth:.infinity)}.buttonStyle(.borderedProminent).tint(.cyan)
                    TextField("HTTPS-адрес Host",text:$address).textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().padding(12).background(.thinMaterial,in:RoundedRectangle(cornerRadius:12))
                    SecureField("Одноразовое приглашение",text:$invitation).padding(12).background(.thinMaterial,in:RoundedRectangle(cornerRadius:12))
                    Button("Подключить"){Task{await state.pair(address:address,invitation:invitation)}}.buttonStyle(.bordered).disabled(address.isEmpty || invitation.isEmpty || state.busy)
                    TextField("Или вставьте JSON приглашения",text:$pasted,axis:.vertical).padding(12).background(.thinMaterial,in:RoundedRectangle(cornerRadius:12))
                    Button("Импортировать приглашение"){parse(pasted)}.disabled(pasted.isEmpty)
                    if state.busy{ProgressView()}
                }.padding(24)
            }.navigationTitle("Nova AI").sheet(isPresented:$scanning){QRScanner{value in scanning=false;parse(value)}}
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
struct ChatView:View {
    @EnvironmentObject var state:NovaState
    @State private var prompt=""
    @State private var history=false
    @State private var importer=false
    var body:some View {
        NavigationStack {
            VStack(spacing:0){
                HStack {
                    Circle().fill(state.connected ? .green : .orange).frame(width:8,height:8)
                    Text(state.connected ? (state.strata ? "Strata подключена":"Strata недоступна"):"Нет соединения").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Menu {ForEach(state.models){m in Button(m.id){state.model=m.id}}} label:{Label(state.model.isEmpty ? "Модель":state.model,systemImage:"chevron.down").font(.caption).lineLimit(1)}
                }.padding(.horizontal).padding(.vertical,10)
                Divider()
                ScrollViewReader{proxy in ScrollView {LazyVStack(alignment:.leading,spacing:16){
                    if state.messages.isEmpty && state.events.isEmpty {VStack(alignment:.leading,spacing:12){Text("Чем займёмся?").font(.largeTitle.bold());Text("Задайте вопрос или поручите работу над проектом.").foregroundStyle(.secondary)}.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,50)}
                    ForEach(state.messages){message in MessageView(message:message)}
                    if let job=state.activeJob {
                        if !job.terminal{ProgressView().controlSize(.small)}
                        AgentLog(events:state.events,showContent:!job.terminal)
                        if job.terminal{Text(statusTitle(job.status)).font(.caption.bold()).foregroundStyle(.secondary)}
                    }
                    ForEach(state.approvals){a in ApprovalView(approval:a)}
                    Color.clear.frame(height:1).id("end")
                }.padding()}.onChange(of:state.events.count){_,_ in if state.events.count%8==0 {proxy.scrollTo("end",anchor:.bottom)}}.onChange(of:state.messages.count){_,_ in proxy.scrollTo("end",anchor:.bottom)}}
                VStack(spacing:10){
                    HStack{
                        Picker("Режим",selection:$state.mode){Text("Чат").tag("chat");Text("Код").tag("code");Text("Анализ").tag("analysis");Text("Аудит").tag("audit");Text("План").tag("plan")}.pickerStyle(.menu)
                        if state.mode != "chat" {Picker("Проект",selection:$state.project){Text("Выбрать проект").tag(String?.none);ForEach(state.projects){Text($0.name).tag(Optional($0.id))}}}
                        Spacer()
                    }
                    if !state.attachments.isEmpty {ScrollView(.horizontal){HStack{ForEach(state.attachments){a in Button{state.attachments.removeAll{$0.id==a.id}}label:{Label(a.name,systemImage:"xmark.circle").font(.caption)}}}}}
                    HStack(alignment:.bottom){
                        Button{importer=true}label:{Image(systemName:"paperclip").font(.title2)}
                        TextField("Сообщение",text:$prompt,axis:.vertical).lineLimit(1...6)
                        if let job=state.activeJob,!job.terminal {Button{Task{await state.stop(job.id)}}label:{Image(systemName:"stop.circle.fill").font(.title)}}
                        else {Button{let text=prompt;prompt="";Task{await state.send(text)}}label:{Image(systemName:"arrow.up.circle.fill").font(.title)}.disabled(prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || state.busy || !state.connected)}
                    }.padding(12).background(.regularMaterial,in:RoundedRectangle(cornerRadius:22))
                }.padding().background(.bar)
            }.navigationTitle("Nova AI").navigationBarTitleDisplayMode(.inline).toolbar{
                ToolbarItem(placement:.topBarLeading){Button{history=true}label:{Image(systemName:"line.3.horizontal")}}
                ToolbarItem(placement:.topBarTrailing){Button{state.newChat()}label:{Image(systemName:"square.and.pencil")}}
            }.sheet(isPresented:$history){HistoryView{chat in history=false;Task{await state.open(chat)}}}
            .fileImporter(isPresented:$importer,allowedContentTypes:[.data],allowsMultipleSelection:true){result in if case .success(let urls)=result{for url in urls{state.addFile(url)}}}
        }
    }
}
struct MessageView:View {
    let message:Message
    var body:some View {
        VStack(alignment:.leading,spacing:8){
            Text(message.role=="user" ? "Вы":"Nova AI").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if let value=try? AttributedString(markdown:message.content,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace)){Text(value).textSelection(.enabled)}
            else{Text(message.content).textSelection(.enabled)}
            HStack{Button {UIPasteboard.general.string=message.content}label:{Image(systemName:"doc.on.doc").font(.caption)};ShareLink(item:message.content){Image(systemName:"square.and.arrow.up").font(.caption)}}
        }.padding(14).frame(maxWidth:.infinity,alignment:.leading).background(message.role=="user" ? Color.cyan.opacity(0.09):Color.clear,in:RoundedRectangle(cornerRadius:16))
    }
}
struct HistoryView:View {
    @EnvironmentObject var state:NovaState
    @State private var query=""
    @State private var archived=false
    @State private var rename:Chat?
    @State private var title=""
    let choose:(Chat)->Void
    var body:some View{NavigationStack{List{
        Toggle("Архив",isOn:$archived)
        ForEach(state.chats.filter{($0.archived==1)==archived && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query))}){chat in
            Button{choose(chat)}label:{VStack(alignment:.leading){Label(chat.title,systemImage:chat.pinned==1 ? "pin.fill":"bubble.left");Text(chat.model).font(.caption).foregroundStyle(.secondary)}}
            .swipeActions{Button(chat.archived==1 ? "Вернуть":"Архив"){Task{await state.updateChat(chat.id,fields:["archived":chat.archived==0])}}.tint(.gray)}
            .swipeActions(edge:.leading){Button(chat.pinned==1 ? "Открепить":"Закрепить"){Task{await state.updateChat(chat.id,fields:["pinned":chat.pinned==0])}}.tint(.cyan)}
            .contextMenu{Button("Переименовать"){rename=chat;title=chat.title}}
        }
    }.searchable(text:$query).navigationTitle("История").refreshable{await state.refresh()}.alert("Переименовать",isPresented:Binding(get:{rename != nil},set:{if !$0{rename=nil}})){TextField("Название",text:$title);Button("Сохранить"){if let rename{Task{await state.updateChat(rename.id,fields:["title":title])}};rename=nil};Button("Отмена",role:.cancel){rename=nil}}}}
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
        }.padding(12).background(.thinMaterial,in:RoundedRectangle(cornerRadius:14))
    }
}
struct ApprovalView:View {
    @EnvironmentObject var state:NovaState
    let approval:Approval
    var body:some View{VStack(alignment:.leading,spacing:8){Label("Требуется разрешение",systemImage:"exclamationmark.shield").font(.headline);Text(approval.action.formatted).font(.caption.monospaced()).textSelection(.enabled);HStack{Button("Отклонить",role:.destructive){Task{await state.resolve(approval.id,false)}};Spacer();Button("Разрешить"){Task{await state.resolve(approval.id,true)}}.buttonStyle(.borderedProminent)}}.padding().background(.orange.opacity(0.12),in:RoundedRectangle(cornerRadius:16))}
}
struct ProjectsView:View {
    @EnvironmentObject var state:NovaState
    var body:some View{NavigationStack{List(state.projects){project in NavigationLink{ProjectDetail(project:project)}label:{VStack(alignment:.leading,spacing:5){Label(project.name,systemImage:"folder.fill").font(.headline);Text(project.path).font(.caption).foregroundStyle(.secondary);Text(["read_only":"Только чтение","confirm":"С подтверждением","autonomous":"Автономный"][project.mode] ?? project.mode).font(.caption)}}}.overlay{if state.projects.isEmpty {ContentUnavailableView("Нет проектов",systemImage:"folder",description:Text("Добавьте рабочую папку в Nova AI Host."))}}.navigationTitle("Проекты").refreshable{await state.refresh()}}}
}
struct ProjectDetail:View {
    @EnvironmentObject var state:NovaState
    let project:Project
    @State private var files:[String]=[]
    @State private var query=""
    var body:some View{List{Section{Button("Выбрать для программирования"){state.project=project.id;state.mode="code"}};Section("Файлы"){ForEach(files.filter{query.isEmpty || $0.localizedCaseInsensitiveContains(query)},id:\.self){path in NavigationLink(path){FileView(project:project.id,path:path)}}}}.navigationTitle(project.name).searchable(text:$query).task{do{files=try await state.files(project.id)}catch{state.error=error.localizedDescription}}}
}
struct FileView:View {
    @EnvironmentObject var state:NovaState
    let project:String;let path:String
    @State private var text=""
    var body:some View{ScrollView([.horizontal,.vertical]){Text(text).font(.system(.caption,design:.monospaced)).textSelection(.enabled).padding()}.navigationTitle(path.components(separatedBy:"/").last ?? path).task{do{text=try await state.file(project,path)}catch{state.error=error.localizedDescription}}}
}
struct JobsView:View {
    @EnvironmentObject var state:NovaState
    var body:some View{NavigationStack{List{ForEach(state.jobs){job in NavigationLink{JobDetail(job:job)}label:{VStack(alignment:.leading,spacing:5){Text(job.prompt).lineLimit(2).font(.headline);Text(statusTitle(job.status)).font(.caption).foregroundStyle(.secondary);Text(Date(timeIntervalSince1970:job.created),style:.relative).font(.caption2)}}}}.navigationTitle("Задания").refreshable{await state.refresh()}.task{await state.refresh()}}}
}
struct JobDetail:View {
    @EnvironmentObject var state:NovaState
    let job:Job
    var body:some View{ScrollView{VStack(alignment:.leading,spacing:16){Text(job.prompt).font(.headline);Text(statusTitle(state.activeJob?.id==job.id ? state.activeJob?.status ?? job.status:job.status));if let result=job.result {Text(result).textSelection(.enabled)}
        if state.activeJob?.id==job.id {AgentLog(events:state.events);ForEach(state.approvals.filter{$0.job==job.id}){ApprovalView(approval:$0)}}
        if !job.terminal {Button("Остановить",role:.destructive){Task{await state.stop(job.id)}}}
    }.padding()}.navigationTitle("Задание").task{state.watch(job)}}
}
struct ComputerView:View {
    @EnvironmentObject var state:NovaState
    var body:some View{NavigationStack{ScrollView{VStack(alignment:.leading,spacing:14){
        if let m=state.metrics {
            Text(m.computer).font(.title.bold());Text(m.os).font(.caption).foregroundStyle(.secondary)
            metric("CPU",m.cpu_percent.map{String(format:"%.0f %%",$0)});metric("RAM",m.ram_used.map{String(format:"%.1f ГБ",$0/1073741824)})
            if let gpu=m.gpu.first {Text(gpu.name).font(.headline);metric("GPU",gpu.utilization.map{String(format:"%.0f %%",$0)});metric("VRAM",gpu.vram_used.map{String(format:"%.0f МБ",$0)});metric("Температура",gpu.temperature.map{String(format:"%.0f °C",$0)});metric("Энергопотребление",gpu.power_w.map{String(format:"%.0f Вт",$0)})
                Chart(Array(state.gpuHistory.enumerated()),id:\.offset){item in LineMark(x:.value("Отсчёт",item.offset),y:.value("GPU",item.element)).foregroundStyle(.cyan)}.chartYScale(domain:0...100).frame(height:150)
            }else{Text("Данные GPU недоступны").foregroundStyle(.secondary)}
        }else{ProgressView("Получение показателей")}
    }.padding()}.navigationTitle("Компьютер").task{while !Task.isCancelled{await state.monitor();try? await Task.sleep(for:.seconds(8))}}}}
    func metric(_ title:String,_ value:String?)->some View{HStack{Text(title).foregroundStyle(.secondary);Spacer();Text(value ?? "Нет данных").font(.headline)}.padding().background(.thinMaterial,in:RoundedRectangle(cornerRadius:14))}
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
        Section("О приложении"){Text("Nova AI 0.1.0");Button("Проверить соединение"){Task{await state.refresh();await state.settings()}}}
    }.navigationTitle("Настройки").task{await state.settings()}.sheet(isPresented:$pair){PairView()}}}
}
