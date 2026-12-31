import AppKit
// Politely quit OBS (same as Cmd+Q). Exit 0 when it has closed.
let id = "com.obsproject.obs-studio"
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: id)
for a in apps { _ = a.terminate() }
let end = Date().addingTimeInterval(15)
while Date() < end {
  if apps.allSatisfy({ kill($0.processIdentifier, 0) != 0 }) { exit(0) }
  RunLoop.current.run(until: Date().addingTimeInterval(0.2))
}
exit(1)
