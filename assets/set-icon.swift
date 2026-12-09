import AppKit

// Finder's per-file icon metadata leaves the signed executable and its entitlements intact.
guard CommandLine.arguments.count == 3,
      let icon = NSImage(contentsOfFile: CommandLine.arguments[2]) else {
    fatalError("usage: set-icon app-path icon.icns")
}
guard NSWorkspace.shared.setIcon(icon, forFile: CommandLine.arguments[1], options: []) else {
    fatalError("could not assign Personal Finder icon")
}
