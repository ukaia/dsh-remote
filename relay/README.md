# DSH Remote push relay

A small Cloudflare Worker that passes encrypted alerts from a paired computer to
Apple's push service, so the app can tell you when a chat needs you.

It holds the app's push key, which cannot ship in a public plug-in. It keeps no
logs and no list of devices:

- A device sends its push token to `/v1/register` and gets back a sealed
  address that only the relay can open. The host computer keeps the address.
- The host posts an alert to `/v1/push`. The text is encrypted with a key that only
  that computer and iPhone have, so the relay and Apple cannot read it. The app's
  notification extension decrypts it on the device.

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
