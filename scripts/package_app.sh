#!/bin/bash
set -euo pipefail

usage() {
    echo "Usage: $0 [destination-directory]"
    echo "Package macos/.build/release into PulseKey.app (default: /Applications)."
}

if [[ "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi
if (( $# > 1 )); then
    usage >&2
    exit 2
fi

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
release="$repo/macos/.build/release"
destination_dir="$(cd "${1:-/Applications}" && pwd -P)"
destination="$destination_dir/PulseKey.app"

check_destination() {
    local pid executable
    for pid in $(/usr/bin/pgrep -x PulseKeyApp || true); do
        executable="$(/bin/ps -p "$pid" -o comm= || true)"
        if [[ "$destination" == /Applications/PulseKey.app ||
              "$executable" == "$destination/Contents/MacOS/PulseKeyApp" ]]; then
            echo "PulseKeyApp is running (PID $pid). Packaging left $destination untouched." >&2
            exit 1
        fi
    done
    if [[ -e "$destination" || -L "$destination" ]]; then
        if [[ -L "$destination" ]] ||
           [[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$destination/Contents/Info.plist" 2>/dev/null || true)" != com.pulsekey.app ]]; then
            echo "Refusing to replace an unexpected bundle at $destination" >&2
            exit 1
        fi
    fi
}

check_destination
if [[ ! -x "$release/PulseKeyApp" ]]; then
    echo "Missing release executable. Run: swift build -c release --package-path macos" >&2
    exit 1
fi

# Stage on the destination volume so the fully signed bundle can be installed atomically.
build_dir="$(mktemp -d "$destination_dir/.pulsekey-package.XXXXXX")"
trap 'rm -rf -- "$build_dir"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

app="$build_dir/PulseKey.app"
iconset="$build_dir/AppIcon.iconset"
master="$iconset/icon_512x512@2x.png"
mkdir -p "$iconset" "$app/Contents/MacOS" "$app/Contents/Resources"

cat > "$build_dir/Artwork.swift" <<'SWIFT'
import AppKit
import Darwin

if CommandLine.arguments[1] == "install" {
    let source = CommandLine.arguments[2]
    let destination = CommandLine.arguments[3]
    let mode = FileManager.default.fileExists(atPath: destination) ? RENAME_SWAP : RENAME_EXCL
    guard renamex_np(source, destination, UInt32(mode)) == 0 else {
        perror("Installing PulseKey.app")
        exit(EXIT_FAILURE)
    }
    exit(EXIT_SUCCESS)
}

let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
context.translateBy(x: 0, y: CGFloat(size))
context.scaleBy(x: 1, y: -1)
context.setLineCap(.round)
context.setLineJoin(.round)

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func outline(_ start: CGPoint, _ draw: (CGMutablePath) -> Void) -> CGPath {
    let path = CGMutablePath()
    path.move(to: start)
    draw(path)
    path.closeSubpath()
    return path
}

func fill(_ path: CGPath, _ pigment: CGColor) {
    context.addPath(path)
    context.setFillColor(pigment)
    context.fillPath()
}

func stroke(_ path: CGPath, _ pigment: CGColor, _ width: CGFloat) {
    context.addPath(path)
    context.setStrokeColor(pigment)
    context.setLineWidth(width)
    context.strokePath()
}

func gradient(_ path: CGPath, _ colors: [CGColor], from top: CGFloat, to bottom: CGFloat, across: CGFloat = 0) {
    context.saveGState()
    context.addPath(path)
    context.clip()
    let blend = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
    context.drawLinearGradient(blend, start: CGPoint(x: 0, y: top), end: CGPoint(x: across, y: bottom), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
}

func line(_ start: CGPoint, _ end: CGPoint) -> CGPath {
    let path = CGMutablePath()
    path.move(to: start)
    path.addLine(to: end)
    return path
}

func roundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func disc(x: CGFloat, y: CGFloat, radius: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius), transform: nil)
}

let bakelite = color(0x3b2b20)
let chassis = color(0x2c2018)
let shadow = color(0x16100c)
let puttyLight = color(0xd5ccb9)
let putty = color(0xc9bea8)
let orange = color(0xe85d1a)
let phosphor = color(0x87f4cf)

let shell = outline(CGPoint(x: 349, y: 92)) { path in
    path.addLine(to: CGPoint(x: 675, y: 92))
    path.addCurve(to: CGPoint(x: 926, y: 343), control1: CGPoint(x: 869, y: 92), control2: CGPoint(x: 926, y: 149))
    path.addLine(to: CGPoint(x: 926, y: 669))
    path.addCurve(to: CGPoint(x: 675, y: 920), control1: CGPoint(x: 926, y: 863), control2: CGPoint(x: 869, y: 920))
    path.addLine(to: CGPoint(x: 349, y: 920))
    path.addCurve(to: CGPoint(x: 98, y: 669), control1: CGPoint(x: 155, y: 920), control2: CGPoint(x: 98, y: 863))
    path.addLine(to: CGPoint(x: 98, y: 343))
    path.addCurve(to: CGPoint(x: 349, y: 92), control1: CGPoint(x: 98, y: 149), control2: CGPoint(x: 155, y: 92))
}
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -17), blur: 33, color: color(0x16100c, alpha: 0.54))
fill(shell, shadow)
context.restoreGState()
gradient(shell, [color(0x4e392c), bakelite, chassis, shadow], from: 92, to: 920, across: 160)
context.saveGState()
context.addPath(shell)
context.clip()
let rim = shell.copy(strokingWithWidth: 22, lineCap: .round, lineJoin: .round, miterLimit: 1)
gradient(rim, [color(0x81634b), color(0x513827), shadow], from: 92, to: 920, across: 210)
context.restoreGState()
stroke(shell, color(0x16100c, alpha: 0.86), 4)

let plate = roundedRect(CGRect(x: 145, y: 139, width: 734, height: 718), radius: 151)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -6), blur: 11, color: color(0x16100c, alpha: 0.7))
stroke(plate, shadow, 12)
context.restoreGState()
gradient(plate, [color(0xece0c8), color(0x5b4e40)], from: 139, to: 857)
let face = roundedRect(CGRect(x: 152, y: 146, width: 720, height: 704), radius: 144)
gradient(face, [puttyLight, putty, color(0xbfb195)], from: 146, to: 850, across: 160)

