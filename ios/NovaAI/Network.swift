import Foundation
import Security
import CryptoKit

struct Endpoint: Codable, Identifiable, Equatable {
    let host_id: String
    let address: String
    let fingerprint: String?
    var remote_address: String? = nil
    var relay_url: String? = nil
    var relay_device_id: String? = nil
    var id: String { host_id }
}
struct Invitation: Codable {
    let host_id: String
    let address: String
    let invitation: String
    let expires: Double
    let fingerprint: String?
}
struct PairResponse: Decodable { let device_id: String; let token: String; let host_id: String }
struct ModelInfo: Codable, Identifiable { let id: String; let context_length: Int?; let max_model_len: Int? }
struct Models: Decodable { let data: [ModelInfo] }
struct HostPing: Decodable { let host_id: String }
struct HostStatus: Decodable { let host_id: String; let strata: Bool; let models: [ModelInfo]; let active_jobs: Int; let internet_tools: [String]?; let remote_address: String? }
enum NovaPlugin: String, Identifiable {
    case webSearch = "web_search"
    case weather = "get_weather"
    var id: String { rawValue }
    var title: String { self == .webSearch ? "Поиск в интернете" : "Погода" }
    var icon: String { self == .webSearch ? "globe" : "cloud.sun" }
    var detail: String { self == .webSearch ? "Найти актуальные сведения и источники" : "Проверить текущую погоду и прогноз" }
}
struct Project: Codable, Identifiable { let id: String; let name: String; let path: String; let mode: String }
struct Chat: Codable, Identifiable { let id: String; let title: String; let model: String; let archived: Int; let pinned: Int; let updated: Double }
struct MessageImage: Codable, Identifiable, Equatable {
    var id = UUID(); let name: String; let mime: String; let data: Data
}
struct Message: Codable, Identifiable {
    let id: Int; let role: String; let content: String; var created: Double? = nil
    var images: [MessageImage]? = nil
}
struct SentImages: Codable {
    let job: String; let created: Double; let prompt: String; let images: [MessageImage]
    static func attach(_ saved: [SentImages], to messages: [Message]) -> [Message] {
        messages.map { message in
            guard message.role == "user", let time = message.created,
                  let match = saved.first(where: { abs($0.created-time) < 0.00001 && $0.prompt == message.content }) else { return message }
            var copy = message; copy.images = match.images; return copy
        }
    }
}
struct Job: Codable, Identifiable {
    let id: String; let chat: String; let project: String?; let mode: String; let model: String
    let prompt: String; let status: String; let created: Double; let updated: Double; let result: String?
    var terminal: Bool { ["completed","needs_review","failed","cancelled","interrupted","length"].contains(status) }
}
enum JSONValue: Codable, Sendable {
    case string(String), number(Double), bool(Bool), array([JSONValue]), object([String:JSONValue]), null
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([String:JSONValue].self) { self = .object(v) }
        else { self = .array(try c.decode([JSONValue].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
    var string: String? { if case .string(let v) = self { return v }; return nil }
    var formatted: String {
        if let s = string { return s }
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted,.sortedKeys]
        if let d = try? e.encode(self), let s = String(data:d,encoding:.utf8) { return s }
        return ""
    }
}
struct AgentEvent: Codable, Identifiable {
    let seq: Int; let job: String; let kind: String; let payload: [String:JSONValue]; let created: Double
    var id: Int { seq }
    var text: String { payload["text"]?.string ?? JSONValue.object(payload).formatted }
}
enum NovaStreamLine {
    static func event(from line: String) throws -> AgentEvent? {
        // Nova Host sends each JSON event on a single data: line. AsyncBytes.lines
        // need not preserve blank separators; never wait for them before decoding.
        guard line.hasPrefix("data:") else { return nil }
        let payload = String(line.dropFirst(5))
        guard !payload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return try JSONDecoder().decode(AgentEvent.self, from: Data(payload.utf8))
    }
}
struct Approval: Decodable, Identifiable { let id: String; let job: String; let action: JSONValue; let status: String }
struct Device: Decodable, Identifiable { let id: String; let name: String; let revoked: Int }
struct GPU: Decodable { let name: String; let utilization: Double?; let temperature: Double?; let vram_used: Double?; let vram_total: Double?; let clock_mhz: Double?; let power_w: Double? }
struct DiskMetric: Decodable { let name:String; let total:Double; let used:Double }
struct Metrics: Decodable { let computer: String; let os: String; let cpu: String?; let cpu_percent: Double?; let ram_total: Double?; let ram_used: Double?; let cpu_temperature: Double?; let gpu: [GPU]; let uptime: Int; let disks:[DiskMetric]? }
struct FileContent: Decodable { let content: String }
struct Attachment: Identifiable { let id = UUID(); let name: String; let mime: String; let data: Data }
struct APIError: LocalizedError { let message: String; var errorDescription: String? { message } }
enum Keychain {
    static func save(_ token: String, for id: String) throws {
        let q: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"NovaAI",kSecAttrAccount as String:id]
        let attributes:[String:Any]=[kSecValueData as String:Data(token.utf8),kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let updated=SecItemUpdate(q as CFDictionary,attributes as CFDictionary)
        if updated == errSecSuccess {return}
        guard updated == errSecItemNotFound else {throw APIError(message:"Не удалось обновить ключ")}
        var a=q; for (key,value) in attributes {a[key]=value}
        guard SecItemAdd(a as CFDictionary,nil) == errSecSuccess else { throw APIError(message:"Не удалось сохранить ключ") }
    }
    static func get(_ id: String) -> String? {
        let q: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"NovaAI",kSecAttrAccount as String:id,kSecReturnData as String:true,kSecMatchLimit as String:kSecMatchLimitOne]
        var value: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&value) == errSecSuccess, let d = value as? Data else { return nil }
        return String(data:d,encoding:.utf8)
    }
    static func delete(_ id: String) {
        SecItemDelete([kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"NovaAI",kSecAttrAccount as String:id] as CFDictionary)
    }
}
final class TrustDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    let fingerprint: String?
    let host: String
    let identityHost: String
    private let lock = NSLock()
    private var lastFailure: String?
    init(fingerprint: String?, host: String, identityHost: String) {
        self.fingerprint = fingerprint; self.host = host; self.identityHost = identityHost
    }
    func clearFailure() { lock.lock(); defer { lock.unlock() }; lastFailure = nil }
    func failure() -> String? { lock.lock(); defer { lock.unlock() }; return lastFailure }
    private func reject(_ reason: String, _ completion: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        lock.lock(); lastFailure = reason; lock.unlock()
        completion(.cancelAuthenticationChallenge, nil)
    }
    // Relay is a TCP forwarder, not a second TLS server. Its address can change;
    // the authenticated TLS identity is the original, explicitly paired Host.
    // In addition to exact DER SHA-256 pinning, validate the original name and
    // TLS trust policy with the pinned certificate as the only trust anchor.
    static func verifyPinned(_ trust: SecTrust, fingerprint: String, identityHost: String) -> String? {
        guard let cert = SecTrustGetCertificateAtIndex(trust, 0) else { return "Host не предоставил TLS-сертификат" }
        let hash = SHA256.hash(data: SecCertificateCopyData(cert) as Data).map { String(format: "%02x", $0) }.joined()
        guard hash == fingerprint.lowercased() else { return "Отпечаток TLS-сертификата не совпадает. Выполните сопряжение с действующим сертификатом Host." }
        guard SecTrustSetAnchorCertificates(trust, [cert] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, identityHost as CFString)) == errSecSuccess else {
            return "Не удалось настроить проверку TLS-сертификата"
        }
        var trustError: CFError?
        guard SecTrustEvaluateWithError(trust, &trustError) else {
            return "Не прошла проверка TLS-сертификата для " + identityHost + ": " + (trustError.map { CFErrorCopyDescription($0) as String } ?? "неизвестная ошибка")
        }
        return nil
    }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition,URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else { completionHandler(.performDefaultHandling,nil); return }
        guard let fingerprint else { completionHandler(.performDefaultHandling,nil); return }
        guard challenge.protectionSpace.host.caseInsensitiveCompare(host) == .orderedSame, let trust = challenge.protectionSpace.serverTrust else {
            reject("Неожиданный TLS-адрес", completionHandler); return
        }
        if let reason = Self.verifyPinned(trust, fingerprint: fingerprint, identityHost: identityHost) {
            reject(reason, completionHandler); return
        }
        completionHandler(.useCredential,URLCredential(trust:trust))
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
struct NovaRoutePolicy {
    static func order(preferRemote: Bool, selected: Int?, fresh: Bool, excluding: Int? = nil) -> [Int] {
        let first = fresh ? (selected ?? (preferRemote ? 1 : 0)) : (preferRemote ? 1 : 0)
        return [first, 1-first].filter { $0 != excluding }
    }
}
private actor NovaRouteCache {
    private var selected: Int?
    private var checkedAt = Date.distantPast
    private var preferRemote: Bool
    private var generation = 0
    init(preferRemote: Bool) { self.preferRemote = preferRemote }
    func read() -> (Int?, Bool, Bool, Int) { (selected, Date().timeIntervalSince(checkedAt) < 15, preferRemote, generation) }
    func success(_ index: Int, generation: Int) {
        guard generation == self.generation else { return }
        selected = index; checkedAt = Date()
    }
    func reset(preferRemote: Bool) {
        self.preferRemote = preferRemote; checkedAt = .distantPast; generation += 1
    }
    func invalidate(_ index: Int) {
        if selected == index { checkedAt = .distantPast }
    }
}

