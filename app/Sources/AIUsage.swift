import Foundation
import Security
import SwiftUI

enum AIProvider: String, CaseIterable {
    case openai, anthropic, cursor
    var title: String { switch self { case .openai: return "OpenAI API"; case .anthropic: return "Claude API"; case .cursor: return "Cursor team" } }
    var documentation: URL { URL(string: self == .openai ? "https://developers.openai.com/api/reference/resources/admin/subresources/organization/subresources/usage/methods/completions" : self == .anthropic ? "https://platform.claude.com/docs/en/manage-claude/usage-cost-api" : "https://cursor.com/docs/account/teams/admin-api")! }
    var accountURL: URL {
        URL(string: self == .openai ? "https://platform.openai.com/settings/organization/admin-keys" : self == .anthropic ? "https://platform.claude.com/settings/admin-keys" : "https://cursor.com/dashboard")!
    }
    var labels: [String] { self == .cursor ? ["Agent requests", "Chat requests", "Composer requests", "Accepted tabs"] : ["Input tokens", "Output tokens"] }
    /// Start of the seven-day report. Claude snaps buckets to UTC days and returns only buckets
    /// that start at or after `starting_at`, so it starts at the UTC midnight six days back to include today.
    func windowStart(now: Date) -> Date {
        guard self == .anthropic else { return now.addingTimeInterval(-7 * 86400) }
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        return utc.date(byAdding: .day, value: -6, to: utc.startOfDay(for: now))!
    }
    /// Key prefix of the admin credential each usage report needs, used to explain a rejected key.
    var adminKeyPrefix: String? { self == .openai ? "sk-admin-" : self == .anthropic ? "sk-ant-admin" : nil }
    func request(key: String, start: Date, end: Date, page: String?) throws -> URLRequest {
        var components = URLComponents(string: self == .openai ? "https://api.openai.com/v1/organization/usage/completions" : self == .anthropic ? "https://api.anthropic.com/v1/organizations/usage_report/messages" : "https://api.cursor.com/teams/daily-usage-data")!
        if self == .openai {
            components.queryItems = [URLQueryItem(name: "start_time", value: String(Int(start.timeIntervalSince1970))), URLQueryItem(name: "end_time", value: String(Int(end.timeIntervalSince1970))), URLQueryItem(name: "bucket_width", value: "1d"), URLQueryItem(name: "limit", value: "31")]
        } else if self == .anthropic {
            // No `ending_at`: Claude returns only buckets that end before it, which would drop today's
            // still-open bucket. Seven daily buckets from `windowStart` cover the six past days and today.
            components.queryItems = [URLQueryItem(name: "starting_at", value: ISO8601DateFormatter().string(from: start)), URLQueryItem(name: "bucket_width", value: "1d"), URLQueryItem(name: "limit", value: "7")]
        }
        if let page, self != .cursor { components.queryItems?.append(URLQueryItem(name: "page", value: page)) }
        var request = URLRequest(url: components.url!); request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        switch self {
        case .openai: request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        case .anthropic: request.setValue(key, forHTTPHeaderField: "x-api-key"); request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .cursor:
            request.httpMethod = "POST" // This endpoint is a read-only analytics query.
            request.setValue("Basic " + Data((key + ":").utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["startDate": Int(start.timeIntervalSince1970 * 1000), "endDate": Int(end.timeIntervalSince1970 * 1000)])
        }
        return request
    }
    func decode(_ data: Data) throws -> AIUsagePage {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let buckets = object["data"] as? [[String: Any]] else { throw AIUsageFailure.invalid }
        var totals = [Int64](repeating: 0, count: labels.count)
        func number(_ row: [String: Any], _ key: String) throws -> Int64 {
            guard let n = row[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite, n.doubleValue >= 0, n.doubleValue < Double(Int64.max), n.doubleValue.rounded(.down) == n.doubleValue else { throw AIUsageFailure.invalid }
            return n.int64Value
        }
        func add(_ index: Int, _ value: Int64) throws {
            let (sum, overflow) = totals[index].addingReportingOverflow(value)
            guard !overflow else { throw AIUsageFailure.invalid }; totals[index] = sum
        }
        for bucket in buckets {
            if self == .cursor {
                for (i, key) in ["agentRequests", "chatRequests", "composerRequests", "totalTabsAccepted"].enumerated() { try add(i, number(bucket, key)) }
            } else {
                guard let rows = bucket["results"] as? [[String: Any]] else { throw AIUsageFailure.invalid }
                for row in rows {
                    try add(1, number(row, "output_tokens"))
                    if self == .openai { try add(0, number(row, "input_tokens")) }
                    else {
                        try add(0, number(row, "uncached_input_tokens")); try add(0, number(row, "cache_read_input_tokens"))
                        guard let cache = row["cache_creation"] as? [String: Any] else { throw AIUsageFailure.invalid }
                        try add(0, number(cache, "ephemeral_5m_input_tokens")); try add(0, number(cache, "ephemeral_1h_input_tokens"))
                    }
                }
            }
        }
        var next: String?
        if self != .cursor {
            guard let more = object["has_more"] as? Bool else { throw AIUsageFailure.invalid }
            if more { guard let p = object["next_page"] as? String, !p.isEmpty else { throw AIUsageFailure.invalid }; next = p }
        } else if let pagination = object["pagination"] as? [String: Any], pagination["hasNextPage"] as? Bool == true {
            // The unpaginated query asks for all active users. Never present a partial page as the team total.
            throw AIUsageFailure.invalid
        }
        return AIUsagePage(totals: totals, next: next)
    }
}
struct AIUsagePage { let totals: [Int64]; let next: String? }
struct AIUsageSnapshot { let totals: [Int64]; let start: Date; let end: Date }
enum AIUsageFailure: Error, LocalizedError, Equatable {
    case invalid, denied, limited, service, keychain
    /// A 401/403 for a key that is not the provider's admin key type.
    case adminKeyRequired(AIProvider)
    /// Another 4xx, with the provider's own explanation when it sent one.
    case rejected(Int, String?)
    var errorDescription: String? { switch self {
    case .adminKeyRequired(.anthropic): return "Claude rejected this key. The usage report needs an Admin API key (starts with sk-ant-admin) created by an organization admin in Claude Console › Settings › Admin keys. Standard sk-ant-api keys and individual accounts cannot read usage."
    case .adminKeyRequired(.openai): return "OpenAI rejected this key. The usage report needs an Admin key (starts with sk-admin-) from Organization settings › Admin keys. Project and personal keys cannot read usage."
    case .adminKeyRequired: return AIUsageFailure.denied.errorDescription
    case let .rejected(status, message): return "The service refused the usage request (HTTP \(status))" + (message.map { ": " + $0 } ?? ".")
    case .invalid: return "The service returned an incomplete or unsupported usage report. No total is shown."
    case .denied: return "The key was rejected or lacks admin access. Check this service's admin key and permissions."
    case .limited: return "The service rate limit was reached. Try again later."
    case .service: return "Usage could not be loaded. Check the connection and retry."
    case .keychain: return "Keychain access failed. Unlock your login keychain and retry."
    } }
}
final class NoUsageRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
enum AIUsageClient {
    typealias Transport = (URLRequest) async throws -> (Data, Int)
    static func fetch(_ provider: AIProvider, key: String, now: Date = Date(), transport: Transport) async throws -> AIUsageSnapshot {
        let start = provider.windowStart(now: now)
        var page: String?, seen = Set<String>(), totals = [Int64](repeating: 0, count: provider.labels.count)
        for _ in 0..<100 {
            let (data, status) = try await transport(provider.request(key: key, start: start, end: now, page: page))
            guard status == 200 else { throw failure(provider, status: status, body: data, key: key) }
            guard data.count <= 20_000_000 else { throw AIUsageFailure.invalid }
            let result = try provider.decode(data)
            for i in totals.indices { let (sum, overflow) = totals[i].addingReportingOverflow(result.totals[i]); guard !overflow else { throw AIUsageFailure.invalid }; totals[i] = sum }
            guard let next = result.next else { return AIUsageSnapshot(totals: totals, start: start, end: now) }
            guard seen.insert(next).inserted else { throw AIUsageFailure.invalid }; page = next
        }
        throw AIUsageFailure.invalid
    }
    static func failure(_ provider: AIProvider, status: Int, body: Data, key: String) -> AIUsageFailure {
        switch status {
        case 401, 403:
            if let prefix = provider.adminKeyPrefix, !key.hasPrefix(prefix) { return .adminKeyRequired(provider) }
            return .denied
        case 429: return .limited
        case 400..<500: return .rejected(status, message(body, key: key))
        default: return .service
        }
    }
    /// The provider's error text (`{"error":{"message":…}}`, `{"error":"…"}` or `{"message":…}`), shortened, never echoing the key.
    static func message(_ body: Data, key: String) -> String? {
        guard body.count < 100_000, let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        let raw = (object["error"] as? [String: Any])?["message"] as? String ?? object["error"] as? String ?? object["message"] as? String
        guard let text = raw?.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces), !text.isEmpty,
              key.isEmpty || !text.contains(key) else { return nil }
        return text.count > 200 ? String(text.prefix(200)) + "…" : text
    }
}
enum UsageKeychain {
    /// Keychain primitives; the defaults are Security.framework. Tests use an isolated service name.
    static var service = "app.wavedock.ai-usage"
    static var update: (CFDictionary, CFDictionary) -> OSStatus = SecItemUpdate
    static var add: (CFDictionary) -> OSStatus = { SecItemAdd($0, nil) }
    static var copy: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>) -> OSStatus = SecItemCopyMatching
    static var delete: (CFDictionary) -> OSStatus = SecItemDelete
    static func query(_ provider: AIProvider) -> [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: provider.rawValue] }
    static func save(_ key: String, provider: AIProvider) throws {
        let attributes = [kSecValueData as String: Data(key.utf8)]
        let updated = update(query(provider) as CFDictionary, attributes as CFDictionary)
        if updated == errSecItemNotFound {
            var item = query(provider); item[kSecValueData as String] = Data(key.utf8); item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard add(item as CFDictionary) == errSecSuccess else { throw AIUsageFailure.keychain }
        } else if updated != errSecSuccess { throw AIUsageFailure.keychain }
    }
    static func load(_ provider: AIProvider) throws -> String {
        var q = query(provider); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard copy(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data, let key = String(data: data, encoding: .utf8) else { throw AIUsageFailure.keychain }; return key
    }
    static func remove(_ provider: AIProvider) throws {
        let status = delete(query(provider) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AIUsageFailure.keychain }
    }
}
@MainActor final class AIUsageWidget: ObservableObject {
    let provider: AIProvider
    @Published var snapshot: AIUsageSnapshot?
    @Published var busy = false
    @Published var status = ""
    @Published var autoRefresh = false {
        didSet {
            guard autoRefresh != oldValue else { return }
            timer?.invalidate()
            timer = autoRefresh ? .widgetRefresh(every: 3600) { [weak self] in self?.refresh() } : nil
        }
    }
    private var generation = 0
    private var started = false
    /// Whether `start()` may read a saved key. Off in test hosts, so rendering never reads the real Keychain.
    static var loadsSavedKey = !(TestEnvironment.isXCTest || CommandLine.arguments.contains("--ui-test") || CommandLine.arguments.contains("--native-test"))
    private(set) var timer: Timer?
    /// Creates the HTTP transport for one refresh and its cleanup. Tests inject a local transport.
    var makeTransport: () -> (AIUsageClient.Transport, () -> Void) = AIUsageWidget.sessionTransport
    static func sessionTransport() -> (AIUsageClient.Transport, () -> Void) {
        let config = URLSessionConfiguration.ephemeral; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: NoUsageRedirects(), delegateQueue: nil)
        return ({ request in
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }, { session.invalidateAndCancel() })
    }
    init(_ provider: AIProvider) {
        self.provider = provider
    }
    deinit { timer?.invalidate() }
    func connect(_ raw: String) {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !key.contains("\n"), !key.contains("\r") else { status = "Enter a valid admin key."; return }
        do { try UsageKeychain.save(key, provider: provider); refresh() } catch { status = AIUsageFailure.keychain.localizedDescription }
    }
    /// Loads usage once per launch for a key saved earlier, so the widget is not blank after a restart.
    func start() {
        guard Self.loadsSavedKey, !started, snapshot == nil, !busy else { return }
        started = true
        guard (try? UsageKeychain.load(provider)) != nil else { return }
        refresh()
    }
    func forget() {
        generation += 1; busy = false; snapshot = nil; autoRefresh = false
        do { try UsageKeychain.remove(provider); status = "Disconnected. Saved key removed." } catch { status = AIUsageFailure.keychain.localizedDescription }
    }
    func refresh() {
        guard !busy else { return }
        let key: String
        do { key = try UsageKeychain.load(provider) } catch { snapshot = nil; status = "Enter a key, or unlock Keychain if one is already saved."; return }
        busy = true; snapshot = nil; let requestID = generation, provider = provider
        let (transport, finish) = makeTransport()
        Task {
            defer { finish() }
            do {
                let result = try await AIUsageClient.fetch(provider, key: key, transport: transport)
                guard requestID == generation else { return }; snapshot = result; status = "Updated " + result.end.formatted(date: .omitted, time: .shortened)
            } catch {
                guard requestID == generation else { return }; snapshot = nil; status = (error as? AIUsageFailure ?? .service).localizedDescription
            }
            if requestID == generation { busy = false }
        }
    }
}
struct AIUsageView: View {
    @Environment(\.connectionSetupAllowed) private var environmentSetupAllowed
    @ObservedObject var widget: AIUsageWidget
    /// Overrides the environment's setup permission so tests can drive both layouts directly.
    var setupAllowedOverride: Bool?
    private var setupAllowed: Bool { setupAllowedOverride ?? environmentSetupAllowed }
    @State private var key = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(widget.provider == .cursor ? "Active team members · last seven days. Requires a Cursor team admin API key." : "Organization API tokens · last seven days. Requires an organization admin key. These are API usage totals, not ChatGPT or Claude subscription allowances.").font(.caption).foregroundStyle(.secondary)
            if let report = widget.snapshot {
                Text(report.start.formatted(date: .abbreviated, time: .omitted) + " – " + report.end.formatted(date: .abbreviated, time: .omitted)).font(.caption)
                ForEach(report.totals.indices, id: \.self) { i in HStack { Text(widget.provider.labels[i]); Spacer(); Text(report.totals[i].formatted()).monospacedDigit() } }
            }
            Text(widget.status).font(.caption).fixedSize(horizontal: false, vertical: true)
            if setupAllowed {
            Link(destination: widget.provider.accountURL) {
                FontAwesomeLabel("Open account dashboard to sign in", icon: widget.provider == .openai ? .openAI : widget.provider == .anthropic ? .claude : .code)
            }.foregroundStyle(.primary)
            Text("Sign in on the provider’s website to obtain an admin key, then save it below. Website sign-in alone does not grant DockGrove access to usage.").font(.caption).foregroundStyle(.secondary)
            SecureField("Admin API key", text: $key).textFieldStyle(.roundedBorder)
            HStack {
                Button { widget.connect(key); key = "" } label: { FontAwesomeLabel("Save key", icon: .key) }.disabled(widget.busy || key.isEmpty)
                Button(action: widget.refresh) { FontAwesomeLabel(widget.busy ? "Loading…" : "Refresh saved key", icon: .refresh) }.disabled(widget.busy)
            }
            Toggle("Refresh hourly while DockGrove is open", isOn: $widget.autoRefresh)
            Button("Disconnect & forget key", action: widget.forget)
            Text("Keys stay in macOS Keychain and are sent only to the selected provider. No key is included in layouts or logs.").font(.caption).foregroundStyle(.secondary)
            } else {
                ConnectionSettingsButton()
                Button("Refresh", action: widget.refresh).disabled(widget.busy)
            }
            Link("API setup and permissions", destination: widget.provider.documentation)
        }.onAppear { widget.start() }
    }
}
