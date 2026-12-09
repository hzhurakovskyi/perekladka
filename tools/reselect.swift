// Після перевстановлення апки вже відкриті вікна тримають зʼєднання зі старим процесом і шлють клавіші в нікуди.
// Якщо Перекладка обрана зараз, перемикаю на ABC і назад: система перепідключає вікна до нового процесу.
import Carbon
import Foundation
func src(_ id: String) -> TISInputSource? {
    (TISCreateInputSourceList([kTISPropertyInputSourceID as String: id] as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource])?.first
}
let cur = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
let curID = Unmanaged<CFString>.fromOpaque(TISGetInputSourceProperty(cur, kTISPropertyInputSourceID)).takeUnretainedValue() as String
let me = "com.perekladka.inputmethod.Perekladka"
guard curID == me, let abc = src("com.apple.keylayout.ABC"), let p = src(me) else { print("перепідключення не треба (зараз \(curID))"); exit(0) }
TISSelectInputSource(abc); Thread.sleep(forTimeInterval: 0.3); TISSelectInputSource(p)
print("перепідключила вікна до нового процесу")
