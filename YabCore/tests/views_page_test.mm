#import <AppKit/AppKit.h>
#include "../src/views_page_view.h"
#include <cmath>
#include <iostream>
#include <limits>

// #744: Chrome's "started debugging this browser" infobar sits above the page
// inside a tab's Views window. The page is drawn from its own top left and
// the window grows by the infobar, so the page stays the size Yab asked for
// and lies where its input (page coordinates) lands.

@interface RenderWidgetHostViewCocoa : NSView
@end
@implementation RenderWidgetHostViewCocoa
@end
@interface FlippedContent : NSView
@end
@implementation FlippedContent
- (BOOL)isFlipped { return YES; }
@end

int main() {
  @autoreleasepool {
    using namespace yabcore;
    int failed = 0, checks = 0;
    auto check = [&](const char* name, bool ok) {
      ++checks;
      if (!ok) { ++failed; std::cerr << "FAIL " << name << '\n'; }
      else std::cout << "PASS " << name << '\n';
    };
    auto near = [](double a, double b) { return std::fabs(a - b) < 1e-9; };

    // Chrome's content view is not flipped (BridgedContentView): a page below
    // a 40 pt infobar in an 800x640 window has its origin at y 0, height 600.
    ViewsPageFrame page;
    check("unflipped rect measured from the top",
          ViewsPageFrameIn(640, false, 0, 0, 800, 600, &page) && near(page.y, 40) &&
          near(page.x, 0) && near(page.width, 800) && near(page.height, 600));
    check("flipped rect keeps its top",
          ViewsPageFrameIn(640, true, 0, 40, 800, 600, &page) && near(page.y, 40));
    check("no infobar: page at the window's top",
          ViewsPageFrameIn(600, false, 0, 0, 800, 600, &page) && near(page.y, 0));
    check("empty page view refused", !ViewsPageFrameIn(600, false, 0, 0, 800, 0, &page));
    check("NaN refused",
          !ViewsPageFrameIn(600, false, std::numeric_limits<double>::quiet_NaN(), 0, 800, 600, &page));

    ViewsPageFrameIn(640, false, 0, 0, 800, 600, &page);
    ViewsPageExtra extra = ViewsPageExtraIn(800, 640, page);
    check("infobar height is the extra", extra.width == 0 && extra.height == 40);
    ViewsPageFrameIn(600, false, 0, 0, 800, 600, &page);
    check("nothing around the page, no extra", ViewsPageExtraIn(800, 600, page) == ViewsPageExtra());
    page.height = 610;  // a page view momentarily larger than its window
    check("extra never negative", ViewsPageExtraIn(800, 600, page).height == 0);

    int width = 0, height = 0;
    ViewsWindowSizeFor(800, 600, extra, &width, &height);
    check("window grows by the infobar", width == 800 && height == 640);
    ViewsWindowSizeFor(799.5, 600.25, ViewsPageExtra(), &width, &height);
    check("window size rounds up as tab.resize did", width == 800 && height == 601);

    check("frame of the current size", ViewsFrameShowsContent(1600, 1280, 2, 800, 640));
    check("older frame is not measured", !ViewsFrameShowsContent(1600, 1200, 2, 800, 640));
    check("bad scale is not measured", !ViewsFrameShowsContent(1600, 1280, 0, 800, 640));

    // The view tree: content view, an infobar band, the page's view below it.
    NSView* content = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 800, 640)];
    NSView* contents = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)];
    auto* rwhv = [[RenderWidgetHostViewCocoa alloc] initWithFrame:contents.bounds];
    [contents addSubview:rwhv];
    [content addSubview:contents];
    [content addSubview:[[NSView alloc] initWithFrame:NSMakeRect(0, 600, 800, 40)]];  // infobar
    check("page view below the infobar",
          ViewsPageFrameOf(content, &page) && near(page.y, 40) && near(page.height, 600));
    ViewsPageExtra measured = ViewsPageExtraIn(NSWidth(content.bounds), NSHeight(content.bounds), page);
    check("measured extra is the infobar", measured.height == 40 && measured.width == 0);

    // A hidden back/forward cached page view is not the page (FindView).
    auto* cached = [[RenderWidgetHostViewCocoa alloc] initWithFrame:content.bounds];
    cached.hidden = YES;
    [content addSubview:cached positioned:NSWindowBelow relativeTo:nil];
    check("hidden cached view is skipped", ViewsPageFrameOf(content, &page) && near(page.y, 40));

    // Infobar gone: the page fills the window again.
    contents.frame = content.bounds; rwhv.frame = contents.bounds;
    check("no infobar, no offset", ViewsPageFrameOf(content, &page) && near(page.y, 0) &&
          near(page.height, 640));

    NSView* flipped = [[FlippedContent alloc] initWithFrame:NSMakeRect(0, 0, 800, 640)];
    auto* below = [[RenderWidgetHostViewCocoa alloc] initWithFrame:NSMakeRect(0, 40, 800, 600)];
    [flipped addSubview:below];
    check("flipped content view", ViewsPageFrameOf(flipped, &page) && near(page.y, 40));

    check("no page view, nothing measured", !ViewsPageFrameOf([[NSView alloc] initWithFrame:NSMakeRect(0, 0, 10, 10)], &page));
    check("no content view, nothing measured", !ViewsPageFrameOf(nil, &page));

    std::cout << checks << " views-page checks, " << failed << " failed\n";
    return failed ? 1 : 0;
  }
}
