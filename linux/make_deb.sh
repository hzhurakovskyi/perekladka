#!/bin/bash
# Збирає .deb для людей: публічний словник, установка в /usr/share/perekladka.
# linux/make_deb.sh 0.1.0  →  build/perekladka_0.1.0_all.deb
set -euo pipefail
umask 022
cd "$(dirname "$0")/.."
VER="${1:-0.1.0}"
ROOT=build/deb
DIR=/usr/share/perekladka
rm -rf "$ROOT"; mkdir -p "$ROOT/DEBIAN" "$ROOT$DIR/perekladka" "$ROOT$DIR/lexicon" "$ROOT$DIR/extra" "$ROOT/usr/share/ibus/component"
install -m 644 linux/perekladka/*.py "$ROOT$DIR/perekladka/"
install -m 755 linux/ibus-engine-perekladka "$ROOT$DIR/"
install -m 644 linux/perekladka.svg "$ROOT$DIR/"
install -m 644 Lexicon/public/*.words "$ROOT$DIR/lexicon/"
install -m 644 linux/extra/*.txt "$ROOT$DIR/extra/"
linux/component.sh "$DIR" "$VER" > "$ROOT/usr/share/ibus/component/perekladka.xml"
sed -i "s/^VERSION = .*/VERSION = \"$VER\"/" "$ROOT$DIR/perekladka/engine.py"
cat > "$ROOT/DEBIAN/control" <<CTL
Package: perekladka
Version: $VER
Architecture: all
Maintainer: Perekladka <noreply@perekladka.invalid>
Depends: ibus, python3, python3-gi, gir1.2-ibus-1.0, libxkbcommon0, libenchant-2-2, hunspell-uk, hunspell-en-us
Section: utils
Priority: optional
Description: Ukrainian/English input method that fixes the layout per word
 Type as usual: a word typed in the wrong layout becomes right on space
 (ghbdsn -> привіт, ошкф -> jira). IBus engine.
CTL
cat > "$ROOT/DEBIAN/postinst" <<'SH'
#!/bin/sh
ibus write-cache --system 2>/dev/null || true
echo "Перезапусти IBus (ibus restart) і додай: Settings → Keyboard → + → Ukrainian → Перекладка"
SH
cat > "$ROOT/DEBIAN/postrm" <<'SH'
#!/bin/sh
ibus write-cache --system 2>/dev/null || true
SH
chmod 755 "$ROOT/DEBIAN/postinst" "$ROOT/DEBIAN/postrm"
dpkg-deb --root-owner-group --build "$ROOT" "build/perekladka_${VER}_all.deb"
echo "build/perekladka_${VER}_all.deb"
