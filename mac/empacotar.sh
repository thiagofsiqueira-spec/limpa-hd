#!/bin/bash
# Monta o "Limpa HD.app" a partir do executável compilado e gera o zip para download.
set -euo pipefail
cd "$(dirname "$0")"

BIN=".build/apple/Products/Release/LimpaHD"           # compilação universal (Intel + Apple Silicon)
[ -f "$BIN" ] || BIN=".build/release/LimpaHD"           # compilação simples

APP="dist/Limpa HD.app"
rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/LimpaHD"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Limpa HD</string>
    <key>CFBundleDisplayName</key><string>Limpa HD</string>
    <key>CFBundleIdentifier</key><string>app.limpahd.mac</string>
    <key>CFBundleExecutable</key><string>LimpaHD</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleDevelopmentRegion</key><string>pt-BR</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

# Ícone: disco com uma "fatia" verde, desenhado com o próprio Swift
cat > /tmp/icone.swift <<'SWIFT'
import AppKit
let size = 1024.0
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let bg = NSBezierPath(roundedRect: NSRect(x: 40, y: 40, width: size - 80, height: size - 80), xRadius: 200, yRadius: 200)
NSColor(red: 0.11, green: 0.18, blue: 0.31, alpha: 1).setFill(); bg.fill()
let c = NSPoint(x: size / 2, y: size / 2)
let ring = NSBezierPath(); ring.appendArc(withCenter: c, radius: 330, startAngle: 0, endAngle: 360)
NSColor(white: 1, alpha: 0.15).setFill(); ring.fill()
let pie = NSBezierPath(); pie.move(to: c); pie.appendArc(withCenter: c, radius: 330, startAngle: 90, endAngle: -160, clockwise: true); pie.close()
NSColor(red: 0.18, green: 0.63, blue: 0.26, alpha: 1).setFill(); pie.fill()
let hole = NSBezierPath(); hole.appendArc(withCenter: c, radius: 120, startAngle: 0, endAngle: 360)
NSColor.white.setFill(); hole.fill()
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
SWIFT
if swift /tmp/icone.swift /tmp/icone.png 2>/dev/null; then
  ICONSET=/tmp/AppIcon.iconset
  rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -z $s $s /tmp/icone.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) /tmp/icone.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns" || true
fi

# Assinatura "ad-hoc" (necessária para rodar em Macs com Apple Silicon)
codesign --force --deep --sign - "$APP"

# Zip que preserva o app corretamente
ditto -c -k --keepParent "$APP" "dist/LimpaHD-mac.zip"
echo "Pronto: $APP e dist/LimpaHD-mac.zip"
