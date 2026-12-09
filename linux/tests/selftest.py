# Перевірка рішення на словах: python3 linux/tests/selftest.py [Lexicon/public]
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from perekladka.core import EN_ID, UK_ID, Decider, Lang, Layout, spell  # noqa: E402

res = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "..", "Lexicon", "public")
en, uk = Layout(EN_ID, Lang.en), Layout(UK_ID, Lang.uk)
d = Decider(res, [], os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "extra"))
for lang in Lang:
    if not spell().has(lang):
        print(f"УВАГА: нема hunspell-словника {lang.value}, результат буде гіршим")


def pair(lang):
    return (en, uk) if lang is Lang.en else (uk, en)


def check(word, lang):
    me, other = pair(lang)
    keys = me.keys(word)
    if keys is None:
        return False, False
    wrong_typed = other.text(keys)  # людина забула перемкнути
    miss = not d.wrong(wrong_typed, word, other.lang, me.lang)
    fp = d.wrong(word, wrong_typed, me.lang, other.lang)
    if miss:
        print("ПРОПУСК", wrong_typed, "->", word)
    if fp:
        print("ЗАЙВЕ", word, "->", wrong_typed)
    return miss, fp


manual = [(w, Lang.uk) for w in ["привіт", "деплой", "мерджі", "треба", "глянь", "зустріч", "спринт", "таска",
                                 "робимо", "завтра", "пофіксила", "реліз", "сьогодні", "людина", "пам'ять",
                                 "в", "і", "з"]] + \
         [(w, Lang.en) for w in ["hello", "jira", "kubernetes", "merge", "deploy", "sprint", "pr", "api", "backend",
                                 "release", "claude", "github", "dashboard", "feature", "review", "a", "i"]]
miss = fp = 0
for w, l in manual:
    m, f = check(w, l)
    miss += m
    fp += f
print(f"ручні {len(manual)}: пропусків {miss}, зайвих {fp}")

fpm = n = caught = total = 0
for l in Lang:
    me, other = pair(l)
    for w, _ in sorted(d.lex[l].freq.items(), key=lambda x: -x[1])[:3000]:
        k = me.keys(w)
        if k is None:
            continue
        n += 1
        if d.wrong(w, other.text(k), l, other.lang):
            fpm += 1
            if fpm <= 10:
                print("ЗАЙВЕ(маса)", w)
        total += 1
        if d.wrong(other.text(k), w, other.lang, l):
            caught += 1
print(f"маса: правильно набрані {n}, зайвих виправлень {fpm}; набрані не в тій розкладці {total}, виправлено {caught}")
sys.exit(0 if miss + fp + fpm == 0 else 1)
