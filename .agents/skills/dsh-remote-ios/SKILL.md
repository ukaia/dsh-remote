---
name: dsh-remote-ios
description: Use for any DSH Remote iOS, Swift, SwiftUI, UIKit, Xcode, simulator, or Xcode project work. Enforces Apple-native APIs, Apple's official Xcode skills, DocumentationSearch verification, and build/test/preview proof. Load before editing anything under ios/ or when asked about the iOS app.
---

# DSH Remote iOS — native-first workflow

This skill is the procedure behind `AGENTS.md`. The goal is working, idiomatic SwiftUI that looks and behaves like a system app, not custom imitations of system controls.

## 1. Check your tools first

- The Xcode MCP tools are named `mcp__xcode__*` (for example `mcp__xcode__BuildProject`, `mcp__xcode__DocumentationSearch`, `mcp__xcode__RunAllTests`, `mcp__xcode__RenderPreview`).
- If they are missing from your tool list, say so plainly and use the fallback in section 6. Do not invent tool output or claim you used Xcode MCP.
- Xcode may ask the user to allow agent access to a workspace the first time. If a tool reports that the agent is not approved, stop and ask the user to approve DSH in Xcode, then retry.

## 2. Consult Apple's own guidance

Load the skill tool before coding:

| Task | Apple skill |
|---|---|
| Any SwiftUI code or review | `swiftui-specialist` |
| iOS 27 APIs, deprecations, new patterns | `swiftui-whats-new-27` |
| iPhone Duo, iPad, resizable window/split view | `app-resizability` |
| Writing or modernizing tests | `modernize-tests` |
| Simulator/device verification | `device-interaction` |
| Profiling or performance | `xctrace` |
| App Intents | `app-intents-specialist`, `app-intents-whats-new-27` |

These are Apple's official published skills, installed under `~/.agents/skills/`. Follow their reference files when a skill points to one; the SwiftUI skill explicitly supersedes older training.

## 3. Verify the API before using it

Before writing a view or modifier:

1. Search Apple documentation with `mcp__xcode__DocumentationSearch` using the exact API or behavior, e.g. "SwiftUI toolbar placement", "Observation @Observable view model", "ContentUnavailableView actions".
2. Confirm the declaration exists and is available at the project's deployment target (iOS 26.0). Use `if #available(iOS 27, *)` only when an iOS 27 API is genuinely needed.
3. If MCP is unavailable, inspect the installed SDK's SwiftUI/UIKit `.swiftinterface` files under the iOS Simulator SDK, or compile a minimal snippet with the project toolchain.
4. Never invent a modifier, initializer, parameter label, or symbol. If you cannot find the API, say so rather than writing plausible-looking code.

`XcodeRefreshCodeIssuesInFile` and the compiler are the final check: code that has not been compiled is not proven.

## 4. Choose the native building block

Start with the platform component; customize only through its supported modifiers.

| Need | Native starting point |
|---|---|
| Navigation stack / pushed detail | `NavigationStack`, `NavigationLink`, `navigationDestination` |
| Sidebar / split layout | `NavigationSplitView` |
| Top-level sections (iPhone) | `TabView` |
| Bar buttons and actions | `.toolbar`, `ToolbarItem`, `ToolbarItemGroup`, system placements |
| Search | `.searchable`, `searchSuggestions`, `.searchToolbarBehavior` if verified |
| Scrollable rows | `List`, `Table`, `Form`, `Section` |
| Lazy transcript / grid | `ScrollView` + `LazyVStack` / `LazyVGrid`, `Grid` |
| Empty / error / no-results state | `ContentUnavailableView` |
| Loading / progress | `ProgressView`, `.redacted(reason:)` |
| Confirm / warn / choose | `.alert`, `.confirmationDialog` |
| Secondary task | `.sheet`, `.popover`, `.inspector` |
| Context actions | `.contextMenu`, `.swipeActions`, `contextMenu(forSelectionType:)` |
| Refresh / pagination | `.refreshable`, `.onAppear` or `.task` on the last row |
| Icons | SF Symbols via `Image(systemName:)` / `Label` |
| Colors, materials, type | `Theme.swift` first, then system colors, `.regularMaterial`, `.ultraThinMaterial`, Dynamic Type text styles |
| Adaptive layout | stacks, `ViewThatFits`, size classes, `containerRelativeFrame`, `safeAreaInset` |
| State and models | `@State`, `@Binding`, `@Observable`, `@Environment`, `.task` |

For an existing codebase, match the surrounding pattern unless it is the thing being fixed. Prefer removing a custom control in favor of a native one over polishing the custom control, but keep the placement and appearance the user approved (see "Native implementation does not mean redesign" in `AGENTS.md`).

### When custom code is unavoidable

Only after the native option is ruled out:

1. State in your working notes and final message which native options you checked and why they do not cover the requirement.
2. Isolate the custom code in the smallest possible `View`, `UIViewRepresentable`, or helper.
3. Still use `Theme.swift` or system colors, materials, SF Symbols, Dynamic Type, safe areas, and accessibility labels/traits.
4. Do not imitate a system chrome (toolbar, navigation bar, sidebar, tab bar, search field, alert, share sheet) with hand-placed shapes and buttons.

