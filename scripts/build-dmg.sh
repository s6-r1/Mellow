#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_PATH="$ROOT_DIR/Mellow.xcodeproj"
SCHEME="Mellow"
CONFIGURATION="Release"
APP_NAME="Mellow.app"

WORK_DIR="$(mktemp -d)"
MOUNT_DIR=""

cleanup() {
  if [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
    hdiutil detach "$MOUNT_DIR" -quiet -force >/dev/null 2>&1 || true
  fi
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

DERIVED_DATA_DIR="$WORK_DIR/DerivedData"
STAGING_DIR="$WORK_DIR/staging"
BG_DIR="$STAGING_DIR/.background"
GEN_SWIFT="$WORK_DIR/generate_bg.swift"
BG_PNG="$BG_DIR/background.png"
RW_DMG="$WORK_DIR/Mellow-rw.dmg"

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

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$BUILT_APP/Contents/Info.plist" 2>/dev/null || echo '1.0.1')"
BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$BUILT_APP/Contents/Info.plist" 2>/dev/null || echo '2')"
VOL_NAME="Mellow $VERSION"

DIST_DIR="$ROOT_DIR/dist"
mkdir -p "$DIST_DIR"
FINAL_DMG="$DIST_DIR/Mellow-$VERSION.dmg"
rm -f "$FINAL_DMG"

echo "==> Generating DMG arrow background (640x360) for Mellow $VERSION ($BUILD_NUMBER)..."
cat > "$GEN_SWIFT" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: generate_bg <out_png>\n", stderr)
    exit(1)
}

let outPath = CommandLine.arguments[1]
let width = 640
let height = 360

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: width,
    pixelsHigh: height,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fputs("Failed to allocate bitmap\n", stderr)
    exit(1)
}
rep.size = NSSize(width: width, height: height)

guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
    fputs("Failed to create graphics context\n", stderr)
    exit(1)
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = nsCtx
let ctx = nsCtx.cgContext
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

// Flip to top-down coordinates matching Finder icon placement (640x360)
ctx.translateBy(x: 0, y: CGFloat(height))
ctx.scaleBy(x: 1, y: -1)

// Clean white background
ctx.setFillColor(NSColor.white.cgColor)
ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

// Arrow only, centered horizontally between Mellow (x=175) and Applications (x=465) at y=165
let arrowStartX: CGFloat = 268
let arrowEndX: CGFloat = 372
let arrowY: CGFloat = 165
let shaftHalf: CGFloat = 7
let headLength: CGFloat = 26
let headHalf: CGFloat = 20
let shaftEndX = arrowEndX - headLength

let arrowPath = CGMutablePath()
arrowPath.move(to: CGPoint(x: arrowStartX, y: arrowY - shaftHalf))
arrowPath.addLine(to: CGPoint(x: shaftEndX, y: arrowY - shaftHalf))
arrowPath.addLine(to: CGPoint(x: shaftEndX, y: arrowY - headHalf))
arrowPath.addLine(to: CGPoint(x: arrowEndX, y: arrowY))
arrowPath.addLine(to: CGPoint(x: shaftEndX, y: arrowY + headHalf))
arrowPath.addLine(to: CGPoint(x: shaftEndX, y: arrowY + shaftHalf))
arrowPath.addLine(to: CGPoint(x: arrowStartX, y: arrowY + shaftHalf))
arrowPath.closeSubpath()

ctx.saveGState()
ctx.beginPath()
ctx.addPath(arrowPath)
ctx.clip()

let cs = CGColorSpaceCreateDeviceRGB()
let arrowColors = [
    NSColor(calibratedRed: 0.56, green: 0.14, blue: 0.62, alpha: 1.0).cgColor,
    NSColor(calibratedRed: 0.08, green: 0.26, blue: 0.96, alpha: 1.0).cgColor
] as CFArray
if let arrowGrad = CGGradient(colorsSpace: cs, colors: arrowColors, locations: [0, 1]) {
    ctx.drawLinearGradient(
        arrowGrad,
        start: CGPoint(x: arrowStartX, y: arrowY),
        end: CGPoint(x: arrowEndX, y: arrowY),
        options: []
    )
}
ctx.restoreGState()

NSGraphicsContext.restoreGraphicsState()

guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try pngData.write(to: URL(fileURLWithPath: outPath))
SWIFT

mkdir -p "$STAGING_DIR" "$BG_DIR"
swift "$GEN_SWIFT" "$BG_PNG"

echo "==> Staging Mellow.app and Applications symlink..."
ditto "$BUILT_APP" "$STAGING_DIR/$APP_NAME"
ln -s /Applications "$STAGING_DIR/Applications"

ICON_SRC="$BUILT_APP/Contents/Resources/AppIcon.icns"
if [[ -f "$ICON_SRC" ]]; then
  cp "$ICON_SRC" "$STAGING_DIR/.VolumeIcon.icns"
fi

echo "==> Creating temporary read-write disk image..."
hdiutil create \
  -srcfolder "$STAGING_DIR" \
  -volname "$VOL_NAME" \
  -fs HFS+ \
  -fsargs "-c c=64,a=16,e=16" \
  -format UDRW \
  -size 120m \
  "$RW_DMG"

echo "==> Mounting disk image to configure Finder layout..."
ATTACH_OUTPUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
MOUNT_DIR="$(echo "$ATTACH_OUTPUT" | awk -F'\t' '/\/Volumes\// {print $NF; exit}')"
if [[ -z "$MOUNT_DIR" || ! -d "$MOUNT_DIR" ]]; then
  echo "Error: Failed to locate mounted volume in hdiutil output:" >&2
  echo "$ATTACH_OUTPUT" >&2
  exit 1
fi

if [[ -f "$MOUNT_DIR/.VolumeIcon.icns" ]]; then
  xcrun SetFile -a C "$MOUNT_DIR" || true
  xcrun SetFile -a V "$MOUNT_DIR/.VolumeIcon.icns" || true
fi
if [[ -d "$MOUNT_DIR/.background" ]]; then
  xcrun SetFile -a V "$MOUNT_DIR/.background" || true
fi

MOUNT_URL="$(python3 -c 'import urllib.parse, sys; print("file://" + urllib.parse.quote(sys.argv[1]) + "/")' "$MOUNT_DIR")"
sleep 1

osascript <<EOF
tell application "Finder"
  set targetDisk to missing value
  repeat with d in (get every disk)
    try
      if (URL of d) is "$MOUNT_URL" then
        set targetDisk to d
        exit repeat
      end if
    end try
  end repeat
  if targetDisk is missing value then
    set targetDisk to disk "$VOL_NAME"
  end if

  tell targetDisk
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set pathbar visible of container window to false
    set the bounds of container window to {180, 120, 820, 508}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 112
    set text size of viewOptions to 13
    set background picture of viewOptions to file ".background:background.png"
    set position of item "$APP_NAME" of container window to {175, 165}
    set position of item "Applications" of container window to {465, 165}
    close
    open
    update without registering applications
    delay 2
  end tell
end tell
EOF

sync
sleep 1

echo "==> Detaching temporary disk image..."
hdiutil detach "$MOUNT_DIR" -quiet || hdiutil detach "$MOUNT_DIR" -force -quiet
MOUNT_DIR=""

echo "==> Converting to compressed read-only DMG: $FINAL_DMG"
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$FINAL_DMG"

echo "==> Verifying DMG..."
hdiutil verify "$FINAL_DMG"

echo "==> Done: $FINAL_DMG"
ls -lh "$FINAL_DMG"
