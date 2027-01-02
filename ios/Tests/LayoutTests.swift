import Foundation
import SwiftUI
import Testing
import UIKit
@testable import DSHRemote

@Suite("Column fit") struct ColumnFitTests {
    private let upright = CGSize(width: 635, height: 867)
    private let sideways = CGSize(width: 867, height: 635)
    private let closed = CGSize(width: 382, height: 644)

    /// iOS lays an app out in other sizes for the app switcher while nobody sees it.
    @Test func picturesForTheAppSwitcherChangeNothing() {
        for (own, others) in [(upright, [sideways, upright]), (sideways, [closed, sideways]), (closed, [sideways, closed])] {
            var fit = ColumnFit()
            fit.measure(own, isInBackground: false)
            let before = fit
            for size in others {
                fit.measure(size, isInBackground: true)
                #expect(fit == before)
            }
        }
    }

    @Test func aRealTurnChangesTheFit() {
        var fit = ColumnFit()
        fit.measure(upright, isInBackground: false)
        #expect(fit.coversPage)
        fit.measure(sideways, isInBackground: false)
        #expect(!fit.coversPage)
    }

    /// Opened or turned while away: the size from the background counts once the app is back.
    @Test func aTurnWhileAwayCountsOnReturn() {
        var fit = ColumnFit()
        fit.measure(upright, isInBackground: false)
        fit.measure(sideways, isInBackground: true)
        #expect(fit.coversPage)
        fit.measure(sideways, isInBackground: false)
        #expect(!fit.coversPage)
    }
}

/// An open Duo held upright, where the list lies over the page.
@MainActor @Suite("List over the page", .serialized) struct CoveringListTests {
    private struct Page: View {
        let session: MacSession
        @State private var router = Router()

        var body: some View {
            TwoColumns(selection: $router.place, needsRoom: .constant(false), depth: 0) { Text("List") } detail: {
                ChatScreen(session: session, route: .new(in: nil))
            }
            .environment(session).environment(router)
            // A window made here counts as in the background, where sizes are not measured.
            .environment(\.scenePhase, .active)
        }
    }

    @available(iOS 27.1, *) private func open() async throws -> (UIWindow, UISplitViewController, UITextView) {
        let session = MacSession(mac: SavedMac(id: "sample", name: "Mac", port: 1, hosts: [], fingerprint: "", deviceID: "", key: Data())) { _ in }
        await session.loadPreview(
            workspace: ["type": "baseline", "value": ["items": []]], list: ["items": []], statuses: ["type": "baseline", "items": []], events: [], status: .online
        )
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 635, height: 867)
        // Held upright, the open Duo has its bars at the top and bottom.
        let host = UIHostingController(rootView: Page(session: session).toolbarVerticalBehavior(.disabled))
        host.traitOverrides.horizontalSizeClass = .regular
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await Task.sleep(for: .seconds(1.5))
        let split = try #require(Self.split(in: host))
        let field = try #require(Self.field(in: window))
        field.resignFirstResponder()
        try await Task.sleep(for: .seconds(1))
        // Now and then iOS opens the list in a new window made here, before anything is typed.
        if split.displayMode != .secondaryOnly {
            split.hide(.primary)
            try await Task.sleep(for: .seconds(1))
        }
        try #require(split.displayMode == .secondaryOnly)
        return (window, split, field)
    }

    private static func split(in controller: UIViewController) -> UISplitViewController? {
        controller as? UISplitViewController ?? controller.children.lazy.compactMap { split(in: $0) }.first
    }

    private static func field(in view: UIView) -> UITextView? {
        if let field = view as? UITextView, field.isEditable { return field }
        return view.subviews.lazy.compactMap { field(in: $0) }.first
    }

    /// The keyboard takes height away, which is not a turn of the device.
    @available(iOS 27.1, *) @Test func typingDoesNotOpenTheList() async throws {
        let (window, split, field) = try await open()
        #expect(field.becomeFirstResponder())
        // With a hardware keyboard the software one only shows for a moment.
        var opened = false
        for _ in 0..<150 {
            if split.displayMode != .secondaryOnly { opened = true }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!opened)
        #expect(field.isFirstResponder)
        field.resignFirstResponder()
        window.isHidden = true
    }

    /// The page's keyboard would lie over the buttons at the bottom of the list.
    @available(iOS 27.1, *) @Test func openingTheListEndsTyping() async throws {
        let (window, split, field) = try await open()
        #expect(field.becomeFirstResponder())
        try await Task.sleep(for: .seconds(1))
        split.show(.primary)
        try await Task.sleep(for: .seconds(1))
        #expect(split.displayMode == .oneOverSecondary)
        #expect(!field.isFirstResponder)
        field.resignFirstResponder()
        window.isHidden = true
    }
}
