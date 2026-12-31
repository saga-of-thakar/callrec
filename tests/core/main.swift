import Foundation

if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "filter" {   // used by tests/run.sh
    let a = CommandLine.arguments
    print(mixFilter(sysIn: "[0:a]", micIn: "[1:a]", sysDelay: 0, micDelay: Int(a[2])!, level: a[3] == "level"))
    exit(0)
}
var fails = 0
func check(_ what: String, _ got: String, _ want: String) {
    if got != want { fails += 1 }
    print("\(got == want ? "PASS" : "FAIL")  \(what)\(got == want ? "" : ": got \(got), want \(want)")")
}
var c = DateComponents(); c.year = 2026; c.month = 12; c.day = 4; c.hour = 12
let day = Calendar(identifier: .gregorian).date(from: c)!
check("name, date and length", fileBase(name: "sm call", start: day, secs: 2535), "sm call, 4 Dec 2026, 42 min 15 sec")
check("no name", fileBase(name: "", start: day, secs: 42), "4 Dec 2026, 42 sec")
check("slash and colon cannot change the folder", fileBase(name: "../a:b", start: day, secs: 1), "..-a-b, 4 Dec 2026, 1 sec")
check("over an hour", fileDuration(3942), "1 hr 5 min 42 sec")
let dir = URL(fileURLWithPath: "/r")
check("free name", freeURL(dir: dir, base: "x", ext: "m4a") { _ in false }.path, "/r/x.m4a")
let taken: Set = ["/r/x.m4a", "/r/x (2).m4a"]
check("never overwrites", freeURL(dir: dir, base: "x", ext: "m4a") { taken.contains($0) }.path, "/r/x (3).m4a")
check("default folder", recordingsDir(kind: "Audio", override: nil, env: [:], home: "/h").path, "/h/Movies/calltape/Audio")
check("CALLTAPE_DIR", recordingsDir(kind: "Video", override: nil, env: ["CALLTAPE_DIR": "/d"], home: "/h").path, "/d/Video")
check("-o wins", recordingsDir(kind: "Video", override: dir, env: ["CALLTAPE_DIR": "/d"], home: "/h").path, "/r")
exit(fails == 0 ? 0 : 1)
