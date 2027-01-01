import Foundation
import Security
import CryptoKit

struct Endpoint: Codable, Identifiable, Equatable {
    let host_id: String
    let address: String
    let fingerprint: String?
    var remote_address: String? = nil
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
struct Message: Codable, Identifiable { let id: Int; let role: String; let content: String }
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
        SecItemDelete(q as CFDictionary)
        var a = q; a[kSecValueData as String] = Data(token.utf8); a[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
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
    init(fingerprint: String?, host: String) { self.fingerprint = fingerprint; self.host = host }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition,URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else { completionHandler(.performDefaultHandling,nil); return }
        guard let fingerprint else { completionHandler(.performDefaultHandling,nil); return }
        guard challenge.protectionSpace.host == host, let trust = challenge.protectionSpace.serverTrust,
              let cert = SecTrustGetCertificateAtIndex(trust,0) else { completionHandler(.cancelAuthenticationChallenge,nil); return }
        let hash = SHA256.hash(data:SecCertificateCopyData(cert) as Data).map { String(format:"%02x",$0) }.joined()
        guard hash == fingerprint.lowercased() else {
            completionHandler(.cancelAuthenticationChallenge,nil); return
        }
        // Trust only the certificate explicitly paired on the phone. Validate the
        // connection's real hostname/IP, expiry and TLS policy using that anchor.
        guard SecTrustSetAnchorCertificates(trust, [cert] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString)) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else {
            completionHandler(.cancelAuthenticationChallenge,nil); return
        }
        completionHandler(.useCredential,URLCredential(trust:trust))
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
private actor NovaRouteCache {
    private var selected: Int?
    private var checkedAt = Date.distantPast
    func read() -> (Int?, Bool) { (selected, Date().timeIntervalSince(checkedAt) < 15) }
    func success(_ index: Int) { selected = index; checkedAt = Date() }
    func reset() { checkedAt = .distantPast }
    func invalidate(_ index: Int) {
        if selected == index { checkedAt = .distantPast }
    }
}

final class API: @unchecked Sendable {
    private struct Route: @unchecked Sendable {
        let address: String
        let session: URLSession
    }
    private struct Ping: Decodable { let host_id: String }
    let endpoint: Endpoint; let token: String?
    private let routes: [Route]
    private let cache = NovaRouteCache()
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
    init(endpoint: Endpoint, token: String?) throws {
        self.endpoint = endpoint; self.token = token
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
            result.append(Route(address:address, session:URLSession(configuration:config,
                delegate:TrustDelegate(fingerprint:endpoint.fingerprint,host:host),delegateQueue:nil)))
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
    func resetRoutes() async { await cache.reset() }
    private func probe(_ index: Int) async throws {
        var req = try request("/v1/ping",index:index)
        req.timeoutInterval = 2.5
        let (data,response) = try await routes[index].session.data(for:req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              try JSONDecoder().decode(Ping.self,from:data).host_id == endpoint.host_id else {
            throw APIError(message:"Host не подтвердил подключение")
        }
    }
    private func choose(force: Bool = false, excluding: Int? = nil) async throws -> Int {
        guard routes.count > 1 else { return 0 }
        let (selected,fresh) = await cache.read()
        if !force, fresh, let selected, selected != excluding { return selected }
        let order = fresh && selected == 1 ? [1,0] : [0,1]
        var failures: [String] = []
        for index in order where index != excluding {
            try Task.checkCancellation()
            do {
                try await probe(index)
                await cache.success(index)
                return index
            } catch {
                try Task.checkCancellation()
                let routeName = index == 0 ? "Локальная сеть" : "Удалённый доступ"
                let ns = error as NSError
                failures.append(routeName + ": " + error.localizedDescription + " (" + String(ns.code) + ")")
            }
        }
        throw APIError(message:failures.isEmpty ? "Компьютер недоступен" : failures.joined(separator:"\n"))
    }
    private func load<T:Decodable>(_ path: String, body: [String:Any]?, index: Int) async throws -> T {
        let (data,response)=try await routes[index].session.data(for:request(path,body:body,index:index))
        guard let r=response as? HTTPURLResponse, (200..<300).contains(r.statusCode) else { throw APIError(message:"Ошибка Host: \((response as? HTTPURLResponse)?.statusCode ?? 0)") }
        return try JSONDecoder().decode(T.self,from:data)
    }
    func get<T:Decodable>(_ path: String, body: [String:Any]? = nil) async throws -> T {
        let index = try await choose(force: body != nil)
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
