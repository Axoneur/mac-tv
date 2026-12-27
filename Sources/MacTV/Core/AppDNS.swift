import CFNetwork
import Combine
import Foundation
import Network

protocol DNSResolving: Sendable {
    func resolve(_ hostname: String) async throws -> [String]
}

actor CloudflareDNSResolver: DNSResolving {
    private struct Answer: Decodable {
        let type: Int
        let data: String
        let ttl: Int
    }

    private struct Response: Decodable {
        let status: Int
        let answers: [Answer]?

        enum CodingKeys: String, CodingKey {
            case status = "Status"
            case answers = "Answer"
        }
    }

    private struct Cached: Sendable {
        let addresses: [String]
        let expiresAt: Date
    }

    static let shared = CloudflareDNSResolver()
    static let endpoint = URL(string: "https://cloudflare-dns.com/dns-query")!

    private let session = URLSession(configuration: .ephemeral)
    private var cache: [String: Cached] = [:]

    func resolve(_ hostname: String) async throws -> [String] {
        if IPv4Address(hostname) != nil || IPv6Address(hostname) != nil { return [hostname] }
        let key = hostname.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let labels = key.split(separator: ".")
        guard !key.isEmpty, key.utf8.count <= 253, !labels.isEmpty,
              labels.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 63 && $0.first != "-" && $0.last != "-" }),
              key.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 46 }) else {
            throw AppDNSFailure.invalidHostname
        }
        if let cached = cache[key], cached.expiresAt > Date() { return cached.addresses }

        async let ipv4 = lookup(key, type: 1)
        async let ipv6 = lookup(key, type: 28)
        let (v4, v6) = try await (ipv4, ipv6)
        let addresses = v4.addresses + v6.addresses
        guard !addresses.isEmpty else { throw AppDNSFailure.noRecords }
        let ttl = max(30, min(600, min(v4.ttl, v6.ttl)))
        if cache.count >= 256, let oldestKey = cache.keys.first { cache.removeValue(forKey: oldestKey) }
        cache[key] = Cached(addresses: addresses, expiresAt: Date().addingTimeInterval(TimeInterval(ttl)))
        return addresses
    }

    private func lookup(_ hostname: String, type: Int) async throws -> (addresses: [String], ttl: Int) {
        var components = URLComponents(url: Self.endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "name", value: hostname),
            URLQueryItem(name: "type", value: String(type))
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: 8)
        request.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              data.count <= 64 * 1024 else { throw AppDNSFailure.lookupFailed }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        guard decoded.status == 0 else {
            if decoded.status == 3 { return ([], 60) }
            throw AppDNSFailure.lookupFailed
        }
        let answers = decoded.answers ?? []
        let addresses = answers.compactMap { answer -> String? in
            guard answer.type == type else { return nil }
            if type == 1, IPv4Address(answer.data) != nil { return answer.data }
            if type == 28, IPv6Address(answer.data) != nil { return answer.data }
            return nil
        }
        return (addresses, answers.filter { $0.type == type }.map(\.ttl).min() ?? 60)
    }
}

enum AppDNSFailure: LocalizedError {
    case invalidHostname
    case noRecords
    case lookupFailed
    case listenerFailed
    case listenerStopped

    var errorDescription: String? {
        switch self {
        case .invalidHostname: String(localized: "The hostname is invalid.")
        case .noRecords: String(localized: "Cloudflare DNS returned no usable address.")
        case .lookupFailed: String(localized: "Cloudflare DNS lookup failed.")
        case .listenerFailed: String(localized: "Mac TV couldn't start its local DNS proxy.")
        case .listenerStopped: String(localized: "Mac TV's local DNS proxy stopped.")
        }
    }
}

@MainActor
final class AppDNSProxy {
    private let listener: NWListener
    private let clients: DNSProxyClients
    let port: UInt16

    private init(listener: NWListener, clients: DNSProxyClients, port: UInt16) {
        self.listener = listener
        self.clients = clients
        self.port = port
    }

