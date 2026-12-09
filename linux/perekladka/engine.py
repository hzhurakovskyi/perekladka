# IBus-обгортка: клавіші з IBus -> Controller, текст і меню назад у IBus.
import os
import subprocess
import sys
import time

import gi

gi.require_version("IBus", "1.0")
from gi.repository import GLib, IBus  # noqa: E402

from .controller import RELEASES_URL, TERMINALS, Controller, Shared  # noqa: E402
from .core import UK_LAYOUTS  # noqa: E402

COMPONENT = "org.freedesktop.IBus.Perekladka"
ENGINE = "perekladka"
VERSION = "0.1.0"

M = IBus.ModifierType
OTHER_MODS = M.CONTROL_MASK | M.MOD1_MASK | M.MOD4_MASK | M.MOD5_MASK | M.SUPER_MASK | M.HYPER_MASK | M.META_MASK
MODIFIER_KEYVALS = {IBus.KEY_Shift_L, IBus.KEY_Shift_R, IBus.KEY_Control_L, IBus.KEY_Control_R, IBus.KEY_Alt_L,
                    IBus.KEY_Alt_R, IBus.KEY_Super_L, IBus.KEY_Super_R, IBus.KEY_Meta_L, IBus.KEY_Meta_R,
                    IBus.KEY_Hyper_L, IBus.KEY_Hyper_R, IBus.KEY_ISO_Level3_Shift, IBus.KEY_Caps_Lock}
# клієнти, за якими не видно справжньої апки (GNOME на Wayland шле все від імені gnome-shell)
ANONYMOUS_CLIENTS = {"", "gnome-shell", "fake", "ibus-ui-gtk3"}


def _schedule(delay, fn):
    def tick():
        fn()
        return False
    GLib.timeout_add(max(1, int(delay * 1000)), tick)


def _open(uri):
    try:
        subprocess.Popen(["xdg-open", uri], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                         start_new_session=True)
    except OSError:
        pass


