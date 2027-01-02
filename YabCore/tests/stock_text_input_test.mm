#import <AppKit/AppKit.h>
#import <objc/message.h>
#include <cassert>
#include <cmath>
#include <cstdint>
#include <map>
#include <string>
#include <vector>

#include "input_view.h"

#define YABCORE_TEXT_INPUT 0

struct Tab {
  std::string id;
  NSWindow* native = nil;
  bool visible = true, internal = false, closing = false, crashed = false;
  uint64_t documentGeneration = 1;
  NSDictionary* textState = nil;
  uint64_t stockTextRevision = 0, stockTextFocusToken = 0, stockTextDocument = 0;
  bool stockTextEditable = false;
  NSDictionary* stockTextLastState = nil;
};

static std::map<std::string, Tab> tabs;
static int pollHurryCalls = 0;
static void PollHurry() { ++pollHurryCalls; }

struct SentEvent {
  std::string name, tab;
  NSDictionary* payload;
};
static std::vector<SentEvent> sent;
static void Event(NSString* name, Tab* tab, NSDictionary* payload) {
  sent.push_back({name.UTF8String, tab ? tab->id : "", [payload copy]});
}

#include "stock_text_input.inc"

@interface RenderWidgetHostViewCocoa : NSView <NSTextInputClient>
@property (nonatomic) int fakeInputType;
@property (nonatomic) int fakeInputFlags;
@property (nonatomic) NSRange fakeSelection;
@property (nonatomic) NSRange fakeMarked;
@property (nonatomic) NSRect fakeScreenCaret;
@end

@implementation RenderWidgetHostViewCocoa
- (int)textInputType { return self.fakeInputType; }
- (int)textInputFlags { return self.fakeInputFlags; }
- (void)insertText:(id)string replacementRange:(NSRange)replacementRange {}
- (void)doCommandBySelector:(SEL)selector {}
- (void)setMarkedText:(id)string selectedRange:(NSRange)selectedRange replacementRange:(NSRange)replacementRange {}
- (void)unmarkText {}
- (NSRange)selectedRange { return self.fakeSelection; }
- (NSRange)markedRange { return self.fakeMarked; }
- (BOOL)hasMarkedText { return self.fakeMarked.location != NSNotFound && self.fakeMarked.length > 0; }
- (NSAttributedString*)attributedSubstringForProposedRange:(NSRange)range actualRange:(NSRangePointer)actualRange { return nil; }
- (NSArray<NSAttributedStringKey>*)validAttributesForMarkedText { return @[]; }
- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actualRange { return self.fakeScreenCaret; }
- (NSUInteger)characterIndexForPoint:(NSPoint)point { return NSNotFound; }
@end

