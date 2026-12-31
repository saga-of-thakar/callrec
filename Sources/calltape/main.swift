// calltape: record a call on macOS.
//
//   calltape audio [name]   system audio + mic       -> .m4a  (Core Audio process tap)
//   calltape video [name]   screen + system audio + mic -> .mp4  (drives OBS)
//
// System audio is taken digitally from macOS, not from the speakers,
// so it works the same with earphones, AirPods or the built-in speakers.
// No audio driver and no admin rights are needed.

import ApplicationServices
import AudioToolbox
import AVFoundation
import CoreAudio
import CoreGraphics
import CoreMedia
import CryptoKit
import Foundation

setvbuf(stdout, nil, _IONBF, 0)

// MARK: - Arguments

struct Options {
    var mode = ""
    var outDir: URL? = nil
    var displayIndex: Int? = nil
    var mic = true
    var keepRaw = false
    var level = true
    var name = ""
    var fps = 30
}

func usage() -> Never {
    print("""
    calltape: record a call on this Mac

      calltape video  [name] [options]   screen + system audio + mic, through OBS  -> .mp4
      calltape audio  [name] [options]   system audio + mic only                   -> .m4a
      calltape transcribe [file]         text from a recording, on this Mac (default: the latest)
      calltape list                      list displays

    name (optional): added to the file name, e.g.
      calltape audio "sm call"  ->  sm call, 4 Dec 2026, 42 min 15 sec.m4a

    options:
      -o DIR          output folder (default: ~/Movies/calltape/Video or /Audio;
                      set CALLTAPE_DIR to change it)
      --display N     display number from 'calltape list' (default: main display)
      --fps N         video frame rate (default: 30)
      --no-mic        do not record the microphone
      --keep-raw      video: also keep the separate system and mic tracks in the .mp4
      --no-level      turn off the mic noise removal + voice boost (on by default)

    Press Ctrl+C to stop recording.
    """)
    exit(1)
}

var opts = Options()
var args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty { usage() }
opts.mode = args.removeFirst()
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "-o": guard !args.isEmpty else { usage() }
        opts.outDir = URL(fileURLWithPath: (args.removeFirst() as NSString).expandingTildeInPath)
    case "--display": guard let n = Int(args.first ?? "") else { usage() }
        args.removeFirst(); opts.displayIndex = n
    case "--fps": guard let n = Int(args.first ?? ""), n > 0 else { usage() }
        args.removeFirst(); opts.fps = n
    case "--no-mic": opts.mic = false
    case "--keep-raw": opts.keepRaw = true
    case "--no-level": opts.level = false
    case "--level": opts.level = true
    default:
        // A word that is not an option is the call name, e.g. calltape audio "sm call"
        if a.hasPrefix("-") || !opts.name.isEmpty { usage() }
        opts.name = a
    }
}
if opts.mode == "screen" { opts.mode = "video" }
guard ["video", "audio", "list"].contains(opts.mode) else { usage() }

// MARK: - Helpers

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(("calltape: " + msg + "\n").data(using: .utf8)!)
    exit(1)
}

func findTool(_ name: String) -> String? {
    for dir in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
        let p = "\(dir)/\(name)"
        if FileManager.default.isExecutableFile(atPath: p) { return p }
    }
    return nil
}

