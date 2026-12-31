#include "../src/window_focus.h"
#include <cassert>

// The storage bubble is a plain native widget, while pages subclass it.
@interface NativeWidgetMacNSWindow : NSWindow
@property BOOL acceptsFocus;
@end
@implementation NativeWidgetMacNSWindow
- (BOOL)canBecomeKeyWindow { return self.acceptsFocus; }
- (BOOL)canBecomeMainWindow { return self.acceptsFocus; }
@end
@interface CefNSWindow : NativeWidgetMacNSWindow
@end
@implementation CefNSWindow
@end

int main() { @autoreleasepool {
  [NSApplication sharedApplication];
  PreventHiddenWindowFocus();
  for (NativeWidgetMacNSWindow* window in @[[NativeWidgetMacNSWindow new], [CefNSWindow new]]) {
    window.acceptsFocus = YES;
    if (window.class == NativeWidgetMacNSWindow.class) {
      assert(!window.canBecomeKeyWindow && !window.canBecomeMainWindow);
      window.level = NSPopUpMenuWindowLevel;
      assert(window.canBecomeKeyWindow && window.canBecomeMainWindow);
    }
    window.alphaValue = 0;
    assert(!window.canBecomeKeyWindow && !window.canBecomeMainWindow);
    window.alphaValue = 1;
    window.ignoresMouseEvents = YES;
    assert(!window.canBecomeKeyWindow && !window.canBecomeMainWindow);
    window.ignoresMouseEvents = NO;
    assert(window.canBecomeKeyWindow && window.canBecomeMainWindow);
    window.acceptsFocus = NO;
    assert(!window.canBecomeKeyWindow && !window.canBecomeMainWindow);
  }
  NSDictionary* browser = @{ (NSString*)kCGWindowOwnerPID: @42, (NSString*)kCGWindowLayer: @0,
                             (NSString*)kCGWindowAlpha: @1 };
  NSMutableDictionary* overlay = [browser mutableCopy];
  overlay[(NSString*)kCGWindowLayer] = @3;
  NSMutableDictionary* hidden = [browser mutableCopy];
  hidden[(NSString*)kCGWindowAlpha] = @0;
  assert(!HasVisibleOwnerWindow(nil, 42));
  assert(!HasVisibleOwnerWindow(@[browser], 43));
  assert(!HasVisibleOwnerWindow(@[overlay, hidden], 42));
  assert(HasVisibleOwnerWindow(@[overlay, hidden, browser], 42));
  puts("PASS window_focus_test");
}}