# увімкнути журнал: touch ~/.config/perekladka/debug  →  ~/.config/perekladka/debug.log (там видно набраний текст,
# крім полів пароля; паролі в терміналі, напр. sudo, IBus від звичайного тексту не відрізняє)
def _log(*parts):
    sh = Shared.s()
    d = os.path.dirname(sh.settings_file)
    if not os.path.exists(os.path.join(d, "debug")):
        return
    try:
        fd = os.open(os.path.join(d, "debug.log"), os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
        with open(fd, "a", encoding="utf-8") as fh:
            fh.write(f"{time.monotonic():.3f} " + " ".join(str(p) for p in parts) + "\n")
    except OSError:
        pass


def _text(s):
    return IBus.Text.new_from_string(s)


class Engine(IBus.Engine):
    __gtype_name__ = "PerekladkaEngine"

    def __init__(self, bus, path):
        try:
            super().__init__(connection=bus.get_connection(), object_path=path, has_focus_id=True)
        except TypeError:
            super().__init__(connection=bus.get_connection(), object_path=path)
        self.ctl = Controller(schedule=_schedule)
        self.purpose = IBus.InputPurpose.FREE_FORM
        self.client_name = ""
        self.caps = 0
        self.focused = False
        self.batching = False
        self.pending = []
        self.pending_marked = None
        Shared.s().listeners.append(self.refresh_props)

    # За одну клавішу в клієнт іде щонайбільше один commit: на Wayland (text-input-v3) другий commit до «done»
    # заміняє перший, і слово перед пробілом зникало.
    def _batch(self, fn):
        self.batching, self.pending, self.pending_marked = True, [], None
        try:
            return fn()
        finally:
            self.batching = False
            self._flush()

    def _flush(self):
        text, marked = "".join(self.pending), self.pending_marked
        self.pending, self.pending_marked = [], None
        if marked is not None and (text or not marked):
            self._preedit("")
        if text:
            _log("commit", repr(text))
            self.commit_text(_text(text))
        if marked:
            self._preedit(marked)

    def insert(self, s):
        if not s:
            return
        if self.batching:
            self.pending.append(s)
        else:
            _log("commit", repr(s))
            self.commit_text(_text(s))

    def set_marked(self, s):
        if self.batching:
            self.pending_marked = s
        else:
            self._preedit(s)

    def _preedit(self, s):
        t = _text(s)
        if s:
            attrs = IBus.AttrList()
            attrs.append(IBus.Attribute.new(IBus.AttrType.UNDERLINE, IBus.AttrUnderline.SINGLE, 0, len(s)))
            t.set_attributes(attrs)
        self.update_preedit_text_with_mode(t, len(s), bool(s), IBus.PreeditFocusMode.COMMIT)

    def replace_before(self, n, s):
        if self.batching and (self.pending or self.pending_marked is not None):
            self.batching = False
            self._flush()
            self.batching = True
        _log("replace", n, repr(s))
        if self.caps & IBus.Capabilite.SURROUNDING_TEXT:
            self.delete_surrounding_text(-n, n)
        else:
            for _ in range(n):
                self.forward_key_event(IBus.KEY_BackSpace, 14, 0)
                self.forward_key_event(IBus.KEY_BackSpace, 14, M.RELEASE_MASK)
        self.insert(s)
        return True

    def app_id(self):
        name = self.client_name.split(":", 1)[-1] if ":" in self.client_name else self.client_name
        name = os.path.basename(name)
        return "" if name in ANONYMOUS_CLIENTS else name

    def is_terminal(self):
        return self.purpose == IBus.InputPurpose.TERMINAL or self.app_id().lower() in TERMINALS

    def has_preedit(self):
        return bool(self.caps & IBus.Capabilite.PREEDIT_TEXT)

    def secret(self):
        return self.purpose in (IBus.InputPurpose.PASSWORD, IBus.InputPurpose.PIN)

    def do_process_key_event(self, keyval, keycode, state):
        if self.secret():  # поле пароля: не обробляю і не пишу в журнал
            return False
        r = self._batch(lambda: self._key(keyval, keycode, state))
        _log("key", IBus.keyval_name(keyval), keycode, hex(state), "->", r)
        return r

    def _key(self, keyval, keycode, state):
        down = not state & M.RELEASE_MASK
        other = bool(state & OTHER_MODS)
        if keyval in MODIFIER_KEYVALS:
            self.ctl.modifier(keycode, down, other, self)
            return False
        if not down:
            return False
        return self.ctl.handle(keycode, bool(state & M.SHIFT_MASK), bool(state & M.LOCK_MASK), other, self)

    def _focus(self, client=""):
        _log("focus", repr(client), "caps", hex(self.caps), "purpose", int(self.purpose))
        self.client_name = client or ""
        self.focused = True
        self.refresh_props()

    def do_focus_in(self):
        self._focus()

    def do_focus_in_id(self, object_path, client):
        self._focus(client)

    def do_focus_out(self):
        self.focused = False
        self.ctl.drop(self)

    def do_focus_out_id(self, object_path):
        self.do_focus_out()

    def do_reset(self):
        _log("reset")
        self.ctl.drop(self)

    def do_enable(self):
        self.refresh_props()

    def do_disable(self):
        self.ctl.drop(self)

    def do_set_capabilities(self, caps):
        self.caps = caps

    def do_set_content_type(self, purpose, hints):
        _log("content-type", int(purpose), int(hints))
        self.purpose = purpose

    def do_destroy(self):
        try:
            Shared.s().listeners.remove(self.refresh_props)
        except ValueError:
            pass
        IBus.Engine.do_destroy(self)

    def refresh_props(self):
        if self.focused:
            self.register_properties(self.build_props())

    def build_props(self):
        sh = Shared.s()
        props = IBus.PropList()

        def item(key, label, kind=IBus.PropType.NORMAL, on=None, sensitive=True, sub=None, to=None):
            p = IBus.Property(key=key, prop_type=kind, label=_text(label), tooltip=_text(label),
                              sensitive=sensitive, visible=True,
                              state=IBus.PropState.CHECKED if on else IBus.PropState.UNCHECKED)
            if sub is not None:
                p.set_sub_props(sub)
            (to or props).append(p)

        seps = iter(range(100))

        def sep():
            props.append(IBus.Property(key=f"sep:{next(seps)}", prop_type=IBus.PropType.SEPARATOR))

        item("auto", "Автопереклад слів", IBus.PropType.TOGGLE, on=sh.enabled)
        app = self.app_id()
        if app:
            item("app", f"Не перекладати в «{app}»", IBus.PropType.TOGGLE, on=app in sh.settings.excludedApps)
        item("count", f"Сьогодні виправлено: {sh.fixed_today}", sensitive=False)
        sep()

        rec = IBus.PropList()
        if not sh.recent:
            item("recent:none", "Ще нічого", sensitive=False, to=rec)
        else:
            item("recent:hint", "Клік: більше не перекладати слово", sensitive=False, to=rec)
            for i, (orig, alt, word) in enumerate(sh.recent):
                item(f"recent:{i}:{word}", f"{orig} → {alt}", IBus.PropType.TOGGLE,
                     on=word in sh.decider.ignore, to=rec)
        item("recent", "Останні виправлення", IBus.PropType.MENU, sub=rec)
        n = len(sh.decider.ignore)
        item("ignore:open", f"Винятки ({n})…" if n else "Винятків нема", sensitive=n > 0)
        if n:
            item("ignore:clear", "Очистити винятки")
        sep()

        lay = IBus.PropList()
        for lid, title in UK_LAYOUTS:
            item(f"layout:{lid}", title, IBus.PropType.RADIO, on=sh.settings.ukLayout == lid, to=lay)
        item("layout", "Українська розкладка", IBus.PropType.MENU, sub=lay)
        item("updates", "Перевірити оновлення…")
        sep()
        item("help", "Двічі Shift: перекинути слово туди-назад", sensitive=False)
        return props

    def do_property_activate(self, name, state):
        sh = Shared.s()
        on = state == IBus.PropState.CHECKED
        if name == "auto":
            sh.enabled = on
        elif name == "app":
            app = self.app_id()
            if app:
                if app in sh.settings.excludedApps:
                    sh.settings.excludedApps.remove(app)
                else:
                    sh.settings.excludedApps.append(app)
                sh.save()
        elif name.startswith("recent:") and name.count(":") >= 2:
            word = name.split(":", 2)[2]
            if word in sh.decider.ignore:
                sh.forget(word)
            else:
                sh.remember(word)
        elif name == "ignore:open":
            if not os.path.exists(sh.ignore_file):
                open(sh.ignore_file, "a").close()
            _open("file://" + sh.ignore_file)
        elif name == "ignore:clear":
            sh.clear_ignore()
        elif name.startswith("layout:") and on:
            sh.set_uk_layout(name.split(":", 1)[1])
        elif name == "updates":
            _open(RELEASES_URL)


class Factory(IBus.Factory):
    def __init__(self, bus):
        self.bus = bus
        self.n = 0
        super().__init__(connection=bus.get_connection(), object_path=IBus.PATH_FACTORY)

    def do_create_engine(self, name):
        self.n += 1
        return Engine(self.bus, f"/org/freedesktop/IBus/Engine/Perekladka/{self.n}")


def engine_desc(icon=""):
    return IBus.EngineDesc(name=ENGINE, longname="Перекладка", description="Укр/англ без перемикання розкладки",
                           language="uk", license="MIT", author="Perekladka", icon=icon, layout="us",
                           symbol="Аa", rank=0)


def main():
    IBus.init()
    bus = IBus.Bus()
    if not bus.is_connected():
        sys.exit("IBus не запущений")
    Shared.s()  # словники вантажу одразу, а не на першій клавіші
    loop = GLib.MainLoop()
    bus.connect("disconnected", lambda *_: loop.quit())
    factory = Factory(bus)
    if "--ibus" in sys.argv:
        bus.request_name(COMPONENT, 0)
    else:
        # ручний запуск для розробки: реєструю компонент сама, вибрати можна через `ibus engine perekladka`
        comp = IBus.Component(name=COMPONENT, description="Перекладка", version=VERSION, license="MIT",
                              author="Perekladka", homepage=RELEASES_URL, command_line="", textdomain="")
        comp.add_engine(engine_desc())
        bus.register_component(comp)
    loop.run()
    del factory
