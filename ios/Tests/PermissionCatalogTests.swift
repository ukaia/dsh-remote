import Foundation
import Testing
@testable import DSHRemote

@MainActor
@Suite("Permission catalog")
struct PermissionCatalogTests {
    private func makeSession() -> MacSession {
        MacSession(
            mac: SavedMac(id: "mac", name: "Mac", port: 7878, hosts: [], fingerprint: "", deviceID: "device", key: Data()),
            onChange: { _ in }
        )
    }

    @Test func aFailedRequestIsRetriedAndRestoresTheControls() async {
        let session = makeSession()
        let reply: JSON = [
            "defaultPreset": "auto",
            "options": [["value": "auto", "name": "Auto"], ["value": "danger-full-access", "name": "Full access"]],
        ]
        var attempts = 0

        await session.loadPermissions(request: {
            attempts += 1
            if attempts == 1 { throw BridgeError.closed }
            return reply
        }, retryDelay: 0)

        #expect(attempts == 2)
        #expect(session.permissionCatalogState == .loaded)
        #expect(session.permissionOptions.map(\.id) == ["auto", "danger-full-access"])
        #expect(session.defaultPermissionOptions.map(\.id) == ["danger-full-access"])
        #expect(session.defaultPermission == "auto")
    }

    @Test func aFailedRefreshKeepsTheLastGoodCatalog() async {
        let session = makeSession()
        let reply: JSON = [
            "defaultPreset": "danger-full-access",
            "options": [["value": "auto", "name": "Auto"], ["value": "danger-full-access", "name": "Full access"]],
            "defaultOptions": [["value": "danger-full-access", "name": "Full access"]],
        ]
        await session.loadPermissions(request: { reply })
        var attempted = false

        await session.loadPermissions(request: {
            attempted = true
            throw BridgeError.closed
        }, isCurrent: { !attempted }, retryDelay: 0)

        #expect(session.permissionCatalogState == .failed)
        #expect(session.permissionOptions.map(\.id) == ["auto", "danger-full-access"])
        #expect(session.defaultPermissionOptions.map(\.id) == ["danger-full-access"])
        #expect(session.defaultPermission == "danger-full-access")
    }

    @Test func anEmptyReplyIsLoadedRatherThanALoadingFailure() async {
        let session = makeSession()

        await session.loadPermissions(request: { ["options": []] })

        #expect(session.permissionCatalogState == .loaded)
        #expect(session.permissionOptions.isEmpty)
        #expect(session.defaultPermission == nil)
    }

    @Test func defaultChoicesExcludeAutoButChatChoicesKeepIt() async {
        let session = makeSession()
        let reply: JSON = [
            "defaultPreset": "workspace-write",
            "options": [
                ["value": "auto", "name": "Auto"],
                ["value": "workspace-write", "name": "Edit project"],
                ["value": "danger-full-access", "name": "Full access"],
            ],
            "defaultOptions": [
                ["value": "workspace-write", "name": "Edit project"],
                ["value": "danger-full-access", "name": "Full access"],
            ],
        ]

        await session.loadPermissions(request: { reply })

        #expect(session.permissionOptions.map(\.id) == ["auto", "workspace-write", "danger-full-access"])
        #expect(session.defaultPermissionOptions.map(\.id) == ["workspace-write", "danger-full-access"])
    }
}
