# Логіка мови вводу «Перекладка» без привʼязки до IBus: поточне слово тримаю підкресленим, на межі слова вирішую,
# кирилиця чи латиниця. Подвійний Shift: перекинути поточне слово (або мову наступних слів) вручну.
# Подвійний Shift після автовиправлення (до наступної літери): відкотити і запамʼятати виняток; ще раз: повернути
# переклад і забути виняток.
import datetime
import json
import os
import time
from dataclasses import asdict, dataclass, field, replace

from .core import (CHAR_KEYS, EN_ID, KEY_BACKSPACE, KEY_ENTER, KEY_KPENTER, KEY_LEFTSHIFT, KEY_RIGHTSHIFT,
                   KEY_SLASH, KEY_SPACE, KEY_TAB, UK_ID, Decider, KeyStroke, Lang, Layout)

HERE = os.path.dirname(os.path.abspath(__file__))


def _lexicon_dir():
    env = os.environ.get("PEREKLADKA_LEXICON")
    if env:
        return env
    for d in (os.path.join(HERE, "..", "lexicon"),
              os.path.join(HERE, "..", "..", "Lexicon", "private"),
              os.path.join(HERE, "..", "..", "Lexicon", "public")):
        if os.path.isfile(os.path.join(d, "uk.words")):
            return os.path.normpath(d)
    return os.path.join(HERE, "..", "lexicon")


def _support_dir():
    env = os.environ.get("PEREKLADKA_SUPPORT")
    if env:
        return env
    base = os.environ.get("XDG_CONFIG_HOME") or os.path.join(os.path.expanduser("~"), ".config")
    return os.path.join(base, "perekladka")


def _today():
    return datetime.date.today().isoformat()


@dataclass
class Settings:
    excludedApps: list = field(default_factory=list)
    ukLayout: str = UK_ID
    day: str = ""
    fixedToday: int = 0


class Shared:
    _s = None

    @classmethod
    def s(cls):
        if cls._s is None:
            cls._s = Shared()
        return cls._s

    def __init__(self):
        support = _support_dir()
        os.makedirs(support, exist_ok=True)
        self.ignore_file = os.path.join(support, "ignore.txt")
        self.off_file = os.path.join(support, "off")
        self.settings_file = os.path.join(support, "settings.json")
        self.ignore_mtime = None
        self.decider = Decider(_lexicon_dir(), self._read_ignore(), os.path.join(HERE, "..", "extra"))
        self.settings = self._load_settings()
        self.en = Layout(EN_ID, Lang.en)
        self.uk = Layout(UK_ID, Lang.uk)
        if self.settings.ukLayout != UK_ID:
            try:
                self.uk = Layout(self.settings.ukLayout, Lang.uk)
            except ValueError:
                pass
        self.mode = Lang.uk
        self.recent = []  # останні автовиправлення для меню, новіші першими: (orig, alt, word)
        self.listeners = []  # хто перемальовує меню після змін

    def _load_settings(self):
        try:
            with open(self.settings_file, encoding="utf-8") as fh:
                raw = json.load(fh)
            known = {k: v for k, v in raw.items() if k in Settings.__dataclass_fields__}
            return Settings(**known)
        except (OSError, ValueError, TypeError):
            return Settings()

    def save(self):
        try:
            with open(self.settings_file, "w", encoding="utf-8") as fh:
                json.dump(asdict(self.settings), fh, ensure_ascii=False)
        except OSError:
            pass
        self.changed()

    def changed(self):
        for fn in list(self.listeners):
            fn()

    def set_uk_layout(self, layout_id):
        try:
            self.uk = Layout(layout_id, Lang.uk)
        except ValueError:
            return
        self.settings.ukLayout = layout_id
        self.save()

    def record_fix(self, orig, alt, word):
        self.recent.insert(0, (orig, alt, word))
        del self.recent[5:]
        today = _today()
        if self.settings.day != today:
            self.settings.day, self.settings.fixedToday = today, 0
        self.settings.fixedToday += 1
        self.save()

    @property
    def fixed_today(self):
        return self.settings.fixedToday if self.settings.day == _today() else 0

    @property
    def enabled(self):
        return not os.path.exists(self.off_file)

    @enabled.setter
    def enabled(self, value):
        if value:
            try:
                os.remove(self.off_file)
            except OSError:
                pass
        else:
            open(self.off_file, "a").close()
        self.changed()

    def layout(self, lang):
        return self.en if lang is Lang.en else self.uk

    def _ignore_stat(self):
        try:
            return os.stat(self.ignore_file).st_mtime_ns
        except OSError:
            return None

    def _read_ignore(self):
        self.ignore_mtime = self._ignore_stat()
        try:
            with open(self.ignore_file, encoding="utf-8") as fh:
                lines = fh.read().splitlines()
        except OSError:
            return set()
        return {Decider.core(l) or l.strip().lower() for l in lines if l.strip()}

    # ignore.txt можна правити руками з меню «Винятки…»: перечитую, якщо файл змінився
    def sync_ignore(self):
        if self._ignore_stat() != self.ignore_mtime:
            self.decider.ignore = self._read_ignore()

    def _write_ignore(self):
        try:
            with open(self.ignore_file, "w", encoding="utf-8") as fh:
                fh.write("".join(w + "\n" for w in sorted(self.decider.ignore)))
        except OSError:
            pass
        self.ignore_mtime = self._ignore_stat()
        self.changed()

    def forget(self, w):
        self.sync_ignore()
        if w in self.decider.ignore:
            self.decider.ignore.discard(w)
            self._write_ignore()

    def remember(self, w):
        self.sync_ignore()
        if w and w not in self.decider.ignore:
            self.decider.ignore.add(w)
            self._write_ignore()

    def clear_ignore(self):
        self.decider.ignore = set()
        self._write_ignore()


