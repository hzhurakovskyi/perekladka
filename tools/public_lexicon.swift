// Публічний словник для роздачі. Жодних особистих текстів:
//  - англійська: системний список слів macOS (/usr/share/dict/words);
//  - обидві мови: робочий сленг з tools/slang/*.txt.
// Усе інше (повна українська й англійська з усіма формами) перевіряє вбудований спелчекер macOS під час набору.
// swift tools/public_lexicon.swift
import Foundation
let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
func slang(_ lang: String) -> [String] {
    let t = (try? String(contentsOf: root.appendingPathComponent("tools/slang/\(lang).txt"), encoding: .utf8)) ?? ""
    return t.split(separator: "\n").filter { !$0.hasPrefix("#") }
        .flatMap { $0.split(separator: " ") }.map { String($0).replacingOccurrences(of: "ʼ", with: "'") }
}
var en: [String: Int] = [:]
for w in ((try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8)) ?? "").split(separator: "\n") {
    let l = w.lowercased(); if l.count >= 2, l.allSatisfy({ $0.isLetter && $0.isASCII }) { en[l] = 3 }
}
for w in slang("en") { en[w] = 10 }
var uk: [String: Int] = [:]
for w in slang("uk") { uk[w] = 10 }
for (lang, d) in [("en", en), ("uk", uk)] {
    let text = d.sorted { $0.key < $1.key }.map { "\($0.key)\t\($0.value)" }.joined(separator: "\n") + "\n"
    try! text.write(to: root.appendingPathComponent("Lexicon/public/\(lang).words"), atomically: true, encoding: .utf8)
    print(lang, d.count, "слів")
}
