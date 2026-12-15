#!/bin/bash
# Збирає мову вводу Перекладка і ставить у ~/Library/Input Methods.  ./build.sh [--no-install] [--public]
set -euo pipefail
cd "$(dirname "$0")"
APP=build/Perekladka.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# словник: особистий (Lexicon/private, збирається з твоїх текстів, у git не йде) або публічний
LEX=Lexicon/public; [ -f Lexicon/private/uk.words ] && [[ " $* " != *" --public "* ]] && LEX=Lexicon/private
[ -f Lexicon/public/uk.words ] || swift tools/public_lexicon.swift .
swiftc -O -framework InputMethodKit Sources/Core.swift Sources/InputController.swift Sources/main.swift \
  -o "$APP/Contents/MacOS/Perekladka"
cp "$LEX"/*.words "$APP/Contents/Resources/"; echo "словник: $LEX"
swift tools/icon.swift "$APP/Contents/Resources/icon.tiff"
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.perekladka.inputmethod.Perekladka</string>
  <key>CFBundleName</key><string>Perekladka</string>
  <key>CFBundleDisplayName</key><string>Перекладка</string>
  <key>CFBundleExecutable</key><string>Perekladka</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSBackgroundOnly</key><true/>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>InputMethodConnectionName</key><string>com.perekladka.inputmethod.Perekladka_Connection</string>
  <key>InputMethodServerControllerClass</key><string>InputController</string>
  <key>TISInputSourceID</key><string>com.perekladka.inputmethod.Perekladka</string>
  <key>TISIntendedLanguage</key><string>uk</string>
  <key>tsInputMethodCharacterRepertoireKey</key><array><string>Cyrl</string><string>Latn</string></array>
  <key>tsInputMethodIconFileKey</key><string>icon.tiff</string>
  <key>TISIconIsTemplate</key><true/>
</dict></plist>
PL
codesign --force --sign - "$APP"
[[ " $* " == *" --no-install "* ]] && exit 0
DEST="$HOME/Library/Input Methods"
mkdir -p "$DEST"
# поки процес перезапускається, клавіші йдуть сирими: чекаю, щоб клавіатура мовчала 5 с (до 10 хв), інакше рву набір посеред слова
for _ in $(seq 600); do
  idle=$(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int($NF/1000000000); exit}' || true)
  [ "${idle:-99}" -ge 5 ] && break; sleep 1
done
pkill -x Perekladka 2>/dev/null || true
rm -rf "$DEST/Perekladka.app"; cp -R "$APP" "$DEST/"
swift tools/register.swift "$DEST/Perekladka.app"
open "$DEST/Perekladka.app"  # після pkill система не завжди сама піднімає процес, тоді клавіші йдуть сирими (англійською)
sleep 1; pgrep -x Perekladka >/dev/null && echo "процес живий" || echo "УВАГА: процес не піднявся"
swift tools/reselect.swift 2>&1 | grep -v "Keyboard Layouts" || true
killall TextInputMenuAgent 2>/dev/null || true  # системний індикатор мови кешує іконку, перезапуск підхоплює нову
echo "Готово. System Settings → Keyboard → Input Sources → Edit → + → Ukrainian → Перекладка"
