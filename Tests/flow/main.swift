// Прогін логіки мови вводу на фейковому полі: клавіші -> що опинилось у тексті.
import AppKit
import InputMethodKit

final class Field: NSObject, IMKTextInput {
    var text = "", marked = ""
    // glue: модель Ghostty + Claude Code. Усе, що вставлено під час keyDown, іде в pty одним шматком із самою клавішею,
    // а шматок, де стирання змішане з текстом, Claude Code відпрацьовує без стирань: обидва варіанти слова злипаються.
    var glue = false, inKey = false, chunk = ""
    func apply(_ str: String) { for ch in str { if ch == "\u{7f}" { if !text.isEmpty { text.removeLast() } } else { text.append(ch) } } }
    func feed(_ str: String) {
        if glue && str.contains("\u{7f}") && str.contains(where: { $0 != "\u{7f}" }) { apply(str.filter { $0 != "\u{7f}" }) } else { apply(str) }
    }
    func put(_ str: String) { if glue && inKey { chunk += str } else { feed(str) } }
    func insertText(_ s: Any!, replacementRange r: NSRange) {
        let str = (s as? NSAttributedString)?.string ?? (s as? String) ?? ""
        marked = ""
        if r.location != NSNotFound { let ns = text as NSString; text = ns.replacingCharacters(in: r, with: str); return }
        put(str.replacingOccurrences(of: "\r", with: "⏎"))
    }
    func unhandled(_ kc: UInt16) {
        switch kc { case 49: put(" "); case 51: put("\u{7f}"); case 36: put("⏎"); default: break }
    }
    func setMarkedText(_ s: Any!, selectionRange: NSRange, replacementRange: NSRange) { marked = (s as? NSAttributedString)?.string ?? (s as? String) ?? "" }
    var cursor: Int? = nil // клік: курсор не в кінці
    var selLen = 0, hideText = false // виділення; апка, що не віддає текст
    func selectedRange() -> NSRange { NSRange(location: cursor ?? (text as NSString).length, length: selLen) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! { nil }
    func length() -> Int { (text as NSString).length }
    func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode, inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { 0 }
    func attributes(forCharacterIndex index: Int, lineHeightRectangle: UnsafeMutablePointer<NSRect>!) -> [AnyHashable: Any]! { [:] }
    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed n: String!) {}
    func selectMode(_ m: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { "test" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ p: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "t" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { hideText ? nil : (text as NSString).substring(with: range) }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}

let en = Shared.s.en; var uk: Layout { Shared.s.uk }
func key(_ kc: UInt16, shift: Bool = false) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [], timestamp: 0, windowNumber: 0, context: nil,
                     characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: kc)!
}
func press(_ c: InputController, _ f: Field, _ kc: UInt16, shift: Bool = false) {
    if !c.handle(key(kc, shift: shift), client: f) { f.unhandled(kc) }
    c.outbox.flush(f)
}
// швидкий набір у терміналі: клавіша кожні 5 мс, черга виводу живе своїм таймером
func pressFast(_ c: InputController, _ f: Field, _ kc: UInt16, shift: Bool = false) {
    f.inKey = true
    if !c.handle(key(kc, shift: shift), client: f) { f.unhandled(kc) }
    f.inKey = false; f.feed(f.chunk); f.chunk = ""
    RunLoop.main.run(until: Date().addingTimeInterval(0.005))
}
func typeFast(_ c: InputController, _ f: Field, _ text: String, as lay: Layout) {
    for ch in text {
        if ch == " " { pressFast(c, f, 49); continue }
        guard let k = lay.keys(for: String(ch))?.first else { fatalError("нема клавіші для \(ch)") }
        pressFast(c, f, k.kc, shift: k.shift)
    }
}
func shiftTap(_ c: InputController, _ f: Field) {
    for flags: NSEvent.ModifierFlags in [.shift, []] {
        let e = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56)
        _ = c.handle(e ?? NSEvent(), client: f)
    }
    c.outbox.flush(f)
}
// тисне клавіші, на яких <text> лежить у розкладці <lay>; що вийде, вирішує мова вводу
func type(_ c: InputController, _ f: Field, _ text: String, as lay: Layout) {
    for ch in text {
        if ch == " " { press(c, f, 49); continue }
        if ch == "⏎" { press(c, f, 36); continue }
        guard let k = lay.keys(for: String(ch))?.first else { fatalError("нема клавіші для \(ch)") }
        press(c, f, k.kc, shift: k.shift)
    }
}
var fails = 0
func expect(_ name: String, _ got: String, _ want: String) {
    print(got == want ? "ок  " : "БРАК", name, "→", "«\(got)»", got == want ? "" : "(чекала «\(want)»)")
    if got != want { fails += 1 }
}
var TERM = false
func fresh(_ mode: Lang) -> (InputController, Field) {
    Shared.s.mode = mode; Shared.s.decider.ignore = []
    let f = Field()
    let c = InputController(server: nil, delegate: nil, client: nil)!
    c.terminalOverride = TERM; c.outbox.hold = true
    return (c, f)
}