@discardableResult
func run(_ tool: String, _ arguments: [String]) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    // -nostdin and a null stdin: ffmpeg must never read the terminal, or it stops.
    p.arguments = tool.hasSuffix("ffmpeg") ? ["-nostdin"] + arguments : arguments
    p.standardInput = FileHandle.nullDevice
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (-1, "\(error)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

// MARK: - Audio-only recorder (Core Audio process tap)
//
// Uses the "System Audio Recording Only" permission, not Screen Recording.
// System audio and mic go to two hidden .caf files, then ffmpeg mixes them.

// 16-bit PCM on disk: about 0.7 GB per hour for system audio, 0.35 GB for the mic.
func pcm16(_ f: AVAudioFormat) -> [String: Any] {
    [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: f.sampleRate,
     AVNumberOfChannelsKey: f.channelCount, AVLinearPCMBitDepthKey: 16,
     AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
}

func hostSeconds(_ t: UInt64) -> Double {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return Double(t) * Double(info.numer) / Double(info.denom) / 1_000_000_000
}

final class TapRecorder: NSObject, @unchecked Sendable {
    let opts: Options
    let outDir: URL
    let sysURL: URL
    let micURL: URL
    var started = Date()
    var stopping = false
    var timer: DispatchSourceTimer?
    let ioQueue = DispatchQueue(label: "calltape.tap")
    let micQueue = DispatchQueue(label: "calltape.mic")

    // system audio
    var tapID = AudioObjectID(kAudioObjectUnknown)
    var aggID = AudioObjectID(kAudioObjectUnknown)
    var procID: AudioDeviceIOProcID?
    var sysFormat: AVAudioFormat?      // format of the file (the tap format at start)
    var tapFormat: AVAudioFormat?      // current tap format; changes if the output device changes
    var tapConverter: AVAudioConverter?
    var sysFile: AVAudioFile?
    var sysFirstHost: UInt64 = 0
    var sysFrames: Int64 = 0
    var sysPeak: Float = 0

    // mic
    let micFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 1, interleaved: false)!
    var engine = AVAudioEngine()
    var micFile: AVAudioFile?
    var micFirstHost: UInt64 = 0
    var micFrames: Int64 = 0
    var micPeak: Float = 0

    init(opts: Options) {
        self.opts = opts
        outDir = recordingsDir(kind: "Audio", override: opts.outDir, env: ProcessInfo.processInfo.environment, home: NSHomeDirectory())
        let pid = ProcessInfo.processInfo.processIdentifier
        sysURL = outDir.appendingPathComponent(".recording_\(pid)_system.caf")
        micURL = outDir.appendingPathComponent(".recording_\(pid)_mic.caf")
    }

    func peak(_ buf: AVAudioPCMBuffer) -> Float {
        guard let ch = buf.floatChannelData else { return 0 }
        var m: Float = 0
        let n = Int(buf.frameLength)
        for c in 0..<Int(buf.format.channelCount) {
            let p = ch[c]
            for i in stride(from: 0, to: n, by: 4) { m = max(m, abs(p[i])) }
        }
        return m
    }

    // A crash leaves hidden .recording_<pid>_*.caf files. Turn them into a normal file.
    func recoverLeftovers() {
        let fm = FileManager.default
        guard let ffmpeg = findTool("ffmpeg"),
              let items = try? fm.contentsOfDirectory(atPath: outDir.path) else { return }
        for f in items where f.hasPrefix(".recording_") && f.hasSuffix("_system.caf") {
            let pidStr = f.dropFirst(".recording_".count).prefix { $0.isNumber }
            guard let pid = Int32(pidStr), kill(pid, 0) != 0 else { continue }   // still recording
            let sys = outDir.appendingPathComponent(f)
            let mic = outDir.appendingPathComponent(".recording_\(pid)_mic.caf")
            let date = (try? fm.attributesOfItem(atPath: sys.path)[.creationDate] as? Date) ?? Date()
            let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "d MMM yyyy HH-mm"
            let dst = outDir.appendingPathComponent("recovered, \(df.string(from: date)).m4a")
            var a = ["-y", "-v", "error", "-i", sys.path]
            if fm.fileExists(atPath: mic.path) {
                a += ["-i", mic.path, "-filter_complex",
                      mixFilter(sysIn: "[0:a]", micIn: "[1:a]", sysDelay: 0, micDelay: 0, level: opts.level), "-map", "[a]"]
            }
            a += ["-c:a", "aac", "-b:a", "160k", dst.path]
            if run(ffmpeg, a).0 == 0 {
                try? fm.removeItem(at: sys); try? fm.removeItem(at: mic)
                print("Recovered an unfinished recording: \(dst.path)")
            }
        }
    }

    func start() async {
        do {
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        } catch { fail("cannot create \(outDir.path): \(error.localizedDescription)") }
        recoverLeftovers()

        if opts.mic {
            let ok = await AVCaptureDevice.requestAccess(for: .audio)
            if !ok {
                print("Microphone access is off. Recording system audio only.")
                print("To fix: System Settings > Privacy & Security > Microphone > Terminal.")
            } else {
                startMic()
            }
        }
        startSystemAudio()

        started = Date()
        print("Recording system audio\(micFile != nil ? " + mic" : ""). Press Ctrl+C to stop.")
        var warned = false
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: 1)
        t.setEventHandler { [weak self] in
            guard let self, !self.stopping else { return }
            let secs = Int(Date().timeIntervalSince(self.started))
            let sys = self.sysPeak > 0.0005 ? "sound" : "silent"
            let mic = self.micFile == nil ? "off" : (self.micPeak > 0.0005 ? "sound" : "silent")
            print("\r  \(duration(secs))   system: \(sys)   mic: \(mic)   ", terminator: "")
            if secs == 8 && self.sysFrames == 0 && !warned {
                warned = true
                print("\n  No system audio data. The System Audio Recording permission may be blocked.")
            }
        }
        t.resume()
        timer = t
    }

    func startSystemAudio() {
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        desc.uuid = UUID()
        desc.name = "calltape"
        desc.isPrivate = true
        desc.muteBehavior = .unmuted

        var err = AudioHardwareCreateProcessTap(desc, &tapID)
        guard err == noErr else { fail("could not create system audio tap (error \(err)). The permission may be blocked.") }

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        err = AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &asbd)
        guard err == noErr, let fmt = AVAudioFormat(streamDescription: &asbd) else {
            fail("could not read the tap audio format (error \(err))")
        }
        sysFormat = fmt
        tapFormat = fmt
        // If the output device changes (e.g. AirPods), the tap format can change.
        // Convert new buffers back to the file format, so the audio keeps its speed.
        var faddr = addr
        AudioObjectAddPropertyListenerBlock(tapID, &faddr, ioQueue) { [weak self] _, _ in
            guard let self else { return }
            var a2 = AudioStreamBasicDescription()
            var sz = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            var ad = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(self.tapID, &ad, 0, nil, &sz, &a2) == noErr,
                  let nf = AVAudioFormat(streamDescription: &a2), let ff = self.sysFormat else { return }
            self.tapFormat = nf
            self.tapConverter = nf == ff ? nil : AVAudioConverter(from: nf, to: ff)
            print("\n  System audio format changed to \(Int(nf.sampleRate)) Hz, \(nf.channelCount) ch. Converting.")
        }

        let agg: [String: Any] = [
            kAudioAggregateDeviceNameKey: "calltape-tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[String: Any]](),
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: desc.uuid.uuidString,
            ]],
        ]
        err = AudioHardwareCreateAggregateDevice(agg as CFDictionary, &aggID)
        guard err == noErr else { fail("could not create the capture device (error \(err))") }

        do {
            sysFile = try AVAudioFile(forWriting: sysURL, settings: pcm16(fmt),
                                      commonFormat: .pcmFormatFloat32, interleaved: fmt.isInterleaved)
        } catch { fail("cannot write \(sysURL.path): \(error.localizedDescription)") }

        err = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, ioQueue) { [weak self] _, inData, inTime, _, _ in
            guard let self, !self.stopping, let file = self.sysFile, let fmt = self.sysFormat,
                  let inFmt = self.tapFormat,
                  let raw = AVAudioPCMBuffer(pcmFormat: inFmt, bufferListNoCopy: inData, deallocator: nil)
            else { return }
            var buf = raw
            if let conv = self.tapConverter {
                let cap = AVAudioFrameCount(Double(raw.frameLength) * fmt.sampleRate / inFmt.sampleRate) + 64
                guard let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: cap) else { return }
                var fed = false
                var cerr: NSError?
                conv.convert(to: out, error: &cerr) { _, st in
                    if fed { st.pointee = .noDataNow; return nil }
                    fed = true; st.pointee = .haveData; return raw
                }
                guard cerr == nil else { return }
                buf = out
            }
            let host = inTime.pointee.mHostTime
            if self.sysFirstHost == 0 { self.sysFirstHost = host }
            // Fill any gap with silence so the timeline stays correct.
            let expected = Int64((hostSeconds(host) - hostSeconds(self.sysFirstHost)) * fmt.sampleRate)
            let gap = expected - self.sysFrames
            if gap > Int64(fmt.sampleRate / 10), let z = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(gap)) {
                z.frameLength = AVAudioFrameCount(gap)
                try? file.write(from: z)
                self.sysFrames += gap
            }
            try? file.write(from: buf)
            self.sysFrames += Int64(buf.frameLength)
            self.sysPeak = self.sysPeak * 0.5 + self.peak(buf) * 0.5
        }
        guard err == noErr, let procID else { fail("could not start system audio (error \(err))") }
        err = AudioDeviceStart(aggID, procID)
        guard err == noErr else { fail("could not start system audio (error \(err)). The permission may be blocked.") }
    }

    func startMic() {
        do {
            micFile = try AVAudioFile(forWriting: micURL, settings: pcm16(micFormat),
                                      commonFormat: .pcmFormatFloat32, interleaved: false)
        } catch { print("Mic file error: \(error.localizedDescription)"); return }
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            // Mic changed, e.g. earphones plugged in or out. Restart on the new mic.
            guard let self, !self.stopping else { return }
            self.engine.inputNode.removeTap(onBus: 0)
            self.engine.stop()
            self.engine = AVAudioEngine()
            self.installMicTap()
        }
        installMicTap()
    }

    func installMicTap() {
        let input = engine.inputNode
        let inFmt = input.outputFormat(forBus: 0)
        guard inFmt.sampleRate > 0, let conv = AVAudioConverter(from: inFmt, to: micFormat) else {
            print("\nNo microphone found."); return
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: inFmt) { [weak self] buf, when in
            guard let self else { return }
            // Convert now, inside the callback: the engine may reuse buf after it returns.
            let ratio = self.micFormat.sampleRate / inFmt.sampleRate
            let cap = AVAudioFrameCount(Double(buf.frameLength) * ratio) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: self.micFormat, frameCapacity: cap) else { return }
            var fed = false
            var cerr: NSError?
            conv.convert(to: out, error: &cerr) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true; status.pointee = .haveData; return buf
            }
            guard cerr == nil, out.frameLength > 0 else { return }
            self.micQueue.async {
                guard !self.stopping, let file = self.micFile else { return }
                let host = when.hostTime
                if self.micFirstHost == 0 { self.micFirstHost = host }
                let expected = Int64((hostSeconds(host) - hostSeconds(self.micFirstHost)) * 48000)
                let gap = expected - self.micFrames
                if gap > 4800, let z = AVAudioPCMBuffer(pcmFormat: self.micFormat, frameCapacity: AVAudioFrameCount(gap)) {
                    z.frameLength = AVAudioFrameCount(gap)
                    try? file.write(from: z)
                    self.micFrames += gap
                }
                try? file.write(from: out)
                self.micFrames += Int64(out.frameLength)
                self.micPeak = self.micPeak * 0.5 + self.peak(out) * 0.5
            }
        }
        do { try engine.start() } catch { print("\nMic start error: \(error.localizedDescription)") }
    }

    func stop() {
        guard !stopping else { return }
        stopping = true
        timer?.cancel()
        print("\nStopping...")
        if let procID {
            AudioDeviceStop(aggID, procID)
            AudioDeviceDestroyIOProcID(aggID, procID)
        }
        if aggID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        ioQueue.sync {}
        micQueue.sync {}
        sysFile = nil   // closes the files
        micFile = nil
        postProcess()
        exit(0)
    }

    func postProcess() {
        let fm = FileManager.default
        // Length of the recorded audio, not the wall clock.
        let sysSecs = sysFormat.map { Double(sysFrames) / $0.sampleRate } ?? 0
        let micSecs = Double(micFrames) / 48000
        let secs = Int(max(sysSecs, micSecs, 0).rounded())
        let base = fileBase(name: opts.name, start: started, secs: secs)
        let finalURL = freeURL(dir: outDir, base: base, ext: "m4a") { fm.fileExists(atPath: $0) }
        let rawDir = outDir.appendingPathComponent("raw")
        try? fm.createDirectory(at: rawDir, withIntermediateDirectories: true)
        let keptSys = rawDir.appendingPathComponent("\(base) system.caf")
        let keptMic = rawDir.appendingPathComponent("\(base) mic.caf")
        func keepRaw() {
            try? fm.moveItem(at: sysURL, to: keptSys)
            try? fm.moveItem(at: micURL, to: keptMic)
        }

        guard let ffmpeg = findTool("ffmpeg") else {
            keepRaw(); print("ffmpeg not found. Raw files kept in \(outDir.path)"); return
        }
        let hasSys = sysFrames > 0
        let hasMic = micFrames > 0
        if !hasSys && !hasMic {
            try? fm.removeItem(at: sysURL); try? fm.removeItem(at: micURL)
            fail("nothing was recorded. Either nothing was playing, or the System Audio Recording or Microphone permission is blocked.")
        }

        var a = ["-y", "-v", "error"]
        if hasSys && hasMic {
            // Line up the two files: delay the one that started later.
            let diffMs = Int((hostSeconds(micFirstHost) - hostSeconds(sysFirstHost)) * 1000)
            let sysDelay = max(0, -diffMs), micDelay = max(0, diffMs)
            a += ["-i", sysURL.path, "-i", micURL.path, "-filter_complex",
                  mixFilter(sysIn: "[0:a]", micIn: "[1:a]", sysDelay: sysDelay, micDelay: micDelay, level: opts.level),
                  "-map", "[a]"]
        } else if hasSys {
            a += ["-i", sysURL.path]
        } else {
            a += ["-i", micURL.path]
            a += ["-af", opts.level ? micLeveler : "highpass=f=100:poles=2,highpass=f=100:poles=2"]
        }
        a += ["-c:a", "aac", "-b:a", "160k", "-ar", "48000", finalURL.path]

        print("Saving (about 1 minute for a 1-hour call)...")
        let (code, out) = run(ffmpeg, a)
        if code == 0 {
            // Keep the separate tracks, compressed (FLAC, lossless), in the raw folder.
            for (src, dst) in [(sysURL, keptSys), (micURL, keptMic)] where fm.fileExists(atPath: src.path) {
                let flac = dst.deletingPathExtension().appendingPathExtension("flac")
                let (c, _) = run(ffmpeg, ["-y", "-v", "error", "-i", src.path, "-c:a", "flac", flac.path])
                if c == 0 { try? fm.removeItem(at: src) } else { try? fm.moveItem(at: src, to: dst) }
            }
            print("Separate tracks kept in: \(rawDir.path)")
            print("Saved: \(finalURL.path)")
            if !hasSys { print("Note: no system audio was recorded, only the mic.") }
        } else {
            keepRaw()
            print("ffmpeg failed, raw files kept in \(outDir.path)\n\(out)")
        }
    }
}