    static func start(resolver: any DNSResolving = CloudflareDNSResolver.shared) async throws -> AppDNSProxy {
        _ = try await resolver.resolve("cloudflare-dns.com")
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host("127.0.0.1"), port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "com.axoneur.mactv.app-dns-proxy")
        let clients = DNSProxyClients()
        let gate = ListenerStartGate()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                if let port = listener.port?.rawValue { gate.finish(.success(port)) }
                else { gate.finish(.failure(AppDNSFailure.listenerFailed)) }
            case .failed:
                gate.finish(.failure(AppDNSFailure.listenerFailed))
            case .cancelled:
                gate.finish(.failure(AppDNSFailure.listenerStopped))
            default:
                break
            }
        }
        listener.newConnectionHandler = { [clients] connection in
            let client = DNSProxyClient(connection: connection, resolver: resolver, queue: queue)
            guard clients.retain(client) else { client.close(); return }
            client.onClose = { [weak clients] client in clients?.release(client) }
            client.start()
        }
        listener.start(queue: queue)
        do {
            let port = try await withCheckedThrowingContinuation { continuation in
                gate.install(continuation)
            }
            return AppDNSProxy(listener: listener, clients: clients, port: port)
        } catch {
            listener.cancel()
            throw error
        }
    }

    func stop() {
        clients.closeAll()
        listener.cancel()
    }

    var proxyDictionary: [String: Any] {
        [
            kCFNetworkProxiesSOCKSEnable as String: 1,
            kCFNetworkProxiesSOCKSProxy as String: "127.0.0.1",
            kCFNetworkProxiesSOCKSPort as String: Int(port)
        ]
    }
}

@MainActor
final class AppNetwork: ObservableObject {
    static let shared = AppNetwork()

    private let preferences: Preferences
    private var proxy: AppDNSProxy?
    private var proxiedSession: URLSession?
    private var startingProxy: Task<AppDNSProxy, Error>?
    @Published private(set) var errorMessage: String?

    init(preferences: Preferences = .shared) {
        self.preferences = preferences
    }

    func session() async throws -> URLSession {
        guard preferences.appDNSOverHTTPS else {
            deactivate()
            return .shared
        }
        errorMessage = nil
        if let proxiedSession { return proxiedSession }

        let startTask: Task<AppDNSProxy, Error>
        if let startingProxy {
            startTask = startingProxy
        } else {
            startTask = Task { try await AppDNSProxy.start() }
            startingProxy = startTask
        }
        do {
            let proxy = try await startTask.value
            startingProxy = nil
            guard preferences.appDNSOverHTTPS else {
                proxy.stop()
                return .shared
            }
            if let proxiedSession { proxy.stop(); return proxiedSession }
            self.proxy = proxy
            let configuration = URLSessionConfiguration.ephemeral
            configuration.connectionProxyDictionary = proxy.proxyDictionary
            let session = URLSession(configuration: configuration)
            proxiedSession = session
            return session
        } catch {
            startingProxy = nil
            errorMessage = error.localizedDescription
            Log.app.error("Couldn't start app-scoped DNS over HTTPS: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    func setDNSOverHTTPS(_ enabled: Bool) async throws {
        if enabled {
            preferences.appDNSOverHTTPS = true
            do {
                _ = try await session()
            } catch {
                preferences.appDNSOverHTTPS = false
                deactivate()
                throw error
            }
        } else {
            preferences.appDNSOverHTTPS = false
            deactivate()
            errorMessage = nil
        }
    }

    private func deactivate() {
        proxiedSession?.invalidateAndCancel()
        proxiedSession = nil
        proxy?.stop()
        proxy = nil
    }
}

private final class ListenerStartGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<UInt16, Error>?
    private var result: Result<UInt16, Error>?
    private var finished = false

    func install(_ continuation: CheckedContinuation<UInt16, Error>) {
        lock.lock()
        let result = self.result
        if result == nil { self.continuation = continuation }
        lock.unlock()
        if let result { continuation.resume(with: result) }
    }

    func finish(_ result: Result<UInt16, Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        self.result = continuation == nil ? result : nil
        lock.unlock()
        guard let continuation else { return }
        continuation.resume(with: result)
    }
}

private final class DNSProxyClients: @unchecked Sendable {
    private let lock = NSLock()
    private var clients: [UUID: DNSProxyClient] = [:]

