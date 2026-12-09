#!/bin/bash
# Ставить Перекладку як рушій IBus.  linux/install.sh [--public] [--enable] [--uninstall] [--no-install]
#   --public      публічний словник, навіть якщо є Lexicon/private
#   --enable      одразу додати Перекладку в джерела вводу GNOME
#   --uninstall   прибрати
#   --no-install  нічого не ставити (./build.sh --no-install на маку лише збирає)
# Файли: $PREFIX/share/perekladka (типово /usr/local), опис для IBus: /usr/share/ibus/component/perekladka.xml
# (IBus читає компоненти лише звідти, тому потрібен sudo).
set -euo pipefail
cd "$(dirname "$0")/.."
PREFIX="${PREFIX:-/usr/local}"
DEST="$PREFIX/share/perekladka"
XML=/usr/share/ibus/component/perekladka.xml
SUDO=""; [ "$(id -u)" -eq 0 ] || SUDO=sudo
has() { [[ " $ARGS " == *" $1 "* ]]; }
ARGS="$*"

enable_source() {
  command -v gsettings >/dev/null || return 0
  local cur; cur=$(gsettings get org.gnome.desktop.input-sources sources 2>/dev/null) || return 0
  [[ "$cur" == *"'perekladka'"* ]] && return 0
  if [[ "$cur" == "@a(ss) []" ]]; then cur="[('ibus', 'perekladka')]"; else cur="${cur%]}, ('ibus', 'perekladka')]"; fi
  gsettings set org.gnome.desktop.input-sources sources "$cur" && echo "додала в джерела вводу GNOME"
}

if has --no-install; then
  echo "на Linux збирати нічого: Python ставиться як є. Пакет: linux/make_deb.sh"; exit 0
fi

# компонент IBus той самий, що в .deb: якщо стоїть пакет, ставити чи видаляти з коду — зламати його
if command -v dpkg >/dev/null && dpkg -S "$XML" >/dev/null 2>&1; then
  echo "Перекладка вже стоїть пакетом. Спершу: sudo apt remove perekladka"; exit 1
fi

if has --uninstall; then
  pkill -f ibus-engine-perekladka 2>/dev/null || true
  $SUDO rm -rf "$DEST" "$XML"
  if command -v gsettings >/dev/null; then
    cur=$(gsettings get org.gnome.desktop.input-sources sources 2>/dev/null || true)
    if [[ "$cur" == *"'perekladka'"* ]]; then
      new=$(python3 -c "import ast,sys; s=ast.literal_eval(sys.argv[1].replace('@a(ss) ','')); print([x for x in s if x!=('ibus','perekladka')])" "$cur")
      gsettings set org.gnome.desktop.input-sources sources "$new"
    fi
  fi
  ibus restart 2>/dev/null || true
  echo "Перекладку прибрано"; exit 0
fi

# залежності: IBus з Python-привʼязками, xkbcommon, enchant і hunspell-словники обох мов
missing=()
python3 -c "import gi; gi.require_version('IBus','1.0'); from gi.repository import IBus" 2>/dev/null || missing+=(python3-gi gir1.2-ibus-1.0)
python3 -c "import ctypes.util as u,sys; sys.exit(0 if u.find_library('xkbcommon') else 1)" || missing+=(libxkbcommon0)
python3 -c "import ctypes.util as u,sys; sys.exit(0 if u.find_library('enchant-2') else 1)" || missing+=(libenchant-2-2)
ls /usr/share/hunspell/uk_UA.dic >/dev/null 2>&1 || missing+=(hunspell-uk)
ls /usr/share/hunspell/en_US.dic >/dev/null 2>&1 || missing+=(hunspell-en-us)
if [ ${#missing[@]} -gt 0 ]; then
  if command -v apt-get >/dev/null; then
    echo "ставлю: ${missing[*]}"; $SUDO apt-get install -y "${missing[@]}"
  else
    echo "УВАГА: постав пакети (назви з Debian/Ubuntu): ${missing[*]}"
  fi
fi

# словник: особистий (Lexicon/private, збирається з твоїх текстів, у git не йде) або публічний
LEX=Lexicon/public; [ -f Lexicon/private/uk.words ] && ! has --public && LEX=Lexicon/private
echo "словник: $LEX"

$SUDO rm -rf "$DEST"
$SUDO mkdir -p "$DEST/perekladka" "$DEST/lexicon" "$DEST/extra"
$SUDO install -m 644 linux/perekladka/*.py "$DEST/perekladka/"
$SUDO install -m 755 linux/ibus-engine-perekladka "$DEST/"
$SUDO install -m 644 linux/perekladka.svg "$DEST/"
$SUDO install -m 644 "$LEX"/*.words "$DEST/lexicon/"
$SUDO install -m 644 linux/extra/*.txt "$DEST/extra/"
linux/component.sh "$DEST" | $SUDO tee "$XML" >/dev/null

pkill -f ibus-engine-perekladka 2>/dev/null || true
$SUDO ibus write-cache --system 2>/dev/null || true
ibus restart 2>/dev/null || echo "перезапусти IBus: ibus restart (або перелогінься)"
has --enable && enable_source
echo "Готово. Settings → Keyboard → Input Sources → + → Ukrainian → Перекладка"