// The panel uses the console's fine, seeded metal grain.
context.saveGState()
context.addPath(face)
context.clip()
let grain = CGMutablePath()
var seed: UInt32 = 53
for y in stride(from: 150, to: 850, by: 5) {
    for x in stride(from: 152, to: 872, by: 7) {
        seed = seed &* 1_664_525 &+ 1_013_904_223
        let dx = Int((seed >> 24) & 3)
        let dy = Int((seed >> 16) & 3)
        let width = Int((seed >> 8) & 3) + 1
        grain.addRect(CGRect(x: x + dx, y: y + dy, width: width, height: 1))
    }
}
fill(grain, color(0x2a211a, alpha: 0.12))
context.restoreGState()

for x: CGFloat in [218, 806] {
    for y: CGFloat in [202, 800] {
        fill(disc(x: x, y: y + 2, radius: 16), color(0x5b4e40))
        gradient(disc(x: x, y: y, radius: 14),
                 [color(0xf9e9c7), color(0x96846a), color(0x675640)], from: y - 14, to: y + 14)
        stroke(line(CGPoint(x: x - 8, y: y + 4), CGPoint(x: x + 8, y: y - 4)), shadow, 3)
    }
}

let bezel = roundedRect(CGRect(x: 182, y: 231, width: 660, height: 412), radius: 96)
gradient(bezel, [color(0x987554), bakelite, chassis, shadow], from: 231, to: 643, across: 115)
stroke(bezel, color(0x2a211a), 5)
let recess = roundedRect(CGRect(x: 202, y: 251, width: 620, height: 372), radius: 80)
gradient(recess, [shadow, shadow, color(0x513827), color(0x674a36)], from: 251, to: 623)
let glass = roundedRect(CGRect(x: 221, y: 267, width: 582, height: 333), radius: 65)
fill(glass, color(0x000000))
context.saveGState()
context.addPath(glass)
context.clip()

let grid = CGMutablePath()
for x in stride(from: 256, through: 768, by: 64) {
    grid.move(to: CGPoint(x: x, y: 267))
    grid.addLine(to: CGPoint(x: x, y: 600))
}
for y in stride(from: 308, through: 596, by: 48) {
    grid.move(to: CGPoint(x: 221, y: y))
    grid.addLine(to: CGPoint(x: 803, y: y))
}
stroke(grid, color(0x28424a, alpha: 0.66), 1.5)

let ticks = CGMutablePath()
for x in stride(from: 240, through: 784, by: 16) {
    ticks.move(to: CGPoint(x: x, y: 447))
    ticks.addLine(to: CGPoint(x: x, y: 457))
}
for y in stride(from: 280, through: 584, by: 12) {
    ticks.move(to: CGPoint(x: 507, y: y))
    ticks.addLine(to: CGPoint(x: 517, y: y))
}
stroke(ticks, color(0x518c83, alpha: 0.55), 1.5)

let reflection = outline(CGPoint(x: 221, y: 267)) { path in
    path.addLine(to: CGPoint(x: 806, y: 267))
    path.addQuadCurve(to: CGPoint(x: 221, y: 389), control: CGPoint(x: 502, y: 295))
}
gradient(reflection, [color(0xe4efee, alpha: 0.13), color(0xe4efee, alpha: 0)], from: 267, to: 384)

