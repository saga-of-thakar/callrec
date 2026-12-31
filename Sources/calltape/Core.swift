// Pure logic with no audio, OBS or permissions, so the tests can run it anywhere.

import Foundation

// File name without extension: optional call name, date, length.
// e.g. "sm call, 4 Dec 2026, 42 min 15 sec"
func fileBase(name: String, start: Date, secs: Int) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "d MMM yyyy"
    let day = f.string(from: start)
    let clean = name.replacingOccurrences(of: "/", with: "-")
        .replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespaces)
    return clean.isEmpty ? "\(day), \(fileDuration(secs))"
                         : "\(clean), \(day), \(fileDuration(secs))"
}

// Duration for file names, e.g. "5 min 42 sec" or "1 hr 5 min 42 sec"
func fileDuration(_ seconds: Int) -> String {
    let h = seconds / 3600, m = (seconds / 60) % 60, sec = seconds % 60
    if h > 0 { return "\(h) hr \(m) min \(sec) sec" }
    if m > 0 { return "\(m) min \(sec) sec" }
    return "\(sec) sec"
}

func duration(_ seconds: Int) -> String {
    String(format: "%02d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
}

// Where recordings go: -o, else $CALLTAPE_DIR, else ~/Movies/calltape. Audio and video get a folder each.
func recordingsDir(kind: String, override: URL?, env: [String: String], home: String) -> URL {
    if let override { return override }
    if let d = env["CALLTAPE_DIR"], !d.isEmpty {
        return URL(fileURLWithPath: (d as NSString).expandingTildeInPath).appendingPathComponent(kind)
    }
    return URL(fileURLWithPath: home).appendingPathComponent("Movies/calltape").appendingPathComponent(kind)
}

// First free name: "x.m4a", then "x (2).m4a", "x (3).m4a". A recording is never overwritten.
func freeURL(dir: URL, base: String, ext: String, exists: (String) -> Bool) -> URL {
    var url = dir.appendingPathComponent("\(base).\(ext)")
    var n = 2
    while exists(url.path) { url = dir.appendingPathComponent("\(base) (\(n)).\(ext)"); n += 1 }
    return url
}

// Mic clean-up. Raises a quiet voice (for example a wired earphone mic) up to 10x,
// after the steady background noise is removed.
// Steps: cut low rumble, remove steady background noise (hiss, fan), then level.
// The noise removal learns the steady noise as it goes (tn=1).
let micLeveler = "highpass=f=100:poles=2,highpass=f=100:poles=2,afftdn=nr=20:nf=-40:tn=1,speechnorm=p=0.5:e=6:c=2:t=0.01:r=0.0002:f=0.001:l=1"

// ffmpeg filter that mixes system audio [sysIn] and mic [micIn] into [a].
func mixFilter(sysIn: String, micIn: String, sysDelay: Int, micDelay: Int, level: Bool) -> String {
    // Always cut the steady rumble below 100 Hz. Voice is above that, so it is not changed.
    let lv = level ? micLeveler + "," : "highpass=f=100:poles=2,highpass=f=100:poles=2,"
    return "\(sysIn)aformat=channel_layouts=stereo,adelay=\(sysDelay):all=1[s];" +
        "\(micIn)aformat=sample_rates=48000,\(lv)aformat=channel_layouts=stereo,adelay=\(micDelay):all=1[m];" +
        "[s][m]amix=inputs=2:duration=longest:normalize=0,alimiter=limit=0.95[a]"
}