final class API: @unchecked Sendable {
    private struct Route: @unchecked Sendable {
        let address: String
        let session: URLSession
        let delegate: TrustDelegate
    }
    private struct Ping: Decodable { let host_id: String }
    let endpoint: Endpoint; let token: String?
    private let routes: [Route]
    private let cache: NovaRouteCache
    private let relay: NovaRelayClient?
    var isRelay:Bool {relay != nil}
    static func validRemote(_ value: String) -> Bool {
        guard let u = URL(string: value), u.scheme == "https",
              let host = u.host, !host.isEmpty, u.user == nil, u.password == nil,
              u.query == nil, u.fragment == nil, u.path.isEmpty || u.path == "/" else { return false }
        return true
    }
    static func validPin(_ value: String?) -> Bool {
        guard let value else { return false }
        return value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
    }
    init(endpoint: Endpoint, token: String?, preferRemote: Bool = false) throws {
        self.endpoint = endpoint; self.token = token
        self.cache = NovaRouteCache(preferRemote: preferRemote)
        if let url = endpoint.relay_url {
            guard let token, let device = endpoint.relay_device_id else { throw APIError(message:"Требуется привязка Nova Relay") }
            relay = try NovaRelayClient(url:url,host:endpoint.host_id,credential:device,kind:"device",token:token)
            routes = []
            return
        }
        relay = nil
        guard let identityHost = URL(string: endpoint.address)?.host else { throw APIError(message:"Некорректный адрес Host") }
        var addresses = [endpoint.address]
        if let remote = endpoint.remote_address, remote != endpoint.address {
            guard Self.validRemote(remote), Self.validPin(endpoint.fingerprint), token != nil else {
                throw APIError(message:"Удалённое подключение требует HTTPS и подтверждённого сертификата Host")
            }
            addresses.append(remote)
        }
        var result: [Route] = []
        for address in addresses {
            guard let url = URL(string:address), url.scheme == "https", let host = url.host, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
                throw APIError(message:"Требуется HTTPS-адрес Host")
            }
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 35; config.timeoutIntervalForResource = 60
            let delegate = TrustDelegate(fingerprint:endpoint.fingerprint, host:host, identityHost:identityHost)
            result.append(Route(address:address, session:URLSession(configuration:config, delegate:delegate, delegateQueue:nil), delegate:delegate))
        }
        routes = result
    }
    deinit { for route in routes { route.session.invalidateAndCancel() } }
    func request(_ path: String, body: [String:Any]? = nil, index: Int = 0) throws -> URLRequest {
        guard let u = URL(string:routes[index].address.trimmingCharacters(in:CharacterSet(charactersIn:"/"))+path) else { throw APIError(message:"Некорректный URL") }
        var r = URLRequest(url:u)
        if let token { r.setValue("Bearer "+token,forHTTPHeaderField:"Authorization") }
        if let body { r.httpMethod="POST"; r.setValue("application/json",forHTTPHeaderField:"Content-Type"); r.httpBody=try JSONSerialization.data(withJSONObject:body) }
        return r
    }
    func resetRoutes(preferRemote: Bool) async { await cache.reset(preferRemote: preferRemote) }
    private func probe(_ index: Int) async throws {
        var req = try request("/v1/ping",index:index)
        req.timeoutInterval = index == 0 ? 3 : 10
        let route = routes[index]
        route.delegate.clearFailure()
        let (data,response) = try await route.session.data(for:req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              try JSONDecoder().decode(Ping.self,from:data).host_id == endpoint.host_id else {
            throw APIError(message:"Host не подтвердил подключение (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0))")
        }
    }
    private func choose(force: Bool = false, excluding: Int? = nil) async throws -> Int {
        guard routes.count > 1 else { return 0 }
        let (selected,fresh,preferRemote,generation) = await cache.read()
        if !force, fresh, let selected, selected != excluding { return selected }
        let order = NovaRoutePolicy.order(preferRemote:preferRemote, selected:selected, fresh:fresh, excluding:excluding)
        var failures: [String] = []
        for index in order {
            for attempt in 0...1 {
                try Task.checkCancellation()
                do {
                    try await probe(index)
                    await cache.success(index, generation:generation)
                    return index
                } catch {
                    try Task.checkCancellation()
                    let ns = error as NSError
                    let diagnostic = routes[index].delegate.failure()
                    // A URLSession cancellation not caused by our own Task can be transient.
                    // Never retry a rejected certificate as if it were a network failure.
                    if attempt == 0, diagnostic == nil, ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { continue }
                    let routeName = index == 0 ? "Локальная сеть" : "Удалённый доступ"
                    failures.append(routeName + " [" + routes[index].address + "]: " + (diagnostic ?? error.localizedDescription) + " (" + String(ns.code) + ")")
                    break
                }
            }
        }
        throw APIError(message:failures.isEmpty ? "Компьютер недоступен" : failures.joined(separator:"\n"))
    }
    private func load<T:Decodable>(_ path: String, body: [String:Any]?, index: Int) async throws -> T {
        let route = routes[index]
        route.delegate.clearFailure()
        do {
            let (data,response)=try await route.session.data(for:request(path,body:body,index:index))
            guard let r=response as? HTTPURLResponse, (200..<300).contains(r.statusCode) else { throw APIError(message:"Ошибка Host: \((response as? HTTPURLResponse)?.statusCode ?? 0)") }
            return try JSONDecoder().decode(T.self,from:data)
        } catch {
            if let reason = route.delegate.failure(), routes.count == 1 { throw APIError(message:reason) }
            throw error
        }
    }
    func get<T:Decodable>(_ path: String, body: [String:Any]? = nil) async throws -> T {
        if let relay { return try await relay.get(path,body:body) }
        let index = try await choose()
        do { return try await load(path,body:body,index:index) }
        catch {
            await cache.invalidate(index)
            // Do not repeat non-idempotent POSTs. Job submission has a stable request_id.
            guard routes.count > 1, !Task.isCancelled, error is URLError,
                  body == nil || (path == "/v1/jobs" && body?["request_id"] is String) else { throw error }
            let next = try await choose(force:true,excluding:index)
            return try await load(path,body:body,index:next)
        }
    }
    func stream(_ job: String, after: Int, receive: @escaping @MainActor (AgentEvent)->Void) async throws {
        if let relay {
            try await relay.streamEvents(job:job,after:after,receive:receive)
            return
        }
        let index = try await choose()
        do {
            var streamRequest=try request("/v1/jobs/"+job+"/stream?after="+String(after),index:index)
            streamRequest.setValue("text/event-stream",forHTTPHeaderField:"Accept")
            streamRequest.setValue("no-cache",forHTTPHeaderField:"Cache-Control")
            let (bytes,response)=try await routes[index].session.bytes(for:streamRequest)
            guard let r=response as? HTTPURLResponse, r.statusCode==200 else { throw APIError(message:"Поток недоступен") }
            for try await line in bytes.lines {
                try Task.checkCancellation()
                if let event = try NovaStreamLine.event(from:line) { await receive(event) }
            }
        } catch {
            await cache.invalidate(index)
            throw error
        }
    }
}

