#ifndef YABCORE_VIEWS_PAGE_VIEW_H_
#define YABCORE_VIEWS_PAGE_VIEW_H_
#import <AppKit/AppKit.h>
#include "input_view.h"
#include "views_page.h"

// Where the page's view is in a Views window's content view (views_page.h).
// It is the view Input sends the page's events through (FindView: the visible
// RenderWidgetHostViewCocoa, never a hidden back/forward cached one), so the
// page is drawn where its input goes.
static bool ViewsPageFrameOf(NSView* content, yabcore::ViewsPageFrame* out) {
  if (!content) return false;
  NSView* page = FindView(content.superview ?: content, @"RenderWidgetHostViewCocoa");
  if (!page || ![page isDescendantOf:content]) return false;
  NSRect rect = [page convertRect:page.bounds toView:content];
  return yabcore::ViewsPageFrameIn(NSHeight(content.bounds), content.isFlipped, NSMinX(rect),
                                   NSMinY(rect), NSWidth(rect), NSHeight(rect), out);
}
#endif