# Термінали малюють підкреслене слово самі і погано: не переносять його на новий рядок і тримають курсор на
# початку слова. Тому в терміналах літери друкую одразу, а неправильне слово після пробілу стираю окремими
# Backspace-байтами з паузою і перенабираю. Паузи потрібні, бо Claude Code пачку «DEL DEL DEL jira» в одному
# шматку не відпрацьовує.
TERMINALS = {"gnome-terminal", "gnome-terminal-server", "kgx", "ptyxis", "konsole", "xterm", "uxterm", "kitty",
             "alacritty", "wezterm", "wezterm-gui", "ghostty", "tilix", "terminator", "xfce4-terminal",
             "mate-terminal", "lxterminal", "qterminal", "foot", "urxvt", "st", "blackbox", "warp", "terminal"}
DEL = "\x7f"
RELEASES_URL = "https://github.com/hzhurakovskyi/perekladka/releases"


class Outbox:
    def __init__(self, schedule=None):
        self.items = []
        self.busy = False
        self.hold = False  # у тестах: чекати явного flush
        self.gap = 0.012
        self.schedule = schedule

    def send(self, parts, client):
        self.items += parts
        if self.hold:
            return
        if self.schedule is None:
            self.flush(client)
            return
        # перший шматок теж після паузи: поки йде клавіша, термінал склеїть вставлене з нею і проковтне саму клавішу
        if not self.busy:
            self.busy = True
            self.schedule(self.gap, lambda: self._step(client))

    def _step(self, client):
        if not self.items:
            self.busy = False
            return
        self._emit(client, self.items.pop(0))
        self.schedule(self.gap, lambda: self._step(client))

    # нова клавіша прийшла, поки черга не дописана: дописую все одразу, щоб порядок не зламався
    def flush(self, client):
        while self.items:
            self._emit(client, self.items.pop(0))

    @staticmethod
    def _emit(client, item):
        if isinstance(item, tuple):
            client.replace_before(*item)
        else:
            client.insert(item)


@dataclass
class Fix:
    alt: str
    orig: str
    word: str
    frm: Lang
    to: Lang
    trailing: bool
    showing_alt: bool