    func retain(_ client: DNSProxyClient) -> Bool {
        lock.lock()
        guard clients.count < 64 else { lock.unlock(); return false }
        clients[client.id] = client
        lock.unlock()
        return true
    }

    func release(_ client: DNSProxyClient) {
        lock.lock()
        clients.removeValue(forKey: client.id)
        lock.unlock()
    }

    func closeAll() {
        lock.lock()
        let clients = Array(self.clients.values)
        self.clients.removeAll()
        lock.unlock()
        clients.forEach { $0.close() }
    }
}

private final class DNSProxyClient: @unchecked Sendable {
    private enum State {
        case greeting, request, resolving, connecting, relaying, closed
    }

    let id = UUID()
    var onClose: ((DNSProxyClient) -> Void)?

    private let connection: NWConnection
    private let resolver: any DNSResolving
    private let queue: DispatchQueue
    private var upstream: NWConnection?
    private var state = State.greeting
    private var isClosed = false
    private var input: [UInt8] = []
    private var pendingTunnelData: [UInt8] = []
    private var addresses: [String] = []
    private var addressIndex = 0
    private var destinationPort: UInt16 = 0

    init(connection: NWConnection, resolver: any DNSResolving, queue: DispatchQueue) {
        self.connection = connection
        self.resolver = resolver
        self.queue = queue
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.close() }
            if case .cancelled = state { self?.close() }
        }
        connection.start(queue: queue)
        readHandshake()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        state = .closed
        connection.stateUpdateHandler = nil
        upstream?.stateUpdateHandler = nil
        connection.cancel()
        upstream?.cancel()
        onClose?(self)
        onClose = nil
    }

    private func readHandshake() {
        guard state == .greeting || state == .request else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, complete, error in
            guard let self, self.state == .greeting || self.state == .request else { return }
            if error != nil || complete {
                self.close()
                return
            }
            if let data { self.input.append(contentsOf: data) }
            guard self.input.count <= 512 else { self.reject(1); return }
            if self.state == .greeting {
                guard self.consumeGreeting() else { self.readHandshake(); return }
            }
            guard self.state == .request else { return }
            guard self.consumeRequest() else { self.readHandshake(); return }
        }
    }

    private func consumeGreeting() -> Bool {
        guard input.count >= 2 else { return false }
        guard input[0] == 5 else { reject(1); return true }
        let count = Int(input[1])
        guard count > 0 else { reject(1); return true }
        guard input.count >= count + 2 else { return false }
        let supportsNoAuth = input[2..<(count + 2)].contains(0)
        input.removeFirst(count + 2)
        guard supportsNoAuth else {
            connection.send(content: Data([5, 0xff]), completion: .contentProcessed { [weak self] _ in self?.close() })
            state = .closed
            return true
        }
        state = .request
        connection.send(content: Data([5, 0]), completion: .contentProcessed { [weak self] error in
            if error != nil { self?.close() }
        })
        return true
    }

    private func consumeRequest() -> Bool {
        guard input.count >= 4 else { return false }
        guard input[0] == 5, input[1] == 1, input[2] == 0 else { reject(7); return true }
        let host: String
        let hostLength: Int
        switch input[3] {
        case 1:
            hostLength = 4
            guard input.count >= 4 + hostLength + 2 else { return false }
            host = input[4..<(4 + hostLength)].map(String.init).joined(separator: ".")
        case 3:
            guard input.count >= 5 else { return false }
            hostLength = Int(input[4])
            guard hostLength > 0, input.count >= 5 + hostLength + 2,
                  let name = String(bytes: input[5..<(5 + hostLength)], encoding: .utf8) else {
                if input.count >= 5 + hostLength + 2 { reject(8); return true }
                return false
            }
            host = name
        case 4:
            hostLength = 16
            guard input.count >= 4 + hostLength + 2 else { return false }
            var address = in6_addr()
            withUnsafeMutableBytes(of: &address) { destination in
                destination.copyBytes(from: input[4..<(4 + hostLength)])
            }
            var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &address, &text, socklen_t(text.count)) != nil else { reject(8); return true }
            host = String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        default:
            reject(8)
            return true
        }
        let offset = input[3] == 3 ? 5 + hostLength : 4 + hostLength
        destinationPort = UInt16(input[offset]) << 8 | UInt16(input[offset + 1])
        guard destinationPort > 0 else { reject(1); return true }
        input.removeFirst(offset + 2)
        pendingTunnelData = input
        input.removeAll(keepingCapacity: false)
        state = .resolving

        Task { [weak self, resolver] in
            do {
                let addresses = try await resolver.resolve(host)
                self?.queue.async { [weak self] in
                    guard let self, self.state == .resolving else { return }
                    self.addresses = addresses
                    self.addressIndex = 0
                    self.connectNext()
                }
            } catch {
                self?.queue.async { [weak self] in
                    guard let self, self.state == .resolving else { return }
                    self.reject(4)
                }
            }
        }
        return true
    }

    private func connectNext() {
        guard addressIndex < addresses.count,
              let host = endpointHost(addresses[addressIndex]),
              let port = NWEndpoint.Port(rawValue: destinationPort) else {
            reject(4)
            return
        }
        addressIndex += 1
        state = .connecting
        let upstream = NWConnection(to: .hostPort(host: host, port: port), using: .tcp)
        self.upstream = upstream
        upstream.stateUpdateHandler = { [weak self, weak upstream] state in
            guard let self, let upstream, self.upstream === upstream, self.state == .connecting else { return }
            switch state {
            case .ready:
                self.state = .relaying
                self.connection.send(content: Data([5, 0, 0, 1, 0, 0, 0, 0, 0, 0]), completion: .contentProcessed { [weak self] error in
                    guard let self, self.state == .relaying else { return }
                    if error != nil { self.close(); return }
                    if !self.pendingTunnelData.isEmpty {
                        self.upstream?.send(content: Data(self.pendingTunnelData), completion: .contentProcessed { [weak self] error in
                            if error != nil { self?.close() }
                        })
                        self.pendingTunnelData.removeAll()
                    }
                    self.relay(from: self.connection, to: upstream)
                    self.relay(from: upstream, to: self.connection)
                })
            case .failed:
                upstream.stateUpdateHandler = nil
                upstream.cancel()
                self.upstream = nil
                self.state = .connecting
                self.connectNext()
            case .cancelled:
                self.close()
            default:
                break
            }
        }
        upstream.start(queue: queue)
    }

    private func relay(from source: NWConnection, to destination: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, complete, error in
            guard let self, self.state == .relaying else { return }
            if error != nil || complete { self.close(); return }
            if let data, !data.isEmpty {
                destination.send(content: data, completion: .contentProcessed { [weak self] error in
                    guard let self else { return }
                    if error != nil { self.close() }
                })
            }
            self.relay(from: source, to: destination)
        }
    }

    private func reject(_ code: UInt8) {
        guard state != .closed else { return }
        state = .closed
        connection.send(content: Data([5, code, 0, 1, 0, 0, 0, 0, 0, 0]), completion: .contentProcessed { [weak self] _ in
            self?.close()
        })
    }

}

@inline(__always)
private func endpointHost(_ value: String) -> NWEndpoint.Host? {
    if let address = IPv4Address(value) { return .ipv4(address) }
    if let address = IPv6Address(value) { return .ipv6(address) }
    return nil
}
