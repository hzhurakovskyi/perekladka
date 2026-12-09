// Ядро Перекладки: карти розкладок ABC і Ukrainian-PC, словники, рішення «слово набране не в тій розкладці».
import AppKit
import Carbon

let EN_ID = "com.apple.keylayout.ABC"
let UK_ID = "com.apple.keylayout.Ukrainian-PC"

enum Lang: String { case en, uk }

struct KeyStroke { let kc: UInt16; let shift: Bool; let caps: Bool }

final class Layout {
    let lang: Lang
    var plain: [UInt16: String] = [:]
    var shifted: [UInt16: String] = [:]
    var reverse: [Character: (UInt16, Bool)] = [:]

    init?(id: String, lang: Lang) {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource],
              let src = list.first,
              let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        self.lang = lang
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        data.withUnsafeBytes { raw in
            let kl = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress!
            for kc in UInt16(0)...50 where kc != 36 && kc != 48 && kc != 49 {
                for shift in [false, true] {
                    var dead: UInt32 = 0, n = 0
                    var buf = [UniChar](repeating: 0, count: 4)
                    UCKeyTranslate(kl, kc, UInt16(kUCKeyActionDown), shift ? 2 : 0, UInt32(LMGetKbdType()),
                                   OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &n, &buf)
                    let s = String(utf16CodeUnits: buf, count: n)
                    if shift { shifted[kc] = s } else { plain[kc] = s }
                    if let c = s.first, reverse[c] == nil { reverse[c] = (kc, shift) }
                }
            }
        }
    }

    func char(_ k: KeyStroke) -> String {
        let s = (k.shift ? shifted[k.kc] : plain[k.kc]) ?? ""
        return k.caps && !k.shift ? s.uppercased() : s
    }
    func text(_ keys: [KeyStroke]) -> String { keys.map(char).joined() }
    func isWordKey(_ kc: UInt16) -> Bool {
        guard let c = plain[kc]?.first else { return false }
        return c.isLetter || c == "ʼ"
    }
    func keys(for text: String) -> [KeyStroke]? {
        var out: [KeyStroke] = []
        for var c in text {
            if c == "'" && lang == .uk { c = "ʼ" }
            guard let (kc, sh) = reverse[c] else { return nil }
            out.append(KeyStroke(kc: kc, shift: sh, caps: false))
        }
        return out
    }
}

final class Lexicon {
    let lang: Lang
    var freq: [String: Int] = [:]
    var tri: [String: Int] = [:]
    var bi: [String: Int] = [:]
    var alphabet = Set<Character>()

    init(lang: Lang, file: URL) {
        self.lang = lang
        guard let txt = try? String(contentsOf: file, encoding: .utf8) else { return }
        for line in txt.split(separator: "\n") {
            let p = line.split(separator: "\t")
            guard p.count == 2, let f = Int(p[1]) else { continue }
            let w = String(p[0]); freq[w] = f
            let padded = Array("^^" + w + "$")
            let weight = 1 + Int(log2(Double(f)))
            for i in 2..<padded.count {
                tri[String(padded[i-2...i]), default: 0] += weight
                bi[String(padded[i-2...i-1]), default: 0] += weight
                alphabet.insert(padded[i])
            }
        }
    }

    func known(_ w: String) -> Bool {
        if (freq[w] ?? 0) >= 3 { return true }
        if w.count < 2 { return false }
        let r = NSSpellChecker.shared.checkSpelling(of: w, startingAt: 0, language: lang.rawValue, wrap: false,
                                                    inSpellDocumentWithTag: 0, wordCount: nil)
        return r.location == NSNotFound
    }

    func score(_ w: String) -> Double {
        let padded = Array("^^" + w + "$")
        let v = Double(max(alphabet.count, 30))
        var s = 0.0
        for i in 2..<padded.count {
            let t = Double(tri[String(padded[i-2...i])] ?? 0)
            let b = Double(bi[String(padded[i-2...i-1])] ?? 0)
            s += log((t + 0.1) / (b + 0.1 * v))
        }
        return s / Double(padded.count - 2)
    }
}

final class Decider {
    let lex: [Lang: Lexicon]
    var ignore: Set<String>
    let single: [Lang: Set<String>] = [.uk: ["в", "і", "й", "з", "у", "а", "о", "я", "є"], .en: ["a", "i"]]
    var margin = 2.0

    init(resources: URL, ignore: Set<String>) {
        lex = [.en: Lexicon(lang: .en, file: resources.appendingPathComponent("en.words")),
               .uk: Lexicon(lang: .uk, file: resources.appendingPathComponent("uk.words"))]
        self.ignore = ignore
    }

    static func core(_ s: String) -> String? {
        var chars = Array(s.lowercased().replacingOccurrences(of: "ʼ", with: "'").replacingOccurrences(of: "’", with: "'"))
        while let f = chars.first, !f.isLetter { chars.removeFirst() }
        while let l = chars.last, !l.isLetter { chars.removeLast() }
        if chars.isEmpty { return nil }
        if chars.contains(where: { !$0.isLetter && $0 != "'" }) { return nil }
        return String(chars)
    }

    // true: typed (у розкладці from) це насправді alt (у розкладці to)
    // слово стоїть у винятках, а без них було б перекладене
    func ignoredFix(typed: String, alt: String, from: Lang, to: Lang) -> Bool {
        guard let t = Decider.core(typed) ?? Optional(typed.lowercased()), ignore.contains(t) else { return false }
        let saved = ignore; ignore = []
        defer { ignore = saved }
        return wrong(typed: typed, alt: alt, from: from, to: to)
    }

    func wrong(typed: String, alt: String, from: Lang, to: Lang) -> Bool {
        guard let a = Decider.core(alt) else { return false }
        // «nht,f»: розділові всередині набраного, а в іншій розкладці це чисте слово «треба»
        guard let t = Decider.core(typed) else { return a.count >= 2 && !ignore.contains(typed.lowercased()) && lex[to]!.known(a) }
        if ignore.contains(t) { return false }
        // «,elm»: кома на краю в іншій розкладці буква («будь»), тож слово довше там, де воно справжнє
        if a.count > t.count, lex[to]!.known(a) { return true }
        if t.count == 1 || a.count == 1 {
            return t.count == 1 && a.count == 1 && !single[from]!.contains(t) && single[to]!.contains(a)
        }
        let lf = lex[from]!, lt = lex[to]!
        if lf.known(t) { return false }
        if lt.known(a) { return true }
        if t.count < 4 { return false }
        let st = lf.score(t), sa = lt.score(a)
        return sa - st > margin && sa > -3.2
    }
}