class Controller:
    """client: insert(text), set_marked(text), replace_before(n, text) -> bool, app_id() -> str,
    is_terminal() -> bool, has_preedit() -> bool"""

    def __init__(self, schedule=None):
        self.buf = []
        self.forced = False  # мову слова задав вручну подвійним Shift
        self.last_fix = None  # останнє автовиправлене слово: подвійний Shift перекидає його, поки не почав нове
        self.shift_clean = False
        self.last_shift_tap = 0.0
        self.terminal_override = None  # для тестів
        self.outbox = Outbox(schedule)
        self.word_end = 0  # 1: слово і пробіл, 2: пробіл стерли (сюди йде крапка)

    @property
    def sh(self):
        return Shared.s()

    # слово, стертий пробіл і клавіша «/» в англійській: це крапка
    def slash_as_dot(self, k):
        return self.word_end == 2 and not self.buf and k.kc == KEY_SLASH and not k.shift and self.sh.mode is Lang.en

    # клавіша, де в українській крапка, в англійській дає «/». У кінці слова це завжди крапка.
    @staticmethod
    def ends_with_slash_key(keys):
        return len(keys) > 1 and keys[-1].kc == KEY_SLASH and not keys[-1].shift

    def dot_fix(self, keys, lang, text):
        if lang is Lang.en and self.ends_with_slash_key(keys) and text.endswith("/"):
            return text[:-1] + "."
        return text

    # у слові є цифра чи символ усередині (MX-123, a/b): таке не перекладаю. Розділові на краях не рахуються.
    def is_tainted(self, keys):
        word = [self.sh.en.is_word_key(k.kc) or self.sh.uk.is_word_key(k.kc) for k in keys]
        if True not in word:
            return True
        first = word.index(True)
        last = len(word) - 1 - word[::-1].index(True)
        return False in word[first:last + 1]

    def auto_on(self, c):
        return self.sh.enabled and (c.app_id() or "") not in self.sh.settings.excludedApps

    def real_term(self, c):
        return self.terminal_override if self.terminal_override is not None else c.is_terminal()

    # літери друкую одразу, без підкресленого слова: термінали і поля, що не вміють його показати
    def is_term(self, c):
        return self.real_term(c) or not c.has_preedit()

    def is_word_key(self, kc):
        return self.sh.en.is_word_key(kc) or self.sh.uk.is_word_key(kc)

    # знак перед словом, різний у двох розкладках («"» і «@», «/» і «.»): тримаю його разом зі словом,
    # щоб подвійний Shift міг перекинути його сам або разом зі словом
    def is_lead_symbol(self, k):
        if any(self.is_word_key(x.kc) for x in self.buf):
            return False
        a, b = self.sh.en.char(k), self.sh.uk.char(k)
        return bool(a) and bool(b) and a != b

    # символ, на якому слово закінчується в обох розкладках (цифри, дужки, лапки, тире)
    def is_boundary_symbol(self, k):
        a, b = self.sh.en.char(k), self.sh.uk.char(k)
        return not a[:1].isalpha() and not b[:1].isalpha() and a not in ("-", "'", "ʼ") and a not in (".", "/")

    # автопереклад лишає знак перед словом як набраний: це може бути і лапка, і @ чи / команди
    def alt_text(self, keys, frm, to):
        lead = 0
        while lead < len(keys) and not self.is_word_key(keys[lead].kc):
            lead += 1
        return self.sh.layout(frm).text(keys[:lead]) + self.sh.layout(to).text(keys[lead:])

    def _make_fix(self, typed, alt, frm, to, trailing, showing_alt):
        return Fix(alt, typed, Decider.core(typed) or typed.lower(), frm, to, trailing, showing_alt)

    # DEL-байти стирають лише в терміналі; звичайне поле без підкресленого слова править текст через IBus
    def retype(self, c, n, text):
        self.outbox.send([DEL] * n + [text] if self.real_term(c) else [(n, text)], c)

    def handle_term(self, kc, shift, caps, other, c):
        sh = self.sh
        self.outbox.flush(c)
        if other:
            self.buf = []
            self.forced = False
            self.last_fix = None
            self.word_end = 0
            return False
        if kc == KEY_BACKSPACE:
            if self.buf:
                self.buf.pop()
                if not self.buf:
                    self.forced = False
                self.word_end = 0
                return False
            self.word_end = 2 if self.word_end == 1 else 0
            # Backspace після виправлення стирає пробіл; відкат лишається на подвійному Shift, поки слово ціле
            self.backspace_fix()
            return False
        if kc in (KEY_SPACE, KEY_ENTER, KEY_KPENTER, KEY_TAB):
            self.last_fix = None
            self.word_end = 0
            if not self.buf:
                return False
            if kc == KEY_SPACE:
                self.word_end = 1
            keys, self.buf = self.buf, []
            was_forced, self.forced = self.forced, False
            if kc != KEY_SPACE or was_forced:
                return False  # Enter і Tab не чіпаю: перенос і відправка важливіші
            frm = sh.mode
            to = frm.other
            typed = sh.layout(frm).text(keys)
            alt = self.dot_fix(keys, to, self.alt_text(keys, frm, to))
            tainted = self.is_tainted(keys)
            if not tainted and self.auto_on(c) and sh.decider.ignored_fix(typed, alt, frm, to):
                # слово у винятках: лишаю як є, але подвійний Shift перекладе його і прибере виняток
                self.last_fix = self._make_fix(typed, alt, frm, to, True, False)
            elif not tainted and self.auto_on(c) and sh.decider.wrong(typed, alt, frm, to):
                sh.mode = to
                sh.record_fix(typed, alt, Decider.core(typed) or typed.lower())
                self.retype(c, len(keys) + 1, alt + " ")
                self.last_fix = self._make_fix(typed, alt, frm, to, True, True)
            # слово лишилось англійським і закінчилось на «/»: це крапка
            if sh.mode is Lang.en and frm is Lang.en and not (self.last_fix and self.last_fix.showing_alt) \
                    and self.ends_with_slash_key(keys):
                self.retype(c, 2, ". ")
            return False
        self.last_fix = None
        if kc not in CHAR_KEYS:
            self.buf = []
            self.forced = False
            self.word_end = 0
            return False
        k = KeyStroke(kc, shift, caps)
        if self.slash_as_dot(k):
            self.word_end = 0
            c.insert(".")
            return True
        self.word_end = 0
        if self.is_word_key(kc) or (self.buf and not self.is_boundary_symbol(k)) or self.is_lead_symbol(k):
            self.buf.append(k)
        elif self.buf:
            # кома, дужка, цифра одразу після слова: слово закінчилось, вирішую його так само, як на пробілі
            keys, self.buf = self.buf, []
            was_forced, self.forced = self.forced, False
            frm = sh.mode
            to = frm.other
            typed = sh.layout(frm).text(keys)
            alt = self.dot_fix(keys, to, self.alt_text(keys, frm, to))
            if not was_forced and not self.is_tainted(keys) and self.auto_on(c) \
                    and sh.decider.wrong(typed, alt, frm, to):
                sh.mode = to
                sh.record_fix(typed, alt, Decider.core(typed) or typed.lower())
                sym = sh.layout(to).char(k)
                c.insert(sym)  # символ одразу, щоб клавіша не пішла сирою
                self.retype(c, len(keys) + 1, alt + sym)  # далі перенабираю слово разом із ним
                return True
        c.insert(sh.layout(sh.mode).char(k))
        return True

    def flip_term(self, c):
        if not self.buf:
            r = self.toggle_fix()
            if r:
                self.retype(c, r[0], r[1])
                return
        self.sh.mode = self.sh.mode.other
        self.last_fix = None
        if not self.buf:
            return
        self.forced = True
        self.retype(c, len(self.buf), self.sh.layout(self.sh.mode).text(self.buf))

    def show_marked(self, c):
        c.set_marked(self.sh.layout(self.sh.mode).text(self.buf))

    def commit_word(self, c, decide=True):
        if not self.buf:
            return ""
        sh = self.sh
        frm = sh.mode
        to = frm.other
        typed = sh.layout(frm).text(self.buf)
        alt = self.dot_fix(self.buf, to, self.alt_text(self.buf, frm, to))
        out = self.dot_fix(self.buf, frm, typed)
        self.last_fix = None
        ok = decide and not self.forced and not self.is_tainted(self.buf) and self.auto_on(c)
        if ok and sh.decider.wrong(typed, alt, frm, to):
            out = alt
            sh.mode = to
            sh.record_fix(typed, alt, Decider.core(typed) or typed.lower())
            self.last_fix = self._make_fix(typed, alt, frm, to, False, True)
        elif ok and sh.decider.ignored_fix(typed, alt, frm, to):
            self.last_fix = self._make_fix(typed, alt, frm, to, False, False)
        c.set_marked("")
        c.insert(out)
        self.buf = []
        self.forced = False
        return out

    # reset/focus-out: підкреслене слово вставляє сам демон IBus (режим COMMIT) або клієнт з client_commit_preedit,
    # як gnome-shell. Вставити його ще й тут — буде двічі.
    def drop(self, c):
        if self.is_term(c):
            self.outbox.flush(c)
        self.buf = []
        self.forced = False
        self.last_fix = None
        self.word_end = 0

    def flip(self, c):
        if not self.buf and self.last_fix is not None:
            saved = replace(self.last_fix)
            r = self.toggle_fix()
            if not r or not c.replace_before(r[0], r[1]):
                if r:  # поле не вміє замінювати текст: повертаю як було
                    if saved.showing_alt:
                        self.sh.forget(saved.word)
                        self.sh.mode = saved.to
                    else:
                        self.sh.remember(saved.word)
                        self.sh.mode = saved.frm
                self.last_fix = None
            return
        self.sh.mode = self.sh.mode.other
        if self.buf:
            self.forced = True
            self.show_marked(c)
        self.last_fix = None

    def backspace_fix(self):
        f = self.last_fix
        if f is None:
            return
        if f.trailing:
            f.trailing = False
        else:
            self.last_fix = None

    # перекинути автовиправлене слово: переклад <-> як набрав. Відкат кладе слово у винятки, повернення прибирає.
    def toggle_fix(self):
        f = self.last_fix
        if f is None:
            return None
        tail = " " if f.trailing else ""
        old = (f.alt if f.showing_alt else f.orig) + tail
        f.showing_alt = not f.showing_alt
        new = (f.alt if f.showing_alt else f.orig) + tail
        if f.showing_alt:
            self.sh.forget(f.word)
            self.sh.mode = f.to
        else:
            self.sh.remember(f.word)
            self.sh.mode = f.frm
        return len(old), new

    def modifier(self, kc, down, other, c, now=None):
        if kc not in (KEY_LEFTSHIFT, KEY_RIGHTSHIFT):
            self.shift_clean = False
            return
        if down:
            self.shift_clean = not other
            return
        if not self.shift_clean:
            return
        self.shift_clean = False
        now = time.monotonic() if now is None else now
        if now - self.last_shift_tap < 0.4:
            self.last_shift_tap = 0.0
            if self.is_term(c):
                self.flip_term(c)
            else:
                self.flip(c)
        else:
            self.last_shift_tap = now

    def handle(self, kc, shift, caps, other, c):
        self.sh.sync_ignore()
        self.shift_clean = False
        self.last_shift_tap = 0.0
        if self.is_term(c):
            return self.handle_term(kc, shift, caps, other, c)
        if other:
            self.commit_word(c, decide=False)
            self.last_fix = None
            self.word_end = 0
            return False
        if kc == KEY_BACKSPACE:
            if self.buf:
                self.buf.pop()
                if not self.buf:
                    self.forced = False
                self.show_marked(c)
                self.word_end = 0
                return True
            self.word_end = 2 if self.word_end == 1 else 0
            # Backspace після виправлення просто стирає пробіл (щоб поставити крапку); відкат лишається на Shift
            self.backspace_fix()
            return False
        if kc == KEY_SPACE:
            self.word_end = 1 if self.buf else 0
            self.commit_word(c)
            c.insert(" ")
            if self.last_fix is not None:
                self.last_fix.trailing = True
            return True
        if kc in (KEY_ENTER, KEY_KPENTER, KEY_TAB):  # слово вставляю, саму клавішу віддаю апці
            self.commit_word(c)
            self.last_fix = None
            self.word_end = 0
            return False
        self.last_fix = None
        if kc not in CHAR_KEYS:  # стрілки, Esc, F-клавіші
            self.commit_word(c)
            self.word_end = 0
            return False
        k = KeyStroke(kc, shift, caps)
        if self.slash_as_dot(k):
            self.word_end = 0
            c.insert(".")
            return True
        self.word_end = 0
        if self.is_word_key(kc) or (self.buf and not self.is_boundary_symbol(k)) or self.is_lead_symbol(k):
            self.buf.append(k)
            self.show_marked(c)
            return True
        # цифри й розділові поза словом: як у поточній мові
        self.commit_word(c)
        c.insert(self.sh.layout(self.sh.mode).char(k))
        return True
