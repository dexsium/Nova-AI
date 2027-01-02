import SwiftUI
import UniformTypeIdentifiers
import UIKit
import PDFKit
import Network
// A display buffer is independent of transport batches. Unicode extended graphemes stay intact.
struct NovaTypingBuffer {
    private var pending:[Character]=[]
    private var offset=0
    private var batchRate=1
    var count:Int { pending.count-offset }
    mutating func append(_ text:String) { pending.append(contentsOf:text); batchRate=max(batchRate,(count+39)/40) }
    mutating func take() -> String {
        guard count>0 else { return "" }
        // About 30 frames/s: one grapheme at low speed, adaptive catch-up for bursts.
        let n=min(count,batchRate)
        let chunk=String(pending[offset..<(offset+n)])
        offset+=n
        if offset==pending.count { pending.removeAll(keepingCapacity:true); offset=0; batchRate=1 }
        else if offset>2048 { pending.removeFirst(offset); offset=0 }
        return chunk
    }
    mutating func reset() { pending.removeAll(); offset=0; batchRate=1 }
}
@MainActor final class NovaState: ObservableObject {
    @Published var endpoints:[Endpoint] = []
    @Published var current:Endpoint?
    @Published var connected=false
    @Published private(set) var connectionDetail=""
    @Published var strata=false
    @Published var models:[ModelInfo]=[]
    @Published var model="" {
        didSet { if !model.isEmpty, let id = current?.id { UserDefaults.standard.set(model, forKey: "nova.model." + id) } }
    }
    @Published private(set) var checkingModel = false
    @Published var chats:[Chat]=[]
    @Published var jobs:[Job]=[]
    @Published var projects:[Project]=[]
    @Published var approvals:[Approval]=[]
    @Published var messages:[Message]=[]
    @Published var activeChat:String?
    @Published var activeJob:Job?
    @Published var events:[AgentEvent]=[]
    @Published private(set) var liveContent=""
    @Published var error=""
    @Published var skills:[String]=[]
    @Published var devices:[Device]=[]
    @Published var metrics:Metrics?
    @Published private(set) var metricsError=""
    private var monitoring=false
    @Published var gpuHistory:[Double]=[]
    @Published var project:String?
    @Published var temperature=0.7
    @Published var maxTokens=4096
    @Published var reasoningEffort = UserDefaults.standard.string(forKey:"reasoningEffort") ?? "auto" {
        didSet { UserDefaults.standard.set(reasoningEffort, forKey:"reasoningEffort") }
    }
    @Published var attachments:[Attachment]=[]
    @Published private(set) var outgoingMessage:Message?
    @Published private(set) var outgoingFailure=""
    private var outgoingBody:[String:Any]?