// MARK: - Video recorder (drives OBS through obs-websocket)
//
// OBS already has the Screen Recording permission, so it does the capture.
// calltape uses its own OBS profile and scene collection, both named "calltape".

let obsApp = ["\(NSHomeDirectory())/Applications/OBS.app", "/Applications/OBS.app"]
    .first { FileManager.default.fileExists(atPath: $0) }
let obsWSConfig = URL(fileURLWithPath: NSHomeDirectory())
    .appendingPathComponent("Library/Application Support/obs-studio/plugin_config/obs-websocket/config.json")

func obsRunning() -> Bool {
    run("/usr/bin/pgrep", ["-x", "OBS"]).0 == 0
}

struct OBSError: Error { let msg: String }

final class OBSClient: @unchecked Sendable {
    let task: URLSessionWebSocketTask
    var nextID = 0

    init(port: Int) {
        task = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)")!)
    }

    func recv() async throws -> [String: Any] {
        let m = try await task.receive()
        var data = Data()
        switch m {
        case .string(let t): data = Data(t.utf8)
        case .data(let d): data = d
        @unknown default: break
        }
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    func send(_ obj: [String: Any]) async throws {
        let d = try JSONSerialization.data(withJSONObject: obj)
        try await task.send(.string(String(data: d, encoding: .utf8)!))
    }

    func connect(password: String) async throws {
        task.resume()
        let hello = try await recv()
        guard (hello["op"] as? Int) == 0, let d = hello["d"] as? [String: Any] else { throw OBSError(msg: "bad hello") }
        var identify: [String: Any] = ["rpcVersion": 1, "eventSubscriptions": 0]
        if let auth = d["authentication"] as? [String: Any],
           let challenge = auth["challenge"] as? String, let salt = auth["salt"] as? String {
            func b64sha(_ s: String) -> String { Data(SHA256.hash(data: Data(s.utf8))).base64EncodedString() }
            identify["authentication"] = b64sha(b64sha(password + salt) + challenge)
        }
        try await send(["op": 1, "d": identify])
        let r = try await recv()
        guard (r["op"] as? Int) == 2 else { throw OBSError(msg: "OBS refused the login") }
    }

    @discardableResult
    func call(_ type: String, _ data: [String: Any] = [:]) async throws -> [String: Any] {
        nextID += 1
        let id = "r\(nextID)"
        var d: [String: Any] = ["requestType": type, "requestId": id]
        if !data.isEmpty { d["requestData"] = data }
        try await send(["op": 6, "d": d])
        while true {
            let r = try await recv()
            guard (r["op"] as? Int) == 7, let rd = r["d"] as? [String: Any], (rd["requestId"] as? String) == id else { continue }
            let st = rd["requestStatus"] as? [String: Any] ?? [:]
            if (st["result"] as? Bool) != true {
                throw OBSError(msg: "\(type): \(st["comment"] as? String ?? "code \(st["code"] ?? "?")")")
            }
            return rd["responseData"] as? [String: Any] ?? [:]
        }
    }
}

