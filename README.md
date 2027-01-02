# DSH Remote

Control DeepSeek Harness (DSH) on your Mac, Windows PC or Linux computer from an iPhone or iPad.

There are two parts: **DSH Remote**, a native iOS app, and
**dsh-remote-bridge**, a DSH plug-in it connects to. They talk directly to each
other over an encrypted connection. There is no server in between, no account,
and no analytics.

This is an unofficial project. It is not made or endorsed by DeepSeek.

## On iPhone Duo

| Open, light | Open, dark |
|---|---|
| <img src="docs/screenshots/duo-open-light.png" width="420" alt="A project's chats beside an open chat"> | <img src="docs/screenshots/duo-open-dark.png" width="420" alt="The same in dark mode"> |

| Closed: project | Closed: chat | Dark | Project settings |
|---|---|---|---|
| <img src="docs/screenshots/duo-closed-project-light.png" width="210" alt="A project's files and chats"> | <img src="docs/screenshots/duo-closed-chat-light.png" width="210" alt="A chat"> | <img src="docs/screenshots/duo-closed-chat-dark.png" width="210" alt="A chat in dark mode"> | <img src="docs/screenshots/duo-closed-settings-light.png" width="210" alt="A project's settings"> |

The pictures show made-up projects.

## What it does

- Read, start, search, pin, rename, duplicate and archive chats, and watch answers arrive live
- Approve or deny what DSH wants to run, and answer its questions
- Queue a message, send it into the current turn, or stop DSH
- See the files a turn changed, with diffs
- Follow a project's work in one panel: shared tasks, subagents, background work and to-dos
- See how full a chat's context is and its token usage, with any provider that reports it; see Ollama Cloud and DeepSeek balances and usage history, and the Claude limits of an account connected to 9Router
- See what a chat or provider probably cost, worked out from its tokens and list prices, and set your own price for any model
- Manage projects, browse and search their files, and open a terminal
- Give each project its own settings: instructions (its AGENTS.md), the model and permissions for new chats, and a mute switch
- Manage plug-ins, MCP servers, schedules, models, API keys and DSH's settings
- Pair with several computers and switch between them
- Get a notification when a chat needs you or a scheduled task finishes, approve or deny a tool from its notification after unlocking, and see an excerpt when a longer reply finishes (not in sideloaded copies)
- Follow a running chat on the Lock Screen and Dynamic Island, with working, waiting, finished and failed states (not in sideloaded copies)
- Back up your list of computers to iCloud, if you want to, and approve new devices without a code
- See whether the computer's DSH is up to date
- Adapts to iPhone, iPad and iPhone Duo

## Install

### 1. The plug-in, on your Mac, Windows PC or Linux computer

Download `dsh-remote-bridge-1.7.0.tgz` from the [releases page](https://github.com/ukaia/dsh-remote/releases), then:

```sh
dsh plugin --profile desktop add ./dsh-remote-bridge-1.7.0.tgz
```

DSH picks it up while running. If **Settings > iPhone Remote** does not appear,
restart DSH. When you update the plug-in, restart DSH afterwards. If macOS asks
whether DSH may accept incoming connections, allow it. On Windows, if Windows
Defender Firewall asks, allow DSH on **private networks only**. If your Linux computer
has a firewall, allow TCP port 7878 from your own network.

#### On a Linux server without a screen

Use DSH's web version, which needs Node 24.22.3 or later, and the `web` profile:

```sh
npm install -g @deepseek-ai/dsh pnpm
dsh plugin --profile web add ./dsh-remote-bridge-1.7.0.tgz
dsh web --no-open --port 13900
```

To see the pairing code, open a tunnel from a computer with a browser, then open the
address that `dsh web` printed:

```sh
ssh -L 13900:127.0.0.1:13900 you@your-server
```

After pairing, the phone connects to port 7878 directly and needs no tunnel. In Docker, use
`--network host`, so that the plug-in sees the server's own addresses, and keep `DSH_HOME`
on a volume, or the pairing is lost with the container.

### 2. The app, on your iPhone or iPad

You need iOS 26 or later. Either:

- **Sideload it.** Download `DSH-Remote-unsigned.ipa` from the latest release and
  install it with a tool that signs it with your own Apple ID, such as AltStore or
  Sideloadly. The file is unsigned, so it does not install by itself. With a free
  Apple ID the app has to be signed again every 7 days.
- **Build it.** See [Building](#building).

### 3. Pair

In DSH on the computer, open **Settings > iPhone Remote** and choose **Show pairing code**. In the
app, tap **Scan Pairing Code**. The code works once and expires after 5 minutes.

## Away from home

The app connects straight to the computer running DSH, so the two need a network path. At home
that is your Wi-Fi. Elsewhere, use a VPN that reaches the computer, such as
Tailscale or WireGuard. Do not forward the port from your router to the internet.

## Security

- TLS 1.3, with the host computer's certificate pinned from the pairing code. A different
  machine at the same address is refused.
- Each device signs in with its own P-256 key, held in the Secure Enclave where
  there is one. Nothing reusable is sent over the network.
- Remove a device at any time in **Settings > iPhone Remote**. It is
  disconnected at once.

**A paired device has the same control over DSH as you have at the host computer.** That
includes running commands and reading files. Pair only devices you trust, and
remove one you lose.

The wire format is in [docs/PROTOCOL.md](docs/PROTOCOL.md).

## Privacy

The app collects no data. Chats, keys and settings go between your device and
the host computer, and nowhere else, with two optional exceptions:

- **Notifications and Live Activities** pass through a small [relay](relay/) and Apple.
  The host computer encrypts their content with a key only your device has, so neither
  can read it. They see delivery, timing and lifecycle metadata, not chat titles or
  activity status. The relay keeps no logs and no list of devices.
- **iCloud backup** puts each computer's name, addresses and certificate fingerprint
  in your iCloud Keychain, never a key. A new device still needs your approval.

To show whether DSH is up to date, the host computer asks DeepSeek's update server
for the newest version number for its platform when one is available.

## Limits

- Sideloaded copies get no notifications or remotely updated Live Activities: Apple
  only delivers their pushes to the signed App Store and TestFlight app.
- Signing in to a DeepSeek account ends in a browser on the host computer, so do that in
  DSH there. API keys can be set from the app.
- Operating-system permission prompts have to be answered at the host computer.

## Building

Plug-in, on macOS, Windows or Linux with Node 22.19 or later:

```sh
cd plugin
npm ci
npm run check
npm test
npm run package
```

App, on macOS with Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
cd ios
cp Config/Local.example.xcconfig Config/Local.xcconfig   # set your team and bundle identifier
xcodegen
open DSHRemote.xcodeproj
```

## License

[MIT](LICENSE)
The app's colors and shapes are adapted from [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness),
MIT License, Copyright (c) 2026 DeepSeek.
