# Ядро Перекладки для Linux: карти розкладок з xkbcommon, словники, рішення «слово набране не в тій розкладці».
import ctypes
import ctypes.util
import math
import os
from dataclasses import dataclass
from enum import Enum

EN_ID = "us"
UK_ID = "ua"
UK_LAYOUTS = [("ua", "Ukrainian"), ("ua(winkeys)", "Ukrainian (Windows)"), ("ua(macOS)", "Ukrainian (macOS)")]

# evdev-коди клавіш (як їх дає IBus)
KEY_BACKSPACE, KEY_TAB, KEY_ENTER, KEY_KPENTER, KEY_SPACE, KEY_SLASH = 14, 15, 28, 96, 57, 53
KEY_LEFTSHIFT, KEY_RIGHTSHIFT = 42, 54
# клавіші з символами: ряд цифр, три ряди літер, бекслеш і ISO-клавіша біля лівого Shift
CHAR_KEYS = frozenset([*range(2, 14), *range(16, 28), *range(30, 42), 43, *range(44, 54), 86])


class Lang(Enum):
    en = "en"
    uk = "uk"

    @property
    def other(self):
        return Lang.uk if self is Lang.en else Lang.en


@dataclass(frozen=True)
class KeyStroke:
    kc: int
    shift: bool = False
    caps: bool = False


class _RuleNames(ctypes.Structure):
    _fields_ = [(n, ctypes.c_char_p) for n in ("rules", "model", "layout", "variant", "options")]


_xkb = None


def _xkblib():
    global _xkb
    if _xkb is None:
        lib = ctypes.CDLL(ctypes.util.find_library("xkbcommon") or "libxkbcommon.so.0")
        lib.xkb_context_new.restype = ctypes.c_void_p
        lib.xkb_context_new.argtypes = [ctypes.c_int]
        lib.xkb_keymap_new_from_names.restype = ctypes.c_void_p
        lib.xkb_keymap_new_from_names.argtypes = [ctypes.c_void_p, ctypes.POINTER(_RuleNames), ctypes.c_int]
        lib.xkb_keymap_mod_get_index.restype = ctypes.c_uint32
        lib.xkb_keymap_mod_get_index.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
        lib.xkb_state_new.restype = ctypes.c_void_p
        lib.xkb_state_new.argtypes = [ctypes.c_void_p]
        lib.xkb_state_update_mask.argtypes = [ctypes.c_void_p] + [ctypes.c_uint32] * 6
        lib.xkb_state_key_get_utf8.restype = ctypes.c_int
        lib.xkb_state_key_get_utf8.argtypes = [ctypes.c_void_p, ctypes.c_uint32, ctypes.c_char_p, ctypes.c_size_t]
        for f in ("xkb_state_unref", "xkb_keymap_unref", "xkb_context_unref"):
            getattr(lib, f).argtypes = [ctypes.c_void_p]
        _xkb = lib
    return _xkb


def parse_layout_id(layout_id):
    if "(" in layout_id and layout_id.endswith(")"):
        name, variant = layout_id[:-1].split("(", 1)
        return name, variant
    return layout_id, ""


class Layout:
    def __init__(self, layout_id, lang):
        self.lang = lang
        self.plain = {}
        self.shifted = {}
        self.reverse = {}
        lib = _xkblib()
        name, variant = parse_layout_id(layout_id)
        ctx = lib.xkb_context_new(0)
        names = _RuleNames(b"evdev", b"pc105", name.encode(), variant.encode(), b"")
        keymap = lib.xkb_keymap_new_from_names(ctx, ctypes.byref(names), 0) if ctx else None
        if not keymap:
            if ctx:
                lib.xkb_context_unref(ctx)
            raise ValueError(f"нема розкладки {layout_id}")
        shift_mask = 1 << lib.xkb_keymap_mod_get_index(keymap, b"Shift")
        buf = ctypes.create_string_buffer(16)
        for shift in (False, True):
            state = lib.xkb_state_new(keymap)
            lib.xkb_state_update_mask(state, shift_mask if shift else 0, 0, 0, 0, 0, 0)
            for kc in sorted(CHAR_KEYS):
                n = lib.xkb_state_key_get_utf8(state, kc + 8, buf, len(buf))
                s = buf.raw[:n].decode("utf-8", "replace") if n > 0 else ""
                (self.shifted if shift else self.plain)[kc] = s
                if s and s[0] not in self.reverse:
                    self.reverse[s[0]] = (kc, shift)
            lib.xkb_state_unref(state)
        lib.xkb_keymap_unref(keymap)
        lib.xkb_context_unref(ctx)

    def char(self, k):
        s = (self.shifted if k.shift else self.plain).get(k.kc, "")
        if k.caps and s.isalpha():
            return s.lower() if k.shift else s.upper()
        return s

    def text(self, keys):
        return "".join(self.char(k) for k in keys)

    def is_word_key(self, kc):
        c = self.plain.get(kc, "")[:1]
        return bool(c) and (c.isalpha() or c == "ʼ" or (c == "'" and self.lang is Lang.uk))

    def keys(self, text):
        out = []
        for c in text:
            if self.lang is Lang.uk and c in "'ʼ":
                hit = self.reverse.get("ʼ") or self.reverse.get("'")
            else:
                hit = self.reverse.get(c)
            if hit is None:
                return None
            out.append(KeyStroke(hit[0], hit[1]))
        return out


