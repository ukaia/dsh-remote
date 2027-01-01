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

Work from the repository root. The Xcode project is `ios/DSHRemote.xcodeproj`, generated from `ios/project.yml`.

1. If `mcp__xcode__XcodeListWorkspaces` shows no DSH Remote workspace, call `mcp__xcode__XcodeOpenWorkspace` with the absolute path of `ios/DSHRemote.xcodeproj`.
2. After adding/removing Swift files or changing targets/settings, run `xcodegen generate` in `ios/` (or the installed `/opt/homebrew/bin/xcodegen`).
3. `mcp__xcode__BuildProject`. On failure, `mcp__xcode__GetBuildLog` and fix the first root error; do not stack speculative fixes.
4. `mcp__xcode__RunAllTests`. Use `mcp__xcode__RunSomeTests` for a focused loop, but finish with the full suite. Tests use Swift Testing (`import Testing`, `@Test`, `#expect`), not XCTest, unless a target explicitly requires otherwise.
5. Visible UI change: inspect it. Use `mcp__xcode__RenderPreview` for a previewable view, or the `device-interaction` skill flow on simulator (start workspace session, install/run, screenshot, interact). Read the resulting screenshot with `read_image` and check layout, clipping, empty/error states, and dark/light appearance as relevant.
6. Only one simulator at a time. Use the **DSH Remote Duo** simulator (`iPhone Duo` is shared with another project). Check `pgrep -fl xcodebuild` before starting a long build. Wait for a run you did not start; never kill it.
7. Device sessions are exclusive, and other chats use the same simulator:
   - Start one session with a unique name, such as the task plus the time. Names cannot be reused soon after closing.
   - To delegate the check, give the session key to exactly one subagent and do not use it yourself meanwhile. The subagent must not start its own session.
   - Call `mcp__xcode__DeviceInteractionEndSession` when finished, including after a failure.
   - On "already in use by a different session", do not take over or retry in a loop. Finish the build and tests, then report the UI as not visually verified.
   - On repeated timeouts or "cannot be connected", retry once with a new session, then report it.

## 6. Fallback when MCP tools are absent

Tell the user once that this chat has no Xcode MCP tools (a new DSH chat after restarting DSH usually gets them). Then use the same project through the shell:

```sh
cd ios   # from the repository root
xcodegen generate
xcodebuild -project DSHRemote.xcodeproj -scheme DSHRemote \
  -destination 'platform=iOS Simulator,name=DSH Remote Duo' \
  -derivedDataPath DerivedData build
xcodebuild -project DSHRemote.xcodeproj -scheme DSHRemote \
  -destination 'platform=iOS Simulator,name=DSH Remote Duo' \
  -derivedDataPath DerivedData test
```

Use `xcrun simctl` and `xcrun simctl io booted screenshot <path>` for simulator verification. If the destination is unavailable, list devices with `xcrun simctl list devices available` and use a valid available iPhone/iPad simulator. Still report the actual build/test output and inspect screenshots before claiming a UI fix.

## 7. Finish criteria

A change is done only when you can state:

- which files changed and why the implementation is the native solution;
- that the build for `DSHRemote` succeeded (with the tool/command used);
- that the full test suite passed, or the exact failing test and why it is out of scope;
- for UI work, what you looked at in a preview or simulator screenshot;
- what remains unverified, if anything.

Never mark work complete on the basis of source inspection alone.