struct RelayInvitation: Codable, Identifiable {
    let version:Int; let host_id:String; let relay_url:String; let credential_id:String; let invitation:String; let expires:Double
    var id:String { credential_id }
    static func parse(_ raw:String) throws -> RelayInvitation {
        let text=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        let data:Data
        let components=URLComponents(string:text)
        let encoded:String?
        if components?.scheme?.lowercased()=="novaai", components?.host?.lowercased()=="pair" {
            encoded=components?.queryItems?.first(where:{$0.name=="data"})?.value
        } else if components?.scheme?.lowercased()=="https",components?.path=="/pair" { encoded=components?.fragment }
        else { encoded=nil }
        if let encoded {
            var base=encoded.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
            base += String(repeating:"=",count:(4-base.count%4)%4)
            guard let decoded=Data(base64Encoded:base) else { throw APIError(message:"Некорректная ссылка сопряжения") }
            data=decoded
        } else { data=Data(text.utf8) }
        let invite=try JSONDecoder().decode(RelayInvitation.self,from:data)
        guard invite.version==2, NovaRelayClient.validID(invite.host_id), NovaRelayClient.validID(invite.credential_id), NovaRelayClient.validURL(invite.relay_url), invite.invitation.utf8.count>=40 else { throw APIError(message:"Некорректное приглашение Nova Relay") }
        if components?.scheme?.lowercased()=="https", components?.host?.lowercased() != URLComponents(string:invite.relay_url)?.host?.lowercased() {throw APIError(message:"Домен ссылки не соответствует Relay")}
        guard invite.expires>Date().timeIntervalSince1970 else { throw APIError(message:"Ссылка истекла. Создайте новое приглашение на компьютере.") }
        return invite
    }
}

