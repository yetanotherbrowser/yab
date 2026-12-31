// Included inside namespace yc after the wire event helpers.
#if YABCORE_OWNCEF_SURFACES
static void PublishOwnCEFSurface(Tab& tab) {
  // Its window publishes itself (PollLayers). This surface is empty, and would
  // say the page has gone.
  if (tab.documentPiP && !tab.externalPage) return;
  const auto& frame = tab.surface;
  const bool nativePage = tab.externalPage && [tab.nativePageReceipt[@"rendererBound"] boolValue];
  // A page in Yab's own Views window: the window is larger than the page by
  // what Chrome put around it, and the page is drawn from its own top left
  // (views_page.h). With nothing around it, the whole window, as before.
  const bool viewsPage = !tab.externalPage && tab.viewsPageKnown;
  const auto extra = tab.externalPage ? yabcore::ViewsPageExtra() : tab.viewsPageExtra;
  NSDictionary* state = @{
    @"contextId": @(frame.context),
    @"width": nativePage ? tab.nativePageReceipt[@"pageWidth"] : @(frame.context ? frame.pixelWidth / (double)frame.scale - extra.width : tab.width),
    @"height": nativePage ? tab.nativePageReceipt[@"pageHeight"] : @(frame.context ? frame.pixelHeight / (double)frame.scale - extra.height : tab.height),
    @"pageX": nativePage ? tab.nativePageReceipt[@"pageX"] : viewsPage ? @(tab.viewsPage.x) : @0,
    @"pageY": nativePage ? tab.nativePageReceipt[@"pageY"] : viewsPage ? @(tab.viewsPage.y) : @0,
    @"pixelWidth": @(frame.pixelWidth), @"pixelHeight": @(frame.pixelHeight),
    @"scale": @(frame.scale), @"requestedScale": @(tab.scale),
    @"visible": @(tab.visible), @"source": @"cefCallback",
    // Surface ownership: which document and renderer this compositor now
    // shows. A cross-process navigation or renderer swap keeps the window
    // compositor's context, so without these the state would read the same
    // and never be published: the client re-checks its host and shown state
    // on each new owner instead of waiting for a resize or a key window.
    @"generation": @(tab.documentGeneration), @"renderer": @(tab.rendererPID)
  };
  NSString* encoded = JSON(state);
  if (![encoded isEqual:tab.lastLayer]) {
    tab.lastLayer = encoded;
    if (!tab.internal) Event(@"layer.changed", &tab, state);
  }
}

// tab.resize with a serial is acknowledged by the first window-compositor CA
// frame at that DIP size. Externally hosted views use Chrome's bounded resize
// deadline (patch 0009), so that root frame waits for the page's new-size
// frame instead of aggregating stale pixels. This is not a display fence.
static void AcknowledgeResize(Tab& tab) {
  const auto& frame = tab.surface;
  if (!tab.resizeSerial || !frame.context || frame.scale <= 0) return;
  const double pageWidth = tab.externalPage ? [tab.nativePageReceipt[@"pageWidth"] doubleValue] : frame.pixelWidth / frame.scale - tab.viewsPageExtra.width;
  const double pageHeight = tab.externalPage ? [tab.nativePageReceipt[@"pageHeight"] doubleValue] : frame.pixelHeight / frame.scale - tab.viewsPageExtra.height;
  if (std::lround(pageWidth) != tab.resizeWidth ||
      std::lround(pageHeight) != tab.resizeHeight) return;
  NSString* serial = tab.resizeSerial;
  tab.resizeSerial = nil;
  if (!tab.internal) Event(@"tab.resized", &tab, @{@"serial": serial,
      @"width": @(tab.resizeWidth), @"height": @(tab.resizeHeight),
      @"contextId": @(frame.context), @"pixelWidth": @(frame.pixelWidth),
      @"pixelHeight": @(frame.pixelHeight), @"scale": @(frame.scale)});
}

static void OwnCEFFrame(const std::string& id, uint32_t context,
                        const CefSize& pixels, float scale) {
  auto found = tabs.find(id);
  if (found == tabs.end() || found->second.closing) return;
  auto& tab = found->second;
  if (tab.surface.Update(context, pixels.width, pixels.height, scale)) {
    // May resize the window, and a frame of the new size can come within.
    FitViewsPage(tab);
    found = tabs.find(id);
    if (found == tabs.end() || found->second.closing) return;
    PublishOwnCEFSurface(found->second);
  }
  AcknowledgeResize(found->second);
}
#endif