final class OBSRecorder: @unchecked Sendable {
    let opts: Options
    let outDir: URL
    var client: OBSClient?
    var launchedOBS = false
    var started = Date()
    var stopping = false
    var timer: DispatchSourceTimer?

    init(opts: Options) {
        self.opts = opts
        outDir = recordingsDir(kind: "Video", override: opts.outDir, env: ProcessInfo.processInfo.environment, home: NSHomeDirectory())
    }

    // Turn on the OBS websocket server and return its port and password.
    func websocketSettings() -> (Int, String) {
        var cfg = (try? JSONSerialization.jsonObject(with: Data(contentsOf: obsWSConfig))) as? [String: Any] ?? [:]
        var pw = cfg["server_password"] as? String ?? ""
        let enabled = cfg["server_enabled"] as? Bool ?? false
        if !enabled || pw.isEmpty || (cfg["auth_required"] as? Bool) != true {
            if obsRunning() {
                fail("OBS is open and its websocket server is off. Quit OBS once, then run calltape video again.")
            }
            if pw.isEmpty {
                pw = (0..<24).map { _ in String("abcdefghijkmnpqrstuvwxyz23456789".randomElement()!) }.joined()
            }
            cfg["server_enabled"] = true
            cfg["auth_required"] = true
            cfg["server_password"] = pw
            cfg["alerts_enabled"] = false
            if cfg["server_port"] == nil { cfg["server_port"] = 4455 }
            try? FileManager.default.createDirectory(at: obsWSConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let d = try? JSONSerialization.data(withJSONObject: cfg, options: [.prettyPrinted, .sortedKeys]) {
                try? d.write(to: obsWSConfig)
            }
            print("Turned on the OBS websocket server (local control of OBS).")
        }
        return (cfg["server_port"] as? Int ?? 4455, pw)
    }

    func chosenDisplay() -> CGDirectDisplayID {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &n)
        let list = Array(ids.prefix(Int(n)))
        if let i = opts.displayIndex {
            guard i >= 1, i <= list.count else { fail("display \(i) not found, run 'calltape list'") }
            return list[i - 1]
        }
        return CGMainDisplayID()
    }