let trace = CGMutablePath()
trace.move(to: CGPoint(x: 263, y: 452))
trace.addLine(to: CGPoint(x: 305, y: 452))
trace.addCurve(to: CGPoint(x: 385, y: 452), control1: CGPoint(x: 331, y: 452), control2: CGPoint(x: 340, y: 379))
trace.addLine(to: CGPoint(x: 407, y: 452))
trace.addLine(to: CGPoint(x: 429, y: 470))
trace.addLine(to: CGPoint(x: 465, y: 324))
trace.addLine(to: CGPoint(x: 510, y: 536))
trace.addQuadCurve(to: CGPoint(x: 551, y: 452), control: CGPoint(x: 535, y: 453))
trace.addLine(to: CGPoint(x: 575, y: 452))
trace.addCurve(to: CGPoint(x: 684, y: 452), control1: CGPoint(x: 608, y: 452), control2: CGPoint(x: 614, y: 347))
trace.addLine(to: CGPoint(x: 751, y: 452))
context.setShadow(offset: .zero, blur: 22, color: color(0x87f4cf, alpha: 0.8))
stroke(trace, color(0x87f4cf, alpha: 0.24), 25)
context.setShadow(offset: .zero, blur: 0, color: nil)
stroke(trace, phosphor, 19)
stroke(trace, color(0xe4efee), 7)
fill(disc(x: 751, y: 452, radius: 24), color(0x87f4cf, alpha: 0.26))
fill(disc(x: 751, y: 452, radius: 13), color(0xffffff))
context.restoreGState()

for y in stride(from: 711, through: 773, by: 31) {
    let slot = CGRect(x: 266, y: y, width: 256, height: 14)
    fill(roundedRect(slot.offsetBy(dx: 0, dy: 3), radius: 7), color(0xece0c8, alpha: 0.75))
    gradient(roundedRect(slot, radius: 7), [shadow, bakelite], from: CGFloat(y), to: CGFloat(y + 14))
}

let badge = roundedRect(CGRect(x: 620, y: 671, width: 162, height: 150), radius: 46)
gradient(badge, [shadow, chassis, color(0x866a50)], from: 671, to: 821)
let well = roundedRect(CGRect(x: 628, y: 678, width: 146, height: 134), radius: 39)
gradient(well, [shadow, color(0x231710), bakelite], from: 678, to: 812)

let keyhole = outline(CGPoint(x: 678, y: 747)) { path in
    path.addCurve(to: CGPoint(x: 701, y: 690), control1: CGPoint(x: 652, y: 730), control2: CGPoint(x: 663, y: 690))
    path.addCurve(to: CGPoint(x: 724, y: 747), control1: CGPoint(x: 739, y: 690), control2: CGPoint(x: 750, y: 730))
    path.addLine(to: CGPoint(x: 742, y: 795))
    path.addQuadCurve(to: CGPoint(x: 734, y: 802), control: CGPoint(x: 744, y: 802))
    path.addLine(to: CGPoint(x: 668, y: 802))
    path.addQuadCurve(to: CGPoint(x: 660, y: 795), control: CGPoint(x: 658, y: 802))
}
context.saveGState()
context.setShadow(offset: .zero, blur: 17, color: color(0xe85d1a, alpha: 0.9))
fill(keyhole, orange)
context.restoreGState()
gradient(keyhole, [color(0xffd085), color(0xff9f4a), orange], from: 690, to: 802)
stroke(keyhole, color(0xff9f4a), 3)

let image = NSBitmapImageRep(cgImage: context.makeImage()!)
try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
SWIFT

/usr/bin/xcrun swiftc "$build_dir/Artwork.swift" -o "$build_dir/artwork"
"$build_dir/artwork" "$master"
for size in 16 32 128 256 512; do
    /usr/bin/sips -z "$size" "$size" "$master" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    if (( size < 512 )); then
        pixels=$(( size * 2 ))
        /usr/bin/sips -z "$pixels" "$pixels" "$master" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
    fi
done
/usr/bin/iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"

cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleDisplayName</key><string>PulseKey</string>
    <key>CFBundleExecutable</key><string>PulseKeyApp</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>com.pulsekey.app</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>PulseKey</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>3.0.0</string>
    <key>CFBundleVersion</key><string>300</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/install -m 755 "$release/PulseKeyApp" "$app/Contents/MacOS/PulseKeyApp"
if [[ -x "$release/pulsekey-gate" ]]; then
    /usr/bin/install -m 755 "$release/pulsekey-gate" "$app/Contents/MacOS/pulsekey-gate"
    /usr/bin/codesign --force --sign - "$app/Contents/MacOS/pulsekey-gate"
fi
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --deep --strict "$app"

check_destination
"$build_dir/artwork" install "$app" "$destination"
echo "Packaged and signed $destination"
