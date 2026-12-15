// Мова вводу «Перекладка»: поточне слово тримаю підкресленим, на межі слова вирішую, кирилиця чи латиниця.
// Подвійний Shift: перекинути поточне слово (або мову наступних слів) вручну.
// Подвійний Shift після автовиправлення (до наступної літери): відкотити і запамʼятати виняток; ще раз: повернути переклад і забути виняток.
import AppKit
import InputMethodKit

final class Shared {
    static let s = Shared()
    let en = Layout(id: EN_ID, lang: .en)!
    var uk = Layout(id: UK_ID, lang: .uk)!
    let decider: Decider
    let ignoreFile: URL
    var mode: Lang = .uk
    var offFile: URL { ignoreFile.deletingLastPathComponent().appendingPathComponent("off") }

    // налаштування меню: settings.json поруч зі списком винятків
    struct Settings: Codable { var excludedApps: [String] = []; var ukLayout = UK_ID; var day = ""; var fixedToday = 0 }
    var settingsFile: URL { ignoreFile.deletingLastPathComponent().appendingPathComponent("settings.json") }
    lazy var settings: Settings = (try? JSONDecoder().decode(Settings.self, from: Data(contentsOf: settingsFile))) ?? Settings()
    func save() { try? JSONEncoder().encode(settings).write(to: settingsFile) }
    func setUkLayout(_ id: String) {
        guard let l = Layout(id: id, lang: .uk) else { return }
        uk = l; settings.ukLayout = id; save()
    }
    // останні автовиправлення для меню, новіші першими
    var recent: [(orig: String, alt: String, word: String)] = []
    func recordFix(orig: String, alt: String, word: String) {
        recent.insert((orig, alt, word), at: 0); if recent.count > 5 { recent.removeLast() }
        let today = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        if settings.day != today { settings.day = today; settings.fixedToday = 0 }
        settings.fixedToday += 1; save()
    }
    var fixedToday: Int {
        let today = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        return settings.day == today ? settings.fixedToday : 0
    }
    var enabled: Bool {
        get { !FileManager.default.fileExists(atPath: offFile.path) }
        set { if newValue { try? FileManager.default.removeItem(at: offFile) } else { FileManager.default.createFile(atPath: offFile.path, contents: nil) } }
    }

