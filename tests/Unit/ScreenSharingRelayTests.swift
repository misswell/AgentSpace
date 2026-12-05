import XCTest
import Network
@testable import AgentSpaceCore

final class ScreenSharingRelayTests: XCTestCase {
    func testRelayDrainsExistingConnectionWithoutAcceptingNewOnes() async throws {
        let queue = DispatchQueue(label: "AgentSpace.relay-test")
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let server = try NWListener(using: parameters)
        let listening = expectation(description: "test service listening")
        let closed = expectation(description: "forwarded connection closed")
        let drained = expectation(description: "relay reports its last connection closed")
        server.stateUpdateHandler = { if case .ready = $0 { listening.fulfill() } }
        server.newConnectionHandler = { connection in
            func echo() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, complete, error in
                    guard let data, !data.isEmpty, error == nil else {
                        connection.cancel(); closed.fulfill(); return
                    }
                    connection.send(content: data, completion: .contentProcessed { _ in
                        if complete { connection.cancel(); closed.fulfill() }
                        else { echo() }
                    })
                }
            }
            connection.start(queue: queue)
            echo()
        }
        server.start(queue: queue)
        defer { server.cancel() }
        await fulfillment(of: [listening], timeout: 5)
        let targetPort = try XCTUnwrap(server.port?.rawValue)
        let relay = ScreenSharingRelay(destinationPort: targetPort)
        defer { relay.stop() }
        let relayPort = try await relay.start()
        let client = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: relayPort)!, using: .tcp)
        defer { client.cancel() }
        // Larger than either pipe's read size, with all byte values. A short
        // recv, accidental UTF-8 conversion or early EOF would lose evidence.
        let payload = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0) })
        let received = expectation(description: "byte-identical echo")
        var echoed = Data()
        func read() {
            client.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, complete, error in
                if let data { echoed.append(data) }
                if echoed.count >= payload.count || complete || error != nil { received.fulfill() }
                else { read() }
            }
        }
        client.stateUpdateHandler = { state in
            if case .ready = state {
                client.send(content: payload, completion: .contentProcessed { _ in })
                read()
            }
        }
        client.start(queue: queue)
        await fulfillment(of: [received], timeout: 10)
        XCTAssertEqual(echoed, payload)
        relay.finishWhenConnectionCloses { drained.fulfill() }
        let stillConnected = expectation(description: "existing connection remains usable")
        let followUp = Data("still connected".utf8)
        client.receive(minimumIncompleteLength: followUp.count, maximumLength: followUp.count) { data, _, _, error in
            XCTAssertNil(error)
            XCTAssertEqual(data, followUp)
            stillConnected.fulfill()
        }
        client.send(content: followUp, completion: .contentProcessed { error in XCTAssertNil(error) })
        await fulfillment(of: [stillConnected], timeout: 5)

        let refused = expectation(description: "listener gone")
        let next = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: relayPort)!, using: .tcp)
        defer { next.cancel() }
        var reported = false
        next.stateUpdateHandler = { state in
            guard !reported else { return }
            switch state {
            case .failed, .waiting(.posix(.ECONNREFUSED)):
                reported = true; refused.fulfill()
            case .ready:
                reported = true; XCTFail("stopped relay still accepts connections"); refused.fulfill()
            default: break
            }
        }
        next.start(queue: queue)
        await fulfillment(of: [refused], timeout: 5)
        client.cancel()
        await fulfillment(of: [drained], timeout: 5)
        await fulfillment(of: [closed], timeout: 5)
    }

    func testCancelledRelayCannotReopen() async {
        let relay = ScreenSharingRelay()
        relay.stop()
        do { _ = try await relay.start(); XCTFail("cancelled relay reopened") }
        catch { XCTAssertTrue(error is ScreenSharingRelay.Failure) }
    }

    /// §414: before the launcher opens Apple's client a second time it asks
    /// the relay whether the first one is still attached. The answer follows
    /// the forwarded pair, not the listener: during a wait the listener stays
    /// open with no client, which is exactly what a closed window leaves.
    func testTheRelaySaysWhetherASystemClientIsAttached() async throws {
        let queue = DispatchQueue(label: "AgentSpace.relay-test.attached")
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let server = try NWListener(using: parameters)
        let listening = expectation(description: "test service listening")
        let dropped = (1...2).map { expectation(description: "relay dropped its pair \($0)") }
        // Read and written on `queue` only, where each server connection reports.
        final class Counter { var value = 0 }
        let accepted = Counter()
        let banner = Data("RFB 003.889\n".utf8)
        server.stateUpdateHandler = { if case .ready = $0 { listening.fulfill() } }
        server.newConnectionHandler = { connection in
            accepted.value += 1
            let order = accepted.value
            connection.start(queue: queue)
            // The banner, then the connection is held until the relay drops it.
            connection.send(content: banner, completion: .contentProcessed { _ in })
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, complete, error in
                XCTAssertTrue(complete || error != nil, "server connection \(order) was answered, not dropped")
                guard order <= dropped.count else { return }
                dropped[order - 1].fulfill()
            }
        }
        server.start(queue: queue)
        defer { server.cancel() }
        await fulfillment(of: [listening], timeout: 5)
        let relay = ScreenSharingRelay(destinationPort: try XCTUnwrap(server.port?.rawValue))
        defer { relay.stop() }
        let relayPort = try await relay.start()
        XCTAssertFalse(relay.isForwarding, "an open listener is not an attached client")

        func attach(_ number: Int) async -> NWConnection {
            let client = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: relayPort)!, using: .tcp)
            let greeted = expectation(description: "client \(number) received the banner through the relay")
            client.stateUpdateHandler = { state in
                guard case .ready = state else { return }
                client.receive(minimumIncompleteLength: banner.count, maximumLength: banner.count) { data, _, _, error in
                    XCTAssertEqual(data, banner)
                    XCTAssertNil(error)
                    greeted.fulfill()
                }
            }
            client.start(queue: queue)
            await fulfillment(of: [greeted], timeout: 5)
            return client
        }

        let first = await attach(1)
        XCTAssertTrue(relay.isForwarding, "the pair exists while the window is open")
        first.cancel()
        await fulfillment(of: [dropped[0]], timeout: 5)
        XCTAssertFalse(relay.isForwarding, "a closed window leaves no pair behind")

        let second = await attach(2)
        XCTAssertTrue(relay.isForwarding, "the listener that stayed open takes the next client")
        second.cancel()
        await fulfillment(of: [dropped[1]], timeout: 5)
        XCTAssertFalse(relay.isForwarding)
    }

    /// macOS files the remembered Screen Sharing password under
    /// `127.0.0.1:<port>` — measured on 2026-10-21, the login keychain held one
    /// `ptcl = "vnc "` item per past attempt, each with a different random
    /// port. The port therefore has to come from the account, and the pinned
    /// value is the promise that a released build keeps honouring an already
    /// remembered password.
    func testTheSignInPortIsStableAndChosenPerAccount() {
        let id = UUID(uuidString: "6EA2FB6B-2B91-4BEE-B7D0-7E76CA28C9A1")!
        XCTAssertEqual(ScreenSharingRelay.stablePort(for: id), 47_949)
        XCTAssertEqual(ScreenSharingRelay.stablePort(for: id),
                       ScreenSharingRelay.stablePort(for: UUID(uuidString: "6EA2FB6B-2B91-4BEE-B7D0-7E76CA28C9A1")!))
        let ids = (1...6).map { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", $0))! }
        let ports = ids.map(ScreenSharingRelay.stablePort(for:))
        XCTAssertEqual(Set(ports).count, ids.count, "accounts collided on \(ports)")
        XCTAssertTrue(ports.allSatisfy { (47_000...47_999).contains($0) },
                      "the reserved range stays out of the kernel's ephemeral ports")
    }

    func testTheRelayBindsTheAccountsPortWhenItIsFree() async throws {
        // Retried rather than trusted: `freePort()` probes a port, closes it, and
        // the relay binds it a moment later. Another test in the same process can
        // take that number in between, which is a race in this harness and not a
        // defect in the relay — measured repeatedly once a second listener began
        // asking the kernel for ephemeral ports (§399 row 1361). A retry keeps the
        // assertion exact: a relay that really ignores `preferredPort` still fails
        // on every attempt.
        var lastBound: UInt16 = 0
        var lastRequested: UInt16 = 0
        for _ in 0..<5 {
            let port = try await freePort()
            let relay = ScreenSharingRelay()
            defer { relay.stop() }
            let bound = try await relay.start(preferredPort: port)
            lastBound = bound
            lastRequested = port
            if bound == port { return }
        }
        XCTFail("the relay answered \(lastBound) for a free port \(lastRequested); an unused saved port must be the one the person's keychain knows")
    }

    /// A local process holding the port must not cost the sign-in; the sheet
    /// falls back to a fresh port and the controller logs that the remembered
    /// password cannot match this time.
    func testATakenPortFallsBackInsteadOfFailingTheSignIn() async throws {
        let queue = DispatchQueue(label: "AgentSpace.relay-test.occupant")
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let occupant = try NWListener(using: parameters)
        let ready = expectation(description: "occupant listening")
        occupant.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        occupant.newConnectionHandler = { $0.cancel() }
        occupant.start(queue: queue)
        defer { occupant.cancel() }
        await fulfillment(of: [ready], timeout: 5)
        let taken = try XCTUnwrap(occupant.port?.rawValue)
        let relay = ScreenSharingRelay()
        defer { relay.stop() }
        let bound = try await relay.start(preferredPort: taken)
        XCTAssertNotEqual(bound, taken)
    }

    private func freePort() async throws -> UInt16 {
        let queue = DispatchQueue(label: "AgentSpace.relay-test.free-port")
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let ready = expectation(description: "probe listener ready")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.newConnectionHandler = { $0.cancel() }
        listener.start(queue: queue)
        await fulfillment(of: [ready], timeout: 5)
        let port = try XCTUnwrap(listener.port?.rawValue)
        listener.cancel()
        return port
    }
}
