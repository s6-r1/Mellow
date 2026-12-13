#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_PATH="$ROOT_DIR/Mellow.xcodeproj"
SCHEME="Mellow"
CONFIGURATION="Release"
APP_NAME="Mellow.app"
PKG_IDENTIFIER="sa.Mellow.pkg"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

DERIVED_DATA_DIR="$WORK_DIR/DerivedData"
PAYLOAD_DIR="$WORK_DIR/payload"
COMPONENT_PLIST="$WORK_DIR/component.plist"
COMPONENT_PKG="$WORK_DIR/MellowComponent.pkg"
RESOURCES_DIR="$WORK_DIR/resources"
DIST_XML="$WORK_DIR/distribution.xml"

echo "==> Building $SCHEME ($CONFIGURATION)..."
xcodebuild \
  -project "$PROJECT_PATH" \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -destination "platform=macOS" \
  -derivedDataPath "$DERIVED_DATA_DIR" \
  clean build | tail -n 20

BUILT_APP="$DERIVED_DATA_DIR/Build/Products/$CONFIGURATION/$APP_NAME"
if [[ ! -d "$BUILT_APP" ]]; then
  echo "Error: Built app not found at $BUILT_APP" >&2
  exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$BUILT_APP/Contents/Info.plist" 2>/dev/null || echo '1.0')"
BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$BUILT_APP/Contents/Info.plist" 2>/dev/null || echo '1')"

DIST_DIR="$ROOT_DIR/dist"
mkdir -p "$DIST_DIR"
OUTPUT_PKG="$DIST_DIR/Mellow-$VERSION.pkg"

echo "==> Preparing payload for Mellow $VERSION ($BUILD_NUMBER)..."
mkdir -p "$PAYLOAD_DIR/Applications"
ditto "$BUILT_APP" "$PAYLOAD_DIR/Applications/$APP_NAME"

pkgbuild --analyze --root "$PAYLOAD_DIR" "$COMPONENT_PLIST"
if /usr/libexec/PlistBuddy -c "Print :0:BundleIsRelocatable" "$COMPONENT_PLIST" >/dev/null 2>&1; then
  /usr/libexec/PlistBuddy -c "Set :0:BundleIsRelocatable false" "$COMPONENT_PLIST"
else
  /usr/libexec/PlistBuddy -c "Add :0:BundleIsRelocatable bool false" "$COMPONENT_PLIST"
fi

echo "==> Building component package..."
pkgbuild \
  --root "$PAYLOAD_DIR" \
  --component-plist "$COMPONENT_PLIST" \
  --identifier "$PKG_IDENTIFIER" \
  --version "$VERSION" \
  --install-location "/" \
  "$COMPONENT_PKG"

mkdir -p "$RESOURCES_DIR"
cat > "$RESOURCES_DIR/welcome.html" <<EOF
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; font-size: 13px; line-height: 1.5; color: #222; }
    h1 { font-size: 18px; margin-bottom: 8px; }
    p { margin: 8px 0; }
  </style>
</head>
<body>
  <h1>Welcome to Mellow</h1>
  <p>This installer will install <strong>Mellow ($VERSION)</strong> into your <code>/Applications</code> folder.</p>
  <p>Mellow is a native macOS Moodle client built with SwiftUI and Liquid Glass, supporting QR code onboarding, university SSO, offline course caching, PDF previews, and embedded YouTube playback.</p>
</body>
</html>
EOF

cat > "$RESOURCES_DIR/conclusion.html" <<EOF
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; font-size: 13px; line-height: 1.5; color: #222; }
    h1 { font-size: 18px; margin-bottom: 8px; }
    p { margin: 8px 0; }
  </style>
</head>
<body>
  <h1>Mellow Is Ready</h1>
  <p><strong>Mellow.app</strong> has been installed in <code>/Applications</code>.</p>
  <p>You can open Mellow from Spotlight or your Applications folder.</p>
</body>
</html>
EOF

cat > "$DIST_XML" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
  <title>Mellow</title>
  <welcome file="welcome.html" mime-type="text/html"/>
  <conclusion file="conclusion.html" mime-type="text/html"/>
  <options customize="never" require-scripts="false" hostArchitectures="arm64"/>
  <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
  <choices-outline>
    <line choice="default">
      <line choice="$PKG_IDENTIFIER"/>
    </line>
  </choices-outline>
  <choice id="default"/>
  <choice id="$PKG_IDENTIFIER" visible="false">
    <pkg-ref id="$PKG_IDENTIFIER"/>
  </choice>
  <pkg-ref id="$PKG_IDENTIFIER" version="$VERSION" onConclusion="none">MellowComponent.pkg</pkg-ref>
</installer-gui-script>
EOF

echo "==> Building installer package: $OUTPUT_PKG"
productbuild \
  --distribution "$DIST_XML" \
  --resources "$RESOURCES_DIR" \
  --package-path "$WORK_DIR" \
  "$OUTPUT_PKG"

echo "==> Done: $OUTPUT_PKG"
ls -lh "$OUTPUT_PKG"