No production mocks, fake data, placeholder screens, or dead controls. If a real implementation depends on something unavailable, surface that to the user instead of faking it.

## 5. Build, test, and look at it

Work from the root of your own worktree (see "One worktree per session" in `AGENTS.md`). The Xcode project is `ios/DSHRemote.xcodeproj`, generated from `ios/project.yml`.

1. Run `scripts/ios.sh setup` once. It links the signing settings and generates the project. Run it again after adding or removing Swift files or changing targets and settings.
2. Call `mcp__xcode__XcodeOpenWorkspace` with the absolute path of **this worktree's** project, and pass the returned `workspaceIdentifier` to every later call. Other copies of the same project can be open.
3. Build with `scripts/ios.sh build` or `mcp__xcode__BuildProject`. On failure, fix the first root error; do not stack speculative fixes.
4. Test with `scripts/ios.sh test` or `mcp__xcode__RunAllTests`. While iterating, use `scripts/ios.sh test -only-testing:DSHRemoteTests/<Suite>` or `mcp__xcode__RunSomeTests`, but finish with the full suite. Tests use Swift Testing (`import Testing`, `@Test`, `#expect`), not XCTest.
5. Look at every visible change; see "Looking at the UI" below.
6. One build at a time. `scripts/ios.sh` refuses while another build runs: wait, never stop it. It cannot see builds inside Xcode, so before an MCP build check `pgrep -x xcodebuild` and that `mcp__xcode__GetBuildLog` reports no build in progress.

### Looking at the UI

Start with a preview: it needs no simulator session and no paired computer. `ios/Sources/Views/Shared/ScreenPreviews.swift` has the main screens with sample data.

- Call `mcp__xcode__RenderPreview` with `DSHRemote/Sources/Views/Shared/ScreenPreviews.swift` and the preview's position in the file, counted from 0. Render one at a time, and check that `displayName` in the reply is the preview you wanted.
- Run `scripts/ios.sh build` after an edit, before rendering. A render right after an edit has shown the code from before it.
- Name the device in `preferredRenderDestination`, using an `identifier` from the reply's `renderDestinations`. Otherwise it uses whatever device the project was last set to. The first render on a device can time out; try again once.
- **A Duo preview does not draw the side rail, the status bar, or their safe area.** It shows a bottom bar instead, and the camera covers the corner button. The real app shows the rail. Never change the layout because of this; check bars and the rail on the simulator only.
- Read the image with `read_image`. Its filename has a special space before AM or PM, so copy it to a plain name first: `cp "$(ls -t <folder>/*.png | head -1)" /tmp/preview.png`.
- For a screen or state that is missing, add a `#Preview` there. Put its body on separate lines: with one-line previews, Xcode rendered the one before. Sample data stays inside `#if DEBUG`.
- Previews are not connected. They do not prove networking, notifications, or a real Live Activity.

Use the simulator for taps, navigation, keyboard, and folding. Use only **DSH Remote Duo** (`iPhone Duo` is shared with another project).

- Sessions are exclusive, and other chats use the same simulator. Start one with a unique name, such as the task plus the time; names cannot be reused soon after closing.
- Send input with `mcp__xcode__DeviceInteractionSynthesize`. Apple's `device-interaction` skill calls it `DeviceEventSynthesize`, which does not exist here.
- Tap the hit point from the latest hierarchy, never a position guessed from the screenshot. Then wait with `w 1` and capture again, because the first capture can be in the middle of a transition.
- A blank or black capture is not proof of a bug. Capture again and compare it with the hierarchy. On the Duo, `simctl io` needs `--display=1`, and has returned blank frames while the app was drawing correctly.
- Xcode 27 shows simulators in Device Hub; there is no Simulator app. Do not use its window as evidence: it can show old frames when covered.
- To delegate the check, give the session key to exactly one subagent and do not use it yourself meanwhile. The subagent must not start its own session.
- On "already in use by a different session", do not take over or retry in a loop. Report the UI as not visually verified. On repeated timeouts or "cannot be connected", retry once with a new session, then report it.
- Do not reboot the simulator or attach a debugger to an app you did not start.
- Call `mcp__xcode__DeviceInteractionEndSession` when finished, including after a failure.

## 6. Fallback when MCP tools are absent

Tell the user once that this chat has no Xcode MCP tools (a new DSH chat after restarting DSH usually gets them). `scripts/ios.sh` builds and tests without them. For a screenshot, use `xcrun simctl io 'DSH Remote Duo' screenshot --display=1 <path>`, and mind the blank frames described above. If you could not see the change, say so.

## 7. Finish criteria

A change is done only when you can state:

- which files changed and why the implementation is the native solution;
- that the build for `DSHRemote` succeeded (with the tool/command used);
- that the full test suite passed, or the exact failing test and why it is out of scope;
- for a bug fix, the test that failed before the fix and passes after it;
- for UI work, what you looked at in a preview or simulator screenshot;
- what remains unverified, if anything.

Never mark work complete on the basis of source inspection alone.