    @Published var availablePlugins:[NovaPlugin]=[]
    @Published var selectedPlugin:NovaPlugin?
    @Published var busy=false
    @Published var pairingError=""
    private var api:API?
    private var watcher:Task<Void,Never>?
    private var typingTask:Task<Void,Never>?
    private var typingBuffer=NovaTypingBuffer()
    private let networkMonitor = NWPathMonitor()
    private var preferRemote = false
    private var refreshTask: Task<Void,Never>?
    private var refreshAgain = false
    private var reconnectTask: Task<Void,Never>?
    private var reconnectDelay: UInt64 = 3
    private var connectionError: String?
    init() {
        if let d=UserDefaults.standard.data(forKey:"hosts"), let list=try? JSONDecoder().decode([Endpoint].self,from:d) { endpoints=list }
        if let first=endpoints.first { select(first) }
        networkMonitor.pathUpdateHandler = { [weak self] path in
            let remoteFirst = path.usesInterfaceType(.cellular) && !path.usesInterfaceType(.wifi) && !path.usesInterfaceType(.wiredEthernet)
            Task { @MainActor in
                guard let self else { return }
                if self.preferRemote != remoteFirst {
                    self.preferRemote = remoteFirst
                    await self.api?.resetRoutes(preferRemote: remoteFirst)
                }
                self.reconnectTask?.cancel(); self.reconnectTask = nil
                self.reconnectDelay = 3
                await self.refresh(coalesce: true)
            }
        }
        networkMonitor.start(queue:DispatchQueue(label:"NovaAI.Network"))
    }
    deinit { networkMonitor.cancel(); reconnectTask?.cancel(); refreshTask?.cancel() }
    func select(_ endpoint:Endpoint) {
        guard outgoingBody == nil else {error="Сначала повтори отправку или убери неотправленное сообщение.";return}
        watcher?.cancel();resetTyping(); reconnectTask?.cancel(); reconnectTask=nil; reconnectDelay=3; api=nil; current=endpoint; connected=false; strata=false; checkingModel=false; activeChat=nil; activeJob=nil; messages=[]; events=[];liveContent=""; chats=[]; jobs=[]; projects=[]; models=[]; model=""; metrics=nil;metricsError="";availablePlugins=[];selectedPlugin=nil;attachments=[]
        guard let token=Keychain.get(endpoint.host_id) else { error="Компьютер не сопряжён"; return }
        do { api=try API(endpoint:endpoint,token:token,preferRemote:preferRemote); loadCache(); Task { await refresh(coalesce: true) } } catch { self.error=error.localizedDescription }
    }
    @discardableResult func pair(_ invite:Invitation) async -> Bool {
        guard invite.expires>Date().timeIntervalSince1970 else { pairingError="Приглашение истекло"; return false }
        return await pair(address:invite.address,invitation:invite.invitation,expected:invite.host_id,fingerprint:invite.fingerprint)
    }
    @discardableResult func pair(address:String,invitation:String,expected:String?=nil,fingerprint:String?=nil) async -> Bool {
        guard !busy else {return false}
        pairingError=""; error=""; busy=true;defer {busy=false}
        do {
            let provisional=Endpoint(host_id:expected ?? "",address:address,fingerprint:fingerprint)
            let client=try API(endpoint:provisional,token:nil)
            let response:PairResponse=try await client.get("/v1/pair",body:["invitation":invitation,"name":UIDevice.current.name])
            guard expected==nil || expected==response.host_id else { throw APIError(message:"Идентификатор компьютера не совпадает") }
            var ep=Endpoint(host_id:response.host_id,address:address,fingerprint:fingerprint)
            if let old=endpoints.first(where:{$0.id==ep.id}),old.remote_address != address {ep.remote_address=old.remote_address}
            try savePair(ep,response.token)
            return true
        } catch { pairingError=error.localizedDescription;return false }
    }
    @discardableResult func pairRelay(_ invite:RelayInvitation) async -> Bool {
        guard !busy else {return false}
        pairingError=""; error=""; busy=true;defer {busy=false}
        do {
            guard invite.expires>Date().timeIntervalSince1970 else {throw APIError(message:"Ссылка истекла")}
            let relay=try NovaRelayClient(url:invite.relay_url,host:invite.host_id,credential:invite.credential_id,kind:"pair",token:invite.invitation)
            let response:PairResponse=try await relay.get("/v1/pair",body:["name":UIDevice.current.name])
            guard response.host_id==invite.host_id,NovaRelayClient.validID(response.device_id) else {throw APIError(message:"Идентификатор компьютера не совпадает")}
            let ep=Endpoint(host_id:response.host_id,address:invite.relay_url,fingerprint:nil,relay_url:invite.relay_url,relay_device_id:response.device_id)
            try savePair(ep,response.token)
            return true
        } catch {pairingError=error.localizedDescription;return false}
    }
    private func savePair(_ ep:Endpoint,_ token:String) throws {
        try Keychain.save(token,for:ep.host_id)
        endpoints.removeAll {$0.id==ep.id}; endpoints.insert(ep,at:0)
        UserDefaults.standard.set(try JSONEncoder().encode(endpoints),forKey:"hosts")
        select(ep)
    }
    func disconnect() {
        guard outgoingBody == nil else{error="Сначала повтори отправку или убери неотправленное сообщение.";return}
        watcher?.cancel();resetTyping(); reconnectTask?.cancel(); reconnectTask=nil; api=nil; connected=false; strata=false; checkingModel=false
        if let ep=current { Keychain.delete(ep.id); endpoints.removeAll {$0.id==ep.id}; UserDefaults.standard.set(try? JSONEncoder().encode(endpoints),forKey:"hosts") }
        current=nil; activeChat=nil; messages=[];events=[];liveContent="";chats=[];jobs=[];selectedPlugin=nil;availablePlugins=[];attachments=[]
    }
    func configureRemote(_ address: String) {
        guard let ep=current, ep.relay_url==nil, let token=Keychain.get(ep.id) else { return }
        guard activeJob == nil || activeJob?.terminal == true else {
            error="Дождись завершения текущего ответа"; return
        }
        let value=address.trimmingCharacters(in:.whitespacesAndNewlines)
        guard API.validRemote(value), API.validPin(ep.fingerprint) else {
            error="Требуется HTTPS-адрес и привязка Host с отпечатком TLS"; return
        }
        guard ep.remote_address != value else { return }
        var updated=ep; updated.remote_address=value
        do {
            let client=try API(endpoint:updated,token:token,preferRemote:preferRemote)
            endpoints=endpoints.map { $0.id == ep.id ? updated : $0 }
            UserDefaults.standard.set(try JSONEncoder().encode(endpoints),forKey:"hosts")
            current=updated; api=client
        } catch { self.error=error.localizedDescription }
    }
    private var cacheURL:URL? {
        guard let id=current?.id else {return nil}
        let folder=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        return folder.appendingPathComponent("chats-"+id+".json")
    }
    private func loadCache() {
        if let u=cacheURL,let d=try? Data(contentsOf:u),let v=try? JSONDecoder().decode([Chat].self,from:d) {chats=v}
        if let id = current?.id, let data = UserDefaults.standard.data(forKey: "nova.models." + id),
           let cached = try? JSONDecoder().decode([ModelInfo].self, from: data) {
            models = cached
            model = cached.first(where: { $0.id == UserDefaults.standard.string(forKey: "nova.model." + id) })?.id ?? cached.first?.id ?? ""
        }
    }
    func refresh(reportErrors: Bool = true, coalesce: Bool = false) async {
        if let task = refreshTask {
            if !coalesce { refreshAgain = true }
            await task.value
            return
        }
        // Independent, single-flight refresh: view cancellation or competing
        // network/foreground notifications must not cancel the active probe.
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            repeat {
                self.refreshAgain = false
                await self.refreshOnce(reportErrors: reportErrors)
            } while self.refreshAgain && !Task.isCancelled
            self.refreshTask = nil
        }
        refreshTask = task
        await task.value
    }
    private func retryConnection() {
        guard api != nil, !connected, reconnectTask == nil else { return }
        let delay = reconnectDelay
        reconnectDelay = min(delay * 2, 20)
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.reconnectTask = nil
            await self.refresh(reportErrors: false)
        }
    }
    private func refreshOnce(reportErrors: Bool) async {
        guard let api else { return }
        // Verify transport independently of the model and of history synchronization.
        do {
            let ping: HostPing = try await api.get("/v1/ping")
            guard self.api === api, !Task.isCancelled else { return }
            guard ping.host_id == current?.id else { throw APIError(message: "Неверный Host") }
            connected = true; connectionDetail = ""
            reconnectTask?.cancel(); reconnectTask = nil; reconnectDelay = 3
            if let connectionError, error == connectionError { error = "" }
            connectionError = nil
        } catch {
            guard self.api === api, !Task.isCancelled else { return }
            connected = false; strata = false; checkingModel = false
            connectionDetail = error.localizedDescription
            if reportErrors && !api.isRelay { connectionError = error.localizedDescription; self.error = error.localizedDescription }
            retryConnection()
            return
        }

        // All independent reads run concurrently; a slow history download must
        // not block the composer or mark a reachable Host as disconnected.
        checkingModel = true
        async let statusRead: HostStatus = api.get("/v1/status")
        async let chatsRead: [Chat] = api.get("/v1/chats")
        async let jobsRead: [Job] = api.get("/v1/jobs")
        async let projectsRead: [Project] = api.get("/v1/projects")
        async let approvalsRead: [Approval] = api.get("/v1/approvals")
        do {
            let status = try await statusRead
            guard self.api === api, !Task.isCancelled else { return }
            guard status.host_id == current?.id else { throw APIError(message: "Неверный Host") }
            if current?.relay_url == nil, let remote = status.remote_address, API.validRemote(remote), API.validPin(current?.fingerprint),
               current?.remote_address != remote, (activeJob == nil || activeJob?.terminal == true) {
                configureRemote(remote)
                if self.api !== api { checkingModel = false; refreshAgain = true; return }
            }
            strata = status.strata; models = status.models
            availablePlugins = (status.internet_tools ?? []).compactMap(NovaPlugin.init(rawValue:))
            if let selectedPlugin, !availablePlugins.contains(selectedPlugin) { self.selectedPlugin = nil }
            if let id = current?.id, let data = try? JSONEncoder().encode(models), !models.isEmpty {
                UserDefaults.standard.set(data, forKey: "nova.models." + id)
            }
            if !models.contains(where: { $0.id == model }) {
                let preferred = current.flatMap { UserDefaults.standard.string(forKey: "nova.model." + $0.id) }
                model = models.first(where: { $0.id == preferred })?.id ?? models.first?.id ?? ""
            }
        } catch {
            guard self.api === api, !Task.isCancelled else { return }
            strata = false; connectionDetail = error.localizedDescription
        }
        checkingModel = false

        let nextChats = try? await chatsRead
        let nextJobs = try? await jobsRead
        let nextProjects = try? await projectsRead
        let nextApprovals = try? await approvalsRead
        guard self.api === api, !Task.isCancelled else { return }
        if let nextChats {
            chats = nextChats
            if let u = cacheURL, let d = try? JSONEncoder().encode(chats) { try? d.write(to: u, options: [.atomic, .completeFileProtection]) }
        }
        if let nextJobs { jobs = nextJobs }
        if let nextProjects { projects = nextProjects }
        if let nextApprovals { approvals = nextApprovals }
    }
    private func messageCache(_ chat:String)->URL? {
        guard let host=current?.id else{return nil}
        let folder=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        return folder.appendingPathComponent("messages-"+host+"-"+chat+".json")
    }
    private func imageCache(_ chat:String)->URL? {
        messageCache(chat)?.deletingPathExtension().appendingPathExtension("images.json")
    }
    private func sentImages(_ chat:String)->[SentImages] {
        guard let url=imageCache(chat),let data=try? Data(contentsOf:url),let saved=try? JSONDecoder().decode([SentImages].self,from:data) else{return []}
        return saved
    }
    private func rememberImages(_ images:[MessageImage],job:Job) throws {
        guard !images.isEmpty,let url=imageCache(job.chat) else{return}
        var saved=sentImages(job.chat);saved.removeAll{$0.job==job.id}
        saved.append(SentImages(job:job.id,created:job.created,prompt:job.prompt,images:images))
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(saved).write(to:url,options:[.atomic,.completeFileProtection])
    }
    private func withImages(_ rows:[Message],chat:String)->[Message] {SentImages.attach(sentImages(chat),to:rows)}
    private func saveMessages(_ chat:String) {
        let textOnly=messages.map { message in var copy=message;copy.images=nil;return copy }
        if let u=messageCache(chat),let d=try? JSONEncoder().encode(textOnly){try? d.write(to:u,options:[.atomic,.completeFileProtection])}
    }
    func updateChat(_ id:String,fields:[String:Any]) async {
        guard let api else{return}
        do{let _:JSONValue=try await api.get("/v1/chats/"+id+"/update",body:fields);await refresh()}catch{self.error=error.localizedDescription}
    }
    func deleteChat(_ id: String) async {
        guard let api else { error = "Нет соединения с сервером"; return }
        guard activeChat != id || outgoingBody == nil else {
            error = "Сначала повтори отправку или убери неотправленное сообщение."
            return
        }
        do {
            let _: JSONValue = try await api.get("/v1/chats/" + id + "/delete", body: [:])
            guard self.api === api else { return }
            if activeChat == id { newChat() }
            chats.removeAll { $0.id == id }
            jobs.removeAll { $0.chat == id }
            for url in [messageCache(id), imageCache(id)].compactMap({ $0 }) {
                try? FileManager.default.removeItem(at: url)
            }
            if let url = cacheURL, let data = try? JSONEncoder().encode(chats) {
                try? data.write(to: url, options: [.atomic, .completeFileProtection])
            }
            await refresh()
        } catch { self.error = error.localizedDescription }
    }
    func newChat() {guard outgoingBody == nil else {error="Сначала повтори отправку или убери неотправленное сообщение.";return};watcher?.cancel();resetTyping();activeChat=nil;activeJob=nil;messages=[];events=[];liveContent="";project=nil;selectedPlugin=nil;attachments=[]}
    func open(_ chat:Chat) async {
        guard outgoingBody == nil else{error="Сначала повтори отправку или убери неотправленное сообщение.";return}
        newChat();activeChat=chat.id
        if let latest = jobs.filter({$0.chat == chat.id}).max(by: {$0.created < $1.created}), let id=latest.project, projects.contains(where: {$0.id == id}) { project=id }
        if let u=messageCache(chat.id),let d=try? Data(contentsOf:u),let v=try? JSONDecoder().decode([Message].self,from:d){messages=withImages(v,chat:chat.id)}
        guard let api else{return}
        do {
            let rows:[Message]=try await api.get("/v1/chats/"+chat.id+"/messages");messages=withImages(rows,chat:chat.id);saveMessages(chat.id)
            if let job=jobs.first(where:{$0.chat==chat.id && !$0.terminal}) {watch(job)}
        } catch {self.error=error.localizedDescription}
    }
    func send(_ prompt:String) async {
        guard api != nil, connected, strata, !model.isEmpty,!prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,!busy,outgoingBody == nil else{return}
        let submitted=attachments
        var body:[String:Any]=["request_id":UUID().uuidString,"prompt":prompt,"model":model,"mode":project == nil ? "chat" : "auto","options":["temperature":temperature,"max_tokens":maxTokens,"attachments":submitted.map{["name":$0.name,"mime":$0.mime,"data":$0.data.base64EncodedString()]}]]
        if ["low","medium","high"].contains(reasoningEffort), var options=body["options"] as? [String:Any] {
            options["reasoning_effort"]=reasoningEffort; body["options"]=options
        }
        if let selectedPlugin, var options=body["options"] as? [String:Any] { options["plugin"]=selectedPlugin.rawValue;body["options"]=options }
        if let activeChat {body["chat"]=activeChat}
        if let project {body["project"]=project}
        let images=submitted.filter{$0.mime.hasPrefix("image/")}.map{MessageImage(name:$0.name,mime:$0.mime,data:$0.data)}
        // Move attachments to the transcript synchronously, before waiting for a network ACK.
        outgoingBody=body;outgoingMessage=Message(id:-1,role:"user",content:prompt,images:images);outgoingFailure=""
        attachments=[];selectedPlugin=nil
        await retryOutgoing()
    }
    func discardOutgoing() {
        guard !busy else{return}
        outgoingBody=nil;outgoingMessage=nil;outgoingFailure=""
    }
    func retryOutgoing() async {
        guard let api,let body=outgoingBody,let pending=outgoingMessage,!busy else{return}
        busy=true;outgoingFailure="";defer{busy=false}
        let job:Job
        do {job=try await api.get("/v1/jobs",body:body)}
        catch {outgoingFailure="Не удалось подтвердить отправку. Повтори отправку — сообщение не будет продублировано.";return}
        guard self.api === api else{return}
        activeChat=job.chat
        let images=pending.images ?? []
        do {try rememberImages(images,job:job)} catch {self.error="Не удалось сохранить фотографии в истории: "+error.localizedDescription}
        var confirmed=pending;confirmed.created=job.created
        // Keep the accepted message visible even if the following history GET fails.
        if !messages.contains(where:{$0.role=="user" && $0.created==job.created}) {messages.append(confirmed)}
        outgoingBody=nil;outgoingMessage=nil;outgoingFailure=""
        watch(job)
        do {
            let rows:[Message]=try await api.get("/v1/chats/"+job.chat+"/messages")
            guard self.api === api,self.activeChat==job.chat,self.activeJob?.id==job.id,self.activeJob?.terminal==false else{return}
            messages=withImages(rows,chat:job.chat);saveMessages(job.chat)
        } catch {connectionDetail="Сообщение принято. Восстанавливаем историю."}
    }
    private func resetTyping() {
        typingTask?.cancel();typingTask=nil;typingBuffer.reset()
    }
    private func enqueueText(_ text:String, jobID:String) {
        typingBuffer.append(text)
        guard typingTask == nil else { return }
        typingTask=Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.activeJob?.id==jobID else {return}
                let chunk=self.typingBuffer.take()
                guard !chunk.isEmpty else {self.typingTask=nil;return}
                self.liveContent+=chunk
                try? await Task.sleep(for:.milliseconds(33))
            }
        }
    }
    func watch(_ job:Job) {
        watcher?.cancel();resetTyping();activeJob=job;events=[];liveContent=""
        watcher=Task { [weak self] in
            guard let self,let api=self.api else{return}
            var delay:Double=0.5
            var lastStatusCheck=Date.distantPast
            while !Task.isCancelled {
                do {
                    let previousCount=self.events.count
                    try await api.stream(job.id,after:self.events.last?.seq ?? 0) { event in
                        if !Task.isCancelled,self.activeJob?.id==job.id,event.seq > (self.events.last?.seq ?? 0) {
                            self.connected=true
                            self.events.append(event)
                            if event.kind=="content" { self.enqueueText(event.text,jobID:job.id) }
                            if event.kind=="approval" { Task { self.approvals=(try? await api.get("/v1/approvals")) ?? self.approvals } }
                        }
                    }
                    guard !Task.isCancelled,self.activeJob?.id==job.id else{return}
                    if api.isRelay {
                        let fresh=self.events.dropFirst(previousCount)
                        let terminal=fresh.contains { $0.kind == "status" && ["completed","needs_review","failed","cancelled","interrupted","length"].contains($0.payload["status"]?.string ?? "") }
                        // Poll only events while generating; do not make every delta wait for status and approval queries.
                        if fresh.count >= 200 || (!terminal && Date().timeIntervalSince(lastStatusCheck)<4) {
                            self.connected=true
                            delay=fresh.isEmpty ? 0.35 : 0.12
                            try await Task.sleep(for:.seconds(delay))
                            continue
                        }
                    }
                    let updated:Job=try await api.get("/v1/jobs/"+job.id)
                    lastStatusCheck=Date()
                    guard !Task.isCancelled,self.activeJob?.id==job.id else{return}
                    self.connected=true
                    if updated.terminal {
                        if self.activeChat==updated.chat {
                            let finalMessages:[Message]=try await api.get("/v1/chats/"+updated.chat+"/messages")
                            guard !Task.isCancelled,self.activeJob?.id==job.id,self.activeChat==updated.chat else{return}
                            // Drain received characters before swapping to the canonical final response.
                            let deadline=ContinuousClock.now.advanced(by:.seconds(2))
                            while self.typingBuffer.count>0 && ContinuousClock.now<deadline {
                                try await Task.sleep(for:.milliseconds(33))
                                guard !Task.isCancelled,self.activeJob?.id==job.id,self.activeChat==updated.chat else{return}
                            }
                            self.resetTyping()
                            self.messages=self.withImages(finalMessages,chat:updated.chat)
                            self.saveMessages(updated.chat)
                        }
                        // Keep the live answer visible until the final message is ready.
                        self.resetTyping(); self.activeJob=updated
                        self.liveContent=""
                        await self.refresh();return
                    }
                    self.activeJob=updated
                    if !api.isRelay { self.approvals=try await api.get("/v1/approvals") }
                    delay=api.isRelay ? 0.2 : 0.5
                } catch {
                    if Task.isCancelled{return}
                    self.connected=false;delay=min(10,delay*2)
                }
                try? await Task.sleep(for:.seconds(delay))
            }
        }
    }
    func stop(_ id:String) async {guard let api else{return}; do {let _:JSONValue=try await api.get("/v1/jobs/"+id+"/cancel",body:[:])}catch {self.error=error.localizedDescription}}
    func resolve(_ id:String,_ approved:Bool) async {guard let api else{return};do {let _:JSONValue=try await api.get("/v1/approvals/"+id+"/resolve",body:["approved":approved]);approvals=try await api.get("/v1/approvals")}catch {self.error=error.localizedDescription}}
    func files(_ project:String) async throws -> [String] {guard let api else{throw APIError(message:"Нет связи")};return try await api.get("/v1/projects/"+project+"/files")}
    func file(_ project:String,_ path:String) async throws -> String {guard let api else{throw APIError(message:"Нет связи")};var c=URLComponents();c.queryItems=[URLQueryItem(name:"path",value:path)];let r:FileContent=try await api.get("/v1/projects/"+project+"/file?"+(c.percentEncodedQuery ?? ""));return r.content}
    func monitor() async {
        guard let api,!monitoring else{return}
        monitoring=true;defer{monitoring=false}
        do {
            let currentMetrics:Metrics=try await api.get("/v1/metrics")
            guard self.api === api,!Task.isCancelled else{return}
            metrics=currentMetrics;metricsError=""
            if let v=currentMetrics.gpu.first?.utilization {gpuHistory.append(v);if gpuHistory.count>60 {gpuHistory.removeFirst()}}
        } catch {
            guard self.api === api,!Task.isCancelled else{return}
            metricsError="Не удалось обновить показатели. Повторяем автоматически."
        }
    }
    func registerPush() async {guard let api,let token=UserDefaults.standard.string(forKey:"apnsToken") else{return};do{let _:JSONValue=try await api.get("/v1/push",body:["token":token])}catch{/* Next registration may retry; do not interrupt chat. */}}
    func openPushJob() async {guard let api,let id=UserDefaults.standard.string(forKey:"pushJob") else{return};do{let job:Job=try await api.get("/v1/jobs/"+id);activeChat=job.chat;watch(job);UserDefaults.standard.removeObject(forKey:"pushJob")}catch{self.error=error.localizedDescription}}
    func settings() async {guard let api, connected || !api.isRelay else{return};do {devices=try await api.get("/v1/devices");skills=try await api.get("/v1/skills")}catch{self.error=error.localizedDescription}}
    func revoke(_ id:String) async {guard let api else{return};do {let _:JSONValue=try await api.get("/v1/devices/"+id+"/revoke",body:[:]);await settings()}catch{self.error=error.localizedDescription}}
    func addImage(_ image:UIImage, name:String) {
        guard attachments.count<4 else { error="Можно прикрепить не более четырёх файлов";return }
        guard image.size.width>0,image.size.height>0 else { error="Некорректное изображение";return }
        // Normalize orientation and strip camera metadata; Keep uploads compact for mobile WebSocket connections.
        for maxSide in [1600.0,1200.0,800.0,480.0] {
            let scale=min(1,CGFloat(maxSide)/max(image.size.width,image.size.height))
            let size=CGSize(width:max(1,image.size.width*scale),height:max(1,image.size.height*scale))
            let format=UIGraphicsImageRendererFormat();format.scale=1;format.opaque=true
            let resized=UIGraphicsImageRenderer(size:size,format:format).image { context in
                context.cgContext.setFillColor(UIColor.white.cgColor); context.cgContext.fill(CGRect(origin:.zero,size:size))
                image.draw(in:CGRect(origin:.zero,size:size))
            }
            for quality in [0.85,0.65,0.45] {
                if let data=resized.jpegData(compressionQuality:quality),data.count<=650_000 {
                    attachments.append(Attachment(name:name+".jpg",mime:"image/jpeg",data:data));return
                }
            }
        }
        error="Не удалось уменьшить изображение до допустимого размера"
    }
    func addFile(_ url:URL) {
        let scoped=url.startAccessingSecurityScopedResource();defer{if scoped{url.stopAccessingSecurityScopedResource()}}
        guard attachments.count<4 else {error="Можно прикрепить не более четырёх файлов";return}
        let type=UTType(filenameExtension:url.pathExtension)
        let limit=(type?.conforms(to:.image) == true) ? 30_000_000 : (type?.conforms(to:.pdf) == true ? 20_000_000 : 1_500_000)
        guard let size=try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize,size<=limit,
              let data=try? Data(contentsOf:url),data.count<=limit else {error="Файл недоступен или слишком большой";return}
        if type?.conforms(to:.image) == true {
            guard let image=UIImage(data:data) else {error="Не удалось открыть изображение";return}
            addImage(image,name:url.deletingPathExtension().lastPathComponent);return
        }
        if type?.conforms(to:.pdf) == true {
            guard let pdf=PDFDocument(data:data), !pdf.isLocked, pdf.pageCount<=100 else {error="PDF закрыт паролем, повреждён или содержит более 100 страниц";return}
            var text=""
            for index in 0..<pdf.pageCount {
                text += (pdf.page(at:index)?.string ?? "") + "\n"
                if text.count>100_000 {error="PDF содержит слишком много текста. Разделите его на части.";return}
            }
            guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {error="В PDF нет извлекаемого текста. Для сканов требуется распознавание.";return}
            attachments.append(Attachment(name:url.lastPathComponent,mime:"text/plain",data:Data(text.utf8)));return
        }
        guard let text=String(data:data,encoding:.utf8),text.count<=100_000 else {error="Поддерживаются текстовые файлы, PDF с текстом и изображения. Текст — не более 100 000 символов.";return}
        let mime=type?.preferredMIMEType == "application/json" ? "application/json" : "text/plain"
        attachments.append(Attachment(name:url.lastPathComponent,mime:mime,data:data))
    }
}