    func start() async {
        guard let app = obsApp else { fail("OBS.app not found in ~/Applications or /Applications") }
        do { try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true) }
        catch { fail("cannot create \(outDir.path): \(error.localizedDescription)") }

        let (port, pw) = websocketSettings()

        if !obsRunning() {
            // OBS leaves a marker file per run and asks about "Safe Mode" if one is left over.
            // OBS is not running, so any marker left is stale.
            let sentinel = URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support/obs-studio/.sentinel")
            for f in (try? FileManager.default.contentsOfDirectory(atPath: sentinel.path)) ?? [] where f.hasPrefix("run_") {
                try? FileManager.default.removeItem(at: sentinel.appendingPathComponent(f))
            }
            print("Starting OBS in the background...")
            run("/usr/bin/open", ["-g", "-a", app, "--args", "--minimize-to-tray",
                                  "--disable-shutdown-check", "--profile", "calltape", "--collection", "calltape"])
            launchedOBS = true
        }

        // Connect, retrying while OBS starts.
        var c: OBSClient?
        if launchedOBS { print("Waiting for OBS (the first start can take 30 seconds)...") }
        for _ in 0..<180 {
            let tryC = OBSClient(port: port)
            do { try await tryC.connect(password: pw); c = tryC; break }
            catch { tryC.task.cancel(); try? await Task.sleep(nanoseconds: 500_000_000) }
        }
        guard let c else {
            fail("""
            could not connect to OBS on port \(port).
            OBS may be showing a dialog (for example "did not shut down properly").
            Open OBS, click "Run in Normal Mode" (not Safe Mode), then run calltape video again.
            """)
        }
        client = c