// The VPS sees routing identifiers and encrypted envelopes only. The key is
// derived locally from the one-time invitation or paired device token.
private struct RelayRejectedError: LocalizedError {
    let message: String
    var errorDescription: String? {message}
}
private struct RelayTransientError: LocalizedError {
    let message: String
    var errorDescription: String? {message}
}
// A socket is leased to exactly one encrypted request at a time.
private actor NovaRelayIdleSocket {
    private var idle: URLSessionWebSocketTask?
    private var returnedAt = Date.distantPast
    func take() -> URLSessionWebSocketTask? {
        let socket = idle
        idle = nil
        guard let socket else { return nil }
        if Date().timeIntervalSince(returnedAt) > 20 || socket.state != .running {
            socket.cancel(with: .normalClosure, reason: nil)
            return nil
        }
        return socket
    }
    func put(_ socket: URLSessionWebSocketTask) {
        idle?.cancel(with: .normalClosure, reason: nil)
        idle = socket
        returnedAt = Date()
    }
}
final class NovaRelayClient: @unchecked Sendable {
    let url:URL; let host:String; let credential:String; let kind:String; let token:String
    private let encryptionKey:SymmetricKey
    private let session:URLSession
    private let idleSocket = NovaRelayIdleSocket()
    private struct Reply: Decodable { let status:Int; let data:Data }
    static func validID(_ value:String)->Bool { UUID(uuidString:value)?.uuidString.lowercased()==value }
    static func validURL(_ value:String)->Bool {
        guard let u=URLComponents(string:value),u.scheme=="wss",let host=u.host,!host.isEmpty,u.user==nil,u.password==nil,u.query==nil,u.fragment==nil,u.path=="/v2/ws",u.port==nil || u.port==443 else {return false}
        return true
    }
    static func key(_ token:String)->SymmetricKey {
        let digest=Data(SHA256.hash(data:Data(token.utf8)))
        return SymmetricKey(data:Data(SHA256.hash(data:Data("nova-relay-v2\0".utf8)+digest)))
    }
    static func aad(_ metadata:[String:String], _ direction:String)->Data {
        Data((["nova-relay-v2"]+["host","credential","id","kind"].map { metadata[$0] ?? "" }+[direction]).joined(separator:"|").utf8)
    }
    init(url:String,host:String,credential:String,kind:String,token:String) throws {
        guard Self.validURL(url),let u=URL(string:url),Self.validID(host),Self.validID(credential),["pair","device"].contains(kind),token.utf8.count>=40 else {throw APIError(message:"Некорректная настройка Nova Relay")}
        self.url=u; self.host=host; self.credential=credential; self.kind=kind; self.token=token; encryptionKey=Self.key(token)
        let config=URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest=90; config.timeoutIntervalForResource=100
        session=URLSession(configuration:config)
    }
    deinit { session.invalidateAndCancel() }
    static func canRetry(_ error: Error, path: String, body: [String:Any]?) -> Bool {
        guard body == nil || (path == "/v1/jobs" && body?["request_id"] is String) else{return false}
        if error is RelayTransientError {return true}
        if error is RelayRejectedError {return body == nil}
        let ns=error as NSError
        if ns.domain==NSPOSIXErrorDomain {return [32,50,51,54,57,60,61,65].contains(ns.code)}
        if ns.domain==NSURLErrorDomain {return [NSURLErrorTimedOut,NSURLErrorCannotConnectToHost,NSURLErrorNetworkConnectionLost,NSURLErrorNotConnectedToInternet,NSURLErrorCancelled,NSURLErrorCannotFindHost,NSURLErrorSecureConnectionFailed].contains(ns.code)}
        return false
    }
    func get<T:Decodable>(_ path:String, body:[String:Any]?=nil) async throws -> T {
        for attempt in 0..<3 {
            try Task.checkCancellation()
            do {return try await requestUsingIdleSocket(path, body: body)}
            catch {
                try Task.checkCancellation()
                guard attempt<2,Self.canRetry(error,path:path,body:body) else{throw error}
                try await Task.sleep(for:.milliseconds(500 * (attempt+1)))
            }
        }
        throw APIError(message:"Не удалось восстановить соединение с Relay")
    }
    private func requestUsingIdleSocket<T: Decodable>(_ path: String, body: [String: Any]?) async throws -> T {
        // Never repeat or risk a stale pooled connection for non-idempotent writes.
        guard kind == "device", body == nil else { return try await requestOnce(path, body: body) }
        let reused = await idleSocket.take()
        let socket = reused ?? session.webSocketTask(with: url)
        if reused == nil {
            socket.maximumMessageSize = 16_004_096
            socket.resume()
        }
        do {
            let value: T = try await requestOnce(path, body: nil, sharedSocket: socket)
            await idleSocket.put(socket)
            return value
        } catch {
            socket.cancel(with: .goingAway, reason: nil)
            try Task.checkCancellation()
            // Older relays may close after one response; a read can safely fall back.
            if reused != nil { return try await requestOnce(path, body: nil) }
            throw error
        }
    }
    // A dedicated sequential encrypted channel for event delivery, without a new TLS handshake for every batch.
    // Older relays close after a single reply; the caller can resume from the last sequence.
    func streamEvents(job:String, after:Int, receive:@escaping @MainActor (AgentEvent)->Void) async throws {
        let socket=session.webSocketTask(with:url)
        socket.maximumMessageSize=16_004_096
        socket.resume()
        defer { socket.cancel(with:.normalClosure,reason:nil) }
        var cursor=after
        var receivedReply=false
        let deadline=ContinuousClock.now.advanced(by:.seconds(20))
        repeat {
            try Task.checkCancellation()
            let events:[AgentEvent]
            do {
                events=try await requestOnce("/v1/jobs/"+job+"/events?after="+String(cursor)+"&wait_ms=1200",body:nil,sharedSocket:socket)
                receivedReply=true
            } catch {
                try Task.checkCancellation()
                if receivedReply { return }
                throw error
            }
            for event in events where event.seq>cursor {
                try Task.checkCancellation()
                await receive(event)
                cursor=event.seq
                if event.kind=="status", ["completed","needs_review","failed","cancelled","interrupted","length"].contains(event.payload["status"]?.string ?? "") { return }
            }
            if events.isEmpty { try await Task.sleep(for:.milliseconds(80)) }
        } while ContinuousClock.now<deadline
    }
    private func requestOnce<T:Decodable>(_ path:String, body:[String:Any]?, sharedSocket:URLSessionWebSocketTask? = nil) async throws -> T {
        let id=UUID().uuidString.lowercased()
        var packet=["host":host,"credential":credential,"id":id,"kind":kind]
        let payload:[String:Any]=["token":token,"path":path,"method":body==nil ? "GET":"POST","body":body.map { $0 as Any } ?? NSNull(),"time":Date().timeIntervalSince1970]
        let plain=try JSONSerialization.data(withJSONObject:payload)
        let sealed=try AES.GCM.seal(plain,using:encryptionKey,authenticating:Self.aad(packet,"request"))
        guard let box=sealed.combined else {throw APIError(message:"Не удалось зашифровать запрос")}
        packet["box"]=box.base64EncodedString()
        let data=try JSONSerialization.data(withJSONObject:["type":"request","packet":packet,"keep_open":sharedSocket != nil])
        let socket=sharedSocket ?? session.webSocketTask(with:url)
        if sharedSocket == nil {
            socket.maximumMessageSize=16_004_096
            socket.resume()
        }
        let timeout=Task { try await Task.sleep(nanoseconds:(path == "/v1/ping" ? 8_000_000_000 : 85_000_000_000)); socket.cancel(with:.goingAway,reason:nil) }
        defer {timeout.cancel();if sharedSocket == nil {socket.cancel(with:.normalClosure,reason:nil)}}
        return try await withTaskCancellationHandler(operation:{
            try await socket.send(.string(String(decoding:data,as:UTF8.self)))
            let raw:Data
            switch try await socket.receive() {
            case .data(let b): raw=b
            case .string(let s): raw=Data(s.utf8)
            @unknown default: throw APIError(message:"Некорректный ответ Relay")
            }
            guard let response=try JSONSerialization.jsonObject(with:raw) as? [String:Any] else {throw APIError(message:"Некорректный ответ Relay")}
            if let error=response["error"] as? String {
                let message:[String:String]=["host_offline":"Компьютер не в сети. Nova AI переподключится автоматически.","host_timeout":"Компьютер не ответил. Проверьте Nova AI Host.","relay_busy":"Relay занят, повторите позже.","host_rejected":"Компьютер отклонил запрос. Проверьте срок действия ссылки или привязку."]
                if ["host_offline","host_timeout","relay_busy"].contains(error) {throw RelayTransientError(message:message[error] ?? error)}
                if error == "host_rejected", kind == "device" {throw RelayRejectedError(message:"Host не смог обработать запрос. Если ошибка повторяется, проверьте состояние Host и привязку.")}
                throw APIError(message:message[error] ?? "Ошибка Nova Relay: "+error)
            }
            guard let reply=response["packet"] as? [String:String], ["host","credential","id","kind"].allSatisfy({reply[$0]==packet[$0]}),let encoded=reply["box"],let encrypted=Data(base64Encoded:encoded) else {throw APIError(message:"Ответ Relay не соответствует запросу")}
            let opened=try AES.GCM.open(AES.GCM.SealedBox(combined:encrypted),using:encryptionKey,authenticating:Self.aad(reply,"response"))
            let result=try JSONDecoder().decode(Reply.self,from:opened)
            guard (200..<300).contains(result.status) else {throw APIError(message:"Ошибка Host (\(result.status))")}
            return try JSONDecoder().decode(T.self,from:result.data)
        },onCancel:{socket.cancel(with:.goingAway,reason:nil)})
    }
}
