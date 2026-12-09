// Перевірка рішення на словах: swiftc Sources/Core.swift Tests/selftest.swift
import AppKit
let en = Layout(id: EN_ID, lang: .en)!, uk = Layout(id: UK_ID, lang: .uk)!
let d = Decider(resources: URL(fileURLWithPath: CommandLine.arguments[1]), ignore: [])
func check(_ word: String, _ lang: Lang) -> (miss: Bool, fp: Bool) {
    let me = lang == .en ? en : uk, other = lang == .en ? uk : en
    guard let keys = me.keys(for: word) else { return (false, false) }
    let wrongTyped = other.text(keys)  // людина забула перемкнути
    let miss = !d.wrong(typed: wrongTyped, alt: word, from: other.lang, to: me.lang)
    let fp = d.wrong(typed: word, alt: wrongTyped, from: me.lang, to: other.lang)
    if miss { print("ПРОПУСК", wrongTyped, "->", word) }
    if fp { print("ЗАЙВЕ", word, "->", wrongTyped) }
    return (miss, fp)
}
let manual: [(String, Lang)] = ["привіт","деплой","мерджі","треба","глянь","зустріч","спринт","таска","робимо","завтра","пофіксила","реліз","сьогодні","людина","пам'ять","в","і","з"].map { ($0, .uk) }
  + ["hello","jira","kubernetes","merge","deploy","sprint","pr","api","backend","release","claude","github","dashboard","feature","review","a","i"].map { ($0, .en) }
var miss = 0, fp = 0
for (w, l) in manual { let r = check(w, l); miss += r.miss ? 1 : 0; fp += r.fp ? 1 : 0 }
print("ручні \(manual.count): пропусків \(miss), зайвих \(fp)")
var fpm = 0, n = 0
for l in [Lang.uk, .en] {
    for (w, _) in d.lex[l]!.freq.sorted(by: { $0.value > $1.value }).prefix(3000) {
        let me = l == .en ? en : uk, other = l == .en ? uk : en
        guard let k = me.keys(for: w) else { continue }
        n += 1; if d.wrong(typed: w, alt: other.text(k), from: l, to: other.lang) { fpm += 1; if fpm <= 10 { print("ЗАЙВЕ(маса)", w) } }
    }
}
var caught = 0, total = 0
for l in [Lang.uk, .en] {
    let me = l == .en ? en : uk, other = l == .en ? uk : en
    for (w, _) in d.lex[l]!.freq.sorted(by: { $0.value > $1.value }).prefix(3000) {
        guard let k = me.keys(for: w) else { continue }
        total += 1; if d.wrong(typed: other.text(k), alt: w, from: other.lang, to: l) { caught += 1 }
    }
}
print("маса: правильно набрані \(n), зайвих виправлень \(fpm); набрані не в тій розкладці \(total), виправлено \(caught)")
exit(miss + fp + fpm == 0 ? 0 : 1)
