# Bridge protocol, version 1

The app opens a WebSocket to `wss://<host>:<port>/v1`. TLS 1.3 is required. The
certificate is self-signed, and the client accepts it only when the SHA-256 of
its DER form equals the fingerprint from the pairing code. Requests that carry an
`Origin` header, which means a web page, are refused.

Messages are JSON. Server messages of 1400 characters or more are sent as binary
frames holding the same JSON in raw DEFLATE. The client always sends text.

## Pairing code

```
dshremote://pair?v=1&id=<host id>&name=<name>&port=<port>&hosts=<comma list>&fp=<hex SHA-256>&ticket=<base64url>
```

The ticket works once, for 5 minutes.

## Signing in

1. Server: `{"t":"hello","v":1,"host":<host id>,"nonce":<nonce>}`
2. Client, first time: `{"t":"pair","ticket","key","name","model","sig"}`, or later:
   `{"t":"auth","device","name","sig"}`
3. Server: `{"t":"ready","device","info"}`, or `{"t":"denied","code","message"}`
   and it closes with code 4001

`key` is the device's P-256 public key as base64 SPKI DER. `sig` is a base64 raw
`r‖s` ECDSA-SHA256 signature over these lines, joined with `\n`:

```
dsh-remote-bridge/1
<host id>
<certificate fingerprint>
<nonce>
<ticket, or device id>
```

The client has 10 seconds and 16 KB to sign in.

`ready.info` carries the host name, plug-in version, Node platform (`darwin`,
`win32`, or another supported host), listener port, and candidate addresses.
Paths returned by the bridge's folder and instruction endpoints are absolute
paths in the host's native format; an iOS client must not parse them as local
iOS paths.

### Being let in without a code

A device that knows a host computer from an iCloud backup (its host id, addresses and
fingerprint, no key) sends `{"t":"ask","key","name","model","sig"}`, signing its
own `key` in place of the ticket. The server answers `{"t":"waiting"}` and holds
the connection for up to 3 minutes until the owner approves it, in DSH or on a
paired phone, and then sends `ready`. At most 3 devices wait at once. Both sides
show the same 6-digit code, the first four bytes of SHA-256 of the key, modulo
a million. Connected phones are told who is waiting with
`{"t":"requests","v":[{"id","name","model","code"}]}`.

## Requests

| Client sends | Server answers |
| --- | --- |
| `{"t":"call","id","ep","args"}` | `{"t":"ok","id","v"}` or `{"t":"err","id","e"}` |
| `{"t":"open","id","ep","args"}` | any number of `{"t":"item","id","v"}`, then `end` or `err` |
| `{"t":"up","id","v"}` | sends a value into an open stream |
| `{"t":"upend","id"}` | ends that input |
| `{"t":"cancel","id"}` | stops an open request |

`ep` is a DSH gateway endpoint such as `session/prompt`, with the arguments DSH
defines. The bridge removes fields the app does not use from the largest
streams, and adds:

