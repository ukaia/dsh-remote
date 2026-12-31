# dsh-remote-bridge

A DeepSeek Harness (DSH) plug-in that lets the DSH Remote app for iPhone and
iPad connect to DSH over a private, encrypted connection.

```sh
dsh plugin --profile desktop add ./dsh-remote-bridge-1.0.3.tgz
```

Restart DSH, open **Settings > iPhone Remote**, and scan the code with the app.
The code works once and expires after 5 minutes.

A paired device has full control over DSH. Remove devices on the same page.

## Options

Set these for the id `remote-bridge` in your profile's `cordis.patch.yml`:

| Option | Default | Meaning |
| --- | --- | --- |
| `port` | `7878` | TCP port to listen on |
| `host` | `0.0.0.0` | Address to listen on. Use a VPN address to accept only that network |

Unofficial. Not made or endorsed by DeepSeek. MIT license.
