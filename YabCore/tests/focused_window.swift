// From a terminal, run "sleep 5 && swift focused_window.swift YAB_PID"
// and click a web input in that browser's Chromium tab during the pause.
// Like Magnet, ask the system's focused app for its focused window.
// On #816's regression the app is YabCore and AXFocusedWindow is missing.
// This probe reads only window identity and permissions, never field data.
import AppKit

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement {
    var value: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(parent, attribute as CFString, &value)
    guard result == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
        fail("\(attribute) missing on process \(pid(parent)) (AX error \(result.rawValue))")
    }
    return value as! AXUIElement
}

func pid(_ element: AXUIElement) -> pid_t {
    var result: pid_t = 0
    AXUIElementGetPid(element, &result)
    return result
}

guard CommandLine.arguments.count == 2, let browser = pid_t(CommandLine.arguments[1]) else {
    fail("Usage: swift focused_window.swift YAB_PID")
}
// Initialize the AppKit session before querying the system-wide element.
_ = NSApplication.shared
guard AXIsProcessTrusted() else { fail("This test requires Accessibility access.") }
guard NSWorkspace.shared.frontmostApplication?.processIdentifier == browser else {
    fail("Bring the test browser to the front first.")
}
let system = AXUIElementCreateSystemWide()
let focused = element(system, kAXFocusedApplicationAttribute)
let app = AXUIElementCreateApplication(browser)
let realWindow = element(app, kAXFocusedWindowAttribute)
let input = element(system, kAXFocusedUIElementAttribute)
guard pid(input) != browser, CFEqual(input, element(app, kAXFocusedUIElementAttribute)) else {
    fail("Focus a Chromium web input in the test browser first.")
}
let target = element(focused, kAXFocusedWindowAttribute)
guard CFEqual(target, realWindow) else { fail("The focused window is not the visible browser window.") }
for attribute in [kAXPositionAttribute, kAXSizeAttribute] {
    var settable: DarwinBoolean = false
    guard AXUIElementIsAttributeSettable(target, attribute as CFString, &settable) == .success, settable.boolValue else {
        fail("The window manager cannot set \(attribute).")
    }
}
print("Web input in process \(pid(input)), movable and resizable window in \(pid(target)).")
