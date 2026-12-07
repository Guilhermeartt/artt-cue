#!/bin/zsh
# Monta "ARTT Cue.app" (o Player de Espetáculo) em app/dist a partir do pacote Swift (sem Xcode).
# Uso: ./build_app.sh            (release)
#      ./build_app.sh debug
set -euo pipefail
cd "$(dirname "$0")"
CONFIG="${1:-release}"
swift build -c "$CONFIG" --product PlayerDeEspetaculo
BIN="$(swift build -c "$CONFIG" --show-bin-path)/PlayerDeEspetaculo"
APP="dist/ARTT Cue.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/pt-BR.lproj"
touch "$APP/Contents/Resources/pt-BR.lproj/InfoPlist.strings"
cp "$BIN" "$APP/Contents/MacOS/PlayerDeEspetaculo"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>ARTT Cue</string>
  <key>CFBundleDisplayName</key><string>ARTT Cue</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>org.arttbold.player-de-espetaculo</string>
  <key>CFBundleExecutable</key><string>PlayerDeEspetaculo</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.4.0</string>
<key>CFBundleDevelopmentRegion</key><string>pt-BR</string>
<key>CFBundleLocalizations</key><array><string>pt-BR</string></array>
<key>CFBundleAllowMixedLocalizations</key><true/>
  <key>CFBundleVersion</key><string>3</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Espetáculo do ARTT Cue</string>
      <key>CFBundleTypeExtensions</key><array><string>espetaculo</string></array>
      <key>CFBundleTypeRole</key><string>Editor</string>
    </dict>
  </array>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "Pronto: $PWD/$APP"
