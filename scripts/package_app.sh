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

func gradient(_ path: CGPath, _ colors: [CGColor], from top: CGFloat, to bottom: CGFloat) {
    context.saveGState()
    context.addPath(path)
    context.clip()
    let blend = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
    context.drawLinearGradient(blend, start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: bottom), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
}

func line(_ start: CGPoint, _ end: CGPoint) -> CGPath {
    let path = CGMutablePath()
    path.move(to: start)
    path.addLine(to: end)
    return path
}

func screen(_ inset: CGFloat) -> CGPath {
    outline(CGPoint(x: 324 + inset, y: 260 + inset)) { path in
        path.addLine(to: CGPoint(x: 700 - inset, y: 260 + inset))
        path.addQuadCurve(to: CGPoint(x: 741 - inset, y: 288 + inset), control: CGPoint(x: 731 - inset, y: 260 + inset))
        path.addLine(to: CGPoint(x: 822 - inset, y: 541 - inset))
        path.addQuadCurve(to: CGPoint(x: 797 - inset, y: 579 - inset), control: CGPoint(x: 834 - inset, y: 575 - inset))
        path.addQuadCurve(to: CGPoint(x: 227 + inset, y: 579 - inset), control: CGPoint(x: 512, y: 610 - inset))
        path.addQuadCurve(to: CGPoint(x: 202 + inset, y: 541 - inset), control: CGPoint(x: 190 + inset, y: 575 - inset))
        path.addLine(to: CGPoint(x: 283 + inset, y: 288 + inset))
        path.addQuadCurve(to: CGPoint(x: 324 + inset, y: 260 + inset), control: CGPoint(x: 293 + inset, y: 260 + inset))
    }
}

context.saveGState()
context.setShadow(offset: .zero, blur: 38, color: color(0x01060b, alpha: 0.44))
fill(CGPath(ellipseIn: CGRect(x: 142, y: 730, width: 740, height: 119), transform: nil),
     color(0x01060b, alpha: 0.36))
context.restoreGState()

let body = outline(CGPoint(x: 214, y: 297)) { path in
    path.addLine(to: CGPoint(x: 810, y: 297))
    path.addLine(to: CGPoint(x: 920, y: 691))
    path.addQuadCurve(to: CGPoint(x: 884, y: 787), control: CGPoint(x: 946, y: 755))
    path.addCurve(to: CGPoint(x: 140, y: 787), control1: CGPoint(x: 691, y: 864), control2: CGPoint(x: 333, y: 864))
    path.addQuadCurve(to: CGPoint(x: 104, y: 691), control: CGPoint(x: 78, y: 755))
}
gradient(body, [color(0x354654), color(0x15232e), color(0x243341), color(0x0b1018)], from: 564, to: 848)
stroke(body, color(0x080e16), 7)

let frontLip = CGMutablePath()
frontLip.move(to: CGPoint(x: 111, y: 725))
frontLip.addQuadCurve(to: CGPoint(x: 151, y: 766), control: CGPoint(x: 110, y: 749))
frontLip.addCurve(to: CGPoint(x: 873, y: 766), control1: CGPoint(x: 337, y: 833), control2: CGPoint(x: 687, y: 833))
frontLip.addQuadCurve(to: CGPoint(x: 913, y: 725), control: CGPoint(x: 914, y: 749))
stroke(frontLip, color(0x0a131c), 7)

let cap = outline(CGPoint(x: 293, y: 181)) { path in
    path.addLine(to: CGPoint(x: 731, y: 181))
    path.addQuadCurve(to: CGPoint(x: 797, y: 223), control: CGPoint(x: 782, y: 181))
    path.addLine(to: CGPoint(x: 905, y: 634))
    path.addQuadCurve(to: CGPoint(x: 869, y: 684), control: CGPoint(x: 918, y: 675))
    path.addCurve(to: CGPoint(x: 155, y: 684), control1: CGPoint(x: 656, y: 741), control2: CGPoint(x: 368, y: 741))
    path.addQuadCurve(to: CGPoint(x: 119, y: 634), control: CGPoint(x: 106, y: 675))
    path.addLine(to: CGPoint(x: 227, y: 223))
    path.addQuadCurve(to: CGPoint(x: 293, y: 181), control: CGPoint(x: 242, y: 181))
}
gradient(cap, [color(0x738391), color(0x3b4a57), color(0x212e38), color(0x40505e)], from: 181, to: 717)
stroke(cap, color(0x101923), 8)
context.saveGState()
context.addPath(cap)
context.clip()
stroke(cap, color(0xa3b9c7, alpha: 0.46), 13)
context.restoreGState()

let bezel = screen(0)
gradient(bezel, [color(0x090e14), color(0x17212b), color(0x697c8a)], from: 260, to: 596)
stroke(bezel, color(0x19242c), 5)

let glass = screen(18)
gradient(glass, [color(0x060e12), color(0x0c1c1c), color(0x03090c)], from: 275, to: 582)
stroke(glass, color(0x040809), 8)
context.saveGState()
context.addPath(glass)
context.clip()