    init() {
        let support = ProcessInfo.processInfo.environment["PEREKLADKA_SUPPORT"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Perekladka")
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        ignoreFile = support.appendingPathComponent("ignore.txt")
        let ign = (try? String(contentsOf: ignoreFile, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        let lex = ProcessInfo.processInfo.environment["PEREKLADKA_LEXICON"].map { URL(fileURLWithPath: $0) } ?? Bundle.main.resourceURL!
        decider = Decider(resources: lex, ignore: Set(ign))
        if settings.ukLayout != UK_ID, let l = Layout(id: settings.ukLayout, lang: .uk) { uk = l }
    }
    func layout(_ l: Lang) -> Layout { l == .en ? en : uk }
    func forget(_ w: String) {
        guard decider.ignore.remove(w) != nil else { return }
        try? (decider.ignore.sorted().joined(separator: "\n") + "\n").write(to: ignoreFile, atomically: true, encoding: .utf8)
    }
    func remember(_ w: String) {
        guard !w.isEmpty, !decider.ignore.contains(w) else { return }
        decider.ignore.insert(w)
        try? (decider.ignore.sorted().joined(separator: "\n") + "\n").write(to: ignoreFile, atomically: true, encoding: .utf8)
    }
}

// Термінали малюють підкреслене слово самі і погано: не переносять його на новий рядок і тримають курсор на початку слова.
// Тому в терміналах літери друкую одразу, а неправильне слово після пробілу стираю окремими Backspace-байтами з паузою
// і перенабираю. Паузи потрібні, бо Claude Code пачку «DEL DEL DEL jira» в одному шматку не відпрацьовує.
let TERMINALS: Set<String> = ["com.mitchellh.ghostty", "com.apple.Terminal", "com.googlecode.iterm2",
                              "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm"]
let DEL = "\u{7f}"
let RELEASES_URL = "https://github.com/hzhurakovskyi/perekladka/releases"
let NOWHERE = NSRange(location: NSNotFound, length: 0)

// черга виводу в термінал: кожен шматок окремим insertText з паузою
final class Outbox {
    var items: [String] = []
    var busy = false
    var hold = false            // у тестах: чекати явного flush
    var gap: TimeInterval = 0.012
    var pending: Bool { busy || !items.isEmpty }
    func send(_ parts: [String], to c: IMKTextInput) {
        items += parts
        if hold { return }
        // перший шматок теж після паузи: поки йде keyDown, Ghostty склеїть вставлене з клавішею і проковтне саму клавішу
        if !busy { busy = true; DispatchQueue.main.asyncAfter(deadline: .now() + gap) { self.step(c) } }
    }
    private func step(_ c: IMKTextInput) {
        guard !items.isEmpty else { busy = false; return }
        c.insertText(items.removeFirst(), replacementRange: NOWHERE)
        DispatchQueue.main.asyncAfter(deadline: .now() + gap) { self.step(c) }
    }
    // дописати все одразу: лише коли клавіша сама йде в апку сирою (Cmd, Ctrl, Option) або фокус пішов.
    // Звичайні клавіші, поки черга не дописана, стають у неї ж: інакше під час keyDown Ghostty склеїть стирання з текстом
    // одним шматком, Claude Code стирання не відпрацює, і набране злипнеться з перекладом.
    func flush(_ c: IMKTextInput) {
        while !items.isEmpty { c.insertText(items.removeFirst(), replacementRange: NOWHERE) }
    }
}

@objc(InputController)
final class InputController: IMKInputController {
    // Модель: я памʼятаю, що сама надрукувала прямо перед курсором (шматки «слово», «символи», «пробіл»).
    // Подвійний Shift перекидає те, що стоїть прямо перед курсором: слово в наборі або останній шматок
    // (за ним щонайбільше один пробіл). Кейси з очікуваним результатом: Tests/CASES.md.
    struct Piece {
        enum Kind { case word, symbol, space }
        var kind: Kind
        var keys: [KeyStroke]
        var orig: String            // як набрано (мовою from)
        var alt: String             // інша розкладка (мовою to)
        var from: Lang
        var to: Lang
        var showingAlt: Bool
        var auto: Bool              // слово вирішувала я: відкат пише виняток, повернення прибирає
        var word: String            // ключ винятку
        var flippable = true        // символи, однакові в обох розкладках (цифри, дужки): перекидати нічого
        var shown: String { showingAlt ? alt : orig }
    }
    var trail: [Piece] = []
    var buf: [KeyStroke] = []
    var forced = false              // мову слова в наборі задали вручну: на межі не вирішую
    var bufLang: Lang?              // символи в наборі показані цією мовою (символ мову наступних слів не міняє)
    var glue: Piece?                // слово, до якого дописую після стертого пробілу чи кінця
    var shiftClean = false
    var lastShiftTap: TimeInterval = 0
    var sh: Shared { Shared.s }
    var terminalOverride: Bool? = nil // для тестів
    let outbox = Outbox()
    var wordEnd = 0 // 1: слово і пробіл, 2: пробіл стерли (сюди йде крапка)

    var cur: Lang { bufLang ?? sh.mode }
    // діагностика: якщо поруч зі списком винятків лежить файл debug, пишу останні 400 подій у debug.log (лише поки файл є)
    static var traceLines: [String] = []
    func trace(_ s: String) {
        let dir = sh.ignoreFile.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("debug").path) else { return }
        let t = String(format: "%.3f", ProcessInfo.processInfo.systemUptime)
        InputController.traceLines.append("\(t) \(s)")
        if InputController.traceLines.count > 400 { InputController.traceLines.removeFirst(100) }
        try? (InputController.traceLines.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent("debug.log"), atomically: true, encoding: .utf8)
    }
    func other(_ l: Lang) -> Lang { l == .en ? .uk : .en }
    func isWord(_ k: KeyStroke) -> Bool { sh.en.isWordKey(k.kc) || sh.uk.isWordKey(k.kc) }

    // слово, стертий пробіл і клавіша «/» в англійській: це крапка
    func slashAsDot(_ k: KeyStroke) -> Bool { wordEnd == 2 && buf.isEmpty && isUkDot(k) && sh.mode == .en }
    // клавіша, яка в укр розкладці дає крапку, а в англ щось інше («/» у Ukrainian – PC, «&» у Ukrainian)
    func isUkDot(_ k: KeyStroke) -> Bool { sh.uk.char(k) == "." && sh.en.char(k) != "." }

    // клавіша, де в українській крапка, в англійській дає «/». У кінці слова це завжди крапка.
    func endsWithSlashKey(_ keys: [KeyStroke]) -> Bool { keys.count > 1 && isUkDot(keys.last!) }
    // символ перед словом у буфері. Англійський термін в укр розкладці: символ набраний тими ж пальцями, що й слово,
    // тож іде разом із ним ("Фтвкшн → @Andriy, .дщпшт → /login). Лапка, яку слово закриває тим самим символом, лишається лапкою.
    // Українське слово в англ розкладці: символ як набраний.
    func altText(_ keys: [KeyStroke], from: Lang, to: Lang, closing: KeyStroke? = nil) -> String {
        let lead = keys.prefix { !isWord($0) }.count
        let quoted = lead > 0 && closing.map { $0.kc == keys[0].kc && $0.shift == keys[0].shift } == true
        let leadLayout = from == .uk && to == .en && !quoted ? sh.layout(to) : sh.layout(from)
        return leadLayout.text(Array(keys.prefix(lead))) + sh.layout(to).text(Array(keys.dropFirst(lead)))
    }
    // розділовий знак одразу після виправленого слова: український. Англ термін посеред укр речення закривають укр комою
    // чи лапкою, а укр слово, набране в англ розкладці, набирали з думкою, що розкладка українська.
    func trailChar(_ k: KeyStroke, fixed: Bool) -> String { fixed ? sh.uk.char(k) : sh.layout(sh.mode).char(k) }
    // символ, який у двох розкладках різний (@ і ", / і .): тримаю в буфері, щоб подвійний Shift міг його перекинути
    func isFlippableSymbol(_ k: KeyStroke) -> Bool { sh.en.char(k) != sh.uk.char(k) }

    func dotFix(_ keys: [KeyStroke], _ lang: Lang, _ text: String) -> String {
        lang == .en && endsWithSlashKey(keys) && text.last.map(String.init) == sh.en.char(keys.last!) ? String(text.dropLast()) + "." : text
    }

    // у слові є цифра чи символ усередині (MX-123, a/b): таке не перекладаю. Розділові на краях не рахуються.
    func isTainted(_ keys: [KeyStroke]) -> Bool {
        let word = keys.map(isWord)
        guard let first = word.firstIndex(of: true), let last = word.lastIndex(of: true) else { return true }
        return word[first...last].contains(false)
    }
    // скільки символів стоїть у наборі після останньої літери (0: літер нема або символів у кінці нема)
    func symbolTail() -> Int {
        guard let last = buf.lastIndex(where: isWord) else { return 0 }
        return buf.count - 1 - last
    }

    func autoOn(_ c: IMKTextInput) -> Bool { sh.enabled && !sh.settings.excludedApps.contains(c.bundleIdentifier() ?? "") }

    func isTerm(_ c: IMKTextInput) -> Bool { terminalOverride ?? TERMINALS.contains(c.bundleIdentifier() ?? "") }

    // ---- шматки перед курсором

    func push(_ p: Piece) {
        if p.kind == .symbol, let l = trail.last, l.kind == .symbol, l.showingAlt == p.showingAlt {
            trail[trail.count - 1].keys += p.keys; trail[trail.count - 1].orig += p.orig; trail[trail.count - 1].alt += p.alt
            trail[trail.count - 1].flippable = trail[trail.count - 1].orig != trail[trail.count - 1].alt
        } else { trail.append(p) }
        if trail.count > 200 { trail.removeFirst(trail.count - 200) }
    }
    func forgetTrail() { trail = []; glue = nil; wordEnd = 0 }

    func symbolPiece(_ keys: [KeyStroke], lang: Lang) -> Piece {
        let o = dotFix(keys, lang, sh.layout(lang).text(keys)), a = dotFix(keys, other(lang), sh.layout(other(lang)).text(keys))
        return Piece(kind: .symbol, keys: keys, orig: o, alt: a, from: lang, to: other(lang), showingAlt: false, auto: false, word: "", flippable: o != a)
    }
    func spacePiece() -> Piece { Piece(kind: .space, keys: [], orig: " ", alt: " ", from: .en, to: .uk, showingAlt: false, auto: false, word: "") }
    func symbolPiece(_ k: KeyStroke, shown: String) -> Piece {
        let lang: Lang = shown == sh.en.char(k) ? .en : .uk
        return symbolPiece([k], lang: lang)
    }
    func wordPiece(_ keys: [KeyStroke], from: Lang, closing: KeyStroke? = nil, showingAlt: Bool, auto: Bool) -> Piece {
        let to = other(from)
        let typed = sh.layout(from).text(keys)
        return Piece(kind: .word, keys: keys, orig: dotFix(keys, from, typed), alt: dotFix(keys, to, altText(keys, from: from, to: to, closing: closing)),
                     from: from, to: to, showingAlt: showingAlt, auto: auto, word: Decider.core(typed) ?? typed.lowercased())
    }

    // закрити набране: вирішити мову (якщо можна) і віддати шматок. sh.mode міняє лише автопереклад.
    func decide(_ keys: [KeyStroke], _ c: IMKTextInput, auto: Bool, closing: KeyStroke? = nil) -> Piece {
        let from = cur
        if let g = glue { // дописане до слова: одне слово, окремо не вирішую
            var p = wordPiece(g.keys + keys, from: from, showingAlt: false, auto: false)
            p.orig = g.shown + sh.layout(from).text(keys)
            return p
        }
        if !keys.contains(where: isWord) { return symbolPiece(keys, lang: from) }
        if !auto || forced || bufLang != nil { return wordPiece(keys, from: from, closing: closing, showingAlt: false, auto: false) }
        var p = wordPiece(keys, from: from, closing: closing, showingAlt: false, auto: false)
        guard !isTainted(keys), autoOn(c) else { return p } // MX-123, a/b: сама не перекладаю, вручну можна
        if sh.decider.wrong(typed: sh.layout(from).text(keys), alt: p.alt, from: from, to: p.to) {
            p.showingAlt = true; p.auto = true; sh.mode = p.to
            sh.recordFix(orig: p.orig, alt: p.alt, word: p.word)
        } else if sh.decider.ignoredFix(typed: sh.layout(from).text(keys), alt: p.alt, from: from, to: p.to) {
            p.auto = true // лишилось через виняток: подвійний Shift перекладе і прибере виняток
        }
        return p
    }
    func resetBuf() { buf = []; forced = false; bufLang = nil; glue = nil }

    // останній шматок перед курсором, який можна перекинути, і текст після нього (щонайбільше один пробіл)
    func target() -> (idx: Int, after: String)? {
        var i = trail.count - 1, after = ""
        if i >= 0, trail[i].kind == .space { after = trail[i].shown; i -= 1 }
        guard i >= 0, trail[i].kind != .space, trail[i].flippable else { return nil }
        return (i, after)
    }
    // перекинути шматок перед курсором; повертає (скільки стерти, що надрукувати)
    func flipTarget() -> (oldLen: Int, text: String)? {
        guard let (i, after) = target() else { return nil }
        var p = trail[i]
        let old = p.shown + after
        p.showingAlt.toggle()
        if p.kind == .word {
            if p.showingAlt { sh.forget(p.word); sh.mode = p.to } else { if p.auto { sh.remember(p.word) }; sh.mode = p.from }
        }
        trail[i] = p
        return (old.count, p.shown + after)
    }
    // бекспейс по вже надрукованому: стираю з останнього шматка
    func eraseTrail() {
        guard var p = trail.popLast() else { return }
        guard p.kind != .space, p.keys.count > 1, p.shown.count > 1 else { return }
        p.keys.removeLast()
        let lang = p.showingAlt ? p.to : p.from
        p.orig = String(p.shown.dropLast()); p.alt = dotFix(p.keys, other(lang), sh.layout(other(lang)).text(p.keys))
        p.from = lang; p.to = other(lang); p.showingAlt = false; p.auto = false
        if p.kind == .word { p.word = Decider.core(p.orig) ?? p.orig.lowercased() } else { p.flippable = p.orig != p.alt }
        trail.append(p)
    }
    // перша літера одразу після слова (стерли пробіл чи кінець): дописую до нього
    func startGlue(_ k: KeyStroke) {
        guard buf.isEmpty, isWord(k), let l = trail.last, l.kind == .word, l.flippable else { return }
        glue = trail.removeLast()
        bufLang = glue!.showingAlt ? glue!.to : glue!.from
    }

    // термінал: стерти n символів на екрані і надрукувати text
    func retype(_ c: IMKTextInput, erase n: Int, _ text: String) {
        trace("retype erase=\(n) text=«\(text)»")
        outbox.send(Array(repeating: DEL, count: n) + [text], to: c)
    }
    // символ, перекинутий ⇧⇧, і за ним літера: символ готовий (він уже на екрані чи йде в поле), слово починається своєю мовою
    @discardableResult
    func closeFlippedSymbol(before k: KeyStroke) -> Piece? {
        guard isWord(k), !buf.isEmpty, !buf.contains(where: isWord), bufLang != nil || ["@", "/"].contains(sh.layout(cur).text(buf)) else { return nil }
        let p = symbolPiece(buf, lang: cur)
        resetBuf(); push(p)
        return p
    }
    func unglue() { if let g = glue { trail.append(g) }; glue = nil }

    // термінал: обробка клавіші. Літери друкуються одразу мовою набору, слово вирішується на межі.
    // термінал: текст на екран; поки черга не дописана, теж у чергу, щоб не обігнати стирання
    func emit(_ c: IMKTextInput, _ s: String) {
        if outbox.pending { outbox.send([s], to: c) } else { c.insertText(s, replacementRange: NOWHERE) }
    }
    // термінал: клавіша, яку апка друкує сама. Поки черга не дописана, ставлю її в чергу і забираю собі (true)
    func passRaw(_ c: IMKTextInput, _ kc: UInt16) -> Bool {
        guard outbox.pending, let s = [UInt16(49): " ", 51: DEL, 36: "\r", 76: "\r", 48: "\t"][kc] else { return false }
        outbox.send([s], to: c); return true
    }

    func handleTerm(_ kc: UInt16, _ f: NSEvent.ModifierFlags, _ c: IMKTextInput) -> Bool {
        if !f.intersection([.command, .control, .option]).isEmpty { outbox.flush(c); resetBuf(); forgetTrail(); return false }
        switch kc {
        case 51: // backspace
            let consumed = passRaw(c, kc)
            if !buf.isEmpty {
                buf.removeLast()
                if buf.isEmpty { unglue(); resetBuf() }
                wordEnd = 0; return consumed
            }
            wordEnd = wordEnd == 1 ? 2 : 0
            eraseTrail()
            return consumed
        case 36, 76, 48: // Enter, Tab: клавіша йде в апку як є, слово не чіпаю (перенос і відправка важливіші)
            let consumed = passRaw(c, kc)
            wordEnd = 0; resetBuf(); forgetTrail()
            return consumed
        case 49: // пробіл: клавіша йде в апку як є, виправлення після неї
            let consumed = passRaw(c, kc)
            wordEnd = 0
            guard !buf.isEmpty else { push(spacePiece()); return consumed }
            wordEnd = 1
            let keys = buf
            let p = decide(keys, c, auto: true)
            resetBuf()
            if p.showingAlt { retype(c, erase: keys.count + 1, p.alt + " ") }
            // слово лишилось англійським і закінчилось на «/»: це крапка («/» і крапка після нього теж: «/.», а не «//»)
            else if p.from == .en, endsWithSlashKey(keys), p.orig.hasSuffix(".") { retype(c, erase: 2, ". ") }
            push(p); push(spacePiece())
            return consumed
        default: break
        }
        guard kc <= 50 else { outbox.flush(c); resetBuf(); forgetTrail(); return false } // стрілка не має обігнати недописане стирання
        let k = KeyStroke(kc: kc, shift: f.contains(.shift), caps: f.contains(.capsLock))
        if slashAsDot(k) { wordEnd = 0; emit(c, "."); push(symbolPiece(k, shown: ".")); return true }
        wordEnd = 0
        closeFlippedSymbol(before: k)
        if isWord(k) || !buf.isEmpty && !isBoundarySymbol(k) || buf.isEmpty && isFlippableSymbol(k) {
            startGlue(k)
            buf.append(k)
            emit(c, sh.layout(cur).char(k))
            return true
        }
        if !buf.isEmpty {
            // кома, дужка, цифра одразу після слова: слово закінчилось, вирішую його так само, як на пробілі
            let keys = buf
            let p = decide(keys, c, auto: true, closing: k)
            resetBuf()
            push(p)
            if p.showingAlt {
                let sym = trailChar(k, fixed: true)
                emit(c, sym)                                       // символ одразу, щоб клавіша не пішла сирою
                retype(c, erase: keys.count + 1, p.alt + sym)      // далі перенабираю слово разом із ним
                push(symbolPiece(k, shown: sym))
                return true
            }
        }
        let s = sh.layout(sh.mode).char(k)
        emit(c, s); push(symbolPiece(k, shown: s))
        return true
    }

    func flipTerm(_ c: IMKTextInput) {
        if buf.isEmpty {
            if let r = flipTarget() { retype(c, erase: r.oldLen, r.text) } else { sh.mode = other(sh.mode) }
            return
        }
        let n = symbolTail()
        if n > 0 { // слово з символом у кінці: слово вирішую як на межі, перекидаю тільки символ
            let onScreen = (glue?.shown.count ?? 0) + buf.count, syms = Array(buf.suffix(n)), symLang = cur
            buf.removeLast(n)
            let p = decide(buf, c, auto: true)
            resetBuf(); push(p)
            buf = syms; forced = true; bufLang = other(symLang)
            retype(c, erase: onScreen, p.shown + sh.layout(cur).text(syms))
            return
        }
        if glue != nil { // дописане слово перекидаю цілим
            let p = decide(buf, c, auto: false)
            resetBuf(); push(p)
            if let r = flipTarget() { retype(c, erase: r.oldLen, r.text) }
            return
        }
        if buf.contains(where: isWord) { sh.mode = other(sh.mode); bufLang = nil } else { bufLang = other(cur) }
        forced = true
        retype(c, erase: buf.count, sh.layout(cur).text(buf))
    }

    // меню мови вводу (клік по іконці в меню-барі)
    override func menu() -> NSMenu! {
        let m = NSMenu(title: "Перекладка")
        func item(_ t: String, _ a: Selector?, on: Bool? = nil, obj: Any? = nil, to menu: NSMenu? = nil) {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: ""); i.target = self; i.representedObject = obj
            if let on { i.state = on ? .on : .off }
            if a == nil { i.isEnabled = false }
            (menu ?? m).addItem(i)
        }
        item("Автопереклад слів", #selector(toggleAuto), on: sh.enabled)
        if let bid = (self.client() as IMKTextInput?)?.bundleIdentifier(), !bid.isEmpty {
            let name = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first?.localizedName ?? bid
            item("Не перекладати в «\(name)»", #selector(toggleApp(_:)), on: sh.settings.excludedApps.contains(bid), obj: bid)
        }
        item("Сьогодні виправлено: \(sh.fixedToday)", nil)
        m.addItem(.separator())

        let rec = NSMenu()
        if sh.recent.isEmpty { item("Ще нічого", nil, to: rec) }
        else {
            item("Клік: більше не перекладати слово", nil, to: rec)
            for r in sh.recent {
                item("\(r.orig) → \(r.alt)", #selector(neverFix(_:)), on: sh.decider.ignore.contains(r.word), obj: r.word, to: rec)
            }
        }
        let recItem = NSMenuItem(title: "Останні виправлення", action: nil, keyEquivalent: ""); recItem.submenu = rec
        m.addItem(recItem)
        let n = sh.decider.ignore.count
        item(n == 0 ? "Винятків нема" : "Винятки (\(n))…", n == 0 ? nil : #selector(openIgnore))
        if n > 0 { item("Очистити винятки", #selector(clearIgnore)) }
        m.addItem(.separator())

        let lay = NSMenu()
        item("Ukrainian – PC", #selector(pickLayout(_:)), on: sh.settings.ukLayout == UK_ID, obj: UK_ID, to: lay)
        item("Ukrainian", #selector(pickLayout(_:)), on: sh.settings.ukLayout == "com.apple.keylayout.Ukrainian", obj: "com.apple.keylayout.Ukrainian", to: lay)
        let layItem = NSMenuItem(title: "Українська розкладка", action: nil, keyEquivalent: ""); layItem.submenu = lay
        m.addItem(layItem)
        item("Перевірити оновлення…", #selector(checkUpdates))
        m.addItem(.separator())
        item("Двічі Shift: перекинути слово туди-назад", nil)
        return m
    }
    @objc func toggleAuto() { sh.enabled.toggle() }
    @objc func toggleApp(_ sender: NSMenuItem) {
        guard let bid = sender.representedObject as? String else { return }
        if let i = sh.settings.excludedApps.firstIndex(of: bid) { sh.settings.excludedApps.remove(at: i) } else { sh.settings.excludedApps.append(bid) }
        sh.save()
    }
    @objc func neverFix(_ sender: NSMenuItem) {
        guard let w = sender.representedObject as? String else { return }
        if sh.decider.ignore.contains(w) { sh.forget(w) } else { sh.remember(w) }
    }
    @objc func pickLayout(_ sender: NSMenuItem) { if let id = sender.representedObject as? String { sh.setUkLayout(id) } }
    @objc func checkUpdates() { NSWorkspace.shared.open(URL(string: RELEASES_URL)!) }
    @objc func openIgnore() {
        if !FileManager.default.fileExists(atPath: sh.ignoreFile.path) { try? "".write(to: sh.ignoreFile, atomically: true, encoding: .utf8) }
        NSWorkspace.shared.open(sh.ignoreFile)
    }
    @objc func clearIgnore() {
        sh.decider.ignore = []
        try? "".write(to: sh.ignoreFile, atomically: true, encoding: .utf8)
    }

    override func recognizedEvents(_ sender: Any!) -> Int {
        Int(NSEvent.EventTypeMask.keyDown.rawValue | NSEvent.EventTypeMask.flagsChanged.rawValue)
    }

    func client(_ sender: Any?) -> IMKTextInput? { (sender as? IMKTextInput) ?? (self.client() as IMKTextInput?) }

    func showMarked(_ c: IMKTextInput) {
        let s = sh.layout(cur).text(buf)
        let attrs = mark(forStyle: kTSMHiliteSelectedRawText, at: NSRange(location: 0, length: s.utf16.count)) as? [NSAttributedString.Key: Any] ?? [:]
        c.setMarkedText(NSAttributedString(string: s, attributes: attrs),
                        selectionRange: NSRange(location: s.utf16.count, length: 0),
                        replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    // вирішує мову набраного і вставляє його; повертає вставлений текст
    @discardableResult
    func commitWord(_ c: IMKTextInput, decide auto: Bool = true, closing: KeyStroke? = nil) -> String {
        guard !buf.isEmpty else { return "" }
        let keys = buf
        let p = decide(keys, c, auto: auto, closing: closing)
        let out = glue != nil ? sh.layout(cur).text(keys) : p.shown // дописане: на екрані вже є початок слова
        resetBuf()
        c.insertText(out, replacementRange: NOWHERE)
        push(p)
        return out
    }

    override func commitComposition(_ sender: Any!) {
        guard let c = client(sender) else { return }
        trace("commitComposition buf=«\(sh.layout(cur).text(buf))»")
        if isTerm(c) { outbox.flush(c); resetBuf(); return }
        commitWord(c)
    }

    func flip(_ c: IMKTextInput) {
        if buf.isEmpty {
            guard let (i, after) = target() else { sh.mode = other(sh.mode); return }
            let old = trail[i].shown + after, len = old.utf16.count
            let sel = c.selectedRange()
            // курсор переставили (клік, виділення): перед ним уже не мій текст, нічого не міняю, лише мову
            let range = NSRange(location: sel.location - len, length: len)
            guard sel.location != NSNotFound, sel.length == 0, sel.location >= len,
                  (c.string(from: range, actualRange: nil)).map({ $0 == old }) ?? true
            else { forgetTrail(); sh.mode = other(sh.mode); return }
            if let r = flipTarget() { c.insertText(r.text, replacementRange: range) }
            return
        }
        let n = symbolTail()
        if n > 0 { // слово з символом у кінці: слово вирішую як на межі, перекидаю тільки символ
            let syms = Array(buf.suffix(n)), symLang = cur
            buf.removeLast(n)
            commitWord(c)
            buf = syms; forced = true; bufLang = other(symLang)
            showMarked(c)
            return
        }
        if glue != nil { commitWord(c, decide: false); flip(c); return } // дописане слово перекидаю цілим
        if buf.contains(where: isWord) { sh.mode = other(sh.mode); bufLang = nil } else { bufLang = other(cur) }
        forced = true
        showMarked(c)
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event, let c = client(sender) else { return false }
        trace("\(event.type == .keyDown ? "key" : "flags") kc=\(event.keyCode) mods=\(event.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue) app=\(c.bundleIdentifier() ?? "?") ctl=\(ObjectIdentifier(self).hashValue % 10000) mode=\(sh.mode) buf=«\(sh.layout(cur).text(buf))» trail=«\(trail.map(\.shown).joined())»")

        if event.type == .flagsChanged {
            let kc = event.keyCode
            guard kc == 56 || kc == 60 else { shiftClean = false; return false }
            let f = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if f.contains(.shift) && f.intersection([.command, .control, .option]).isEmpty {
                shiftClean = true
            } else if shiftClean {
                shiftClean = false
                let now = ProcessInfo.processInfo.systemUptime
                if now - lastShiftTap < 0.4 { lastShiftTap = 0; if isTerm(c) { flipTerm(c) } else { flip(c) } } else { lastShiftTap = now }
            }
            return false
        }
        guard event.type == .keyDown else { return false }
        shiftClean = false; lastShiftTap = 0

        let kc = event.keyCode
        let f = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if isTerm(c) { return handleTerm(kc, f, c) }
        if !f.intersection([.command, .control, .option]).isEmpty {
            commitWord(c, decide: false); forgetTrail()
            return false
        }
        switch kc {
        case 51: // backspace
            if !buf.isEmpty {
                buf.removeLast()
                if buf.isEmpty { unglue(); resetBuf(); c.setMarkedText("", selectionRange: NSRange(location: 0, length: 0), replacementRange: NOWHERE) }
                else { showMarked(c) }
                wordEnd = 0
                return true
            }
            wordEnd = wordEnd == 1 ? 2 : 0
            eraseTrail() // бекспейс іде в апку, я лише памʼятаю, що стерлось
            return false
        case 49: // space
            wordEnd = buf.isEmpty ? 0 : 1
            commitWord(c)
            c.insertText(" ", replacementRange: NOWHERE)
            push(spacePiece())
            return true
        case 36, 76, 48: // return, enter, tab: вставляю слово, саму клавішу віддаю апці
            commitWord(c); forgetTrail()
            return false
        default: break
        }
        guard kc <= 50 else { commitWord(c); forgetTrail(); return false } // стрілки, Esc, F-клавіші
        let k = KeyStroke(kc: kc, shift: f.contains(.shift), caps: f.contains(.capsLock))
        if slashAsDot(k) { wordEnd = 0; c.insertText(".", replacementRange: NOWHERE); push(symbolPiece(k, shown: ".")); return true }
        wordEnd = 0
        // символ перед словом висить підкресленим, подвійний Shift перекидає його скільки завгодно разів.
        // @ і / віддаю в поле на першій літері: Jira, Slack, Chat відкривають підказку на самій клавіші, а підкреслене не бачать.
        if isWord(k), !buf.isEmpty, buf.allSatisfy({ !isWord($0) }), bufLang != nil || ["@", "/"].contains(sh.layout(cur).text(buf)) {
            let p = symbolPiece(buf, lang: cur)
            c.insertText(p.orig, replacementRange: NOWHERE)
            resetBuf(); push(p)
        }
        if isWord(k) || !buf.isEmpty && !isBoundarySymbol(k) || buf.isEmpty && isFlippableSymbol(k) {
            startGlue(k)
            buf.append(k)
            showMarked(c)
            return true
        }
        // цифри й розділові поза словом, однакові в обох розкладках: як є
        let had = !buf.isEmpty
        commitWord(c, closing: k)
        let fixed = had && trail.last?.kind == .word && trail.last?.showingAlt == true
        let s = trailChar(k, fixed: fixed)
        c.insertText(s, replacementRange: NOWHERE)
        push(symbolPiece(k, shown: s))
        return true
    }

    // символ, на якому слово закінчується в обох розкладках (цифри, дужки, лапки, тире)
    func isBoundarySymbol(_ k: KeyStroke) -> Bool {
        let a = sh.en.char(k), b = sh.uk.char(k)
        return !(a.first?.isLetter ?? false) && !(b.first?.isLetter ?? false) && !"-'ʼ".contains(a) && a != "." && a != "/" && b != "."
    }
}
