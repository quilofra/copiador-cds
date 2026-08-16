#!/bin/bash
# Compila la app y arma el bundle .app listo para usar.
set -euo pipefail
cd "$(dirname "$0")"

APP="Copiador de CDs.app"
DEST="${1:-$HOME/Applications}"

echo "==> Compilando (release)…"
swift build -c release

echo "==> Icono…"
python3 hacer_icono.py

echo "==> Armando el bundle…"
rm -rf "build/$APP"
mkdir -p "build/$APP/Contents/MacOS" "build/$APP/Contents/Resources"
cp .build/release/Copiador "build/$APP/Contents/MacOS/Copiador"
cp build/Copiador.icns "build/$APP/Contents/Resources/Copiador.icns"

cat > "build/$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>                 <string>Copiador de CDs</string>
    <key>CFBundleDisplayName</key>          <string>Copiador de CDs</string>
    <key>CFBundleIdentifier</key>           <string>com.quilofra.copiadorcds</string>
    <key>CFBundleExecutable</key>           <string>Copiador</string>
    <key>CFBundleIconFile</key>             <string>Copiador</string>
    <key>CFBundlePackageType</key>          <string>APPL</string>
    <key>CFBundleShortVersionString</key>   <string>1.0</string>
    <key>CFBundleVersion</key>              <string>1</string>
    <key>LSMinimumSystemVersion</key>       <string>26.0</string>
    <key>NSHighResolutionCapable</key>      <true/>
    <key>LSApplicationCategoryType</key>    <string>public.app-category.utilities</string>
    <key>NSDesktopFolderUsageDescription</key>
    <string>Para guardar en el Escritorio las carpetas de cada CD copiado.</string>
    <key>NSRemovableVolumesUsageDescription</key>
    <string>Para leer los CDs y DVDs que metas en el lector.</string>
</dict>
</plist>
PLIST

echo "==> Firmando…"
codesign --force --deep --sign - "build/$APP"

echo "==> Instalando en $DEST…"
mkdir -p "$DEST"
rm -rf "$DEST/$APP"
cp -R "build/$APP" "$DEST/$APP"

echo
echo "Listo: $DEST/$APP"
