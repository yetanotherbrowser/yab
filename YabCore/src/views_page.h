#ifndef YABCORE_VIEWS_PAGE_H_
#define YABCORE_VIEWS_PAGE_H_
#include <algorithm>
#include <cmath>

// A tab Yab makes itself is a CefBrowserView alone in a frameless Views
// window, and Yab draws that window's whole compositor (OwnCEFFrame). Chrome
// can still put its own Views above the page inside that window: the
// "<extension> started debugging this browser" infobar, for one. The page's
// view then starts below the window's top, while every pointer event is the
// page's own (Input: CDP points are the page's, and native events convert
// through the page's view). Drawn from the window's top, the page sat lower
// than where its input landed, by the infobar's height, and the infobar's
// buttons, drawn over the page, took no input at all (#744).
//
// So the page's place in the window is published, as a Chrome-created page's
// is (cef-patches external_host_mac.mm, State and ApplySize): the client
// draws the page at its view's top, and the window grows by what surrounds
// the page, so the page keeps the size Yab asked for. Chrome's own UI around
// the page stays out of sight, as the rest of that window is.
namespace yabcore {

// Where the page's view is in the window's content view (the compositor's
// root), in points from its top left.
struct ViewsPageFrame {
  double x = 0, y = 0, width = 0, height = 0;
};

// What lies around the page in the window: the window is this much larger
// than the page Yab asked for.
struct ViewsPageExtra {
  int width = 0, height = 0;
  bool operator==(const ViewsPageExtra& other) const {
    return width == other.width && height == other.height;
  }
  bool operator!=(const ViewsPageExtra& other) const { return !(*this == other); }
};

// A rectangle in the content view's own coordinates, as AppKit converts it,
// measured from the content view's top whether or not that view is flipped.
inline bool ViewsPageFrameIn(double contentHeight, bool flipped, double x, double y,
                             double width, double height, ViewsPageFrame* out) {
  if (!out || !std::isfinite(contentHeight) || !std::isfinite(x) || !std::isfinite(y) ||
      !std::isfinite(width) || !std::isfinite(height) || contentHeight <= 0 ||
      width <= 0 || height <= 0) return false;
  out->x = x;
  out->y = flipped ? y : contentHeight - (y + height);
  out->width = width;
  out->height = height;
  return true;
}

inline ViewsPageExtra ViewsPageExtraIn(double contentWidth, double contentHeight,
                                       const ViewsPageFrame& page) {
  ViewsPageExtra extra;
  extra.width = static_cast<int>(std::max(0L, std::lround(contentWidth - page.width)));
  extra.height = static_cast<int>(std::max(0L, std::lround(contentHeight - page.height)));
  return extra;
}

// Whether a compositor frame shows the content view at its current size, so
// the page's view it is measured with was laid out for that frame (Views lays
// out before it paints). A frame of an older size can arrive with the page's
// view already laid out for a newer one; growing by their difference would
// count a change twice, as patch 0062 guards against for Chrome's windows.
inline bool ViewsFrameShowsContent(int pixelWidth, int pixelHeight, float scale,
                                   double contentWidth, double contentHeight) {
  return std::isfinite(scale) && scale > 0 && pixelWidth > 0 && pixelHeight > 0 &&
         std::isfinite(contentWidth) && std::isfinite(contentHeight) &&
         std::lround(contentWidth * scale) == pixelWidth &&
         std::lround(contentHeight * scale) == pixelHeight;
}

// The window size that leaves the page at the size asked for.
inline void ViewsWindowSizeFor(double width, double height, const ViewsPageExtra& extra,
                               int* windowWidth, int* windowHeight) {
  *windowWidth = static_cast<int>(std::ceil(width)) + extra.width;
  *windowHeight = static_cast<int>(std::ceil(height)) + extra.height;
}

}  // namespace yabcore
#endif