for y in stride(from: 286, through: 583, by: 5) {
    stroke(line(CGPoint(x: 215, y: y), CGPoint(x: 809, y: y)), color(0x000509, alpha: 0.24), 1)
}
for column in -4...4 {
    let x = CGFloat(column)
    stroke(line(CGPoint(x: 512 + x * 39, y: 267), CGPoint(x: 512 + x * 67, y: 591)),
           color(0x589b80, alpha: column == 0 ? 0.58 : 0.26), column == 0 ? 3 : 1.5)
}
for row in 0...6 {
    let y = 307 + row * 44
    stroke(line(CGPoint(x: 214, y: y), CGPoint(x: 810, y: y)),
           color(0x589b80, alpha: row == 3 ? 0.58 : 0.26), row == 3 ? 3 : 1.5)
}
for x in stride(from: 252, through: 780, by: 16) {
    stroke(line(CGPoint(x: x, y: 435), CGPoint(x: x, y: 443)), color(0x73b397, alpha: 0.66), 1.5)
}
for y in stride(from: 296, through: 576, by: 12) {
    stroke(line(CGPoint(x: 508, y: y), CGPoint(x: 516, y: y)), color(0x73b397, alpha: 0.66), 1.5)
}

let reflection = outline(CGPoint(x: 277, y: 280)) { path in
    path.addLine(to: CGPoint(x: 746, y: 280))
    path.addLine(to: CGPoint(x: 276, y: 389))
    path.addLine(to: CGPoint(x: 246, y: 389))
}
gradient(reflection, [color(0xb6eee8, alpha: 0.13), color(0xb6eee8, alpha: 0)], from: 277, to: 390)

let trace = CGMutablePath()
trace.move(to: CGPoint(x: 253, y: 464))
trace.addLine(to: CGPoint(x: 310, y: 464))
trace.addCurve(to: CGPoint(x: 396, y: 464), control1: CGPoint(x: 340, y: 464), control2: CGPoint(x: 344, y: 423))
trace.addLine(to: CGPoint(x: 439, y: 464))
trace.addLine(to: CGPoint(x: 459, y: 477))
trace.addLine(to: CGPoint(x: 490, y: 332))
trace.addLine(to: CGPoint(x: 524, y: 514))
trace.addQuadCurve(to: CGPoint(x: 556, y: 464), control: CGPoint(x: 541, y: 464))
trace.addLine(to: CGPoint(x: 579, y: 464))
trace.addCurve(to: CGPoint(x: 688, y: 464), control1: CGPoint(x: 611, y: 465), control2: CGPoint(x: 622, y: 392))
trace.addLine(to: CGPoint(x: 773, y: 464))
context.setShadow(offset: .zero, blur: 25, color: color(0x34ffa1, alpha: 0.9))
stroke(trace, color(0x30ff9b, alpha: 0.35), 15)
context.setShadow(offset: .zero, blur: 9, color: color(0x42ffb3))
stroke(trace, color(0x5bffab), 10)
context.setShadow(offset: .zero, blur: 0, color: nil)
stroke(trace, color(0xd3ffe6), 4)
context.restoreGState()

let badge = outline(CGPoint(x: 759, y: 708)) { path in
    path.addQuadCurve(to: CGPoint(x: 831, y: 693), control: CGPoint(x: 797, y: 703))
    path.addQuadCurve(to: CGPoint(x: 848, y: 703), control: CGPoint(x: 845, y: 690))
    path.addLine(to: CGPoint(x: 853, y: 739))
    path.addQuadCurve(to: CGPoint(x: 842, y: 756), control: CGPoint(x: 855, y: 751))
    path.addQuadCurve(to: CGPoint(x: 765, y: 776), control: CGPoint(x: 805, y: 769))
    path.addQuadCurve(to: CGPoint(x: 750, y: 765), control: CGPoint(x: 751, y: 778))
    path.addLine(to: CGPoint(x: 747, y: 725))
    path.addQuadCurve(to: CGPoint(x: 759, y: 708), control: CGPoint(x: 746, y: 712))
}
gradient(badge, [color(0x0b1720), color(0x192a35)], from: 693, to: 775)
stroke(badge, color(0x647886, alpha: 0.7), 3)
let keyhole = outline(CGPoint(x: 794, y: 738)) { path in
    path.addCurve(to: CGPoint(x: 804, y: 717), control1: CGPoint(x: 783, y: 732), control2: CGPoint(x: 790, y: 717))
    path.addCurve(to: CGPoint(x: 811, y: 735), control1: CGPoint(x: 816, y: 717), control2: CGPoint(x: 819, y: 729))
    path.addLine(to: CGPoint(x: 818, y: 749))
    path.addLine(to: CGPoint(x: 792, y: 755))
}
context.saveGState()
context.setShadow(offset: .zero, blur: 18, color: color(0xffb450, alpha: 0.9))
fill(keyhole, color(0xffc575))
context.restoreGState()
stroke(keyhole, color(0xffdf9a), 2)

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
