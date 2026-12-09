import AppKit
import InputMethodKit
import Carbon

// інсталятор кличе з --register від імені користувача: мова одразу зʼявляється в списку, без перелогіну
if CommandLine.arguments.contains("--register") {
    let ok = TISRegisterInputSource(Bundle.main.bundleURL as CFURL) == noErr
    print(ok ? "registered" : "register failed"); exit(ok ? 0 : 1)
}

let name = Bundle.main.infoDictionary?["InputMethodConnectionName"] as? String ?? "Perekladka_Connection"
let server = IMKServer(name: name, bundleIdentifier: Bundle.main.bundleIdentifier)
_ = Shared.s // словники вантажу одразу, а не на першій клавіші
NSApplication.shared.run()
_ = server
