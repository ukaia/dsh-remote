# DSH Remote — agent instructions

DSH Remote is a native SwiftUI iOS app (`ios/`), a TypeScript DSH plug-in (`plugin/`), and a Cloudflare relay (`relay/`). Use `git log`, `git status`, and `ios/project.yml` for current state and version. `HANDOFF.md` is background and release notes; its "Current state" section is a dated snapshot, so trust git where they differ. It is local-only, so it exists only in the main checkout, not in worktrees; never commit it.

## Non-negotiable: native Apple solutions first

You are expected to know Swift, not to invent it. Before writing iOS/SwiftUI/UIKit code:

1. Load the project skill `dsh-remote-ios` and the relevant Apple skill: `swiftui-specialist` for any SwiftUI work, `swiftui-whats-new-27` for new SDK APIs, `app-resizability` for Duo/iPad/window layout, `modernize-tests` for tests, and `xctrace` for performance.
2. Verify every API you are not certain exists in the installed SDK. Use `mcp__xcode__DocumentationSearch` first, or the SDK's `.swiftinterface` when MCP is unavailable. Never guess an initializer, modifier, parameter label, or availability.
3. Reach for the system component before writing a custom one: `NavigationStack`/`NavigationSplitView`, native `.toolbar` and `ToolbarItem`, `.searchable`, `List`/`Table`/`Form`, `ContentUnavailableView`, `ProgressView`, `.sheet`/`.popover`/`.alert`/`.confirmationDialog`, `.contextMenu`, `.swipeActions`, `.refreshable`, SF Symbols, `Theme.swift` and system colors/materials, Dynamic Type, and standard accessibility modifiers.
4. If no native API fits the need, stop and explain what you checked and why it falls short before writing custom code. Keep any unavoidable custom view small and isolated; never reimplement a system control, toolbar, sidebar, navigation bar, or icon by hand.
5. Do not add third-party dependencies or packages without explicit approval. Use Apple frameworks and the code already in the repo.

## Native implementation does not mean redesign

"Make it native" changes how something is built, not where it sits or how it looks. Keep the layout, placement, and styling the user approved. If native APIs cannot reproduce it, stop, explain the limitation, and ask; do not substitute a different layout. An audit or review request is not permission to move controls.

Approved by the user:

- Closed iPhone Duo chat list: a **vertical side rail in two groups**. Bell and usage allowance at the top; Settings, Search, and New Chat at the bottom. Built with native toolbar placements (`.topBarTrailing` and `.bottomBar`), which the system moves to the side. New Chat is visually prominent.
- Rejected by the user: moving Settings, Search, and New Chat into a horizontal bottom bar on the closed Duo.

## Colors and shapes

The app follows DSH's own look. Use the colors and shapes in `ios/Sources/Views/Shared/Theme.swift`; where it has none, use the system's. Do not replace a `Theme` color with a system default or add a literal color in a view.

## One worktree per session

Several sessions work here at once. Any session that changes files works in its own worktree; reading does not need one.

1. **Start:** `enter_worktree` with a short task name (or `git worktree add .agents/worktrees/<name> -b <name>`), then `scripts/ios.sh setup`. For plug-in or relay work, also run `npm ci` in that folder.
2. **Build and test:** `scripts/ios.sh build` and `scripts/ios.sh test` from the worktree. They allow one build at a time across all worktrees. If one answers "Refused", wait and try again; never stop the other build or bypass the lock.
3. **Xcode MCP:** open this worktree's own `ios/DSHRemote.xcodeproj` and pass its `workspaceIdentifier` to every call. Without it you may build the main checkout's code instead of yours. Xcode asks the user to approve each new project; if it does, tell the user, carry on with the scripts, and never approve it yourself.
4. **Finish:** commit on the branch and report its name. Merge into `main` only when asked, and only if `main` is clean and the tests pass on the result. Never push unless asked.

## Hard rules for this repo

- Deployment target is **iOS 26.0**; toolchain is Xcode 27 / Swift 6 with warnings treated as errors. Guard iOS 27-only APIs with availability checks. Keep code concurrency-clean.
- `ios/project.yml` is the source of truth. Run `xcodegen generate` after adding/removing files or changing targets/settings. Do not hand-edit `ios/DSHRemote.xcodeproj` or `project.pbxproj`.
- The Xcode MCP tools that change project structure or settings (`XcodeNewTarget`, `XcodeMakeDir`, `UpdateTargetBuildSetting`, `UpdateFileCompilerFlags`, `AddInfoPlist`, `AddEntitlement`) edit files that `xcodegen generate` overwrites. Make those changes in `project.yml` instead.
- Only one simulator at a time. Use **DSH Remote Duo**. Other chats share it: one agent drives it at a time, and every device session gets ended when finished. Never stop a build, simulator, or device session you did not start. If it is busy, wait or report the UI as not visually verified.
- No mocks, fake data, dead buttons, placeholder text, TODO stubs, or invented behavior in production paths. If something is not implemented, say so.
- Do not print or commit secrets (`ios/Config/Local.xcconfig`, keys, provisioning files). Do not touch other copies of this app outside this repository. Do not run release/upload/TestFlight actions or restart the user's DSH install without explicit permission.
- Keep the diff scoped to the request. Preserve unrelated work; the repo may have uncommitted changes from another session. Check `git status` before editing and never revert someone else's files.

## Required loop for every iOS/Swift change

1. **Read first.** Read the relevant source, the main checkout's `HANDOFF.md`, and `git diff --stat`. Understand the existing native pattern before changing it.
2. **Verify API.** Query Apple documentation for the exact API and check the deployment target. Read the relevant reference file from the Apple skill (`~/.agents/skills/<skill>/references/`) when the skill points to one.
3. **For a bug, write the failing test first.** Run it, see it fail for the reason the user reported, then fix the code and see it pass. Show both results. If the logic sits in a view or a system callback, move the decision into a small pure function and test that, as `ChatActivityLifecycle` in `LiveActivities.swift` does. If a test is truly impossible, such as for pure layout, say why and show before and after screenshots instead.
4. **Implement the smallest native change.** Prefer deleting custom code in favor of a system component over adding more custom code. Follow `swiftui-specialist` for state, environment, `ForEach` identity, and animation choices.
5. **Build.** Use `scripts/ios.sh build`, or `mcp__xcode__BuildProject` with `mcp__xcode__GetBuildLog` for failures. The lock cannot see builds inside Xcode: before an MCP build or test, check `pgrep -x xcodebuild` and that `GetBuildLog` reports no build in progress. Never claim Xcode MCP was used when it was not.
6. **Test.** Run `scripts/ios.sh test` or `mcp__xcode__RunAllTests` (or a filter while iterating) and require zero failures. Xcode counts every argument of a parameterized test and the script counts functions, so its total is lower for the same suite. Tests use Swift Testing (`import Testing`, `@Test`, `#expect`).
7. **See the UI change.** For any visible change, render the matching preview in `ScreenPreviews.swift` with `mcp__xcode__RenderPreview`, or run on the simulator, and inspect the screenshot with `read_image`. A successful build is not visual proof.
8. **Report evidence.** Final message: what changed, files, build result, test result/count, what was visually checked, and anything not verified. Never say "done", "all good", or "tested" without command output.

## Known regressions not to reintroduce

- Hand-positioned rail overlays, duplicate toolbar buttons, and a hand-drawn activity icon were replaced by native toolbars and an SF Symbol. Do not bring back those implementations. The vertical rail layout itself is approved (see above).
- Loading all chat messages in an eager `VStack` made heavy chats stall; keep transcript rows lazy.
