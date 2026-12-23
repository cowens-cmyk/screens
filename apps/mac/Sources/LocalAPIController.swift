import SystemConfiguration
import Foundation
import LocalAPI
import Observation
import Security

enum NetworkInfo {

    /// The address a phone on this Mac's network reaches it at: the one on
    /// the interface macOS sends through (Wi-Fi or Ethernet, whichever is in
    /// use), else en0, else any other en port.
    static func lanIPv4() -> String? {
        let addresses = ipv4Addresses()
        if let primary = primaryInterface(), let ip = addresses.first(where: { $0.name == primary })?.ip {
            return ip
        }
        return addresses.first { $0.name == "en0" }?.ip ?? addresses.first { $0.name.hasPrefix("en") }?.ip
    }

    /// "10.1.2.x": the network a phone has to be on, for the settings.
    static func networkHint() -> String? {
        lanIPv4().map { ip in
            var parts = ip.split(separator: ".").map(String.init)
            guard parts.count == 4 else { return ip }
            parts[3] = "x"
            return parts.joined(separator: ".")
        }
    }

    private static func primaryInterface() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "Screens" as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        else { return nil }
        return global["PrimaryInterface"] as? String
    }

    private static func ipv4Addresses() -> [(name: String, ip: String)] {
        var found: [(name: String, ip: String)] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(pointer.pointee.ifa_flags)
            guard flags & IFF_UP == IFF_UP, flags & IFF_LOOPBACK == 0,
                  let addr = pointer.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET)
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(
                addr, socklen_t(addr.pointee.sa_len),
                &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST
            )
            found.append((String(cString: pointer.pointee.ifa_name), String(cString: host)))
        }
        return found
    }
}

enum LocalAPIDefaultKeyKeychain {
    private static let service = "com.example.mxuslides.localapi"
    private static let account = "default-key"

    static let vault = honorsSkipKeychain && ProcessInfo.processInfo.environment["MXU_SKIP_KEYCHAIN"] == "1"
        ? APIDefaultKeyVault.inMemory()
        : APIDefaultKeyVault(load: { load() }, save: { save($0) }, clear: { clear() })

    #if DEBUG || MXU_PERF_HOOKS
    private static let honorsSkipKeychain = true
    #else
    private static let honorsSkipKeychain = false
    #endif

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func load() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func save(_ secret: String) {
        clear()
        var attributes = baseQuery
        attributes[kSecValueData as String] = Data(secret.utf8)
        SecItemAdd(attributes as CFDictionary, nil)
    }

    private static func clear() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}

@MainActor
@Observable
final class LocalAPIController {
    static let enabledKey = "localAPI.enabled"
    static let portKey = "localAPI.port"
    static let defaultPort: UInt16 = 6980
    static let defaultKeyOfferedKey = "localAPI.defaultKeyOffered"

    private(set) var running = false
    private(set) var lastError: String?
    let tokens: APITokenStore

    private(set) var keysRevision = 0

    private let appModel: AppModel

    let bridge: AppAPIBridge
    /// Claude's tools for building presentations, on the same port (POST /mcp).
    let mcp: ScreensMCP
    private var server: LocalAPIServer?
    private var serverTask: Task<Void, Never>?

    private var generation = 0

    /// Each topic's last send, so a topic's events go out in the order they happened.
    @ObservationIgnored private var publishTail: [APITopic: Task<Void, Never>] = [:]
    @ObservationIgnored private var lightingSent: Data?
    @ObservationIgnored private var lightingOwed = false
    @ObservationIgnored private var lightingTask: Task<Void, Never>?

    private var cachedDefaultKeySecret: String?
    private var defaultKeyTask: Task<Void, Never>?

    init(
        appModel: AppModel, controls: ServiceControls,
        render: RenderContext,
        scheduler: SchedulerController? = nil,
        router: ActionRouter? = nil
    ) {
        self.appModel = appModel
        self.bridge = AppAPIBridge(
            appModel: appModel, controls: controls,
            render: render,
            scheduler: scheduler
        )
        // The router, so MCP changes to the live slide (a lower third, a
        // stage layout) reach the stream and stage at once.
        self.mcp = ScreensMCP(model: appModel, router: router)
        self.tokens = APITokenStore(
            fileURL: appModel.client.rootURL
                .appendingPathComponent("local-api-tokens.json"),
            vault: LocalAPIDefaultKeyKeychain.vault
        )
        if enabled {
            start()
        }
    }

    var defaultKeySecret: String? {
        access(keyPath: \.keysRevision)
        return cachedDefaultKeySecret
    }

    var hasAnyKey: Bool {
        access(keyPath: \.keysRevision)
        return !tokens.all.isEmpty
    }

    var allKeys: [APIToken] {
        access(keyPath: \.keysRevision)
        return tokens.all
    }

    func keysDidChange() {
        keysRevision += 1
    }

    private func resolveDefaultKey() {
        guard defaultKeyTask == nil else { return }
        let store = tokens
        let offered = UserDefaults.standard.bool(forKey: Self.defaultKeyOfferedKey)
        defaultKeyTask = Task { [weak self] in
            let secret = await Task.detached(priority: .utility) {
                store.ensureDefaultKey(evenIfPopulated: !offered)
            }.value
            guard let self else { return }
            UserDefaults.standard.set(true, forKey: Self.defaultKeyOfferedKey)
            self.cachedDefaultKeySecret = secret
            self.defaultKeyTask = nil
            self.keysDidChange()
        }
    }

    func revokeKey(id: String) {
        let store = tokens
        Task { [weak self] in
            let secret = await Task.detached(priority: .utility) {
                store.revoke(id: id)
                return store.defaultKeySecret
            }.value
            guard let self else { return }
            self.cachedDefaultKeySecret = secret
            self.keysDidChange()
        }
    }

