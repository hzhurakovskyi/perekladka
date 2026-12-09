#!/bin/bash
# Збирає інсталятор для людей: публічний словник, установка в /Library/Input Methods.
# ./tools/make_pkg.sh 0.1.0  →  build/Perekladka-0.1.0.pkg
set -euo pipefail
cd "$(dirname "$0")/.."
VER="${1:-0.1.0}"
./build.sh --no-install --public
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VER" build/Perekladka.app/Contents/Info.plist
rm -rf build/pkgroot; mkdir -p build/pkgroot
cp -R build/Perekladka.app build/pkgroot/
xattr -cr build/pkgroot   # без службових атрибутів macOS, інакше в pkg лізуть файли ._*
codesign --force --sign - build/pkgroot/Perekladka.app
COPYFILE_DISABLE=1 pkgbuild --root build/pkgroot --install-location "/Library/Input Methods" --scripts pkg/scripts \
  --identifier com.perekladka.inputmethod.pkg --version "$VER" "build/Perekladka-$VER.pkg"
echo "build/Perekladka-$VER.pkg"
