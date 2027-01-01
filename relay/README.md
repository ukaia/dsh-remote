# DSH Remote push relay

A small Cloudflare Worker that passes encrypted alerts and Live Activity updates
from a paired computer to Apple's push service, so the app can tell you when a
chat needs you and keep its Live Activity current.

It holds the app's push key, which cannot ship in a public plug-in. It keeps no
logs and no list of devices:

- A device sends its push token to `/v1/register` and gets back a sealed
  address that only the relay can open. The host computer keeps the address.
- The host posts an alert to `/v1/push`. The text is encrypted with a key that only
  that computer and iPhone have, so the relay and Apple cannot read it. The app's
  notification extension decrypts it on the device.
- The host posts a Live Activity state to `/v1/activity` as
  `{address, state, event, timestamp}`: `address` from `/v1/register`, `state` the
  encrypted ActivityKit content state as base64 (at most 3200 characters),
  `event` either `update` or `end`, and `timestamp` an integer in Unix seconds.
  The relay sends it to the token inside `address` with
  `apns-push-type: liveactivity`, topic
  `<bundle-id>.push-type.liveactivity`, priority 10, and a five-minute
  expiration. The payload is only `aps` with `timestamp`, `event`, and
  `content-state: {sealed: state}`; an `end` also carries `dismissal-date` 300
  seconds after `timestamp`. No plaintext title, chat, or host is sent, and no
  alert is shown.

Both push endpoints validate the payload before opening the address,
rate-limit pushes per address, and return `410` when Apple reports the token as
unregistered or invalid for the topic.

Running your own needs an Apple push key for your own build of the app:

```sh
npm install && npm test
npx wrangler deploy
npx wrangler secret put APNS_KEY       # contents of the .p8 file
npx wrangler secret put APNS_KEY_ID
npx wrangler secret put APNS_TEAM_ID
npx wrangler secret put APNS_TOPIC     # your bundle id
openssl rand -base64 32 | npx wrangler secret put ADDRESS_KEY
```

Then set `relay` in the plug-in's configuration to your Worker's address.
