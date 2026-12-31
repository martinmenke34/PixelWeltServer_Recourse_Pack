#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT="$ROOT_DIR/RCB_EV10K_iOS.xcodeproj"
SCHEME="RCBDiagnose"
BUILD_DIR="$ROOT_DIR/build"
DERIVED_DATA="$BUILD_DIR/DerivedData"
APP_PATH="$DERIVED_DATA/Build/Products/Release-iphoneos/RCBDiagnose.app"
IPA_PATH="$BUILD_DIR/RCBDiagnose-unsigned.ipa"

cd "$ROOT_DIR"

if [[ ! -d "$PROJECT" ]]; then
  echo "ERROR: Xcode project not found: $PROJECT" >&2
  exit 2
fi

mkdir -p "$BUILD_DIR"
rm -rf "$DERIVED_DATA" "$BUILD_DIR/ipa" "$IPA_PATH"

xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build 2>&1 | tee "$BUILD_DIR/xcodebuild.log"

# Do not create an IPA unless Xcode really produced a complete .app bundle.
if [[ ! -d "$APP_PATH" ]]; then
  echo "ERROR: Xcode did not create $APP_PATH. No IPA was packaged." >&2
  exit 3
fi

APP_INFO="$APP_PATH/Info.plist"
if [[ ! -f "$APP_INFO" ]]; then
  echo "ERROR: App bundle has no Info.plist. No IPA was packaged." >&2
  exit 4
fi

BUNDLE_TYPE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundlePackageType' "$APP_INFO")"
EXECUTABLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP_INFO")"
if [[ "$BUNDLE_TYPE" != "APPL" || -z "$EXECUTABLE" || ! -f "$APP_PATH/$EXECUTABLE" ]]; then
  echo "ERROR: The built app bundle is incomplete (package type or executable missing)." >&2
  exit 5
fi

# An unsigned IPA is intended to be signed by AltStore/SideStore on the user's own device.
mkdir -p "$BUILD_DIR/ipa/Payload"
/usr/bin/ditto "$APP_PATH" "$BUILD_DIR/ipa/Payload/RCBDiagnose.app"

cd "$BUILD_DIR/ipa"
/usr/bin/zip -qry "$IPA_PATH" Payload

# Validate the actual ZIP root. This prevents the previous empty Payload/ artifact.
ZIP_LIST="$BUILD_DIR/ipa_contents.txt"
/usr/bin/unzip -Z1 "$IPA_PATH" > "$ZIP_LIST"
if ! grep -Fxq 'Payload/RCBDiagnose.app/Info.plist' "$ZIP_LIST"; then
  echo "ERROR: IPA is missing Payload/RCBDiagnose.app/Info.plist." >&2
  exit 6
fi
if ! grep -Fxq "Payload/RCBDiagnose.app/$EXECUTABLE" "$ZIP_LIST"; then
  echo "ERROR: IPA is missing the app executable under Payload/RCBDiagnose.app." >&2
  exit 7
fi

printf '\nIPA created and validated: %s\n' "$IPA_PATH"
printf 'App bundle: Payload/RCBDiagnose.app\n'
printf 'Executable: %s\n' "$EXECUTABLE"
