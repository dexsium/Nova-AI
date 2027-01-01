import SwiftUI
import Charts
import WebKit
import MapKit

// Only known native components are rendered. No HTML, JavaScript or remote images.
enum NovaBlock: Equatable {
    case paragraph(String), heading(Int,String), quote(String), bullet(String,String,Int)
    case rule, code(String,String), table([[String]]), visual(String), image(String,String)
}
enum NovaMarkdown {
    static func parse(_ raw: String) -> [NovaBlock] {
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [NovaBlock] = [], paragraph: [String] = []
        var i = 0
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
        }
        while i < lines.count {
            let line = lines[i], trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { flush(); i += 1; continue }
            if trimmed.hasPrefix("~~~") || trimmed.hasPrefix(fence) {
                flush()
                let marker = String(trimmed.prefix(3))
                let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                i += 1; var body: [String] = []
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(marker) {
                    body.append(lines[i]); i += 1
                }
                let complete = i < lines.count
                if complete { i += 1 }
                let text = body.joined(separator: "\n")
                if language == "nova-visual" && complete { blocks.append(.visual(text)) }
                else if language != "nova-visual" || complete { blocks.append(.code(language,text)) }
                else { blocks.append(.paragraph("Подготавливаю визуальный блок…")) }
                continue
            }
            if i+1 < lines.count, trimmed.contains("|"), separator(lines[i+1]) {
                let header = cells(trimmed)
                if !header.isEmpty && header.count <= 20 {
                    flush(); var rows = [header]; i += 2
                    while i < lines.count && lines[i].contains("|") && !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                        let row = cells(lines[i])
                        if row.count != header.count { break }
                        rows.append(row); i += 1
                    }
                    blocks.append(.table(rows)); continue
                }
            }
            if trimmed.hasPrefix("!["), trimmed.hasSuffix(")"), let split = trimmed.range(of: "](") {
                let alt = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<split.lowerBound])
                let url = String(trimmed[split.upperBound...].dropLast())
                if let parsed = URL(string: url), parsed.scheme?.lowercased() == "https", parsed.host != nil, parsed.user == nil, parsed.password == nil {
                    flush(); blocks.append(.image(alt,url)); i += 1; continue
                }
            }
            let hashes = trimmed.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
                flush(); blocks.append(.heading(hashes,String(trimmed.dropFirst(hashes)).trimmingCharacters(in: .whitespaces))); i += 1; continue
            }
            let compact = trimmed.filter { !$0.isWhitespace }
            if compact.count >= 3 && (compact.allSatisfy { $0 == "-" } || compact.allSatisfy { $0 == "*" } || compact.allSatisfy { $0 == "_" }) {
                flush(); blocks.append(.rule); i += 1; continue
            }
            if trimmed.hasPrefix(">") {
                flush()
                var quoted: [String] = []
                while i < lines.count {
                    let quoteLine = lines[i].trimmingCharacters(in: .whitespaces)
                    guard quoteLine.hasPrefix(">") else { break }
                    quoted.append(String(quoteLine.dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                blocks.append(.quote(quoted.joined(separator: "\n")))
                continue
            }
            if let range = trimmed.range(of: #"^(?:[-+*]|\d+[.)])\s+"#, options: .regularExpression) {
                flush()
                let rawMarker = String(trimmed[range]).trimmingCharacters(in: .whitespaces)
                var content = String(trimmed[range.upperBound...]), marker = rawMarker.first?.isNumber == true ? rawMarker : "•"
                if content.hasPrefix("[ ] ") { marker = "☐"; content = String(content.dropFirst(4)) }
                else if content.lowercased().hasPrefix("[x] ") { marker = "☑"; content = String(content.dropFirst(4)) }
                let depth = min(3, max(0,(line.count - trimmed.count)/2))
                blocks.append(.bullet(marker,content,depth)); i += 1; continue
            }
            paragraph.append(line); i += 1
        }
        flush(); return blocks
    }
    private static let fence = String(repeating: "\u{0060}", count: 3)
    static func cells(_ line: String) -> [String] {
        var line = line.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("|") { line.removeFirst() }
        if line.hasSuffix("|") && !line.hasSuffix("\\|") { line.removeLast() }
        let sentinel = "\u{E000}"
        return line.replacingOccurrences(of: "\\|", with: sentinel)
            .components(separatedBy: "|").map { $0.replacingOccurrences(of: sentinel, with: "|").trimmingCharacters(in: .whitespaces) }
    }
    static func separator(_ line: String) -> Bool {
        guard line.contains("|") else { return false }
        let parts = cells(line)
        return !parts.isEmpty && parts.allSatisfy { $0.range(of: #"^:?-{3,}:?$"#,options: .regularExpression) != nil }
    }
}
private func novaInline(_ raw: String) -> Text {
    if var rich = try? AttributedString(markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
        // Remove non-web links (including custom app schemes and local files).
        let unsafe = rich.runs.compactMap { run -> Range<AttributedString.Index>? in
            guard let url = run.link, !["https","http"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return run.range
        }
        for range in unsafe { rich[range].link = nil }
        return Text(rich)
    }
    return Text(raw)
}
private struct NovaPanel: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(NovaPalette.surface, in: RoundedRectangle(cornerRadius: 19))
            .overlay { RoundedRectangle(cornerRadius: 19).strokeBorder(NovaPalette.line).allowsHitTesting(false) }
    }
}
struct NovaRenderedMessage: View {
    let content: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(NovaMarkdown.parse(content).enumerated()), id: \.offset) { _, block in
                render(block)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    @ViewBuilder private func render(_ block: NovaBlock) -> some View {
        switch block {
        case .paragraph(let value):
            novaInline(value).font(.body).lineSpacing(5).textSelection(.enabled)
        case .heading(let level, let value):
            novaInline(value).font(level == 1 ? .title2.weight(.bold) : level == 2 ? .title3.weight(.semibold) : .headline)
                .padding(.top, 4).textSelection(.enabled)
        case .quote(let value): NovaQuotePanel(value: value)
        case .bullet(let marker, let value, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(marker).font(.body.weight(.medium)).foregroundStyle(.secondary).frame(minWidth: 18, alignment: .trailing)
                novaInline(value).font(.body).lineSpacing(4).textSelection(.enabled)
            }.padding(.leading, CGFloat(depth)*12)
        case .rule: Divider()
        case .code(let language, let value): NovaCodePanel(language: language, code: value)
        case .table(let rows): NovaTablePanel(rows: rows)
        case .image(let alt, let url): NovaImagePanel(alt: alt, url: url)
        case .visual(let json):
            if let data = json.data(using: .utf8), data.count <= 100_000, let visual = try? JSONDecoder().decode(NovaVisual.self, from: data), visual.isValid {
                NovaVisualPanel(visual: visual)
            } else {
                NovaCodePanel(language: "JSON", code: json)
            }
        }
    }
}
private struct NovaQuotePanel: View {
    let value: String
    @State private var copied = false
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            novaInline(value)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 8)
            Button {
                UIPasteboard.general.string = value
                copied = true
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(copied ? NovaPalette.accent : .secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(copied ? "Скопировано" : "Копировать цитату")
        }
        .padding(10)
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2)
                .fill(NovaPalette.accent)
                .frame(width: 3)
                .padding(.vertical, 10)
                .padding(.leading, 10)
                .allowsHitTesting(false)
        }
        .background(NovaPalette.surface, in: RoundedRectangle(cornerRadius: 9))
        .onChange(of: value) { _, _ in copied = false }
    }
}
enum NovaHTMLDocument {
    static func canPreview(language: String, code: String) -> Bool {
        guard !code.isEmpty, code.utf8.count <= 512_000 else { return false }
        let lang = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["html", "htm", "xhtml"].contains(lang) { return true }
        let prefix = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lang.isEmpty && (prefix.hasPrefix("<!doctype html") || prefix.hasPrefix("<html"))
    }
    // Render only the supplied markup. Inline CSS and embedded images are supported.
    static func isolated(_ code: String) -> String {
        """
        <!doctype html>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; connect-src 'none'; frame-src 'none'; object-src 'none'; media-src 'none'; form-action 'none'; base-uri 'none'">
        """ + "\n" + code
    }
}
private struct NovaHTMLPreview: UIViewRepresentable {
    let html: String
    final class Coordinator: NSObject, WKNavigationDelegate {
        private var initialLoad = true
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let url = navigationAction.request.url
            if initialLoad && navigationAction.navigationType == .other &&
                (url?.absoluteString == "about:blank" || url?.scheme == "applewebdata") {
                initialLoad = false
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        // Block network/file resources before any untrusted markup is loaded.
        let rules = """
        [{"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^file:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^ftp:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^wss?:"},"action":{"type":"block"}}]
        """
        let document = NovaHTMLDocument.isolated(html)
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "NovaOfflinePreviewV1", encodedContentRuleList: rules) { [weak view] ruleList, _ in
            DispatchQueue.main.async {
                guard let view else { return }
                guard let ruleList else {
                    view.loadHTMLString(NovaHTMLDocument.isolated("<p>Не удалось включить безопасный предпросмотр.</p>"), baseURL: nil)
                    return
                }
                view.configuration.userContentController.add(ruleList)
                view.loadHTMLString(document, baseURL: nil)
            }
        }
        return view
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.stopLoading()
        uiView.navigationDelegate = nil
    }
}
private struct NovaCodePanel: View {
    let language: String
    let code: String
    @State private var copied = false
    @State private var previewHTML: String?
    private var highlighted: AttributedString {
        var result = AttributedString(code)
        // Bounded lexical highlighting; plain monospaced text for larger snippets.
        guard code.utf16.count < 16000, let regex = try? NSRegularExpression(pattern: #"\b(?:func|let|var|class|struct|enum|import|return|if|else|for|while|def|from|const|async|await|try|catch|public|private|true|false|null|None)\b|\"(?:\\.|[^\"\\])*\"|'(?:\\.|[^'\\])*'"#) else { return result }
        for match in regex.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
            if let range = Range(match.range, in: code), let start = AttributedString.Index(range.lowerBound, within: result), let end = AttributedString.Index(range.upperBound, within: result) {
                result[start..<end].foregroundColor = NovaPalette.accent
            }
        }
        return result
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "Код" : language.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if NovaHTMLDocument.canPreview(language: language, code: code) || previewHTML != nil {
                    Button {
                        if previewHTML == nil { previewHTML = code } else { previewHTML = nil }
                    } label: {
                        Label(previewHTML == nil ? "Предпросмотр" : "Код", systemImage: previewHTML == nil ? "eye" : "chevron.left.forwardslash.chevron.right")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(NovaPalette.accent)
                    .accessibilityIdentifier("nova.htmlPreview")
                }
                Button {
                    UIPasteboard.general.string = code; copied = true
                } label: { Label(copied ? "Скопировано" : "Копировать", systemImage: copied ? "checkmark" : "doc.on.doc").font(.caption.weight(.medium)) }
                .buttonStyle(.plain)
            }.padding(12)
            Divider()
            if let previewHTML {
                NovaHTMLPreview(html: previewHTML)
                    .frame(height: 440)
                    .accessibilityIdentifier("nova.htmlPreview.web")
                Text("Локальный предпросмотр · HTML и CSS")
                    .font(.caption2).foregroundStyle(.secondary).padding(10)
            } else {
                ScrollView(.horizontal) {
                    Text(highlighted).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                        .padding(12).fixedSize(horizontal: true, vertical: false)
                }
            }
        }.background(NovaPalette.surface, in: RoundedRectangle(cornerRadius: 15))
            .clipShape(RoundedRectangle(cornerRadius: 15))
            .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(NovaPalette.line).allowsHitTesting(false) }
            .onChange(of: code) { _, _ in copied = false }
    }
}
private struct NovaTablePanel: View {
    let rows: [[String]]
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private var compactRows: Bool {
        (rows.first?.count ?? 0) > 3 && horizontalSizeClass != .regular
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if compactRows, let headings = rows.first {
                ForEach(Array(rows.dropFirst().enumerated()), id: \.offset) { index, row in
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(Array(row.enumerated()), id: \.offset) { col, value in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(headings.indices.contains(col) ? headings[col] : "").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                novaInline(value).font(.subheadline).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    if index < rows.count-2 { Divider() }
                }
            } else {
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, value in
                            novaInline(value).font(rowIndex == 0 ? .subheadline.weight(.semibold) : .subheadline)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 10).padding(.horizontal, 8).textSelection(.enabled)
                        }
                    }.frame(maxWidth: .infinity)
                        .background(rowIndex == 0 ? NovaPalette.accent.opacity(0.10) : (rowIndex.isMultiple(of: 2) ? NovaPalette.line.opacity(0.3) : Color.clear))
                    if rowIndex < rows.count-1 { Divider() }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .background(NovaPalette.surface, in: RoundedRectangle(cornerRadius: 14))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(NovaPalette.line).allowsHitTesting(false) }
    }
}
enum NovaMediaURL {
    static func trusted(_ raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw), url.scheme == "https",
              url.host?.lowercased() == "relay.bscheker.ru", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, url.query == nil, url.fragment == nil,
              url.path.range(of: #"^/api/nova/media/[a-f0-9]{64}\.(jpg|png|webp)$"#, options: .regularExpression) != nil
        else { return nil }
        return url
    }
}
struct NovaVisual: Decodable {
    struct Item: Decodable {
        let title: String; let value: String?; let subtitle: String?; let url: String?
        let imageUrl: String?; let latitude: Double?; let longitude: Double?
        var coordinate: CLLocationCoordinate2D? {
            guard let latitude, let longitude, latitude.isFinite, longitude.isFinite,
                  (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
            return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
    }
    struct Point: Decodable { let label: String; let value: Double; let series: String? }
    struct Day: Decodable { let day: String; let high: Double?; let low: Double?; let code: Int? }
    let type: String
    let title: String?
    let subtitle: String?
    let unit: String?
    let items: [Item]?
    let points: [Point]?
    let temperature: Double?
    let feelsLike: Double?
    let weatherCode: Int?
    let humidity: Double?
    let wind: Double?
    let days: [Day]?
    let source: String?
    var isValid: Bool {
        switch type {
        case "weather": return temperature?.isFinite == true && (days?.count ?? 0) <= 14
        case "line","bar","pie": return !(points ?? []).isEmpty && (points?.count ?? 0) <= 100 && (points ?? []).allSatisfy { $0.value.isFinite && (type != "pie" || $0.value >= 0) } && (type != "pie" || (points ?? []).contains { $0.value > 0 })
        case "gallery": return !(items ?? []).isEmpty && (items?.count ?? 0) <= 8 && (items ?? []).allSatisfy { NovaMediaURL.trusted($0.imageUrl) != nil }
        case "map": return !(items ?? []).isEmpty && (items?.count ?? 0) <= 12 && (items ?? []).allSatisfy { $0.coordinate != nil }
        case "metrics","cards","products","timeline","callout": return !(items ?? []).isEmpty && (items?.count ?? 0) <= 30
        default: return false
        }
    }
}
private struct NovaVisualPanel: View {
    let visual: NovaVisual
    @State private var selectedLabel: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title = visual.title { Text(title).font(.headline) }
            if let subtitle = visual.subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            switch visual.type {
            case "weather": weather
            case "bar","line","pie": plot
            case "gallery": photoCards
            case "products","cards":
                if (visual.items ?? []).contains(where: { NovaMediaURL.trusted($0.imageUrl) != nil }) { photoCards } else { itemList }
            case "map": NovaMapPanel(items: visual.items ?? [])
            default: itemList
            }
            if let source = visual.source { Text(source).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled) }
        }.modifier(NovaPanel())
    }
    private func number(_ value: Double?, unit: String = "") -> String {
        guard let value, value.isFinite else { return "—" }
        return value.formatted(.number.precision(.fractionLength(0...1))) + unit
    }
    private func weatherIcon(_ code: Int?) -> String {
        switch code ?? -1 {
        case 0: "sun.max.fill"
        case 1...2: "cloud.sun.fill"
        case 3: "cloud.fill"
        case 45,48: "cloud.fog.fill"
        case 51...69,80...82: "cloud.rain.fill"
        case 71...79,85...86: "cloud.snow.fill"
        case 95...99: "cloud.bolt.rain.fill"
        default: "cloud"
        }
    }
    private var weather: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                Image(systemName: weatherIcon(visual.weatherCode)).font(.system(size: 44)).symbolRenderingMode(.multicolor)
                VStack(alignment: .leading, spacing: 3) {
                    Text(number(visual.temperature, unit: "°")).font(.system(size: 48, weight: .light)).monospacedDigit()
                    Text("Ощущается как " + number(visual.feelsLike, unit: "°")).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            HStack {
                Label(number(visual.humidity, unit: "%"), systemImage: "humidity")
                Spacer()
                Label(number(visual.wind, unit: " км/ч"), systemImage: "wind")
            }.font(.subheadline).foregroundStyle(.secondary)
            if let days = visual.days, !days.isEmpty {
                Divider()
                ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                    HStack(spacing: 10) {
                        Text(day.day).font(.caption.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: weatherIcon(day.code)).symbolRenderingMode(.multicolor).frame(width: 26)
                        Text(number(day.low, unit: "°")).foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
                        weatherRange(day, days: days)
                        Text(number(day.high, unit: "°")).frame(width: 48,alignment: .trailing)
                    }.font(.subheadline).monospacedDigit()
                }
            }
        }
    }
    private func weatherRange(_ day: NovaVisual.Day, days: [NovaVisual.Day]) -> some View {
        let minValue = days.compactMap(\.low).min() ?? 0
        let maxValue = days.compactMap(\.high).max() ?? minValue
        let spread = max(1,maxValue-minValue)
        let start = min(1,max(0,((day.low ?? minValue)-minValue)/spread))
        let end = min(1,max(start,((day.high ?? maxValue)-minValue)/spread))
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(NovaPalette.line)
                Capsule().fill(NovaPalette.accent).frame(width: max(2,geo.size.width*CGFloat(end-start))).offset(x:geo.size.width*CGFloat(start))
            }
        }.frame(width: 44,height: 5)
    }
    private var photoCards: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 136), spacing: 10)], alignment: .leading, spacing: 14) {
            ForEach(Array((visual.items ?? []).enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 5) {
                    if let url = NovaMediaURL.trusted(item.imageUrl) { NovaRemotePhoto(title: item.title, url: url) }
                    Text(item.title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    if let value = item.value { Text(value).font(.headline.weight(.semibold)).fixedSize(horizontal: false, vertical: true) }
                    if let subtitle = item.subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    if let source = item.url, let address = URL(string: source), ["http","https"].contains(address.scheme ?? ""), address.host != nil, address.user == nil, address.password == nil {
                        Link(destination: address) { Label("Источник", systemImage: "arrow.up.right").font(.caption.weight(.medium)) }
                    }
                }.frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }
    private var plot: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let unit = visual.unit { Text(unit).font(.caption).foregroundStyle(.secondary) }
            Chart {
                ForEach(Array((visual.points ?? []).enumerated()), id: \.offset) { _, point in
                    if visual.type == "pie" {
                        SectorMark(angle: .value("Значение",point.value),innerRadius: .ratio(0.58),angularInset: 2)
                            .foregroundStyle(by: .value("Категория",point.label))
                    } else if visual.type == "bar" {
                        BarMark(x: .value("Категория",point.label),y: .value("Значение",point.value))
                            .foregroundStyle(by: .value("Серия",point.series ?? "Данные"))
                    } else {
                        LineMark(x: .value("Категория",point.label),y: .value("Значение",point.value))
                            .foregroundStyle(by: .value("Серия",point.series ?? "Данные"))
                        PointMark(x: .value("Категория",point.label),y: .value("Значение",point.value))
                            .foregroundStyle(by: .value("Серия",point.series ?? "Данные"))
                    }
                }
            }.frame(height: 210)
            if let selectedLabel, let selected = visual.points?.first(where: { $0.label == selectedLabel }) {
                Text(selected.label + ": " + number(selected.value, unit: visual.unit.map { " " + $0 } ?? "")).font(.subheadline.weight(.semibold))
            }
            if let points = visual.points {
                DisclosureGroup("Значения") {
                    ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                        Button { selectedLabel = point.label } label: {
                            HStack { Text(point.label + (point.series.map { " · " + $0 } ?? "")); Spacer(); Text(number(point.value, unit: visual.unit.map { " " + $0 } ?? "")).monospacedDigit() }.font(.caption)
                        }.buttonStyle(.plain).foregroundStyle(selectedLabel == point.label ? NovaPalette.accent : .primary)
                    }
                }.font(.caption)
            }
        }
    }
    private var itemList: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array((visual.items ?? []).enumerated()), id: \.offset) { index, item in
                if index > 0 { Divider() }
                HStack(alignment: .top, spacing: 10) {
                    if visual.type == "timeline" { Image(systemName: "circle.fill").font(.caption).foregroundStyle(NovaPalette.accent).padding(.top,4) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.subheadline.weight(.medium))
                        if let subtitle = item.subtitle { novaInline(subtitle).font(.caption).foregroundStyle(.secondary) }
                        if let urlString = item.url, let url = URL(string: urlString), ["http","https"].contains(url.scheme?.lowercased() ?? "") {
                            Link(destination: url) { Label("Открыть источник", systemImage: "arrow.up.right").font(.caption.weight(.medium)) }
                        }
                    }
                    Spacer(minLength: 5)
                    if let value = item.value { Text(value).font(.subheadline.weight(.semibold)).multilineTextAlignment(.trailing) }
                }
            }
        }.textSelection(.enabled)
    }
}

