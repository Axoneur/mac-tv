import CFNetwork
import Foundation
import Network
import Testing
@testable import MacTV

@Suite @MainActor
struct AppDNSTests {
    private actor FixedDNSResolver: DNSResolving {
        func resolve(_ hostname: String) async throws -> [String] { ["127.0.0.1"] }
    }

    private final class LocalHTTPServer: @unchecked Sendable {
        private let listener: NWListener
        private let queue = DispatchQueue(label: "MacTV.AppDNSTests.http-server")

        init() throws {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host("127.0.0.1"), port: .any)
            listener = try NWListener(using: parameters)
        }

        func start() async throws -> UInt16 {
            try await withCheckedThrowingContinuation { continuation in
                listener.stateUpdateHandler = { [listener] state in
                    switch state {
                    case .ready:
                        if let port = listener.port?.rawValue { continuation.resume(returning: port) }
                        else { continuation.resume(throwing: AppDNSFailure.listenerFailed) }
                    case .failed(let error):
                        continuation.resume(throwing: error)
                    default:
                        break
                    }
                }
                listener.newConnectionHandler = { [queue] connection in
                    connection.start(queue: queue)
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
                        let response = Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok".utf8)
                        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
                    }
                }
                listener.start(queue: queue)
            }
        }

        func stop() { listener.cancel() }
    }

    @Test
    func privateDNSIsOffByDefaultAndPersistsWhenEnabled() throws {
        let suite = "MacTV.AppDNSTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let preferences = Preferences(defaults: defaults)
        #expect(!preferences.appDNSOverHTTPS)

        preferences.appDNSOverHTTPS = true
        #expect(Preferences(defaults: defaults).appDNSOverHTTPS)
        #expect(SettingsPanel.Section.watching.rows.contains(.appDNSOverHTTPS))
    }

    @Test
    func proxyBindsAnEphemeralLoopbackPortAndExposesSOCKS5Configuration() async throws {
        let proxy = try await AppDNSProxy.start(resolver: FixedDNSResolver())
        defer { proxy.stop() }

        #expect(proxy.port > 0)
        #expect(proxy.proxyDictionary[kCFNetworkProxiesSOCKSEnable as String] as? Int == 1)
        #expect(proxy.proxyDictionary[kCFNetworkProxiesSOCKSProxy as String] as? String == "127.0.0.1")
        #expect(proxy.proxyDictionary[kCFNetworkProxiesSOCKSPort as String] as? Int == Int(proxy.port))
    }

    @Test
    func proxiedURLSessionResolvesHostnameThroughTheConfiguredProxy() async throws {
        let server = try LocalHTTPServer()
        let serverPort = try await server.start()
        defer { server.stop() }

        let proxy = try await AppDNSProxy.start(resolver: FixedDNSResolver())
        defer { proxy.stop() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = proxy.proxyDictionary
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let url = try #require(URL(string: "http://unresolvable-through-system.invalid:\(serverPort)/"))
        let (data, response) = try await session.data(from: url)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(data == Data("ok".utf8))
    }

    @Test
    func resolverRejectsInvalidHostnamesBeforeNetworkLookup() async {
        await #expect(throws: AppDNSFailure.invalidHostname) {
            try await CloudflareDNSResolver.shared.resolve("invalid hostname")
        }
    }
}
