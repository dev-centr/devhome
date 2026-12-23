/// Smooth S-curve scroll-to-section for page anchors.
///
/// Thin wrapper over DUI's `ScrollbarController.scrollToAnchor` (sigmoid S-curve,
/// survives rebuilds). The app registers its controller once at startup.
module ui.page_scroll;

import dui;
import ui.context : uiRebuild;

private __gshared ScrollbarController* gController;

/// Called once by the app with its `DuiApp.scrollbars`.
void registerPageScrollController(ScrollbarController* c) @trusted nothrow
{
    gController = c;
}

/// Ask the scroll area that contains the widget tagged with `anchorId(id)` to glide
/// there with the S-curve easing.
void requestScrollToAnchor(string id) @trusted
{
    if (gController is null || !id.length)
        return;
    gController.scrollToAnchor(id, 450f, 12f);
    uiRebuild();
}
