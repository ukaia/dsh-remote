# Release scripts

`release.sh` packages the plug-in, archives the iOS app, and writes the unsigned
sideload IPA without a relay URL or notification extension. With `--upload`, it
also exports and uploads the signed build to TestFlight.

Prerequisites:

- Xcode 27, XcodeGen, Node 22.19 or later, and the plug-in's installed npm dependencies.
- `ios/Config/Local.xcconfig` with `DEVELOPMENT_TEAM` and `APP_BUNDLE_ID`.
- For `--upload`, set `ASC_KEY_ID` to the App Store Connect API key id. The key is
  read from `~/.appstoreconnect/private_keys/AuthKey_<id>.p8`, or from
  `ASC_KEY_PATH`. Set `ASC_ISSUER_ID`, or keep the issuer id in
  `~/.appstoreconnect/issuer_id`.

```sh
scripts/release.sh            # plug-in package and unsigned IPA
scripts/release.sh --upload   # also export and upload to TestFlight
```

Build products stay in the ignored `ios/build/release/` and
`ios/DerivedData/release/` directories. The script does not print credentials or
write them into the release artifacts.
