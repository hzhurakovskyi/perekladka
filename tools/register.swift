// Реєструє мову вводу в системі (щоб зʼявилась у списку без перелогіну). Нічого не вмикає.
import Carbon
let url = URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL
print("register:", TISRegisterInputSource(url) == noErr ? "ok" : "fail")