class Spell:
    # hunspell-словники через enchant; без словника мови перевірка просто каже «не знаю»
    CODES = {Lang.en: ("en_US", "en_GB", "en"), Lang.uk: ("uk_UA", "uk")}

    def __init__(self):
        self.dicts = {}
        try:
            lib = ctypes.CDLL(ctypes.util.find_library("enchant-2") or "libenchant-2.so.2")
        except OSError:
            return
        lib.enchant_broker_init.restype = ctypes.c_void_p
        lib.enchant_broker_request_dict.restype = ctypes.c_void_p
        lib.enchant_broker_request_dict.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
        lib.enchant_dict_check.restype = ctypes.c_int
        lib.enchant_dict_check.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_ssize_t]
        self.lib = lib
        self.broker = lib.enchant_broker_init()
        for lang, codes in self.CODES.items():
            for code in codes:
                d = lib.enchant_broker_request_dict(self.broker, code.encode())
                if d:
                    self.dicts[lang] = d
                    break

    def has(self, lang):
        return lang in self.dicts

    def check(self, word, lang):
        d = self.dicts.get(lang)
        if not d:
            return False
        b = word.encode("utf-8")
        return self.lib.enchant_dict_check(d, b, len(b)) == 0


_spell = None


def spell():
    global _spell
    if _spell is None:
        _spell = Spell()
    return _spell


class Lexicon:
    def __init__(self, lang, path, extra=None):
        self.lang = lang
        self.freq = {}
        self.tri = {}
        self.bi = {}
        self.alphabet = set()
        try:
            with open(path, encoding="utf-8") as fh:
                lines = fh.read().split("\n")
        except OSError:
            lines = []
        for line in lines:
            p = line.split("\t")
            if len(p) != 2:
                continue
            try:
                self._add(p[0], int(p[1]))
            except ValueError:
                continue
        # extra: слова через пробіл, рядки з # пропускаю (формат tools/slang)
        try:
            with open(extra, encoding="utf-8") as fh:
                for line in fh:
                    if not line.startswith("#"):
                        for w in line.split():
                            self._add(w.lower().replace("ʼ", "'"), 10)
        except (OSError, TypeError):
            pass

    def _add(self, w, f):
        self.freq[w] = f
        padded = "^^" + w + "$"
        weight = 1 + int(math.log2(f)) if f > 0 else 1
        tri, bi = self.tri, self.bi
        for i in range(2, len(padded)):
            t = padded[i - 2:i + 1]
            tri[t] = tri.get(t, 0) + weight
            b = t[:2]
            bi[b] = bi.get(b, 0) + weight
            self.alphabet.add(padded[i])

    def known(self, w):
        if self.freq.get(w, 0) >= 3:
            return True
        if len(w) < 2:
            return False
        return spell().check(w, self.lang)

    def score(self, w):
        padded = "^^" + w + "$"
        v = float(max(len(self.alphabet), 30))
        s = 0.0
        for i in range(2, len(padded)):
            t = self.tri.get(padded[i - 2:i + 1], 0)
            b = self.bi.get(padded[i - 2:i], 0)
            s += math.log((t + 0.1) / (b + 0.1 * v))
        return s / (len(padded) - 2)


class Decider:
    SINGLE = {Lang.uk: set("війзуаояє"), Lang.en: {"a", "i"}}

    def __init__(self, resources, ignore, extra=None):
        self.lex = {lang: Lexicon(lang, os.path.join(resources, f"{lang.value}.words"),
                                  os.path.join(extra, f"{lang.value}.txt") if extra else None) for lang in Lang}
        self.ignore = set(ignore)
        self.margin = 2.0

    @staticmethod
    def core(s):
        chars = list(s.lower().replace("ʼ", "'").replace("’", "'"))
        while chars and not chars[0].isalpha():
            chars.pop(0)
        while chars and not chars[-1].isalpha():
            chars.pop()
        if not chars:
            return None
        if any(not c.isalpha() and c != "'" for c in chars):
            return None
        return "".join(chars)

    # слово стоїть у винятках, а без них було б перекладене
    def ignored_fix(self, typed, alt, frm, to):
        t = Decider.core(typed) or typed.lower()
        if t not in self.ignore:
            return False
        saved, self.ignore = self.ignore, set()
        try:
            return self.wrong(typed, alt, frm, to)
        finally:
            self.ignore = saved

    # True: typed (у розкладці frm) це насправді alt (у розкладці to)
    def wrong(self, typed, alt, frm, to):
        a = Decider.core(alt)
        if a is None:
            return False
        t = Decider.core(typed)
        # «nht,f»: розділові всередині набраного, а в іншій розкладці це чисте слово «треба»
        if t is None:
            return len(a) >= 2 and typed.lower() not in self.ignore and self.lex[to].known(a)
        if t in self.ignore:
            return False
        # «,elm»: кома на краю в іншій розкладці буква («будь»), тож слово довше там, де воно справжнє
        if len(a) > len(t) and self.lex[to].known(a):
            return True
        if len(t) == 1 or len(a) == 1:
            return len(t) == 1 and len(a) == 1 and t not in self.SINGLE[frm] and a in self.SINGLE[to]
        lf, lt = self.lex[frm], self.lex[to]
        if lf.known(t):
            return False
        if lt.known(a):
            return True
        if len(t) < 4:
            return False
        st, sa = lf.score(t), lt.score(a)
        return sa - st > self.margin and sa > -3.2
