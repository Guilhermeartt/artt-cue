#!/bin/zsh
# Monta "ARTT Cue.app" (o Player de Espetáculo) em app/dist a partir do pacote Swift (sem Xcode).
# Uso: ./build_app.sh                    (release, macOS 15 ou mais novo, Apple Silicon)
#      ./build_app.sh debug
#      ./build_app.sh macos13            (versão para macOS 13 Ventura ou mais novo, Intel e
#                                         Apple Silicon, em app/dist-macos13; ver Package.swift)
set -euo pipefail
cd "$(dirname "$0")"
CONFIG=release
MACOS13=0
for arg in "$@"; do
  case "$arg" in
    debug|release) CONFIG="$arg" ;;
    macos13) MACOS13=1 ;;
    *) echo "Argumento desconhecido: $arg" >&2; exit 1 ;;
  esac
done
if [[ $MACOS13 == 1 ]]; then
  # Pasta de compilação própria: as duas versões não se misturam.
  export ARTT_CUE_MACOS13=1
  SCRATCH=(--scratch-path .build-macos13)
  MINOS=13.0
  APP="dist-macos13/ARTT Cue.app"
  BIN=".build-macos13/PlayerDeEspetaculo-universal"
  BINS=()
  for TRIPLE in arm64-apple-macosx13.0 x86_64-apple-macosx13.0; do
    swift build -c "$CONFIG" "${SCRATCH[@]}" --triple "$TRIPLE" --product PlayerDeEspetaculo
    BINS+=("$(swift build -c "$CONFIG" "${SCRATCH[@]}" --triple "$TRIPLE" --show-bin-path)/PlayerDeEspetaculo")
  done
  lipo -create "${BINS[@]}" -output "$BIN"
else
  MINOS=15.0
  APP="dist/ARTT Cue.app"
  swift build -c "$CONFIG" --product PlayerDeEspetaculo
  BIN="$(swift build -c "$CONFIG" --show-bin-path)/PlayerDeEspetaculo"
fi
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
  <key>NSMicrophoneUsageDescription</key><string>O ARTT Cue lê a entrada de áudio escolhida como canal secundário (música ambiente) para misturar na saída do espetáculo.</string>
  <key>NSAppleEventsUsageDescription</key><string>O ARTT Cue ajusta o volume do Spotify na chave Espetáculo ⇄ Ambiente.</string>
  <key>CFBundleDisplayName</key><string>ARTT Cue</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>org.arttbold.player-de-espetaculo</string>
  <key>CFBundleExecutable</key><string>PlayerDeEspetaculo</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.6.1</string>
<key>CFBundleDevelopmentRegion</key><string>pt-BR</string>
<key>CFBundleLocalizations</key><array><string>pt-BR</string></array>
<key>CFBundleAllowMixedLocalizations</key><true/>
  <key>CFBundleVersion</key><string>12</string>
  <key>LSMinimumSystemVersion</key><string>${MINOS}</string>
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
# Assinatura. Com o certificado de assinatura "ARTT Cue (assinatura local)" no Keychain (ou outro,
# pelo nome em ARTT_CUE_ASSINATURA), a identidade do app é "este bundle id + este certificado" e
# não muda entre compilações: o macOS mantém as permissões dadas (Monitoramento de Entrada,
# acesso a disco externo) ao atualizar. Sem certificado, a assinatura é ad hoc, e para o macOS
# cada compilação é um app novo (permissões pedidas de novo).
SIGN_ID="${ARTT_CUE_ASSINATURA:-ARTT Cue (assinatura local)}"
if security find-certificate -c "$SIGN_ID" >/dev/null 2>&1 \
   && codesign --force --sign "$SIGN_ID" "$APP" >/dev/null 2>&1; then
  echo "Assinado com o certificado \"$SIGN_ID\"."
else
  codesign --force --sign - "$APP" >/dev/null 2>&1 || true
  echo "Assinatura ad hoc (certificado \"$SIGN_ID\" não encontrado)."
fi
echo "Pronto: $PWD/$APP"
