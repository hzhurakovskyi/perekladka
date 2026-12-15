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
    var buf: [KeyStroke] = []
    var forced = false          // мову слова задав вручну подвійним Shift
    // останнє автовиправлене слово: подвійний Shift перекидає його між перекладом і набраним, поки не почав нове
    struct Fix { var alt: String; var orig: String; var word: String; var from: Lang; var to: Lang; var trailing: Bool; var showingAlt: Bool; var auto = true }
    var lastFix: Fix?
    var shiftClean = false
    var lastShiftTap: TimeInterval = 0
    var sh: Shared { Shared.s }
    var terminalOverride: Bool? = nil // для тестів
    let outbox = Outbox()
    var wordEnd = 0 // 1: слово і пробіл, 2: пробіл стерли (сюди йде крапка)
    // скільки клавіш попереднього слова ще стоїть одразу перед курсором (стерли пробіл чи кінець слова).
    // Літери, дописані туди, це продовження того слова: окремо його шматок не перекладаю («jira⌫s» не стає «jiraі»).
    var tail = 0
    func startsGlued() -> Bool { buf.isEmpty && tail > 0 && wordEnd != 1 }
    // символ у кінці слова, перекинутий подвійним Shift («прибрати.» → «прибрати/»): мова слова лишається, після символу повертаю її
    var restoreMode: Lang?
    func restore() { if let m = restoreMode { sh.mode = m; restoreMode = nil } }
    func isWord(_ k: KeyStroke) -> Bool { sh.en.isWordKey(k.kc) || sh.uk.isWordKey(k.kc) }
    // скільки символів стоїть у буфері після останньої літери слова (0, якщо літер нема чи символів у кінці нема)
    func symbolTail() -> Int {
        guard let last = buf.lastIndex(where: isWord) else { return 0 }
        return buf.count - 1 - last
    }

    // слово, стертий пробіл і клавіша «/» в англійській: це крапка
    func slashAsDot(_ k: KeyStroke) -> Bool { wordEnd == 2 && buf.isEmpty && k.kc == 44 && !k.shift && sh.mode == .en }

    // клавіша, де в українській крапка, в англійській дає «/». У кінці слова це завжди крапка.
    func endsWithSlashKey(_ keys: [KeyStroke]) -> Bool { keys.count > 1 && keys.last!.kc == 44 && !keys.last!.shift }
    // символ перед словом у буфері. Англійський термін в укр розкладці: символ набраний тими ж пальцями, що й слово,
    // тож іде разом із ним ("Фтвкшн → @Andriy, .дщпшт → /login). Лапка, яку слово закриває тим самим символом, лишається лапкою.
    // Українське слово в англ розкладці: символ як набраний.
    func altText(_ keys: [KeyStroke], from: Lang, to: Lang, closing: KeyStroke? = nil) -> String {
        let lead = keys.prefix { !sh.en.isWordKey($0.kc) && !sh.uk.isWordKey($0.kc) }.count
        let quoted = lead > 0 && closing.map { $0.kc == keys[0].kc && $0.shift == keys[0].shift } == true
        let leadLayout = from == .uk && to == .en && !quoted ? sh.layout(to) : sh.layout(from)
        return leadLayout.text(Array(keys.prefix(lead))) + sh.layout(to).text(Array(keys.dropFirst(lead)))
    }
    // розділовий знак одразу після виправленого слова: український. Англ термін посеред укр речення закривають укр комою
    // чи лапкою, а укр слово, набране в англ розкладці, набирали з думкою, що розкладка українська.
    func trailChar(_ k: KeyStroke, fixed: Bool) -> String { fixed ? sh.uk.char(k) : sh.layout(sh.mode).char(k) }
    // слово, що лишилось як набране: подвійний Shift після пробілу перекладе його, винятків не чіпаючи
    func plainFix(_ keys: [KeyStroke], from: Lang, trailing: Bool) -> Fix? {
        guard !isTainted(keys) else { return nil }
        let to: Lang = from == .en ? .uk : .en
        let typed = sh.layout(from).text(keys)
        return Fix(alt: dotFix(keys, to, altText(keys, from: from, to: to)), orig: dotFix(keys, from, typed),
                   word: Decider.core(typed) ?? typed.lowercased(), from: from, to: to, trailing: trailing, showingAlt: false, auto: false)
    }
    // символ, який у двох розкладках різний (@ і ", / і .): тримаю в буфері, щоб подвійний Shift міг його перекинути
    func isFlippableSymbol(_ k: KeyStroke) -> Bool { sh.en.char(k) != sh.uk.char(k) }

    func dotFix(_ keys: [KeyStroke], _ lang: Lang, _ text: String) -> String {
        lang == .en && endsWithSlashKey(keys) && text.hasSuffix("/") ? String(text.dropLast()) + "." : text
    }

    // у слові є цифра чи символ усередині (MX-123, a/b): таке не перекладаю. Розділові на краях не рахуються.
    func isTainted(_ keys: [KeyStroke]) -> Bool {
        let word = keys.map { sh.en.isWordKey($0.kc) || sh.uk.isWordKey($0.kc) }
        guard let first = word.firstIndex(of: true), let last = word.lastIndex(of: true) else { return true }
        return word[first...last].contains(false)
    }

    func autoOn(_ c: IMKTextInput) -> Bool { sh.enabled && !sh.settings.excludedApps.contains(c.bundleIdentifier() ?? "") }

    func isTerm(_ c: IMKTextInput) -> Bool { terminalOverride ?? TERMINALS.contains(c.bundleIdentifier() ?? "") }

    // термінал: стерти n символів на екрані і надрукувати text
    func retype(_ c: IMKTextInput, erase n: Int, _ text: String) {
        outbox.send(Array(repeating: DEL, count: n) + [text], to: c)
    }

    // термінал: обробка клавіші. Літери друкуються одразу мовою sh.mode, слово вирішується на межі.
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
        if !f.intersection([.command, .control, .option]).isEmpty { outbox.flush(c); buf = []; restore(); lastFix = nil; tail = 0; return false }
        switch kc {
        case 51: // backspace
            let consumed = passRaw(c, kc)
            if !buf.isEmpty { buf.removeLast(); if buf.isEmpty { forced = false }; wordEnd = 0; return consumed }
            if wordEnd != 1 { tail = max(0, tail - 1) }
            wordEnd = wordEnd == 1 ? 2 : 0
            // Backspace після виправлення стирає пробіл; відкат лишається на подвійному Shift, поки слово ціле
            backspaceFix()
            return consumed
        case 49, 36, 76, 48: // пробіл, Enter, Tab: клавіша йде в апку як є, виправлення після неї
            let consumed = passRaw(c, kc)
            lastFix = nil
            wordEnd = 0
            tail = kc == 49 ? buf.count : 0
            guard !buf.isEmpty else { return consumed }
            defer { restore() }
            if kc == 49 { wordEnd = 1 }
            let keys = buf; buf = []
            let wasForced = forced; forced = false
            let from = sh.mode, to: Lang = from == .en ? .uk : .en
            defer { // слово лишилось англійським і закінчилось на «/»: це крапка («/» і крапка після нього теж: «/.», а не «//»)
                if kc == 49, sh.mode == .en, from == .en, lastFix?.showingAlt != true, endsWithSlashKey(keys) { retype(c, erase: 2, ". ") }
            }
            if kc == 49 && wasForced { lastFix = plainFix(keys, from: from, trailing: true) }
            if kc != 49 || wasForced { return consumed } // Enter і Tab не чіпаю: перенос і відправка важливіші
            let typed = sh.layout(from).text(keys), alt = dotFix(keys, to, altText(keys, from: from, to: to))
            let tainted = isTainted(keys)
            if !tainted, autoOn(c) && sh.decider.ignoredFix(typed: typed, alt: alt, from: from, to: to) {
                // слово у винятках: лишаю як є, але подвійний Shift перекладе його і прибере виняток
                lastFix = Fix(alt: alt, orig: typed, word: Decider.core(typed) ?? typed.lowercased(), from: from, to: to, trailing: true, showingAlt: false)
                return consumed
            }
            guard !tainted, autoOn(c) && sh.decider.wrong(typed: typed, alt: alt, from: from, to: to) else {
                lastFix = plainFix(keys, from: from, trailing: true)
                return consumed
            }
            sh.mode = to
            sh.recordFix(orig: typed, alt: alt, word: Decider.core(typed) ?? typed.lowercased())
            retype(c, erase: keys.count + 1, alt + " ")
            lastFix = Fix(alt: alt, orig: typed, word: Decider.core(typed) ?? typed.lowercased(), from: from, to: to, trailing: true, showingAlt: true)
            return consumed
        default: break
        }
        lastFix = nil
        guard kc <= 50 else { outbox.flush(c); buf = []; restore(); tail = 0; return false } // стрілка не має обігнати недописане стирання
        let k = KeyStroke(kc: kc, shift: f.contains(.shift), caps: f.contains(.capsLock))
        if slashAsDot(k) { wordEnd = 0; tail = 0; emit(c, "."); return true }
        let glued = startsGlued() && (sh.en.isWordKey(kc) || sh.uk.isWordKey(kc))
        wordEnd = 0; tail = 0
        if sh.en.isWordKey(kc) || sh.uk.isWordKey(kc) || !buf.isEmpty && !isBoundarySymbol(k) || buf.isEmpty && isFlippableSymbol(k) {
            if glued { forced = true }
            buf.append(k)
        } else if !buf.isEmpty {
            // кома, дужка, цифра одразу після слова: слово закінчилось, вирішую його так само, як на пробілі
            let keys = buf; buf = []
            defer { restore() }
            let wasForced = forced; forced = false
            let from = sh.mode, to: Lang = from == .en ? .uk : .en
            let typed = sh.layout(from).text(keys), alt = dotFix(keys, to, altText(keys, from: from, to: to, closing: k))
            let tainted = isTainted(keys)
            if !wasForced, !tainted, autoOn(c) && sh.decider.wrong(typed: typed, alt: alt, from: from, to: to) {
                sh.mode = to
                sh.recordFix(orig: typed, alt: alt, word: Decider.core(typed) ?? typed.lowercased())
                let sym = trailChar(k, fixed: true)
                emit(c, sym)                                       // символ одразу, щоб клавіша не пішла сирою
                retype(c, erase: keys.count + 1, alt + sym)        // далі перенабираю слово разом із ним
                return true
            }
        }
        emit(c, sh.layout(sh.mode).char(k))
        return true
    }

    func flipTerm(_ c: IMKTextInput) {
        if buf.isEmpty, let r = toggleFix() { retype(c, erase: r.oldLen, r.text); return }
        let n = symbolTail()
        if n > 0 { // слово з символом у кінці: слово на екрані лишаю, перекидаю тільки символ
            buf = Array(buf.suffix(n))
            restoreMode = restoreMode ?? sh.mode
        }
        sh.mode = sh.mode == .en ? .uk : .en
        lastFix = nil
        guard !buf.isEmpty else { return }
        forced = true
        retype(c, erase: buf.count, sh.layout(sh.mode).text(buf))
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
        let s = sh.layout(sh.mode).text(buf)
        let attrs = mark(forStyle: kTSMHiliteSelectedRawText, at: NSRange(location: 0, length: s.utf16.count)) as? [NSAttributedString.Key: Any] ?? [:]
        c.setMarkedText(NSAttributedString(string: s, attributes: attrs),
                        selectionRange: NSRange(location: s.utf16.count, length: 0),
                        replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    // вирішує мову слова в буфері і вставляє його; повертає вставлений текст
    @discardableResult
    func commitWord(_ c: IMKTextInput, decide: Bool = true, closing: KeyStroke? = nil) -> String {
        guard !buf.isEmpty else { return "" }
        let from = sh.mode, to: Lang = from == .en ? .uk : .en
        let typed = sh.layout(from).text(buf), alt = dotFix(buf, to, altText(buf, from: from, to: to, closing: closing))
        var out = dotFix(buf, from, typed)
        lastFix = nil
        let tainted = isTainted(buf)
        if decide && !forced && !tainted && autoOn(c) && sh.decider.wrong(typed: typed, alt: alt, from: from, to: to) {
            out = alt; sh.mode = to
            sh.recordFix(orig: typed, alt: alt, word: Decider.core(typed) ?? typed.lowercased())
            lastFix = Fix(alt: alt, orig: typed, word: Decider.core(typed) ?? typed.lowercased(), from: from, to: to, trailing: false, showingAlt: true)
        } else if decide && !forced && !tainted && autoOn(c) && sh.decider.ignoredFix(typed: typed, alt: alt, from: from, to: to) {
            lastFix = Fix(alt: alt, orig: typed, word: Decider.core(typed) ?? typed.lowercased(), from: from, to: to, trailing: false, showingAlt: false)
        } else if decide && !forced && autoOn(c) {
            lastFix = plainFix(buf, from: from, trailing: false)
        }
        c.insertText(out, replacementRange: NSRange(location: NSNotFound, length: 0))
        buf = []; forced = false
        restore()
        return out
    }

    override func commitComposition(_ sender: Any!) {
        guard let c = client(sender) else { return }
        if isTerm(c) { outbox.flush(c); buf = []; return }
        commitWord(c)
    }

    func flip(_ c: IMKTextInput) {
        if buf.isEmpty, lastFix != nil { // подвійний Shift після виправлення: туди-назад
            let sel = c.selectedRange()
            guard sel.location != NSNotFound, let r = toggleFix(), sel.location >= r.oldLen else { lastFix = nil; return }
            c.insertText(r.text, replacementRange: NSRange(location: sel.location - r.oldLen, length: r.oldLen))
            return
        }
        let n = symbolTail()
        if n > 0 { // слово з символом у кінці: слово лишаю, як є, перекидаю тільки символ
            let symbols = Array(buf.suffix(n)); buf.removeLast(n)
            commitWord(c)
            buf = symbols
            restoreMode = restoreMode ?? sh.mode
        }
        sh.mode = sh.mode == .en ? .uk : .en
        lastFix = nil
        if !buf.isEmpty { forced = true; showMarked(c) }
    }

    func backspaceFix() {
        guard var f = lastFix else { return }
        if f.trailing { f.trailing = false; lastFix = f } else { lastFix = nil }
    }

    // перекинути автовиправлене слово: переклад <-> як набрав. Відкат кладе слово у винятки, повернення прибирає.
    func toggleFix() -> (oldLen: Int, text: String)? {
        guard var f = lastFix else { return nil }
        let tail = f.trailing ? " " : ""
        let old = (f.showingAlt ? f.alt : f.orig) + tail
        f.showingAlt.toggle()
        let new = (f.showingAlt ? f.alt : f.orig) + tail
        // виняток лише для автовиправлень: слово, яке я сама не чіпала, перекидається туди-назад без запису
        if f.showingAlt { sh.forget(f.word); sh.mode = f.to } else { if f.auto { sh.remember(f.word) }; sh.mode = f.from }
        lastFix = f
        return (old.count, new)
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event, let c = client(sender) else { return false }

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
            commitWord(c, decide: false); lastFix = nil; tail = 0
            return false
        }
        switch kc {
        case 51: // backspace
            if !buf.isEmpty {
                buf.removeLast()
                if buf.isEmpty { forced = false; c.setMarkedText("", selectionRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0)) }
                else { showMarked(c) }
                wordEnd = 0
                return true
            }
            if wordEnd != 1 { tail = max(0, tail - 1) }
            wordEnd = wordEnd == 1 ? 2 : 0
            // Backspace після виправлення просто стирає пробіл (щоб поставити крапку); відкат лишається на подвійному Shift
            backspaceFix()
            return false
        case 49: // space
            if buf.isEmpty { lastFix = nil } // другий пробіл: подвійний Shift уже не знає, де слово
            wordEnd = buf.isEmpty ? 0 : 1
            tail = buf.count
            commitWord(c)
            c.insertText(" ", replacementRange: NSRange(location: NSNotFound, length: 0))
            if lastFix != nil { lastFix!.trailing = true }
            return true
        case 36, 76, 48: // return, enter, tab: вставляю слово, саму клавішу віддаю апці
            commitWord(c); lastFix = nil; tail = 0
            return false
        default: break
        }
        lastFix = nil
        guard kc <= 50 else { commitWord(c); tail = 0; return false } // стрілки, Esc, F-клавіші
        let k = KeyStroke(kc: kc, shift: f.contains(.shift), caps: f.contains(.capsLock))
        if slashAsDot(k) { wordEnd = 0; tail = 0; c.insertText(".", replacementRange: NSRange(location: NSNotFound, length: 0)); return true }
        let glued = startsGlued() && (sh.en.isWordKey(kc) || sh.uk.isWordKey(kc))
        wordEnd = 0; tail = 0
        // символ перед словом висить підкресленим, подвійний Shift перекидає його скільки завгодно разів.
        // @ і / віддаю в поле на першій літері: Jira, Slack, Chat відкривають підказку на самій клавіші, а підкреслене не бачать.
        if (sh.en.isWordKey(kc) || sh.uk.isWordKey(kc)), !buf.isEmpty,
           buf.allSatisfy({ !sh.en.isWordKey($0.kc) && !sh.uk.isWordKey($0.kc) }),
           ["@", "/"].contains(sh.layout(sh.mode).text(buf)) {
            c.insertText(sh.layout(sh.mode).text(buf), replacementRange: NSRange(location: NSNotFound, length: 0))
            buf = []; forced = false; restore()
        }
        if sh.en.isWordKey(kc) || sh.uk.isWordKey(kc) || !buf.isEmpty && !isBoundarySymbol(k) || buf.isEmpty && isFlippableSymbol(k) {
            if glued { forced = true }
            buf.append(k)
            showMarked(c)
            return true
        }
        // цифри й розділові поза словом, однакові в обох розкладках: як є
        commitWord(c, closing: k)
        c.insertText(trailChar(k, fixed: lastFix?.showingAlt == true), replacementRange: NSRange(location: NSNotFound, length: 0))
        lastFix = nil
        return true
    }

    // символ, на якому слово закінчується в обох розкладках (цифри, дужки, лапки, тире)
    func isBoundarySymbol(_ k: KeyStroke) -> Bool {
        let a = sh.en.char(k), b = sh.uk.char(k)
        return !(a.first?.isLetter ?? false) && !(b.first?.isLetter ?? false) && !"-'ʼ".contains(a) && a != "." && a != "/"
    }
}
