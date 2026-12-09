# Прогін логіки мови вводу на фейковому полі: клавіші -> що опинилось у тексті.
# PEREKLADKA_SUPPORT=$(mktemp -d) python3 linux/tests/flow.py
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
os.environ.setdefault("PEREKLADKA_LEXICON", os.path.join(os.path.dirname(__file__), "..", "..", "Lexicon", "public"))
if "PEREKLADKA_SUPPORT" not in os.environ:
    import tempfile
    os.environ["PEREKLADKA_SUPPORT"] = tempfile.mkdtemp()

from perekladka.controller import Controller, Shared  # noqa: E402
from perekladka.core import KEY_BACKSPACE, KEY_ENTER, KEY_LEFTSHIFT, KEY_SLASH, KEY_SPACE, UK_ID, Lang  # noqa: E402


class Field:
    def __init__(self):
        self.text = ""
        self.marked = ""

    def insert(self, s):
        self.marked = ""
        for ch in s:
            if ch == "\x7f" and self.del_erases:
                self.text = self.text[:-1]
            else:
                self.text += ch

    def set_marked(self, s):
        self.marked = s

    def replace_before(self, n, s):
        if len(self.text) < n:
            return False
        self.text = self.text[:len(self.text) - n] + s
        return True

    def unhandled(self, kc):
        if kc == KEY_SPACE:
            self.text += " "
        elif kc == KEY_BACKSPACE:
            self.text = self.text[:-1]
        elif kc == KEY_ENTER:
            self.text += "⏎"

    def app_id(self):
        return "test"

    preedit = True
    del_erases = True  # DEL стирає лише в терміналі, звичайне поле вставить його як символ

    def is_terminal(self):
        return False

    def has_preedit(self):
        return self.preedit


sh = Shared.s()
en = sh.en


def press(c, f, kc, shift=False):
    if not c.handle(kc, shift, False, False, f):
        f.unhandled(kc)
    c.outbox.flush(f)


clock = [100.0]


def shift_tap(c, f):
    clock[0] += 0.1
    c.modifier(KEY_LEFTSHIFT, True, False, f, now=clock[0])
    c.modifier(KEY_LEFTSHIFT, False, False, f, now=clock[0])
    c.outbox.flush(f)


def double_shift(c, f):
    shift_tap(c, f)
    shift_tap(c, f)
    clock[0] += 1


# тисне клавіші, на яких text лежить у розкладці lay; що вийде, вирішує мова вводу
def type_(c, f, text, lay):
    for ch in text:
        if ch == " ":
            press(c, f, KEY_SPACE)
            continue
        if ch == "⏎":
            press(c, f, KEY_ENTER)
            continue
        ks = lay.keys(ch)
        if not ks:
            raise SystemExit(f"нема клавіші для {ch}")
        press(c, f, ks[0].kc, ks[0].shift)


fails = 0


def expect(name, got, want):
    global fails
    ok = got == want
    print("ок  " if ok else "БРАК", name, "→", f"«{got}»", "" if ok else f"(чекала «{want}»)")
    if not ok:
        fails += 1


TERM = False  # літери друкуються одразу: термінал або поле без підкресленого тексту
MODE = "app"


def fresh(mode):
    sh.mode = mode
    sh.decider.ignore = set()
    f = Field()
    c = Controller()
    c.terminal_override = {"app": False, "term": True, "nopreedit": None}[MODE]
    f.preedit = MODE != "nopreedit"
    f.del_erases = MODE == "term"
    c.outbox.hold = True
    return c, f


def has(w):
    return "є" if w in sh.decider.ignore else "нема"


