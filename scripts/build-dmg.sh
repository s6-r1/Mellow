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
BG_1X="$WORK_DIR/bg_1x.png"
BG_2X="$WORK_DIR/bg_2x.png"
BG_TIFF="$BG_DIR/background.tiff"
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

echo "==> Generating Retina DMG background for Mellow $VERSION ($BUILD_NUMBER)..."
cat > "$GEN_SWIFT" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 4 else {
    fputs("Usage: generate_bg <version> <out_1x_png> <out_2x_png>\n", stderr)
    exit(1)
}

let version = CommandLine.arguments[1]
let out1xPath = CommandLine.arguments[2]
let out2xPath = CommandLine.arguments[3]

let width: CGFloat = 660
let height: CGFloat = 400

func renderBackground(scale: CGFloat, to path: String) throws {
    let pixelWidth = Int(width * scale)
    let pixelHeight = Int(height * scale)

    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelWidth,
        pixelsHigh: pixelHeight,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "DMGBG", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
    }
    rep.size = NSSize(width: width, height: height)

    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        throw NSError(domain: "DMGBG", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create context"])
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    ctx.scaleBy(x: scale, y: scale)

    // Flip to top-down coordinates matching Finder icon placement (width x height)
    ctx.translateBy(x: 0, y: height)
    ctx.scaleBy(x: 1, y: -1)

    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    let cs = CGColorSpaceCreateDeviceRGB()

    // Base soft gradient background
    let bgColors = [
        NSColor(calibratedRed: 0.968, green: 0.972, blue: 0.992, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.945, green: 0.953, blue: 0.988, alpha: 1.0).cgColor
    ] as CFArray
    if let bgGradient = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0, 1]) {
        ctx.drawLinearGradient(bgGradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: width, y: height), options: [])
    }

    // Subtle Mellow brand ambient glow (purple top-left, blue bottom-right)
    let purpleGlow = [
        NSColor(calibratedRed: 0.58, green: 0.13, blue: 0.57, alpha: 0.11).cgColor,
        NSColor(calibratedRed: 0.58, green: 0.13, blue: 0.57, alpha: 0.0).cgColor
    ] as CFArray
    if let g1 = CGGradient(colorsSpace: cs, colors: purpleGlow, locations: [0, 1]) {
        ctx.drawRadialGradient(g1, startCenter: CGPoint(x: 90, y: 40), startRadius: 0, endCenter: CGPoint(x: 90, y: 40), endRadius: 280, options: [])
    }

    let blueGlow = [
        NSColor(calibratedRed: 0.02, green: 0.20, blue: 1.0, alpha: 0.10).cgColor,
        NSColor(calibratedRed: 0.02, green: 0.20, blue: 1.0, alpha: 0.0).cgColor
    ] as CFArray
    if let g2 = CGGradient(colorsSpace: cs, colors: blueGlow, locations: [0, 1]) {
        ctx.drawRadialGradient(g2, startCenter: CGPoint(x: 570, y: 360), startRadius: 0, endCenter: CGPoint(x: 570, y: 360), endRadius: 300, options: [])
    }

    // Soft glass card behind the icon drop zone
    let cardRect = CGRect(x: 54, y: 88, width: 552, height: 224)
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 24, cornerHeight: 24, transform: nil)
    ctx.saveGState()
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.72).cgColor)
    ctx.addPath(cardPath)
    ctx.fillPath()
    ctx.setStrokeColor(NSColor(calibratedRed: 0.35, green: 0.36, blue: 0.55, alpha: 0.12).cgColor)
    ctx.setLineWidth(1.0)
    ctx.addPath(cardPath)
    ctx.strokePath()
    ctx.restoreGState()

    // Subtle dashed target frame around Applications icon area (x=480, y=190)
    let targetRect = CGRect(x: 416, y: 118, width: 128, height: 128)
    let targetPath = CGPath(roundedRect: targetRect, cornerWidth: 22, cornerHeight: 22, transform: nil)
    ctx.saveGState()
    ctx.setStrokeColor(NSColor(calibratedRed: 0.22, green: 0.26, blue: 0.72, alpha: 0.18).cgColor)
    ctx.setLineWidth(1.5)
    ctx.setLineDash(phase: 0, lengths: [5, 5])
    ctx.addPath(targetPath)
    ctx.strokePath()
    ctx.restoreGState()

    // Prominent gradient arrow from Mellow (left) -> Applications (right)
    let arrowStartX: CGFloat = 272
    let arrowEndX: CGFloat = 388
    let arrowY: CGFloat = 186
    let shaftHalf: CGFloat = 7.5
    let headLength: CGFloat = 28
    let headHalf: CGFloat = 22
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
    ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 10, color: NSColor(calibratedRed: 0.25, green: 0.18, blue: 0.65, alpha: 0.24).cgColor)
    ctx.beginPath()
    ctx.addPath(arrowPath)
    ctx.clip()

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

    // Draw top & bottom typography in standard AppKit unflipped coordinates via text matrix or flip back
    ctx.saveGState()
    // Unflip for NSString drawing
    ctx.translateBy(x: 0, y: height)
    ctx.scaleBy(x: 1, y: -1)

    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center

    let titleAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 21, weight: .bold),
        .foregroundColor: NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.18, alpha: 1.0),
        .paragraphStyle: paragraph
    ]
    let title = "Install Mellow" as NSString
    title.draw(in: CGRect(x: 0, y: height - 56, width: width, height: 28), withAttributes: titleAttrs)

    let subtitleAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
        .foregroundColor: NSColor(calibratedRed: 0.36, green: 0.38, blue: 0.48, alpha: 1.0),
        .paragraphStyle: paragraph
    ]
    let subtitle = "Version \(version) • Native macOS Moodle Client" as NSString
    subtitle.draw(in: CGRect(x: 0, y: height - 78, width: width, height: 20), withAttributes: subtitleAttrs)

    let instructionAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 13.5, weight: .medium),
        .foregroundColor: NSColor(calibratedRed: 0.24, green: 0.26, blue: 0.36, alpha: 1.0),
        .paragraphStyle: paragraph
    ]
    let instruction = "Drag Mellow to the Applications folder to install" as NSString
    instruction.draw(in: CGRect(x: 0, y: 42, width: width, height: 24), withAttributes: instructionAttrs)

    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "DMGBG", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try pngData.write(to: URL(fileURLWithPath: path))
}

try renderBackground(scale: 1.0, to: out1xPath)
try renderBackground(scale: 2.0, to: out2xPath)
SWIFT

swift "$GEN_SWIFT" "$VERSION" "$BG_1X" "$BG_2X"

mkdir -p "$STAGING_DIR" "$BG_DIR"
tiffutil -cathidpicheck "$BG_1X" "$BG_2X" -out "$BG_TIFF"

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

sleep 1

osascript <<EOF
tell application "Finder"
  tell disk "$VOL_NAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set pathbar visible of container window to false
    set the bounds of container window to {180, 120, 840, 548}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 112
    set text size of viewOptions to 13
    set background picture of viewOptions to file ".background:background.tiff"
    set position of item "$APP_NAME" of container window to {180, 186}
    set position of item "Applications" of container window to {480, 186}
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