    var enabled: Bool {
        get {
            access(keyPath: \.running) 
            return UserDefaults.standard.bool(forKey: Self.enabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
            newValue ? start() : stop()
        }
    }

    var port: UInt16 {
        let stored = UserDefaults.standard.integer(forKey: Self.portKey)
        return (1024 ... 65535).contains(stored) ? UInt16(stored) : Self.defaultPort
    }

    func setPort(_ newPort: UInt16) {
        guard newPort != port, newPort >= 1024 else { return }
        UserDefaults.standard.set(Int(newPort), forKey: Self.portKey)
        if running {
            restart()
        }
    }

    var lanAddress: String? {
        NetworkInfo.lanIPv4().map { "\($0):\(port)" }
    }

    var docsURL: String {
        let hostPort = lanAddress ?? "localhost:\(port)"
        return "http://\(hostPort)/docs"
    }

    func start() {
        guard serverTask == nil else { return }
        lastError = nil
        generation += 1

        resolveDefaultKey()
        let info = APIServerInfo(
            name: Host.current().localizedName ?? "Screens",
            product: "Screens",
            apiVersion: OpenAPIDocument.apiVersion,
            schemaVersion: OpenAPIDocument.documentSchemaVersion()
        )
        let server = LocalAPIServer(
            configuration: .init(
                port: port,
                serviceName: info.name,
                advertise: true,
                info: info,
                anywhereURL: PhoneRemoteController.cmsURL
            ),
            routes: APIRouteTable.build(bridge: bridge) + [mcp.server(version: info.apiVersion).route()],
            tokens: tokens
        )
        self.server = server
        running = true
        serverTask = Task { [weak self] in
            do {
                try await server.run()
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.server === server else { return }
                    self.lastError = "\(error)"
                    self.running = false
                    self.serverTask = nil
                    self.server = nil
                }
            }
        }
        armPublishers()
    }

    func stop() {
        serverTask?.cancel()
        serverTask = nil
        if let server {
            Task { await server.stop() }
        }
        server = nil
        running = false
        generation += 1
        publishTail = [:]
        lightingTask?.cancel()
        lightingTask = nil
        lightingOwed = false
        lightingSent = nil
    }

    private func restart() {
        stop()
        start()
    }

    private func armPublishers() {
        observe(.show) { bridge in try? Self.encode(bridge.showStatus()) }
        observe(.timers) { bridge in try? Self.encode(bridge.timers()) }
        observe(.transport) { bridge in try? Self.encode(bridge.transportRows()) }
        observe(.outputs) { bridge in try? Self.encode(bridge.outputsStatus()) }
        observe(.library) { bridge in try? Self.encode(bridge.librarySummary()) }
        observe(.scheduler) { bridge in try? Self.encode(bridge.schedulerStatus()) }
        observeLighting()
    }

    private static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }

    /// Watches what `snapshot` reads and pushes a fresh one on each change.
    /// It re-arms from the same read it sends, before the send: re-arming
    /// after the send left a gap, and a slide fired inside it went unheard
    /// until the next change, so Prism could sit on the slide before.
    @discardableResult
    private func observe(
        _ topic: APITopic, snapshot: @escaping @MainActor (AppAPIBridge) -> Data?
    ) -> Data? {
        guard running else { return nil }
        let armedGeneration = generation
        return withObservationTracking { [bridge] in
            snapshot(bridge)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.running, self.generation == armedGeneration else { return }
                if let payload = self.observe(topic, snapshot: snapshot) {
                    self.publish(topic, payload)
                }
            }
        }
    }

    private func publish(_ topic: APITopic, _ payload: Data) {
        guard let server else { return }
        let previous = publishTail[topic]
        publishTail[topic] = Task {
            await previous?.value
            await server.events.publish(APIEvent(topic: topic, payload: payload))
        }
    }

    // MARK: Lighting

    /// The lighting topic: GET /v1/lighting/backgrounds, pushed when its
    /// answer changes, so Prism re-reads a song's colours the moment its
    /// background is swapped instead of on its next poll. The answer reads
    /// decks that may not be open yet, so it can't be watched directly;
    /// instead a write to anything the answer reads (plans, decks, media,
    /// themes, the lighting and service day settings), a plan opened, or a
    /// running version picked asks for a fresh answer, and only one that
    /// differs from the last is sent.
    private func observeLighting() {
        guard running else { return }
        let armedGeneration = generation
        withObservationTracking { [appModel] in
            _ = appModel.currentServiceID
            _ = appModel.version(of: .service)
            _ = appModel.version(of: .presentation)
            _ = appModel.version(of: .media)
            _ = appModel.version(of: .theme)
            _ = appModel.version(of: .slideBuildingSettings)
            _ = appModel.rememberedVersionName
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.running, self.generation == armedGeneration else { return }
                self.observeLighting()
                self.lightingOwed = true
                self.sendLightingIfChanged(generation: armedGeneration)
            }
        }
    }

    private func sendLightingIfChanged(generation armed: Int) {
        guard lightingTask == nil else { return }
        lightingTask = Task { @MainActor [weak self] in
            while let self, self.lightingOwed {
                // A burst (a plan sync, an import) folds into one answer.
                try? await Task.sleep(for: .milliseconds(150))
                guard self.running, self.generation == armed else { return }
                self.lightingOwed = false
                let answer = await self.bridge.lightingBackgrounds()
                guard self.running, self.generation == armed else { return }
                if let data = try? Self.encode(answer), data != self.lightingSent {
                    self.lightingSent = data
                    self.publish(.lighting, data)
                }
            }
            guard let self, self.generation == armed else { return }
            self.lightingTask = nil
        }
    }
}