| Endpoint | Purpose |
| --- | --- |
| `bridge/status` | Paired devices and connection details |
| `bridge/revoke {id}` | Remove a device |
| `bridge/directories {path?}` | Folders, for choosing a project |
| `bridge/createDirectory {path,name}` | Make a folder |
| `bridge/diff {session,seq,index}` | One changed file, as diff hunks |
| `bridge/dshVersion` | `{installed, latest, newer, installedTested, latestTested}` |
| `bridge/providerAccount {provider,range?,refresh?}` | Sanitized provider balance and usage history. `range` is `24h`, `7d` (default) or `30d`. Only a supported adapter (Ollama Cloud, DeepSeek or 9Router) is queried; for 9Router (provider id `nine-router`) that is a one-token Claude message, at most every 5 minutes unless `refresh` is set, because Claude's session and weekly limits only come with a reply; unknown and local-only routes answer `unsupported`. No credential or raw provider response is returned. |
| `bridge/costEstimate {chat}` | What a chat and its subagents probably cost in US dollars: `{currency, chat, subagents?}`, each `{amount?, requests, unpriced, models}`. See [Estimated cost](#estimated-cost) |
| `bridge/costEstimate {provider,today?}` | The same for a provider: `{currency, today, week, month}`, with `models` only in `month` (30 days). `today` is when the phone's day began, in milliseconds |
| `bridge/setPrice {provider,model,price}` | Set a model's `{input, output, cacheRead?, cacheWrite?}` in US dollars per million tokens; `null` goes back to DSH's price |
| `bridge/approve {id}`, `bridge/deny {id}` | Answer a device that is waiting to be let in |
| `bridge/push {relay,address,key,events,muted}` | Where this phone's alerts go, and project folders to keep quiet; `{}` turns them off |
| `bridge/activity {chat,relay,address,key,startedAt,activity,tint?,tints?}` | Register or replace one chat's Live Activity token and ActivityKit generation id; `{chat,startedAt?,activity}` unregisters only that generation |
| `bridge/instructions {path}`, `bridge/saveInstructions {path,text}` | A project folder's `AGENTS.md` (or `CLAUDE.md`) |

## Estimated cost

The plug-in multiplies the tokens DSH recorded for each reply and history compaction by
the model's price, from the price list that ships inside DSH or one set with `bridge/setPrice`.
Nothing is asked of the provider. Each model's `origin` says where its price comes from: `dsh`,
`custom`, `account` (the provider reports cost itself), `local` (it runs on the computer or its
network) or `none`. `unpriced` counts the requests of `none`, which `amount` leaves out. With
`plan`, the model is used through a subscription: its own `amount` is what the same use would cost
by the token, and the total leaves it out.

- A request in several chats, such as after duplicating one, counts once for a provider.
- A price change in DSH applies to use after the plug-in noticed it. A set price applies to all use.
- Not counted: deleted chats, failed attempts, chat titles, web search, and use outside DSH.

## Alerts

A phone registers with the relay (`relay/`) and gives each host computer the sealed
address it got back, a random 32-byte key, and which of `input`, `finished` and
`schedule` it wants. The host posts `{address, alert, collapse}` to
`<relay>/v1/push`, where `alert` is base64 AES-256-GCM (nonce, ciphertext, tag)
of `{"t": title, "b": body, "c": chat id, "h": host id}`. The app's notification
extension decrypts it on the device.

An approval alert additionally carries `{"k":"approval","r":request id}`. The
plug-in puts the same random, opaque ID in the original approval event's
`dshRemoteApprovalId` field before DSH forwards that event. After decrypting, the
notification service selects the native approval category with **Allow Once** and
**Deny** actions; both require an unlocked device. The app reconnects directly to
the paired computer, waits briefly for its new `$events` stream to replay the exact
matching request, and sends the existing `$events/result` outcome `allowed-once` or
`rejected` with that stream's fresh client ID. It never chooses a request by chat ID
or arrival order. A missing, expired, or already-answered request cannot be answered
by this path; an unreachable computer or missing request produces a plain failure
notification without approval actions. The relay payload and endpoints do not change.
User-question and new-device pairing alerts do not use these actions.

For a successful longer reply, `body` is the turn's last text answer, with
whitespace collapsed and the existing 400-character cap applied by the host. If
the turn has no text answer, it falls back to `Finished.` Reasoning is never
included. Failed replies and scheduled tasks keep their status messages.

## Live Activities

While the app is in the foreground, starting a turn also starts a Live Activity for
that chat when the person and build allow it, and ends any other, so there is one tile
at a time. Opening the app also starts one when a chat already works and there is no tile,
which brings back one that was swiped away. The app registers the activity's own
ActivityKit token through `/v1/register` and gives the host computer the sealed
address, the chat id, a key made for this one activity, and the activity's Unix start
time. Registrations survive a plug-in restart and are removed when the activity ends,
is dismissed, or is unregistered.

On a state change, the host posts `{address, state, event, timestamp}` to
`<relay>/v1/activity`. `state` is base64 AES-256-GCM (nonce, ciphertext, tag) of:

```
{"t": title, "s": status, "b": start time, "c": chat id, "h": host id,
 "r": approval id, "n": tool name, "w": what, "y": why, "d": seconds, "p": project color}
```

`status` is `working`, `waiting`, `finished`, or `failed`. The first two use an
`update` event; the final two use `end`. The relay and Apple receive only the opaque
address, timing and lifecycle metadata, and `content-state: {"sealed": state}`. The
widget extension authenticates and decrypts the state on the device, including its
host binding. Final activities remain for five minutes before dismissal.

`p` is an index into the app's project colors, and absent outside projects. Only the phone knows
these colors, so the registration brings them: `tint` for its chat, and `tints`, an object from
each project folder to its color.

`tints`, even when empty, also says that the app can show another chat in the same activity. When
the registered chat's turn ends and `session/list` has another main chat running, the host then
sends that chat's state as an `update` instead of the `end`, and moves the registration to it. A
chat that waits for an answer comes first, then the one updated last; the innermost project folder
around its `cwd` gives its color. `b` is when its turn started, if the host saw that. Without
`tints`, or with nothing else running, the activity ends with its chat.

`r`, `n`, `w` and `y` are present only while `waiting` for an approval, and name the chat's oldest
open request. `r` is the same id as in the approval alert and in the request DSH forwards,
so Allow and Deny on the activity answer exactly that request. When it is answered and
another is open, the host sends `waiting` again for the next one. `d` is how long the turn
took on the host's clock, sent once it is over if the host saw it start. Older apps ignore
these fields.

`w` is what the approval is about, in one line of at most 160 characters: the command, the files,
or else the arguments of the tool call. It is missing when the host did not see that call. `y` is
the reason, of at most 200, starting with the wider access it asks for. Both are only ever sent
encrypted. The request DSH forwards to the phone carries the same words in
`dshRemoteApprovalWhat` and `dshRemoteApprovalWhy`.

Tapping an activity opens `dshremote://chat?host=<host id>&chat=<chat id>`, with the chat it shows.
