#!/usr/bin/env python3
"""Особистий словник: частоти слів uk/en з твоїх власних текстів (нотатки, документи в .md).
Використання: python3 tools/build_lexicon.py ~/Notes
Вихід: Lexicon/private/{uk,en}.words (слово\tчастота, freq>=2). Ця тека в .gitignore:
в особистому словнику імена людей і назви з твоєї роботи, у репо йому не місце."""
import os, re, sys, collections
if len(sys.argv) < 2: sys.exit("вкажи теку з текстами: python3 tools/build_lexicon.py ~/Notes")
ROOT = os.path.expanduser(sys.argv[1])
OUT = os.path.join(os.path.dirname(__file__), "..", "Lexicon", "private")
EN = "qwertyuiop[]asdfghjkl;'zxcvbnm,.`\\"
UK = "йцукенгшщзхїфівапролджєячсмитьбюґʼ"
en2uk = dict(zip(EN, UK)); uk2en = dict(zip(UK, EN))
TOK = re.compile(r"[\w'ʼ’]+")
CYR = re.compile(r"^[а-щьюяєіїґ]+(?:'[а-щьюяєіїґ]+)*$")
LAT = re.compile(r"^[a-z]+$")
uk, en = collections.Counter(), collections.Counter()
skip = {".git", "node_modules", ".obsidian", ".trash", "Archive"}
for dp, dns, fns in os.walk(ROOT):
    dns[:] = [d for d in dns if d not in skip]
    for fn in fns:
        if not fn.endswith(".md"): continue
        try: txt = open(os.path.join(dp, fn), encoding="utf-8", errors="ignore").read()
        except OSError: continue
        for t in TOK.findall(txt.lower()):
            t = t.replace("ʼ", "'").replace("’", "'").strip("'")
            if not 1 <= len(t) <= 24: continue
            if CYR.match(t): uk[t] += 1
            elif LAT.match(t): en[t] += 1
# слово, набране не в тій розкладці й так збережене, не має ставати "правильним"
def conv(w, m): return "".join(m.get(c, c) for c in w.replace("'", "ʼ"))
for w, f in list(en.items()):
    c = conv(w, en2uk).replace("ʼ", "'")
    if uk.get(c, 0) > f: del en[w]
for w, f in list(uk.items()):
    c = conv(w, uk2en)
    if en.get(c, 0) > f: del uk[w]
os.makedirs(OUT, exist_ok=True)
for name, cnt in (("uk", uk), ("en", en)):
    with open(os.path.join(OUT, f"{name}.words"), "w") as fh:
        for w, f in cnt.most_common():
            if f < 2: break
            fh.write(f"{w}\t{f}\n")
    print(name, sum(1 for f in cnt.values() if f >= 2), "words")
