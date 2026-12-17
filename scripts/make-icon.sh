#!/bin/bash
# Regenerates Resources/AppIcon.icns from assets/icon.svg using only built-in macOS tools.
#   qlmanage  -> rasterize the SVG at 1024px (WebKit-backed Quick Look renderer; text renders correctly)
#   swift     -> clip that render to the SVG's rounded rect (Quick Look paints the corners white) and
#                place it on Apple's icon grid: 824px artwork centered on a transparent 1024px canvas
#   sips      -> produce every iconset size
#   iconutil  -> pack the .iconset into .icns
# The resulting .icns is committed, so normal builds never need this script.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SVG="$ROOT/assets/icon.svg"
OUT="$ROOT/Resources/AppIcon.icns"
CORNER_RATIO="14/64"   # rx / width from assets/icon.svg

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

qlmanage -t -s 1024 -o "$WORK" "$SVG" >/dev/null 2>&1
RAW="$WORK/$(basename "$SVG").png"
[ -f "$RAW" ] || { echo "error: qlmanage failed to rasterize $SVG" >&2; exit 1; }

cat > "$WORK/compose.swift" <<'SWIFT'
import AppKit
let args = CommandLine.arguments
let (input, output) = (args[1], args[2])
let ratio = Double(args[3])!
let canvas = 1024, art = 824
guard let src = NSImage(contentsOf: URL(fileURLWithPath: input)) else { fputs("cannot load \(input)\n", stderr); exit(1) }
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: canvas, pixelsHigh: canvas,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current!.imageInterpolation = .high
let o = CGFloat(canvas - art) / 2
let rect = NSRect(x: o, y: o, width: CGFloat(art), height: CGFloat(art))
let r = CGFloat(art) * CGFloat(ratio)
NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).addClip()
src.draw(in: rect)
NSGraphicsContext.restoreGraphicsState()
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
SWIFT

MASTER="$WORK/master.png"
RATIO=$(echo "scale=6; $CORNER_RATIO" | bc)
swift "$WORK/compose.swift" "$RAW" "$MASTER" "$RATIO"

ICONSET="$WORK/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z $size $size "$MASTER" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z $double $double "$MASTER" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done

mkdir -p "$(dirname "$OUT")"
iconutil -c icns "$ICONSET" -o "$OUT"
echo "Wrote $OUT"