        // OBS accepts the connection before it has loaded everything. Wait until it is ready.
        var ready = false
        for _ in 0..<120 {
            if (try? await c.call("GetRecordStatus")) != nil { ready = true; break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        if !ready { fail("OBS did not become ready within 60 seconds") }
        do {
            let rs = try await c.call("GetRecordStatus")
            if (rs["outputActive"] as? Bool) == true { fail("OBS is already recording. Stop that recording first.") }
            try await setup(c)
            try await c.call("StartRecord")
        } catch let e as OBSError {
            fail("OBS: \(e.msg)")
        } catch { fail("OBS: \(error.localizedDescription)") }

        started = Date()
        print("Recording screen + system audio\(opts.mic ? " + mic" : "") with OBS. Press Ctrl+C to stop.")
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: 1)
        t.setEventHandler { [weak self] in
            guard let self, !self.stopping else { return }
            print("\r  \(duration(Int(Date().timeIntervalSince(self.started))))  ", terminator: "")
        }
        t.resume()
        timer = t
    }

    // Create or update the "calltape" profile and scene collection.
    func setup(_ c: OBSClient) async throws {
        // Profile
        let profiles = try await c.call("GetProfileList")
        if (profiles["profiles"] as? [String] ?? []).contains("calltape") {
            if (profiles["currentProfileName"] as? String) != "calltape" {
                try await c.call("SetCurrentProfile", ["profileName": "calltape"])
            }
        } else {
            try await c.call("CreateProfile", ["profileName": "calltape"])
        }
        func param(_ cat: String, _ name: String, _ value: String) async throws {
            try await c.call("SetProfileParameter", ["parameterCategory": cat, "parameterName": name, "parameterValue": value])
        }
        try await param("Output", "Mode", "Simple")
        try await param("SimpleOutput", "FilePath", outDir.path)
        try await param("SimpleOutput", "RecFormat2", "hybrid_mp4")
        try await param("SimpleOutput", "RecQuality", "Small")
        try await param("SimpleOutput", "RecEncoder", "apple_h264")
        try await param("SimpleOutput", "RecAudioEncoder", "aac")
        try await param("SimpleOutput", "ABitrate", "160")
        try await param("Output", "FilenameFormatting", "calltape %CCYY-%MM-%DD %hh-%mm-%ss")

        // Canvas: the display's pixel size, recorded at most 1920 wide.
        let did = chosenDisplay()
        var pw = 1920, ph = 1080
        if let mode = CGDisplayCopyDisplayMode(did) { pw = mode.pixelWidth; ph = mode.pixelHeight }
        var ow = pw, oh = ph
        if ow > 1920 { oh = Int(Double(ph) * 1920 / Double(pw)); ow = 1920 }
        oh -= oh % 2; ow -= ow % 2
        try await c.call("SetVideoSettings", ["baseWidth": pw, "baseHeight": ph,
                                              "outputWidth": ow, "outputHeight": oh,
                                              "fpsNumerator": opts.fps, "fpsDenominator": 1])

        // Scene collection
        let cols = try await c.call("GetSceneCollectionList")
        if (cols["sceneCollections"] as? [String] ?? []).contains("calltape") {
            if (cols["currentSceneCollectionName"] as? String) != "calltape" {
                try await c.call("SetCurrentSceneCollection", ["sceneCollectionName": "calltape"])
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        } else {
            try await c.call("CreateSceneCollection", ["sceneCollectionName": "calltape"])
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }

        let scene = (try await c.call("GetCurrentProgramScene"))["currentProgramSceneName"] as? String ?? "Scene"
        let inputs = (try await c.call("GetInputList"))["inputs"] as? [[String: Any]] ?? []
        let names = Set(inputs.compactMap { $0["inputName"] as? String })

        var uuid = ""
        if let u = CGDisplayCreateUUIDFromDisplayID(did)?.takeRetainedValue() {
            uuid = (CFUUIDCreateString(nil, u) as String?) ?? ""
        }
        let screenSettings: [String: Any] = ["type": 0, "display_uuid": uuid, "show_cursor": true, "hide_obs": true]
        if names.contains("calltape Screen") {
            try await c.call("SetInputSettings", ["inputName": "calltape Screen", "inputSettings": screenSettings])
        } else {
            try await c.call("CreateInput", ["sceneName": scene, "inputName": "calltape Screen",
                                             "inputKind": "screen_capture", "inputSettings": screenSettings])
        }
        // Make the screen fill the canvas.
        let item = try await c.call("GetSceneItemId", ["sceneName": scene, "sourceName": "calltape Screen"])
        sceneName = scene
        screenItem = item["sceneItemId"] as? Int
        if let id = item["sceneItemId"] as? Int {
            try await c.call("SetSceneItemEnabled", ["sceneName": scene, "sceneItemId": id, "sceneItemEnabled": true])
            try await c.call("SetSceneItemTransform", ["sceneName": scene, "sceneItemId": id, "sceneItemTransform": [
                "positionX": 0, "positionY": 0, "alignment": 5,
                "boundsType": "OBS_BOUNDS_SCALE_INNER", "boundsAlignment": 0,
                "boundsWidth": pw, "boundsHeight": ph]])
        }

        // System audio: macOS Audio Capture, whole desktop. Independent of the output device.
        if !names.contains("calltape System Audio") {
            try await c.call("CreateInput", ["sceneName": scene, "inputName": "calltape System Audio",
                                             "inputKind": "sck_audio_capture", "inputSettings": ["type": 0]])
        }
        // Mic: the system default input, so it follows earphones in and out.
        let micInputs = inputs.filter { ($0["inputKind"] as? String) == "coreaudio_input_capture" }
            .compactMap { $0["inputName"] as? String }
        var micName = micInputs.first ?? "calltape Mic"
        if micInputs.isEmpty {
            try await c.call("CreateInput", ["sceneName": scene, "inputName": micName,
                                             "inputKind": "coreaudio_input_capture",
                                             "inputSettings": ["device_id": "default"]])
        } else {
            try await c.call("SetInputSettings", ["inputName": micName, "inputSettings": ["device_id": "default"]])
        }
        for m in micInputs.dropFirst() { _ = try? await c.call("SetInputMute", ["inputName": m, "inputMuted": true]) }
        if !opts.mic { micName = micInputs.first ?? micName }
        try await c.call("SetInputMute", ["inputName": micName, "inputMuted": !opts.mic])
        try await c.call("SetInputMute", ["inputName": "calltape System Audio", "inputMuted": false])

        // Track 1 = system audio, track 2 = mic. calltape mixes them after the call,
        // so a quiet mic can be raised.
        let off: [String: Bool] = ["1": false, "2": false, "3": false, "4": false, "5": false, "6": false]
        var sysTracks = off; sysTracks["1"] = true
        var micTracks = off; micTracks["2"] = true
        try await c.call("SetInputAudioTracks", ["inputName": "calltape System Audio", "inputAudioTracks": sysTracks])
        for m in micInputs.isEmpty ? [micName] : micInputs {
            try await c.call("SetInputAudioTracks", ["inputName": m, "inputAudioTracks": micTracks])
        }
        try await param("SimpleOutput", "RecTracks", "3")
        micNames = micInputs.isEmpty ? [micName] : micInputs
    }

    var sceneName = "Scene"
    var screenItem: Int?

    func setScreen(_ on: Bool) async {
        guard let c = client, let id = screenItem else { return }
        _ = try? await c.call("SetSceneItemEnabled", ["sceneName": sceneName, "sceneItemId": id, "sceneItemEnabled": on])
        // Mic and system audio sources follow, so OBS captures nothing while idle.
        for n in ["calltape System Audio"] + micNames {
            _ = try? await c.call("SetInputMute", ["inputName": n, "inputMuted": on ? (n != "calltape System Audio" && !opts.mic) : true])
        }
    }
    var micNames: [String] = []

    func stop() {
        guard !stopping else { return }
        stopping = true
        timer?.cancel()
        print("\nStopping...")
        Task {
            var path = ""
            do {
                let r = try await client?.call("StopRecord") ?? [:]
                path = r["outputPath"] as? String ?? ""
                // Wait until OBS has finished writing the file.
                for _ in 0..<60 {
                    let st = try await client?.call("GetRecordStatus") ?? [:]
                    if (st["outputActive"] as? Bool) != true { break }
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                var last: Int64 = -1
                for _ in 0..<20 {
                    let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? -2
                    if size == last && size > 0 { break }
                    last = size
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
            } catch { print("OBS stop error: \(error)") }
            // Turn the capture off so OBS idles. scripts/check.sh then closes OBS.
            await setScreen(false)
            client?.task.cancel(with: .normalClosure, reason: nil)
            DispatchQueue.main.async { self.finish(path) }
        }
    }

    func finish(_ path: String) {
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
            fail("OBS did not report a file. Check \(outDir.path)")
        }
        let src = URL(fileURLWithPath: path)
        var secs = Int(Date().timeIntervalSince(started))
        if let ffprobe = findTool("ffprobe") {
            let (_, o) = run(ffprobe, ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path])
            if let d = Double(o.trimmingCharacters(in: .whitespacesAndNewlines)) { secs = Int(d.rounded()) }
        }
        let base = fileBase(name: opts.name, start: started, secs: secs)
        let ext = src.pathExtension.isEmpty ? "mp4" : src.pathExtension
        let dst = freeURL(dir: outDir, base: base, ext: ext) { FileManager.default.fileExists(atPath: $0) }
        // Mix track 1 (system) and track 2 (mic) into one track, with the mic leveled.
        var tracks = 0
        if let ffprobe = findTool("ffprobe") {
            let (_, o) = run(ffprobe, ["-v", "error", "-select_streams", "a", "-show_entries", "stream=index",
                                       "-of", "csv=p=0", path])
            tracks = o.split(separator: "\n").filter { !$0.isEmpty }.count
        }
        if tracks < 2 && opts.mic {
            print("WARNING: the OBS file has \(tracks) audio track(s), so the mic may be missing.")
        }
        if tracks >= 2, let ffmpeg = findTool("ffmpeg") {
            print("Saving (about 1 minute for a 1-hour call)...")
            var a = ["-y", "-v", "error", "-i", path, "-filter_complex",
                     mixFilter(sysIn: "[0:a:0]", micIn: "[0:a:1]", sysDelay: 0, micDelay: 0, level: opts.level),
                     "-map", "0:v:0", "-map", "[a]"]
            if opts.keepRaw { a += ["-map", "0:a:0", "-map", "0:a:1"] }
            a += ["-c:v", "copy", "-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart", dst.path]
            let (code, out) = run(ffmpeg, a)
            // Only delete the OBS file if the mixed file is as long as it.
            var mixedSecs = -1
            if code == 0, let ffprobe = findTool("ffprobe") {
                let (_, o) = run(ffprobe, ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", dst.path])
                mixedSecs = Int((Double(o.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1).rounded())
            }
            if code == 0 && abs(mixedSecs - secs) <= 2 {
                try? FileManager.default.removeItem(at: src)
                print("Saved: \(dst.path)")
                exit(0)
            }
            if code == 0 { try? FileManager.default.removeItem(at: dst) }
            print("Mixing failed or the mixed file was too short. Keeping the OBS file with 2 audio tracks.\n\(out)")
        }
        do { try FileManager.default.moveItem(at: src, to: dst); print("Saved: \(dst.path)") }
        catch { print("Saved: \(path) (rename failed: \(error.localizedDescription))") }
        exit(0)
    }
}

// MARK: - Main

if opts.mode == "list" {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    var n: UInt32 = 0
    CGGetActiveDisplayList(16, &ids, &n)
    for (i, d) in ids.prefix(Int(n)).enumerated() {
        let main = d == CGMainDisplayID() ? "  (main)" : ""
        let m = CGDisplayCopyDisplayMode(d)
        print("\(i + 1): \(m?.pixelWidth ?? 0)x\(m?.pixelHeight ?? 0)\(main)")
    }
    exit(0)
}

// Keep the Mac awake while recording. Video also keeps the display on.
let awake = ProcessInfo.processInfo.beginActivity(
    options: opts.mode == "audio" ? [.idleSystemSleepDisabled, .userInitiated]
                                  : [.idleSystemSleepDisabled, .idleDisplaySleepDisabled, .userInitiated],
    reason: "calltape is recording")

signal(SIGINT, SIG_IGN)
signal(SIGTERM, SIG_IGN)
signal(SIGHUP, SIG_IGN)
let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
// SIGHUP: the Terminal window was closed. Save the recording anyway.
let sighup = DispatchSource.makeSignalSource(signal: SIGHUP, queue: .main)

if opts.mode == "audio" {
    let recorder = TapRecorder(opts: opts)
    sigint.setEventHandler { recorder.stop() }
    sigterm.setEventHandler { recorder.stop() }
    sighup.setEventHandler { recorder.stop() }
    sigint.resume(); sigterm.resume(); sighup.resume()
    Task { await recorder.start() }
} else if opts.mode == "video" {
    let recorder = OBSRecorder(opts: opts)
    sigint.setEventHandler { recorder.stop() }
    sigterm.setEventHandler { recorder.stop() }
    sighup.setEventHandler { recorder.stop() }
    sigint.resume(); sigterm.resume(); sighup.resume()
    Task { await recorder.start() }
}
dispatchMain()
