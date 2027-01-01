# Release scripts

`release.sh` packages the plug-in, archives the iOS app, and writes the unsigned
sideload IPA without a relay URL or notification extension. With `--upload`, it
also exports and uploads the signed build to TestFlight.

The release script requires macOS and Xcode. The plug-in alone can be tested and
packed on macOS or Windows with the commands in the root README's Building section.

App and plug-in versions are independent: bump only the component being changed,
and increment the iOS build number for every TestFlight upload. Use `app-v<version>`
and `plugin-v<version>` tags for their respective GitHub releases. Each app release
can include the current plug-in package for a one-stop install, even when their
version numbers differ.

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