int main() { @autoreleasepool {
  [NSApplication sharedApplication];
  NSRect windowFrame = NSMakeRect(100, 200, 800, 600);
  NSWindow* window = [[NSWindow alloc] initWithContentRect:windowFrame
                                                 styleMask:NSWindowStyleMaskBorderless
                                                   backing:NSBackingStoreBuffered
                                                     defer:NO];
  window.releasedWhenClosed = NO;
  RenderWidgetHostViewCocoa* view = [[RenderWidgetHostViewCocoa alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)];
  view.fakeInputType = 0;
  view.fakeInputFlags = 0;
  view.fakeSelection = NSMakeRange(NSNotFound, 0);
  view.fakeMarked = NSMakeRange(NSNotFound, 0);
  view.fakeScreenCaret = NSZeroRect;
  [window.contentView addSubview:view];

  Tab tab;
  tab.id = "tab-1";
  tab.native = window;

  // 1. Initial non-editable state publishes cancelled/zero focusToken once.
  PublishStockTextInput(tab);
  assert(sent.size() == 1);
  assert(sent.back().name == "page.textInput");
  assert([sent.back().payload[@"stateVersion"] isEqual:@1]);
  assert([sent.back().payload[@"coordinateSpace"] isEqual:@"rootPage"]);
  assert([sent.back().payload[@"editable"] isEqual:@NO]);
  assert([sent.back().payload[@"focusToken"] isEqual:@"0"]);
  assert([sent.back().payload[@"cancelled"] isEqual:@YES]);

  // 2. Identical state is deduplicated.
  PublishStockTextInput(tab);
  assert(sent.size() == 1);

  // 3. Focusing a text input emits editable=true, focusToken=1, and top-left DIP caretBounds.
  view.fakeInputType = 1;
  view.fakeInputFlags = 512;
  view.fakeSelection = NSMakeRange(0, 0);
  // Top-left (24, 33, 1, 14) in an unflipped 800x600 view at window origin (100, 200):
  // bottom-left local y = 600 - 33 - 14 = 553, screen y = 200 + 553 = 753.
  view.fakeScreenCaret = NSMakeRect(124, 753, 1, 14);
  PublishStockTextInput(tab, true);
  assert(pollHurryCalls == 1);
  assert(sent.size() == 2);
  NSDictionary* focused = sent.back().payload;
  assert([focused[@"editable"] isEqual:@YES]);
  assert([focused[@"secure"] isEqual:@NO]);
  assert([focused[@"cancelled"] isEqual:@NO]);
  assert([focused[@"focusToken"] isEqual:@"1"]);
  assert([focused[@"selection"][@"valid"] isEqual:@YES]);
  assert([focused[@"selection"][@"start"] isEqual:@0]);
  assert([focused[@"selection"][@"end"] isEqual:@0]);
  assert([focused[@"caretBounds"][@"x"] isEqual:@24]);
  assert([focused[@"caretBounds"][@"y"] isEqual:@33]);
  assert([focused[@"caretBounds"][@"width"] isEqual:@1]);
  assert([focused[@"caretBounds"][@"height"] isEqual:@14]);

  // 4. Composition updates keep the same focusToken so AppKit keeps composing.
  view.fakeMarked = NSMakeRange(0, 2);
  view.fakeSelection = NSMakeRange(2, 0);
  view.fakeScreenCaret = NSMakeRect(134, 753, 1, 14);
  PublishStockTextInput(tab);
  assert(sent.size() == 3);
  NSDictionary* composing = sent.back().payload;
  assert([composing[@"focusToken"] isEqual:@"1"]);
  assert([composing[@"composition"][@"valid"] isEqual:@YES]);
  assert([composing[@"composition"][@"start"] isEqual:@0]);
  assert([composing[@"composition"][@"end"] isEqual:@2]);
  assert([composing[@"caretBounds"][@"x"] isEqual:@34]);

  // 5. Password field turns editable off and marks secure=true.
  view.fakeInputType = 2;
  view.fakeMarked = NSMakeRange(NSNotFound, 0);
  PublishStockTextInput(tab);
  assert(sent.size() == 4);
  assert([sent.back().payload[@"editable"] isEqual:@NO]);
  assert([sent.back().payload[@"secure"] isEqual:@YES]);
  assert([sent.back().payload[@"focusToken"] isEqual:@"0"]);
  assert(sent.back().payload[@"caretBounds"] == nil);

  // 6. Former-password text field also stays non-editable for IME.
  view.fakeInputType = 1;
  view.fakeInputFlags = 1 << 12;
  PublishStockTextInput(tab);
  assert(sent.size() == 5);
  assert([sent.back().payload[@"editable"] isEqual:@NO]);
  assert([sent.back().payload[@"secure"] isEqual:@YES]);
  assert([sent.back().payload[@"focusToken"] isEqual:@"0"]);

  // 7. Refocusing an ordinary text field allocates a new focusToken.
  view.fakeInputType = 1;
  view.fakeInputFlags = 0;
  PublishStockTextInput(tab);
  assert(sent.size() == 6);
  assert([sent.back().payload[@"editable"] isEqual:@YES]);
  assert([sent.back().payload[@"focusToken"] isEqual:@"2"]);

  // 8. A document navigation allocates a fresh focusToken.
  ++tab.documentGeneration;
  PublishStockTextInput(tab);
  assert(sent.size() == 7);
  assert([sent.back().payload[@"focusToken"] isEqual:@"3"]);

  // 9. Hiding the tab clears editable state.
  tab.visible = false;
  PublishStockTextInput(tab);
  assert(sent.size() == 8);
  assert([sent.back().payload[@"editable"] isEqual:@NO]);
  assert([sent.back().payload[@"focusToken"] isEqual:@"0"]);
  assert([sent.back().payload[@"cancelled"] isEqual:@YES]);

  // 10. Internal tabs publish nothing.
  Tab internalTab;
  internalTab.id = "internal-1";
  internalTab.internal = true;
  internalTab.native = window;
  PublishStockTextInput(internalTab);
  assert(sent.size() == 8);

  // 11. Poll sweep visits tabs in the map.
  tab.visible = true;
  view.fakeInputType = 1;
  view.fakeInputFlags = 0;
  tabs["tab-1"] = tab;
  PublishStockTextInputs();
  assert(sent.size() == 9);
  assert([sent.back().payload[@"editable"] isEqual:@YES]);
  assert([sent.back().payload[@"focusToken"] isEqual:@"4"]);

  tabs.clear();
  sent.clear();
  [window close];
} }