private struct NovaMapPanel: View {
    let items: [NovaVisual.Item]
    var body: some View {
        Map(initialPosition: .automatic) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                if let coordinate = item.coordinate { Marker(item.title, coordinate: coordinate) }
            }
        }.frame(height: 240).clipShape(RoundedRectangle(cornerRadius: 12))
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            if let coordinate = item.coordinate {
                Button {
                    let placemark = MKPlacemark(coordinate: coordinate)
                    let mapItem = MKMapItem(placemark: placemark)
                    mapItem.name = item.title
                    mapItem.openInMaps()
                } label: {
                    HStack { Image(systemName: "mappin.circle"); VStack(alignment: .leading) {
                        Text(item.title).font(.subheadline.weight(.medium))
                        if let subtitle = item.subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                    }; Spacer(); Image(systemName: "arrow.up.right") }
                }.buttonStyle(.plain)
            }
        }
    }
}
private struct NovaRemotePhoto: View {
    let title: String
    let url: URL
    @State private var photo: MessageImage?
    @State private var selected: MessageImage?
    @State private var failed = false
    var body: some View {
        Button {
            if let photo { selected = photo }
            else if failed { failed = false; Task { await load() } }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(NovaPalette.surface)
                if let photo, let image = UIImage(data: photo.data) {
                    GeometryReader { proxy in
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                    }
                } else if failed {
                    VStack(spacing: 5) { Image(systemName: "photo"); Text("Повторить").font(.caption) }.foregroundStyle(.secondary)
                } else { ProgressView() }
            }.frame(height: 125).frame(maxWidth: .infinity).clipped().clipShape(RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain).accessibilityLabel("Открыть фотографию " + title)
            .task(id: url) { photo = nil; failed = false; await load() }
            .fullScreenCover(item: $selected) { photo in NovaPhotoViewer(photo: photo) }
    }
    @MainActor private func load() async {
        guard photo == nil else { return }
        do {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
            config.httpShouldSetCookies = false
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  response.url == url, let mime = response.mimeType,
                  ["image/jpeg","image/png","image/webp"].contains(mime),
                  data.count <= 3_000_000, UIImage(data: data) != nil else { failed = true; return }
            if !Task.isCancelled { photo = MessageImage(name: title, mime: mime, data: data) }
        } catch { if !Task.isCancelled { failed = true } }
    }
}

private struct NovaImagePanel: View {
    let alt: String
    let url: String
    @State private var show = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !alt.isEmpty { Text(alt).font(.subheadline.weight(.medium)) }
            if let address = URL(string: url) {
                if show {
                    AsyncImage(url: address) { phase in
                        switch phase {
                        case .success(let image): image.resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12))
                        case .failure: Label("Не удалось загрузить изображение",systemImage: "photo").foregroundStyle(.secondary)
                        default: ProgressView().frame(maxWidth: .infinity,minHeight: 100)
                        }
                    }.frame(maxHeight: 320)
                } else {
                    Button { show = true } label: { Label("Показать изображение",systemImage: "photo") }.buttonStyle(.bordered)
                }
                Link(address.host ?? "Источник", destination: address).font(.caption)
            }
        }.modifier(NovaPanel())
    }
}

