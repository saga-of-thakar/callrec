import AppKit
// marker SECS : show a small magenta/green badge on every display
// scan        : read 480x300 rgb24 frames on stdin; exit 0 if any holds the badge, 1 if none, 2 if no frames
// alert TEXT  : show a red warning for 15 seconds
let args = CommandLine.arguments
func windows(_ secs: Double, _ make: (NSScreen) -> (NSRect, NSView)) {
  let app = NSApplication.shared; app.setActivationPolicy(.accessory)
  var keep: [NSWindow] = []
  for s in NSScreen.screens {
    let (r, v) = make(s)
    let w = NSPanel(contentRect: r, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    w.level = .screenSaver; w.ignoresMouseEvents = true; w.hidesOnDeactivate = false
    w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    w.contentView = v; w.setFrame(r, display: true); w.orderFrontRegardless(); keep.append(w)
  }
  DispatchQueue.main.asyncAfter(deadline: .now() + secs) { exit(0) }
  app.run(); _ = keep
}
func alertView(_ text: String) -> NSView {
  let v = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 92))
  v.wantsLayer = true; v.layer?.backgroundColor = NSColor(srgbRed: 0.8, green: 0.1, blue: 0.1, alpha: 1).cgColor
  let l = NSTextField(wrappingLabelWithString: text)
  l.font = .boldSystemFont(ofSize: 19); l.textColor = .white; l.alignment = .center; l.isSelectable = false
  let h = l.sizeThatFits(NSSize(width: 600, height: 1000)).height
  l.frame = NSRect(x: 20, y: (92 - h) / 2, width: 600, height: h); v.addSubview(l)
  return v
}
final class Badge: NSView {
  override func draw(_ d: NSRect) {
    NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: bounds.midX, height: bounds.height).fill()
    NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1).setFill(); NSRect(x: bounds.midX, y: 0, width: bounds.midX, height: bounds.height).fill()
  }
}
switch args.count > 1 ? args[1] : "" {
case "marker":
  windows(Double(args[2]) ?? 4) { s in
    let w = s.frame.width * 0.08, h = s.frame.height * 0.06
    return (NSRect(x: s.frame.minX + 12, y: s.frame.minY + 12, width: w, height: h), Badge())
  }
case "alert":
  windows(15) { s in
    return (NSRect(x: s.frame.midX - 320, y: s.frame.maxY - 170, width: 640, height: 92), alertView(args[2]))
  }
case "render": // alert as a PNG file, for checking without a popup
  _ = NSApplication.shared
  let v = alertView(args[2]), rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
  v.cacheDisplay(in: v.bounds, to: rep)
  try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[3]))
case "scan":
  let W = 480, H = 300, n = W * H * 3
  let d = [UInt8](FileHandle.standardInput.readDataToEndOfFile())
  if d.count < n { exit(2) }
  for f in 0..<(d.count / n) {
    var pairs = 0 // rows where a magenta run is directly followed by a green run
    for y in 0..<H {
      var m = 0, g = 0, gap = 0, hit = false
      for x in 0..<W {
        let i = f * n + (y * W + x) * 3, r = Int(d[i]), gr = Int(d[i+1]), b = Int(d[i+2])
        if r > 170 && b > 170 && gr < 110 { m += 1; g = 0; gap = 0 }
        else if gr > 170 && r < 150 && b < 130 { g += 1; if m >= 10 && g >= 10 { hit = true; break } }
        else { gap += 1; g = 0; if gap > 4 { m = 0 } }
      }
      if hit { pairs += 1 }
    }
    if pairs >= 8 { exit(0) }
  }
  exit(1)
default: exit(64)
}
