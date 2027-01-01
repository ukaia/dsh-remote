#!/bin/bash
# Build the DSH Remote release artifacts. Optionally upload the signed app to TestFlight.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IOS="$ROOT/ios"
WORK="$IOS/build/release"
DERIVED="$IOS/DerivedData/release"
PUBLIC_BUNDLE_ID="io.github.ukaia.dshremote"

if [[ "${1:-}" != "" && "${1:-}" != "--upload" ]]; then
    echo "Usage: scripts/release.sh [--upload]" >&2
    exit 2
fi

# Before anything is deleted: a second release would remove the first one's files.
source "$ROOT/scripts/build-lock.sh"
hold_build_lock "$ROOT/scripts/release.sh" "$@"

# Only ever replace this exact ignored build directory.
if [[ "$WORK" != "$IOS/build/release" ]]; then
    echo "Refusing to replace an unexpected release directory." >&2
    exit 2
fi
rm -rf "$WORK"
mkdir -p "$WORK" "$DERIVED"

cd "$IOS"
xcodegen generate
TEAM=$(sed -n 's/^DEVELOPMENT_TEAM *= *//p' Config/Local.xcconfig | tr -d ' ')
APP=$(sed -n 's/^APP_BUNDLE_ID *= *//p' Config/Local.xcconfig | tr -d ' ')
if [[ ! "$TEAM" =~ ^[A-Z0-9]+$ || ! "$APP" =~ ^[A-Za-z0-9.-]+$ ]]; then
    echo "Config/Local.xcconfig must supply DEVELOPMENT_TEAM and APP_BUNDLE_ID." >&2
    exit 2
fi

(cd "$ROOT/plugin" && npm run package)

# Homebrew's rsync breaks xcodebuild's export copy, so use the system toolchain.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

xcodebuild archive -project DSHRemote.xcodeproj -scheme DSHRemote \
    -destination 'generic/platform=iOS' \
    -archivePath "$WORK/DSHRemote.xcarchive" -derivedDataPath "$DERIVED/signed" \
    CODE_SIGNING_ALLOWED=NO AppIdentifierPrefix="$TEAM." > "$WORK/archive.log" 2>&1
grep -E 'error:|ARCHIVE' "$WORK/archive.log" || true

# The archive is unsigned; attach the entitlements that the signed export preserves.
printf '%s' '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>keychain-access-groups</key><array>' > "$WORK/ext.entitlements"
printf '<string>%s.%s.push</string>' "$TEAM" "$APP" >> "$WORK/ext.entitlements"
printf '%s' '</array></dict></plist>' >> "$WORK/ext.entitlements"
printf '%s' '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>aps-environment</key><string>production</string><key>keychain-access-groups</key><array>' > "$WORK/app.entitlements"
printf '<string>%s.%s</string><string>%s.%s.push</string>' "$TEAM" "$APP" "$TEAM" "$APP" >> "$WORK/app.entitlements"
printf '%s' '</array></dict></plist>' >> "$WORK/app.entitlements"
APP_PATH="$WORK/DSHRemote.xcarchive/Products/Applications/DSH Remote.app"
for EXT in DSHRemoteNotifications DSHRemoteLiveActivities; do
    codesign -f -s - --entitlements "$WORK/ext.entitlements" "$APP_PATH/PlugIns/$EXT.appex"
done
codesign -f -s - --entitlements "$WORK/app.entitlements" "$APP_PATH"

if [[ "${1:-}" == "--upload" ]]; then
    : "${ASC_KEY_ID:?Set ASC_KEY_ID to the App Store Connect API key id.}"
    KEY_PATH="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8}"
    if [[ ! -f "$KEY_PATH" ]]; then
        echo "Set ASC_KEY_PATH to the App Store Connect API key file." >&2
        exit 2
    fi
    if [[ -n "${ASC_ISSUER_ID:-}" ]]; then
        ISSUER="$ASC_ISSUER_ID"
    elif [[ -f "$HOME/.appstoreconnect/issuer_id" ]]; then
        ISSUER=$(tr -d '[:space:]' < "$HOME/.appstoreconnect/issuer_id")
    else
        echo "Set ASC_ISSUER_ID or provide ~/.appstoreconnect/issuer_id." >&2
        exit 2
    fi
    cat > "$WORK/upload.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>destination</key><string>upload</string>
<key>manageAppVersionAndBuildNumber</key><false/>
<key>method</key><string>app-store-connect</string>
<key>signingStyle</key><string>automatic</string>
<key>teamID</key><string>$TEAM</string>
<key>uploadSymbols</key><true/>
</dict></plist>
PLIST
    xcodebuild -exportArchive -archivePath "$WORK/DSHRemote.xcarchive" \
        -exportPath "$WORK/store" -exportOptionsPlist "$WORK/upload.plist" \
        -allowProvisioningUpdates -authenticationKeyPath "$KEY_PATH" \
        -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ISSUER" \
        > "$WORK/export.log" 2>&1
    sed "s/$ASC_KEY_ID/<key>/g" "$WORK/export.log" | grep -E 'error:|EXPORT|Upload succeeded' || true
fi

# The public sideload package has no relay URL and no extensions, which only work with pushes.
UNSIGNED="$WORK/unsigned"
mkdir -p "$UNSIGNED/Payload"
xcodebuild archive -project DSHRemote.xcodeproj -scheme DSHRemote \
    -destination 'generic/platform=iOS' \
    -archivePath "$UNSIGNED/DSHRemote.xcarchive" -derivedDataPath "$DERIVED/public" \
    CODE_SIGNING_ALLOWED=NO APP_BUNDLE_ID="$PUBLIC_BUNDLE_ID" PUSH_RELAY_URL= \
    AppIdentifierPrefix= DEVELOPMENT_TEAM= > "$WORK/public-archive.log" 2>&1
grep -E 'error:|ARCHIVE' "$WORK/public-archive.log" || true
cp -R "$UNSIGNED/DSHRemote.xcarchive/Products/Applications/DSH Remote.app" "$UNSIGNED/Payload/"
rm -rf "$UNSIGNED/Payload/DSH Remote.app/PlugIns"
xattr -cr "$UNSIGNED/Payload"
(cd "$UNSIGNED" && zip -qryX DSH-Remote-unsigned.ipa Payload)
printf 'Unsigned app: %s\n' "$UNSIGNED/DSH-Remote-unsigned.ipa"
printf 'Plug-in packages are in %s\n' "$ROOT/plugin"
