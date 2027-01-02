# dsh-remote-bridge

A DeepSeek Harness (DSH) plug-in that lets the DSH Remote app for iPhone and
iPad connect to DSH on macOS, Windows or Linux over a private, encrypted connection.

```sh
dsh plugin --profile desktop add ./dsh-remote-bridge-1.5.0.tgz
```

Restart DSH, open **Settings > iPhone Remote**, and scan the code with the app.
The code works once and expires after 5 minutes.

Allow incoming connections when macOS asks. On Windows, allow DSH through
Windows Defender Firewall on private networks only if it asks. On Linux, allow TCP
port 7878 from your own network if there is a firewall.

On a server without a screen, use `--profile web` instead and run
`dsh web --no-open --port 13900`. Open the address it prints through
`ssh -L 13900:127.0.0.1:13900 you@your-server`. In Docker, use `--network host` and
keep `DSH_HOME` on a volume.

A paired device has full control over DSH. Remove devices on the same page.

## Options

Set these for the id `remote-bridge` in your profile's `cordis.patch.yml`:

| Option | Default | Meaning |
| --- | --- | --- |
| `port` | `7878` | TCP port to listen on |
| `host` | `0.0.0.0` | Address to listen on. Use a VPN address to accept only that network |

Unofficial. Not made or endorsed by DeepSeek. MIT license.
