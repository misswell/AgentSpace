import XCTest
@testable import AgentSpaceCore

/// The fixed per-account address: the deterministic allocator, the choice
/// record, and the helper's own validation of the operation that serves it.
final class AccountAddressTests: XCTestCase {

    private var tempRoot: String = ""

    override func setUpWithError() throws {
        tempRoot = NSTemporaryDirectory() + "/account-address-tests-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: tempRoot)
    }

    private var paths: VirtualNetworkPaths { VirtualNetworkPaths(root: tempRoot) }

    // MARK: The allocator

    func testEveryAccountLandsInsideTheRangeAndKeepsClearOfItsEdges() {
        for _ in 0..<200 {
            let id = UUID()
            let address = AgentLoopbackAddress.address(for: id)
            let table = AgentLoopbackAddress.addresses(for: [id])
            XCTAssertEqual(address, table[id])
            XCTAssertTrue(AgentLoopbackAddress.isAlias(address!), "outside 127.100/16: \(address!)")
            let low = address!.rawValue & 0xffff
            XCTAssertNotEqual(low, 0, "the .0.0 spelling is never handed out")
            XCTAssertNotEqual(low, 0xffff, "the .255.255 spelling is never handed out")
        }
    }

    func testTheTableIsStableRegardlessOfOrderAndDuplicates() {
        let accounts = (0..<12).map { _ in UUID() }
        XCTAssertEqual(
            AgentLoopbackAddress.addresses(for: accounts),
            AgentLoopbackAddress.addresses(for: accounts.reversed()))
        XCTAssertEqual(
            AgentLoopbackAddress.addresses(for: accounts),
            AgentLoopbackAddress.addresses(for: accounts + accounts))
    }

    func testAccountsNeverShareAnAddress() {
        let accounts = (0..<500).map { _ in UUID() }
        let table = AgentLoopbackAddress.addresses(for: accounts)
        XCTAssertEqual(table.count, accounts.count)
        XCTAssertEqual(Set(table.values.map(\.rawValue)).count, accounts.count)
    }

    func testOneAccountComputesItsOwnTableEntryAmongItsNeighbours() {
        let a = UUID(), b = UUID(), c = UUID()
        let table = AgentLoopbackAddress.addresses(for: [a, b, c])
        XCTAssertEqual(AgentLoopbackAddress.address(for: b, among: [a, c]), table[b])
    }

    // MARK: The helper's own gate

    func testRetiredAliasOperationsAlwaysRejectRequests() throws {
        let addresses: [String?] = [nil, "127.100.4.5", "127.100.199.37", "127.0.0.1", "not-an-address", ""]
        for operation in [HelperOperation.addLoopbackAlias, .removeLoopbackAlias] {
            for address in addresses {
                let request = HelperRequest(operation: operation, address: address)
                let problem = try XCTUnwrap(HelperValidation.validate(request, existingAccounts: []))
                XCTAssertEqual(problem.code, .helperRejected)
                XCTAssertTrue(problem.message.contains("retired"))
            }
        }
    }

    func testLegacyAliasRequestsDecodeAndAreRejected() throws {
        for operation in [HelperOperation.addLoopbackAlias, .removeLoopbackAlias] {
            let json = """
            {"id":"legacy","operation":"\(operation.rawValue)","address":"127.100.4.5"}
            """
            let decoded = try JSONDecoder().decode(HelperRequest.self, from: Data(json.utf8))
            XCTAssertEqual(decoded.operation, operation)
            XCTAssertEqual(decoded.address, "127.100.4.5")
            XCTAssertEqual(HelperValidation.validate(decoded, existingAccounts: [])?.code, .helperRejected)
        }

        let legacy = try JSONDecoder().decode(HelperRequest.self, from: Data("""
        {"id":"x","operation":"helperStatus"}
        """.utf8))
        XCTAssertNil(legacy.address, "old records decode unchanged, address absent")
    }

}
