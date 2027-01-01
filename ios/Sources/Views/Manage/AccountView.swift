import SwiftUI

/// The DeepSeek account DSH is signed in to.
struct AccountSection: View {
    /// Shows only the balance, and nothing while signed out.
    var isSummary = false
    @Environment(MacSession.self) private var session
    @State private var account: Account?
    @State private var isSigningOut = false
    @State private var revision = 0
    @State private var runner = ActionRunner()

    private struct Account {
        var isSignedIn: Bool
        var name: String?
        var balances: [String] = []
        var usage: URL?
        var topUp: URL?
    }

    var body: some View {
        if isSummary { summary } else { full }
    }

    private var summary: some View {
        Section {
            ForEach(account?.balances ?? [], id: \.self) { LabeledContent("Balance", value: $0) }
            if account?.isSignedIn == true, let url = account?.usage { Link("DeepSeek Usage", destination: url) }
        } header: { if account?.isSignedIn == true { Text("DeepSeek account") } }
        .task { await load() }
    }

    private var full: some View {
        Section {
            if let account {
                if account.isSignedIn {
                    LabeledContent("Signed in", value: account.name ?? "")
                    ForEach(account.balances, id: \.self) { LabeledContent("Balance", value: $0) }
                    if let url = account.usage { Link("Usage", destination: url) }
                    if let url = account.topUp { Link("Add Credit", destination: url) }
                    Button("Sign Out", role: .destructive) { isSigningOut = true }
                } else {
                    Text("Not signed in").foregroundStyle(.secondary)
                }
            } else { ProgressView() }
        } header: { Text("DeepSeek account") } footer: {
            if account?.isSignedIn == false { Text("DeepSeek finishes sign-in in a browser on your computer, so sign in from DSH there. An API key can be set here.") }
        }
        .task(id: revision) { await load() }
        .confirmationDialog("Sign DSH out of DeepSeek?", isPresented: $isSigningOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) {
                runner.run { try await session.call("account/signOut", ["client": Self.client]); revision += 1 }
            }
        } message: { Text("You can only sign in again on your computer.") }
        .errorAlert(runner)
    }

    private static var client: JSON {
        ["version": "1.0.0", "locale": JSON(Locale.current.language.languageCode?.identifier ?? "en"), "timezoneOffsetSeconds": JSON(TimeZone.current.secondsFromGMT())]
    }

    private func load() async {
        guard let state = try? await session.call("account/getState") else { account = Account(isSignedIn: false); return }
        var next = Account(isSignedIn: state.status.string == "credential-stored", usage: state.links.usageUrl.webLink, topUp: state.links.topUpUrl.webLink)
        account = next
        guard next.isSignedIn else { return }
        async let profile = try? session.call("account/getProfile", ["client": Self.client])
        async let balance = try? session.call("account/getBalance", ["client": Self.client])
        if let value = await profile?.value { next.name = value.name.string ?? value.contact.string }
        next.balances = (await balance?["value"].array ?? []).compactMap { wallet in
            guard let amount = wallet.balance.string, let currency = wallet.currency.string else { return nil }
            return Decimal(string: amount)?.formatted(.currency(code: currency)) ?? amount
        }
        account = next
    }
}

private extension JSON {
    var value: JSON { self["value"] }
    var webLink: URL? { string.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil } }
}
