#pragma once
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <initializer_list>

static Class ChromiumWidgetClass() {
  static Class widget = NSClassFromString(@"NativeWidgetMacNSWindow");
  return widget;
}

static bool Concealed(NSWindow* window) {
  if (window.alphaValue <= 0 || window.ignoresMouseEvents) return true;
  // A normal-level Chrome bubble can take focus before PollLayers first conceals it.
  return window.class == ChromiumWidgetClass() && window.level == NSNormalWindowLevel;
}

static void PreventHiddenWindowFocus() {
  // Hook the class shared by Chromium bubbles and CefNSWindow pages.
  Class widget = ChromiumWidgetClass() ?: NSClassFromString(@"CefNSWindow");
  if (!widget) return;
  for (SEL selector : {@selector(canBecomeKeyWindow), @selector(canBecomeMainWindow)}) {
    Method method = class_getInstanceMethod(widget, selector);
    auto original = (BOOL (*)(NSWindow*, SEL))method_getImplementation(method);
    IMP guarded = imp_implementationWithBlock(^BOOL(NSWindow* window) {
      return !Concealed(window) && original(window, selector);
    });
    class_replaceMethod(widget, selector, guarded, method_getTypeEncoding(method));
  }
}

static bool HasVisibleOwnerWindow(NSArray<NSDictionary*>* windows, pid_t owner) {
  for (NSDictionary* window in windows) {
    if ([window[(NSString*)kCGWindowOwnerPID] intValue] == owner &&
        [window[(NSString*)kCGWindowLayer] intValue] == kCGNormalWindowLevel &&
        [window[(NSString*)kCGWindowAlpha] doubleValue] > 0) return true;
  }
  return false;
}