for MODE in ("app", "term", "nopreedit"):
    TERM = MODE != "app"
    print({"app": "--- звичайна апка", "term": "--- термінал", "nopreedit": "--- поле без підкресленого тексту"}[MODE])
    uk = sh.uk
    # 1. Пише українською, термін англійською без перемикання
    c, f = fresh(Lang.uk)
    type_(c, f, "глянь ", uk); type_(c, f, "jira ", en); type_(c, f, "pr ", en); type_(c, f, "будь ласка ", uk)
    expect("укр речення з Jira і PR набраними в укр", f.text, "глянь jira pr будь ласка ")
    # 2. Забув перемкнути з англійської: українські слова набрані латиницею
    c, f = fresh(Lang.en); type_(c, f, "привіт треба деплой ", uk)
    expect("укр слова в англ режимі", f.text, "привіт треба деплой ")
    # 3. Звичайний англ текст не чіпає
    c, f = fresh(Lang.en); type_(c, f, "merge the release branch ", en)
    expect("англ текст", f.text, "merge the release branch ")
    # 4. Звичайний укр текст не чіпає
    c, f = fresh(Lang.uk); type_(c, f, "зроби мені звіт на завтра ", uk)
    expect("укр текст", f.text, "зроби мені звіт на завтра ")
    # 5. Підкреслене слово під час набору
    c, f = fresh(Lang.uk); type_(c, f, "при", uk)
    expect("під час набору", f.text if TERM else f.marked, "при")
    # 6. Подвійний Shift одразу після виправлення відкочує
    c, f = fresh(Lang.uk); type_(c, f, "jira ", en); double_shift(c, f)
    expect("відкат подвійним Shift", f.text, "ошкф ")
    # 6б. Backspace після виправлення стирає пробіл, і можна ставити крапку
    c, f = fresh(Lang.uk); type_(c, f, "глянь ", uk); type_(c, f, "jira ", en)
    press(c, f, KEY_BACKSPACE); press(c, f, KEY_SLASH)
    expect("пробіл геть, крапка", f.text, "глянь jira.")
    # 6в. Стер пробіл і тоді передумав: подвійний Shift усе ще відкочує
    c, f = fresh(Lang.uk); type_(c, f, "jira ", en); press(c, f, KEY_BACKSPACE); double_shift(c, f)
    expect("відкат після стертого пробілу", f.text, "ошкф")
    # 6г. Ще раз подвійний Shift: назад переклад і виняток зникає
    c, f = fresh(Lang.uk); type_(c, f, "jira ", en); double_shift(c, f)
    expect("після відкату виняток є", has("ошкф"), "є")
    double_shift(c, f)
    expect("назад переклад", f.text, "jira ")
    expect("виняток прибрано", has("ошкф"), "нема")
    # 6д. Те саме після стертого пробілу
    c, f = fresh(Lang.uk); type_(c, f, "jira ", en); press(c, f, KEY_BACKSPACE); double_shift(c, f); double_shift(c, f)
    expect("туди-назад без пробілу", f.text, "jira")
    # 6е. Слово у винятках: не перекладає, але подвійний Shift перекладає і прибирає виняток
    c, f = fresh(Lang.uk); sh.decider.ignore = {"ошкф"}; type_(c, f, "jira ", en)
    expect("виняток не перекладає", f.text, "ошкф ")
    double_shift(c, f)
    expect("Shift перекладає виняток", f.text, "jira ")
    expect("і прибирає його", has("ошкф"), "нема")
    # 6ж. Кома одразу після слова в чужій розкладці
    c, f = fresh(Lang.en); type_(c, f, "норм, ", uk)
    expect("кома після слова", f.text, "норм, ")
    # 6з. Крапка: англійське слово і клавіша, де в укр крапка
    c, f = fresh(Lang.uk); type_(c, f, "глянь ", uk); type_(c, f, "jira", en); type_(c, f, ". ", uk)
    expect("jira з крапкою", f.text, "глянь jira. ")
    c, f = fresh(Lang.en); type_(c, f, "merge", en); type_(c, f, ". ", uk)
    expect("англ слово з крапкою", f.text, "merge. ")
    c, f = fresh(Lang.en); type_(c, f, "привіт. ", uk)
    expect("укр слово з крапкою в англ режимі", f.text, "привіт. ")
    c, f = fresh(Lang.en); type_(c, f, "and/or ", en)
    expect("слеш усередині не чіпаю", f.text, "and/or ")
    # 6и. Вимкнений автопереклад нічого не перекладає
    c, f = fresh(Lang.uk); sh.enabled = False; type_(c, f, "jira ", en); sh.enabled = True
    expect("вимкнено", f.text, "ошкф ")
    # 6к. Апка у винятках: не перекладає
    c, f = fresh(Lang.uk); sh.settings.excludedApps = ["test"]; type_(c, f, "jira ", en); sh.settings.excludedApps = []
    expect("апка у винятках", f.text, "ошкф ")
    # 6л. Лічильник і останні виправлення
    sh.recent = []; before = sh.fixed_today
    c, f = fresh(Lang.uk); type_(c, f, "jira ", en)
    expect("лічильник +1", str(sh.fixed_today - before), "1")
    expect("останнє виправлення", f"{sh.recent[0][0]}→{sh.recent[0][1]}" if sh.recent else "-", "ошкф→jira")
    # 6м. Розкладка ua(macOS), як мак-«Ukrainian»
    sh.set_uk_layout("ua(macOS)")
    c, f = fresh(Lang.en); type_(c, f, "привіт ", sh.uk)
    expect("розкладка ua(macOS)", f.text, "привіт ")
    sh.set_uk_layout(UK_ID); uk = sh.uk
    # 7. Подвійний Shift перекидає поточне слово
    c, f = fresh(Lang.uk); type_(c, f, "xyz", en)
    double_shift(c, f); press(c, f, KEY_SPACE)
    expect("подвійний Shift", f.text, "xyz ")
    # 8. Enter після слова не губиться
    c, f = fresh(Lang.uk); type_(c, f, "тепер⏎ний ", uk)
    expect("Enter після слова", f.text, "тепер⏎ний ")
    # 9. Enter одразу після терміна
    c, f = fresh(Lang.uk); type_(c, f, "глянь ", uk); type_(c, f, "jira⏎", en)
    expect("Enter одразу після терміна", f.text, "глянь ошкф⏎" if TERM else "глянь jira⏎")
    # 10. Термін і назад в українську в одному реченні
    c, f = fresh(Lang.uk); type_(c, f, "залий ", uk); type_(c, f, "hotfix ", en); type_(c, f, "на прод ", uk)
    expect("туди й назад", f.text, "залий hotfix на прод ")

    # 11. Розділові знаки в обох мовах
    for mode, lay, text in [(Lang.en, "uk", "привіт, як справи? "), (Lang.uk, "en", "hello, how are you? "),
                            (Lang.en, "uk", "зроби так: спочатку деплой; потім реліз. "),
                            (Lang.uk, "en", "note: first deploy; then release. "),
                            (Lang.en, "uk", "чому? бо так! "), (Lang.uk, "en", "wait... what? ")]:
        c, f = fresh(mode); type_(c, f, text, sh.uk if lay == "uk" else en)
        expect(f"розділові: {text.strip()}", f.text, text)
    # знак перед словом автопереклад лишає як набраний, слово за ним перекладає
    c, f = fresh(Lang.uk); type_(c, f, '"', sh.uk); type_(c, f, "jira ", en)
    expect("лапка перед терміном", f.text, '"jira ')
    c, f = fresh(Lang.en); type_(c, f, '"привіт" ', sh.uk)
    expect("знак перед словом як набраний", f.text, '@привіт" ')

    # 12. Ctrl після ручного перекидання не вимикає переклад наступного слова
    c, f = fresh(Lang.uk); type_(c, f, "xyz", en); double_shift(c, f)
    if not c.handle(22, False, False, True, f):  # Ctrl+U
        f.unhandled(22)
    type_(c, f, " привіт ", uk)
    expect("Ctrl після подвійного Shift", f.text[-7:], "привіт ")
    # 13. «/» після стрілки і Backspace лишається слешем
    c, f = fresh(Lang.en); type_(c, f, "merge ", en); press(c, f, 105); press(c, f, KEY_BACKSPACE); press(c, f, KEY_SLASH)
    expect("слеш після стрілки", f.text + f.marked, "merge/")
    # 14. ignore.txt, поправлений руками, підхоплюється одразу, з великої і з \r теж
    c, f = fresh(Lang.uk)
    with open(sh.ignore_file, "w", encoding="utf-8") as fh:
        fh.write("Ошкф\r\n")
    os.utime(sh.ignore_file, ns=(1, 1))
    type_(c, f, "jira ", en)
    expect("ручний виняток", f.text, "ошкф ")
    sh.clear_ignore()
    # 16. Символ у чужій розкладці: подвійний Shift перекидає його, винятків не додає
    c, f = fresh(Lang.uk); type_(c, f, "@", en); double_shift(c, f); type_(c, f, "amber ", en)
    expect("собачка подвійним Shift", f.text, "@amber ")
    expect("без винятків", "нема" if not sh.decider.ignore else "є", "нема")
    c, f = fresh(Lang.uk); type_(c, f, "/", en); double_shift(c, f); type_(c, f, "help ", en)
    expect("слеш подвійним Shift", f.text, "/help ")
    c, f = fresh(Lang.uk); type_(c, f, "/help", en); double_shift(c, f); press(c, f, KEY_SPACE)
    expect("слеш разом зі словом", f.text, "/help ")
    c, f = fresh(Lang.en); type_(c, f, "/", en); double_shift(c, f); double_shift(c, f); press(c, f, KEY_SPACE)
    expect("туди-назад символ", f.text, "/ ")
    c, f = fresh(Lang.uk); type_(c, f, '" 5', sh.uk); press(c, f, KEY_SPACE)
    expect("символ і цифра", f.text, '" 5 ')

# 15. Caps Lock і Shift разом дають малі літери, як заведено в xkb
h = en.keys("h")[0]
expect("Caps+Shift", en.char(type(h)(h.kc, True, True)) + sh.uk.char(type(h)(h.kc, True, True)), "hр")
expect("Caps", en.char(type(h)(h.kc, False, True)), "H")

sys.exit(0 if fails == 0 else 1)