for (t, ukl) in [(false, UK_ID), (true, UK_ID), (false, "com.apple.keylayout.Ukrainian"), (true, "com.apple.keylayout.Ukrainian")] {
    TERM = t; Shared.s.setUkLayout(ukl); print((t ? "--- термінал" : "--- звичайна апка") + " · " + ukl)
    let PC = ukl == UK_ID
    func E(_ s: String) -> String { en.text(uk.keys(for: s)!) }   // укр слово, набране в англ розкладці
    func U(_ s: String) -> String { uk.text(en.keys(for: s)!) }   // англ слово, набране в укр розкладці
    let D = en.char(uk.keys(for: ".")![0])                        // що дає укр крапка в англ розкладці: «/» у PC, «&» в Ukrainian
// 1. Пише українською, термін англійською без перемикання (пальці в укр розкладці набирають jira як "огкф")
var (c, f) = fresh(.uk)
type(c, f, "глянь ", as: uk); type(c, f, "jira ", as: en); type(c, f, "pr ", as: en); type(c, f, "будь ласка ", as: uk)
expect("укр речення з Jira і PR набраними в укр", f.text, "глянь jira pr будь ласка ")
// 2. Забув перемкнути з англійської: українські слова набрані латиницею
(c, f) = fresh(.en); type(c, f, "привіт треба деплой ", as: uk)
expect("укр слова в англ режимі", f.text, "привіт треба деплой ")
// 3. Звичайний англ текст не чіпає
(c, f) = fresh(.en); type(c, f, "merge the release branch ", as: en)
expect("англ текст", f.text, "merge the release branch ")
// 4. Звичайний укр текст не чіпає
(c, f) = fresh(.uk); type(c, f, "зроби мені звіт на завтра ", as: uk)
expect("укр текст", f.text, "зроби мені звіт на завтра ")
// 5. Підкреслене слово під час набору
(c, f) = fresh(.uk); type(c, f, "при", as: uk)
expect("під час набору", TERM ? f.text : f.marked, "при")
// 6. Backspace одразу після виправлення відкочує
(c, f) = fresh(.uk); type(c, f, "jira ", as: en); shiftTap(c, f); shiftTap(c, f)
expect("відкат подвійним Shift", f.text, "ошкф ")
// 6б. Backspace після виправлення стирає пробіл, і можна ставити крапку
(c, f) = fresh(.uk); type(c, f, "глянь ", as: uk); type(c, f, "jira ", as: en); press(c, f, 51); press(c, f, 44)
if PC { expect("пробіл геть, крапка", f.text, "глянь jira.") }
// 6в. Стер пробіл і тоді передумав: подвійний Shift усе ще відкочує
(c, f) = fresh(.uk); type(c, f, "jira ", as: en); press(c, f, 51); shiftTap(c, f); shiftTap(c, f)
expect("відкат після стертого пробілу", f.text, "ошкф")
// 6г. Ще раз подвійний Shift: назад переклад і виняток зникає
(c, f) = fresh(.uk); type(c, f, "jira ", as: en); shiftTap(c, f); shiftTap(c, f)
expect("після відкату виняток є", Shared.s.decider.ignore.contains("ошкф") ? "є" : "нема", "є")
shiftTap(c, f); shiftTap(c, f)
expect("назад переклад", f.text, "jira ")
expect("виняток прибрано", Shared.s.decider.ignore.contains("ошкф") ? "є" : "нема", "нема")
// 6д. Те саме після стертого пробілу
(c, f) = fresh(.uk); type(c, f, "jira ", as: en); press(c, f, 51); shiftTap(c, f); shiftTap(c, f); shiftTap(c, f); shiftTap(c, f)
expect("туди-назад без пробілу", f.text, "jira")
// 6е. Слово у винятках: не перекладає, але подвійний Shift перекладає і прибирає виняток
(c, f) = fresh(.uk); Shared.s.decider.ignore = ["ошкф"]; type(c, f, "jira ", as: en)
expect("виняток не перекладає", f.text, "ошкф ")
shiftTap(c, f); shiftTap(c, f)
expect("Shift перекладає виняток", f.text, "jira ")
expect("і прибирає його", Shared.s.decider.ignore.contains("ошкф") ? "є" : "нема", "нема")
// 6е2. Виняток вручну до пробілу: подвійний Shift посеред слова перекладає і його
(c, f) = fresh(.uk); Shared.s.decider.ignore = ["ошкф"]; type(c, f, "jira", as: en); shiftTap(c, f); shiftTap(c, f); press(c, f, 49)
expect("виняток вручну до пробілу", f.text, "jira ")
// 6е3. Виняток після пробілу в англ режимі (укр слово, набране латиницею)
(c, f) = fresh(.en); Shared.s.decider.ignore = [en.text(uk.keys(for: "привіт")!)]; type(c, f, "привіт ", as: uk); shiftTap(c, f); shiftTap(c, f)
expect("виняток вручну після пробілу", f.text, "привіт ")
// 6ж. Кома одразу після слова в чужій розкладці (норм, набране як yjhv?)
(c, f) = fresh(.en); type(c, f, "норм, ", as: uk)
expect("кома після слова", f.text, "норм, ")
// 6з. Крапка: англійське слово і клавіша, де в укр крапка
(c, f) = fresh(.uk); type(c, f, "глянь ", as: uk); type(c, f, "jira", as: en); type(c, f, ". ", as: uk)
expect("jira з крапкою", f.text, "глянь jira. ")
(c, f) = fresh(.en); type(c, f, "merge", as: en); type(c, f, ". ", as: uk)
expect("англ слово з крапкою", f.text, "merge. ")
(c, f) = fresh(.en); type(c, f, "привіт. ", as: uk)
expect("укр слово з крапкою в англ режимі", f.text, "привіт. ")
(c, f) = fresh(.en); type(c, f, "and/or ", as: en)
expect("слеш усередині не чіпаю", f.text, "and/or ")
// 6и. Вимкнений автопереклад нічого не перекладає
(c, f) = fresh(.uk); Shared.s.enabled = false; type(c, f, "jira ", as: en); Shared.s.enabled = true
expect("вимкнено", f.text, "ошкф ")
// 6к. Апка у винятках: не перекладає
(c, f) = fresh(.uk); Shared.s.settings.excludedApps = ["test"]; type(c, f, "jira ", as: en); Shared.s.settings.excludedApps = []
expect("апка у винятках", f.text, "ошкф ")
// 6л. Лічильник і останні виправлення
Shared.s.recent = []; let before = Shared.s.fixedToday
(c, f) = fresh(.uk); type(c, f, "jira ", as: en)
expect("лічильник +1", "\(Shared.s.fixedToday - before)", "1")
expect("останнє виправлення", Shared.s.recent.first.map { "\($0.orig)→\($0.alt)" } ?? "-", "ошкф→jira")
// 6м. Звичайна українська розкладка (не PC)
Shared.s.setUkLayout("com.apple.keylayout.Ukrainian")
(c, f) = fresh(.en); type(c, f, "привіт ", as: Shared.s.uk)
expect("розкладка Ukrainian", f.text, "привіт ")
Shared.s.setUkLayout(ukl)
// 7. Подвійний Shift перекидає поточне слово
(c, f) = fresh(.uk); type(c, f, "xyz", as: en)  // у режимі uk показується як кирилиця
shiftTap(c, f); shiftTap(c, f); press(c, f, 49)
expect("подвійний Shift", f.text, "xyz ")
// 8. Enter після слова не губиться
(c, f) = fresh(.uk); type(c, f, "тепер⏎ний ", as: uk)
expect("Enter після слова", f.text, "тепер⏎ний ")
// 9. Enter одразу після терміна
(c, f) = fresh(.uk); type(c, f, "глянь ", as: uk); type(c, f, "jira⏎", as: en)
expect("Enter одразу після терміна", f.text, TERM ? "глянь ошкф⏎" : "глянь jira⏎")
// 11. Символ команди в чужій розкладці: подвійний Shift перекидає його, винятків не додає
(c, f) = fresh(.uk); type(c, f, "@", as: en); shiftTap(c, f); shiftTap(c, f); type(c, f, "amber ", as: en)
expect("собачка подвійним Shift", f.text, "@amber ")
expect("без винятків", Shared.s.decider.ignore.isEmpty ? "нема" : "є", "нема")
(c, f) = fresh(.uk); type(c, f, "/", as: en); shiftTap(c, f); shiftTap(c, f); type(c, f, "help ", as: en)
expect("слеш подвійним Shift", f.text, "/help ")
(c, f) = fresh(.uk); type(c, f, "/", as: en); type(c, f, "help", as: en); shiftTap(c, f); shiftTap(c, f); press(c, f, 49)
expect("слеш разом зі словом", f.text, "/help ")
(c, f) = fresh(.en); type(c, f, "/", as: en); shiftTap(c, f); shiftTap(c, f); shiftTap(c, f); shiftTap(c, f); press(c, f, 49)
expect("туди-назад символ", f.text, "/ ")
// 12. Символ, приліплений до терміна, перекладається разом зі словом: "Фтвкшн → @amber, .дщпшт → /login
(c, f) = fresh(.uk); type(c, f, "\"", as: uk); type(c, f, "amber ", as: en)
expect("собачка разом зі словом", f.text, "@amber ")
(c, f) = fresh(.uk); type(c, f, ".", as: uk); type(c, f, "login ", as: en)
expect("слеш разом зі словом", f.text, D + "login ")
// 12а. Звичайна апка (Jira, Chat): @ висить, поки не почнеш імʼя, тоді йде в поле і Jira відкриває список
(c, f) = fresh(.en); type(c, f, "@", as: en); shiftTap(c, f); shiftTap(c, f); shiftTap(c, f); shiftTap(c, f); type(c, f, "a", as: en)
expect("@ туди-назад і в поле на першій літері", TERM ? f.text : f.text + "|" + f.marked, TERM ? "@a" : "@|a")
// 12б. " в укр розкладці: подвійний Shift перемикає скільки завгодно разів
(c, f) = fresh(.uk); type(c, f, "\"", as: uk); shiftTap(c, f); shiftTap(c, f)
expect("лапка → @", TERM ? f.text : f.marked, "@")
shiftTap(c, f); shiftTap(c, f)
expect("@ → лапка", TERM ? f.text : f.marked, "\"")
shiftTap(c, f); shiftTap(c, f)
expect("лапка → @ втретє", TERM ? f.text : f.marked, "@")
// 12в. Слово посеред набору і після пробілу теж перемикається туди-назад багато разів
(c, f) = fresh(.uk); type(c, f, "ошкф", as: uk); for _ in 0..<3 { shiftTap(c, f); shiftTap(c, f) }; press(c, f, 49)
expect("слово тричі", f.text, "jira ")
(c, f) = fresh(.uk); type(c, f, "qzv ", as: en); for _ in 0..<3 { shiftTap(c, f); shiftTap(c, f) }
expect("після пробілу тричі", f.text, "qzv ")
// 13. Слово не переклалось, пробіл уже стоїть: подвійний Shift перекладає його без стирання пробілу
(c, f) = fresh(.uk); type(c, f, "qzv ", as: en); shiftTap(c, f); shiftTap(c, f)
expect("Shift після пробілу", f.text, "qzv ")
(c, f) = fresh(.uk); type(c, f, "qzv  ", as: en); shiftTap(c, f); shiftTap(c, f)
expect("два пробіли: слово не псую", f.text, "йям  ")
(c, f) = fresh(.uk); type(c, f, "qzv", as: en); type(c, f, ". ", as: uk); shiftTap(c, f); shiftTap(c, f)
expect("Shift після крапки й пробілу", f.text, "qzv. ")
expect("без винятків", Shared.s.decider.ignore.isEmpty ? "нема" : "є", "нема")
(c, f) = fresh(.uk); type(c, f, "\" 5", as: uk); press(c, f, 49)
expect("символ і цифра", f.text, "\" 5 ")
// 15. Стер пробіл і дописав до слова: дописане це продовження, окремо його шматок не перекладаю
(c, f) = fresh(.uk); type(c, f, "jira ", as: en); press(c, f, 51); type(c, f, "s ", as: en)
expect("jira⌫s не стає jiraі", f.text, "jiras ")
(c, f) = fresh(.en); Shared.s.decider.ignore = ["csv"]; type(c, f, "csv ", as: en); press(c, f, 51); type(c, f, "s ", as: en)
expect("виняток csv⌫s", f.text, "csvs ")
(c, f) = fresh(.uk); type(c, f, "ab ", as: en); for _ in 0..<3 { press(c, f, 51) }; type(c, f, "jira ", as: en)
expect("стерла слово цілком: нове вирішую як завжди", f.text, "jira ")
// 16. Символ у кінці слова: подвійний Shift перекидає тільки символ, слово і мова лишаються
(c, f) = fresh(.uk); type(c, f, "прибрати.", as: uk); shiftTap(c, f); shiftTap(c, f); press(c, f, 49); type(c, f, "далі ", as: uk)
expect("прибрати. → прибрати/", f.text, "прибрати" + D + " далі ")
(c, f) = fresh(.uk); type(c, f, "прибрати.", as: uk); shiftTap(c, f); shiftTap(c, f); shiftTap(c, f); shiftTap(c, f); press(c, f, 49)
expect("символ туди-назад", f.text, "прибрати. ")
// 17. Слеш, перекинутий подвійним Shift, і крапка після нього: «/.», а не «//»
(c, f) = fresh(.uk); type(c, f, "тут ", as: uk); type(c, f, ".", as: uk); shiftTap(c, f); shiftTap(c, f); type(c, f, ". ", as: uk)
expect("слеш і крапка", f.text, "тут " + D + ". ")
// ---- Кейси з Tests/CASES.md: ⇧⇧ перекидає те, що стоїть прямо перед курсором
func ss(_ c: InputController, _ f: Field) { shiftTap(c, f); shiftTap(c, f) }
func bs(_ c: InputController, _ f: Field, _ n: Int = 1) { for _ in 0..<n { press(c, f, 51) } }
func ign(_ w: String) -> String { Shared.s.decider.ignore.contains(w) ? "є" : "нема" }
(c, f) = fresh(.uk); type(c, f, "jira ", as: en); expect("К1 автопереклад", f.text, "jira ")
(c, f) = fresh(.uk); type(c, f, "xyz", as: en); ss(c, f); press(c, f, 49); expect("К2 слово в наборі", f.text, "xyz ")
(c, f) = fresh(.uk); type(c, f, "прибрати.", as: uk); ss(c, f); expect("К3 лише символ", f.text + f.marked, "прибрати" + D)
(c, f) = fresh(.uk); type(c, f, "прибрати.", as: uk); ss(c, f); ss(c, f); press(c, f, 49); expect("К4 символ туди-назад", f.text, "прибрати. ")
(c, f) = fresh(.uk); type(c, f, "прибрати.", as: uk); ss(c, f); press(c, f, 49); type(c, f, "далі ", as: uk); expect("К5 мова лишилась", f.text, "прибрати" + D + " далі ")
(c, f) = fresh(.uk); type(c, f, "прибрати.", as: uk); ss(c, f); press(c, f, 49); ss(c, f); expect("К6 після пробілу перекидається символ", f.text, "прибрати. ")
(c, f) = fresh(.uk); type(c, f, "прибрати.", as: uk); bs(c, f); ss(c, f); press(c, f, 49); expect("К7 стер символ у наборі", f.text, E("прибрати") + " ")
(c, f) = fresh(.uk); type(c, f, "прибрати. ", as: uk); bs(c, f, 2); ss(c, f); expect("К8 стер пробіл і символ, стою на слові", f.text, E("прибрати"))
(c, f) = fresh(.uk); type(c, f, "прибрати.", as: uk); ss(c, f); press(c, f, 49); bs(c, f, 2); ss(c, f); expect("К9 після перекинутого символу", f.text, E("прибрати"))
(c, f) = fresh(.uk); type(c, f, "слово ", as: uk); ss(c, f); expect("К10 звичайне слово", f.text, E("слово") + " "); expect("К10 без винятку", ign("слово"), "нема")
(c, f) = fresh(.uk); type(c, f, "jira ", as: en); ss(c, f); expect("К11 відкат", f.text, "ошкф "); expect("К11 виняток", ign("ошкф"), "є")
ss(c, f); expect("К12 назад", f.text, "jira "); expect("К12 виняток прибрано", ign("ошкф"), "нема")
(c, f) = fresh(.uk); type(c, f, "jira ", as: en); bs(c, f); ss(c, f); expect("К13 відкат без пробілу", f.text, "ошкф")
(c, f) = fresh(.uk); type(c, f, "jira ", as: en); bs(c, f); type(c, f, "s ", as: en); expect("К14 дописане", f.text, "jiras ")
(c, f) = fresh(.uk); type(c, f, "jira ", as: en); bs(c, f); type(c, f, "s", as: en); ss(c, f); expect("К15 дописане слово цілим", f.text + f.marked, U("jiras"))
(c, f) = fresh(.uk); type(c, f, "ab ", as: en); bs(c, f, 3); type(c, f, "jira ", as: en); expect("К16 стер слово цілком", f.text, "jira ")
(c, f) = fresh(.uk); type(c, f, ".", as: uk); ss(c, f); type(c, f, ". ", as: uk); expect("К17 слеш і крапка", f.text, D + ". ")
(c, f) = fresh(.uk); type(c, f, "слово5", as: uk); bs(c, f); ss(c, f); expect("К18 стер цифру", f.text + f.marked, E("слово"))
(c, f) = fresh(.uk); type(c, f, "слово  ", as: uk); ss(c, f); expect("К19 два пробіли: лише мова", "\(f.text)|\(Shared.s.mode)", "слово  |en")
(c, f) = fresh(.uk); type(c, f, "слово ", as: uk); ss(c, f); ss(c, f); press(c, f, 49); type(c, f, "далі ", as: uk); expect("К20 туди-назад і мова", f.text, "слово  далі ")
(c, f) = fresh(.en); type(c, f, "привіт ", as: uk); ss(c, f); expect("К21 англ відкат", f.text, E("привіт") + " "); expect("К21 виняток", ign(E("привіт")), "є")
(c, f) = fresh(.en); type(c, f, "привіт", as: uk); press(c, f, 44); ss(c, f); press(c, f, 49); if PC { expect("К22 англ режим, символ", f.text, "привіт. ") }
(c, f) = fresh(.uk); Shared.s.decider.ignore = ["ошкф"]; type(c, f, "jira ", as: en); ss(c, f); expect("К23 виняток перекладається", f.text, "jira "); expect("К23 виняток прибрано", ign("ошкф"), "нема")
(c, f) = fresh(.uk); type(c, f, "@", as: en); ss(c, f); type(c, f, "amber ", as: en); expect("К24 собачка", f.text, "@amber ")
(c, f) = fresh(.uk); type(c, f, "слово ", as: uk); press(c, f, 123); ss(c, f); expect("К25 після стрілки текст не чіпаю", f.text, "слово ")
(c, f) = fresh(.uk); type(c, f, "jira ", as: en); bs(c, f); type(c, f, "s", as: en); type(c, f, ".", as: uk); ss(c, f); press(c, f, 49)
expect("К26 дописане слово з символом", f.text, "jiras. ")
if !TERM { // у терміналі клік не видно: це межа моделі
(c, f) = fresh(.uk); type(c, f, "слово інше ", as: uk); f.cursor = 6; ss(c, f); expect("К27 клік: чужий текст не чіпаю, лише мова", "\(f.text)|\(Shared.s.mode)", "слово інше |en")
}
(c, f) = fresh(.uk); type(c, f, "прибрати. ", as: uk); ss(c, f); expect("К32 крапка в кінці речення лишається, перекидається слово", f.text, E("прибрати") + ". ")
(c, f) = fresh(.uk); type(c, f, "jira5 ", as: en); expect("К33 цифра після слова закриває його, як кома", f.text, "jira5 ")
(c, f) = fresh(.uk); type(c, f, "прибрати.", as: uk); ss(c, f); type(c, f, "ab", as: en); ss(c, f); press(c, f, 49)
expect("К34 після перекинутого символу літери і ⇧⇧", f.text, "прибрати" + D + "ab ")
(c, f) = fresh(.en); type(c, f, "word ", as: en); bs(c, f); press(c, f, 123); type(c, f, "/", as: en)
expect("К35 після стрілки слеш лишається слешем", f.text + f.marked, "word/")
(c, f) = fresh(.uk); type(c, f, "5. ", as: uk); ss(c, f); expect("К36 символ після цифри перекидається", f.text, "5" + D + " ")
(c, f) = fresh(.uk); type(c, f, "слово раз два три чотири пять шість сім вісім девять ", as: uk); bs(c, f, 48); ss(c, f)
expect("К37 стер довгий хвіст, стою на слові", f.text, E("слово"))
(c, f) = fresh(.en); type(c, f, "/ab", as: en); ss(c, f); press(c, f, 49); expect("К38 слеш перед словом лишається, перекидається слово", f.text, "/" + U("ab") + " ")
if !TERM {
(c, f) = fresh(.uk); type(c, f, "слово ", as: uk); f.selLen = 2; ss(c, f); expect("К39 виділення: текст не чіпаю, лише мова", "\(f.text)|\(Shared.s.mode)", "слово |en")
(c, f) = fresh(.uk); type(c, f, "слово ", as: uk); f.hideText = true; ss(c, f); expect("К40 апка не віддає текст: довіряю памʼяті", f.text, E("слово") + " ")
}
(c, f) = fresh(.uk); type(c, f, "прибрати.. ", as: uk); bs(c, f, 2); ss(c, f); expect("К41 після стирання крапка речення лишається", f.text, E("прибрати") + ".")
(c, f) = fresh(.uk); type(c, f, "MX-123 ", as: en); expect("К28 MX-123 сама не чіпаю", f.text, "MX-123 ")
(c, f) = fresh(.en); type(c, f, "and/or", as: en); ss(c, f); press(c, f, 49); expect("К29 a/b вручну в наборі", f.text, U("and/or") + " ")
(c, f) = fresh(.uk); type(c, f, "слово 5 ", as: uk); ss(c, f); expect("К30 цифру ⇧⇧ не чіпає", f.text, "слово 5 ")
(c, f) = fresh(.uk); type(c, f, "jira", as: en); press(c, f, 48); ss(c, f); expect("К31 після Tab текст не чіпаю", f.text, TERM ? "ошкф" : "jira")
// 10. Термін і назад в українську в одному реченні
(c, f) = fresh(.uk); type(c, f, "залий ", as: uk); type(c, f, "hotfix ", as: en); type(c, f, "на прод ", as: uk)
expect("туди й назад", f.text, "залий hotfix на прод ")
}
// 14. Термінал, швидкий набір: виправлення не злипається з наступними клавішами
TERM = true
for (name, mode, words, lay, want) in [("укр терміни підряд", Lang.uk, "jira pr deploy hotfix ", en, "jira pr deploy hotfix "),
                                       ("забув перемкнути", Lang.en, "привіт треба деплой зараз ", uk, "привіт треба деплой зараз ")] {
    var (c, f) = fresh(mode); c.outbox.hold = false; f.glue = true
    typeFast(c, f, words, as: lay)
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    expect("швидко: " + name, f.text, want)
}
exit(fails == 0 ? 0 : 1)
