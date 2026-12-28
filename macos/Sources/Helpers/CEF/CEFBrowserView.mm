#import "CEFBrowserView.h"
#import "CEFBridge.h"
#import <AppKit/AppKit.h>
#if DEBUG
#import <os/log.h>
#endif

// CEF headers are only available after running scripts/download-cef.sh.
// When absent, the view compiles in stub mode — all methods are no-ops.
#define GHOSTTIES_CEF_AVAILABLE __has_include("include/cef_browser.h")

#if GHOSTTIES_CEF_AVAILABLE
#import "include/cef_app.h"
#import "include/cef_browser.h"
#import "include/cef_client.h"
#import "include/cef_life_span_handler.h"
#import "include/cef_devtools_message_observer.h"
#import "include/cef_registration.h"
#include <vector>
#import "include/cef_display_handler.h"
#import "include/cef_load_handler.h"
#import "include/cef_focus_handler.h"
#import "include/wrapper/cef_helpers.h"
#endif

// ---------------------------------------------------------------------------
// URL scheme allowlist — only http, https, and about are permitted.
// ---------------------------------------------------------------------------

static BOOL GhosttiesIsAllowedScheme(NSString *urlString) {
    if (!urlString || urlString.length == 0) return NO;
    NSString *lower = [urlString lowercaseString];
    return [lower hasPrefix:@"https://"]
        || [lower hasPrefix:@"http://"]
        || [lower hasPrefix:@"about:"];
}

#if GHOSTTIES_CEF_AVAILABLE
static bool GhosttiesIsAllowedSchemeCef(const CefString &url) {
    if (url.empty()) return false;
    std::string s = url.ToString();
    // Convert only the scheme portion to lowercase for comparison.
    std::string lower;
    lower.reserve(8);
    for (size_t i = 0; i < s.size() && i < 8; ++i) {
        lower += static_cast<char>(tolower(static_cast<unsigned char>(s[i])));
    }
    return lower.compare(0, 8, "https://") == 0
        || lower.compare(0, 7, "http://") == 0
        || lower.compare(0, 6, "about:") == 0;
}
#endif

// Forward-declare private methods so C++ handlers can call them.
@interface CEFBrowserView ()
- (void)_didChangeURL:(NSString *)url;
- (void)_didChangeTitle:(NSString *)title;
- (void)_didChangeLoadingState:(BOOL)loading canGoBack:(BOOL)back canGoForward:(BOOL)forward;
- (void)_notifyCreationFailed;
#if GHOSTTIES_CEF_AVAILABLE
- (void)_createBrowserNow;
- (void)_startCreationWatchdog;
- (void)_browserDidCreate:(CefRefPtr<CefBrowser>)browser;
- (void)_browserDidClose;
- (BOOL)_isAppInitiatedClose;
- (BOOL)_isMainBrowser:(CefRefPtr<CefBrowser>)browser;
- (BOOL)_hasMainBrowser;
- (BOOL)_isPageBrowser:(CefRefPtr<CefBrowser>)browser;
- (void)_noteOutsideCloseAccepted;
- (void)_browserDidRequestClose;
- (void)_pageArrived;
#endif
@end

/// Views CEF holds a bare pointer to: it adds the page's view inside ours when
/// the page arrives, whoever has let go of ours by then. A view stays until its
/// page is created, creation is refused, or CEF has shut down: any time limit
/// would free it under a page that is merely late. Counted, since a retry can
/// leave two pages on the way.
static NSCountedSet<CEFBrowserView *> *sAwaitingPage;

#if GHOSTTIES_CEF_AVAILABLE

#pragma mark - GhosttiesDisplayHandler

class GhosttiesDisplayHandler : public CefDisplayHandler {
public:
    explicit GhosttiesDisplayHandler(CEFBrowserView *view) : view_(view) {}

    void OnAddressChange(CefRefPtr<CefBrowser> browser,
                         CefRefPtr<CefFrame> frame,
                         const CefString &url) override {
        if (!frame->IsMain()) return;
        CEFBrowserView *v = view_;
        if (!v || ![v _isPageBrowser:browser]) return;
        NSString *nsURL = [NSString stringWithUTF8String:url.ToString().c_str()];
        dispatch_async(dispatch_get_main_queue(), ^{
            [v _didChangeURL:nsURL];
        });
    }

    void OnTitleChange(CefRefPtr<CefBrowser> browser,
                       const CefString &title) override {
        CEFBrowserView *v = view_;
        if (!v || ![v _isPageBrowser:browser]) return;
        NSString *nsTitle = [NSString stringWithUTF8String:title.ToString().c_str()];
        dispatch_async(dispatch_get_main_queue(), ^{
            [v _didChangeTitle:nsTitle];
        });
    }

private:
    __weak CEFBrowserView *view_;
    IMPLEMENT_REFCOUNTING(GhosttiesDisplayHandler);
};

#pragma mark - GhosttiesLoadHandler

class GhosttiesLoadHandler : public CefLoadHandler {
public:
    explicit GhosttiesLoadHandler(CEFBrowserView *view) : view_(view) {}

    void OnLoadingStateChange(CefRefPtr<CefBrowser> browser,
                              bool isLoading,
                              bool canGoBack,
                              bool canGoForward) override {
        CEFBrowserView *v = view_;
        if (!v || ![v _isPageBrowser:browser]) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            [v _didChangeLoadingState:isLoading
                            canGoBack:canGoBack
                         canGoForward:canGoForward];
        });
    }

private:
    __weak CEFBrowserView *view_;
    IMPLEMENT_REFCOUNTING(GhosttiesLoadHandler);
};

#pragma mark - GhosttiesLifeSpanHandler

/// Developer tools that are open, each in a window of its own.
static std::vector<CefRefPtr<CefBrowser>> &GhosttiesOpenDevTools() {
    static auto *open = new std::vector<CefRefPtr<CefBrowser>>();
    return *open;
}

/// Whether any is left. CEF can call one closed with its window still up; no
/// other window of ours is Chromium's.
static bool GhosttiesHasDevTools() {
    if (!GhosttiesOpenDevTools().empty()) return true;
    Class chromium = NSClassFromString(@"NativeWidgetMacNSWindow");
    for (NSWindow *window in NSApp.windows) {
        // Its tooltips and menus have no title bar.
        if (chromium && window.isVisible && (window.styleMask & NSWindowStyleMaskTitled) &&
            [window isKindOfClass:chromium]) return true;
    }
    return false;
}

class GhosttiesLifeSpanHandler : public CefLifeSpanHandler {
public:
    explicit GhosttiesLifeSpanHandler(CEFBrowserView *view) : view_(view) {}

    // Intercept all popups — user-gesture popups navigate the current browser
    // instead of opening a new window; non-user-gesture popups are blocked
    // entirely to prevent uncontrolled popup windows.
    bool OnBeforePopup(CefRefPtr<CefBrowser> browser,
                       CefRefPtr<CefFrame> frame,
                       int popup_id,
                       const CefString& target_url,
                       const CefString& target_frame_name,
                       CefLifeSpanHandler::WindowOpenDisposition target_disposition,
                       bool user_gesture,
                       const CefPopupFeatures& popupFeatures,
                       CefWindowInfo& windowInfo,
                       CefRefPtr<CefClient>& client,
                       CefBrowserSettings& settings,
                       CefRefPtr<CefDictionaryValue>& extra_info,
                       bool* no_javascript_access) override {
        // Redirect explicit user clicks (target=_blank links) to current browser.
        if (user_gesture && !target_url.empty()) {
            // Block disallowed schemes (file://, javascript://, data://, etc.).
            if (!GhosttiesIsAllowedSchemeCef(target_url)) {
                NSLog(@"[CEFBrowserView] Blocked popup with disallowed scheme: %s",
                      target_url.ToString().c_str());
                return true;  // Cancel the popup.
            }
            browser->GetMainFrame()->LoadURL(target_url);
            return true;
        }
        return true;  // Block all non-user-gesture popups.
    }

    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        CEF_REQUIRE_UI_THREAD();
#if DEBUG
        NSLog(@"[CEFDiag] OnAfterCreated fired — browser materialised.");
#endif
        [view_ _pageArrived];
        CEFBrowserView *v = view_;
        // DevTools shares this client, so it reports here too; only the
        // first browser the view creates is the page.
        if (v && ![v _hasMainBrowser]) {
            [v _browserDidCreate:browser];
        } else if (v) {
            GhosttiesOpenDevTools().push_back(browser);
        }
    }

    // Without this override CEF's default sends `performClose:` to the
    // browser's top-level NSWindow, which here is the whole workspace window
    // (it raises "Close Window?" and, on a repeat, closes every terminal).
    // Returning true tells CEF we own the close: it proceeds to destroy the
    // browser and fires OnBeforeClose, where the view is removed.
    //
    // A close the app did not start (`Page.close`, `Target.closeTarget`,
    // `window.close()`) is reported to the delegate so the UI can drop the
    // tab. Always returns true: the delegate decides what closing means, and
    // it must never fall through to the window.
    bool DoClose(CefRefPtr<CefBrowser> browser) override {
        CEF_REQUIRE_UI_THREAD();
        CEFBrowserView *v = view_;
        // DevTools (same client) closing is not the page closing.
        if (v && [v _isMainBrowser:browser] && ![v _isAppInitiatedClose]) {
            [v _noteOutsideCloseAccepted];
            dispatch_async(dispatch_get_main_queue(), ^{
                [v _browserDidRequestClose];
            });
        }
        return true;
    }

    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
        CEF_REQUIRE_UI_THREAD();
        std::erase_if(GhosttiesOpenDevTools(), [&](auto &tools) { return tools->IsSame(browser); });
        CEFBrowserView *v = view_;
        if (v && [v _isMainBrowser:browser]) {
            [v _browserDidClose];
        }
    }

private:
    __weak CEFBrowserView *view_;
    IMPLEMENT_REFCOUNTING(GhosttiesLifeSpanHandler);
};

#pragma mark - GhosttiesFocusHandler

// A loading page never takes the keys from a text field being typed in.
// CEF's default focuses the page on every browser-initiated load, which
// pulled the keys out of the address field a moment after Cmd+T opened a
// tab. Any other navigation focus is left as it was (it also moves the keys
// to a new page view after a cross-process navigation).
class GhosttiesFocusHandler : public CefFocusHandler {
public:
    explicit GhosttiesFocusHandler(CEFBrowserView *view) : view_(view) {}

    bool OnSetFocus(CefRefPtr<CefBrowser> browser, FocusSource source) override {
        CEF_REQUIRE_UI_THREAD();
        if (source != FOCUS_SOURCE_NAVIGATION) return false;
        CEFBrowserView *v = view_;
        // While a field is being edited, its shared field editor (an NSText)
        // is the window's first responder.
        return [v.window.firstResponder isKindOfClass:[NSText class]];
    }

private:
    __weak CEFBrowserView *view_;
    IMPLEMENT_REFCOUNTING(GhosttiesFocusHandler);
};

#pragma mark - GhosttiesCefClient

class GhosttiesCefClient : public CefClient {
public:
    GhosttiesCefClient(CEFBrowserView *view)
        : life_span_handler_(new GhosttiesLifeSpanHandler(view))
        , display_handler_(new GhosttiesDisplayHandler(view))
        , load_handler_(new GhosttiesLoadHandler(view))
        , focus_handler_(new GhosttiesFocusHandler(view)) {}

    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override {
        return life_span_handler_;
    }

    CefRefPtr<CefDisplayHandler> GetDisplayHandler() override {
        return display_handler_;
    }

    CefRefPtr<CefLoadHandler> GetLoadHandler() override {
        return load_handler_;
    }

    CefRefPtr<CefFocusHandler> GetFocusHandler() override {
        return focus_handler_;
    }

private:
    CefRefPtr<GhosttiesLifeSpanHandler> life_span_handler_;
    CefRefPtr<GhosttiesDisplayHandler> display_handler_;
    CefRefPtr<GhosttiesLoadHandler> load_handler_;
    CefRefPtr<GhosttiesFocusHandler> focus_handler_;
    IMPLEMENT_REFCOUNTING(GhosttiesCefClient);
};

#pragma mark - GhosttiesTargetIdObserver

/// Message ids for in-process DevTools calls. Explicit ids must keep
/// increasing per browser, so every caller draws from one counter.
static int GhosttiesNextDevToolsMessageId() {
    static int next = 1000000;
    return next++;
}

/// One-shot observer for a single `Target.getTargetInfo` call. Reads
/// `targetInfo.targetId` out of the method result and hands it to the
/// completion on the main queue.
class GhosttiesTargetIdObserver : public CefDevToolsMessageObserver {
public:
    explicit GhosttiesTargetIdObserver(void (^completion)(NSString * _Nullable))
        : completion_([completion copy]) {}

    void SetMessageId(int messageId) { messageId_ = messageId; }

    void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser,
                                int message_id,
                                bool success,
                                const void* result,
                                size_t result_size) override {
        if (message_id != messageId_ || !completion_) return;
        NSString *targetId = nil;
        if (success && result && result_size > 0) {
            NSData *data = [NSData dataWithBytes:result length:result_size];
            id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([json isKindOfClass:[NSDictionary class]]) {
                id info = ((NSDictionary *)json)[@"targetInfo"];
                id tid = [info isKindOfClass:[NSDictionary class]] ? ((NSDictionary *)info)[@"targetId"] : nil;
                if ([tid isKindOfClass:[NSString class]] && [(NSString *)tid length] > 0) targetId = tid;
            }
        }
        void (^done)(NSString * _Nullable) = completion_;
        completion_ = nil;
        dispatch_async(dispatch_get_main_queue(), ^{ done(targetId); });
    }

private:
    int messageId_ = 0;
    void (^completion_)(NSString * _Nullable);
    IMPLEMENT_REFCOUNTING(GhosttiesTargetIdObserver);
};

#endif // GHOSTTIES_CEF_AVAILABLE

#pragma mark - CEFBrowserView private interface

@interface CEFBrowserView () {
#if GHOSTTIES_CEF_AVAILABLE
    CefRefPtr<CefBrowser> _browser;
    CefRefPtr<GhosttiesCefClient> _client;
    /// Keeps DevTools observers registered until they have delivered.
    std::vector<CefRefPtr<CefRegistration>> _devToolsRegistrations;
#endif
}

/// Work waiting for `OnAfterCreated` (e.g. a target-id lookup issued right
/// after creating the view). Drained in -_browserDidCreate:.
@property (nonatomic, strong) NSMutableArray<void (^)(void)> *afterCreateBlocks;

#if DEBUG
/// Set from OnAfterCreated (via -_browserDidCreate:), read by the
/// CreateBrowser watchdog to report whether the browser ever materialised.
@property (nonatomic) BOOL diagAfterCreatedFired;
#endif

@property (nonatomic, readwrite) BOOL isLoading;
@property (nonatomic, readwrite) BOOL canGoBack;
@property (nonatomic, readwrite) BOOL canGoForward;
@property (nonatomic, readwrite, nullable) NSString *currentURL;
@property (nonatomic, readwrite, nullable) NSString *currentTitle;
@property (nonatomic, readwrite) BOOL browserCreated;
@property (nonatomic, readwrite) NSInteger creationAttemptCount;
@property (nonatomic, readwrite) BOOL creationFailed;
@property (nonatomic, readwrite) BOOL creationFailedDueToPreviousCrash;
/// Set once the app itself asks the browser to close (-closeBrowser or
/// dealloc), so `DoClose` can tell that apart from a close that came from
/// the page or a DevTools client.
@property (nonatomic) BOOL appInitiatedClose;
/// Set when `DoClose` accepted a close that did not come from the app. CEF
/// then considers the close under way, so a later `CloseBrowser` is a no-op
/// and the browser has to be finished by tearing down its native view.
@property (nonatomic) BOOL outsideCloseAccepted;
/// Set by -closeBrowser, including before there is a page to close.
@property (nonatomic) BOOL closeAsked;
/// Pending URL captured at init time; consumed the moment creation is
/// actually attempted (deferred until the view is in a window).
@property (nonatomic, copy, nullable) NSString *pendingURL;
/// One-shot timer started right after `CreateBrowser` is called. If
/// `OnAfterCreated` hasn't fired by the time it elapses, creation is
/// treated as failed. Ships in Release — this is a behavioral safety net,
/// not a diagnostic.
@property (nonatomic, strong, nullable) NSTimer *creationWatchdogTimer;

@end

#pragma mark - CEFBrowserView implementation

@implementation CEFBrowserView

+ (BOOL)closeAllDevTools {
#if GHOSTTIES_CEF_AVAILABLE
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
    for (int tick = 0; GhosttiesHasDevTools() && deadline.timeIntervalSinceNow > 0; tick++) {
        // Asked again now and then: tools still loading ignore a close.
        // A copy: closing takes each one off the list.
        if (tick % 40 == 0) {
            for (auto &tools : std::vector(GhosttiesOpenDevTools())) tools->GetHost()->CloseBrowser(true);
        }
        CefDoMessageLoopWork();
        [NSThread sleepForTimeInterval:0.005];
    }
    return !GhosttiesHasDevTools();
#else
    return YES;
#endif
}

- (instancetype)initWithFrame:(NSRect)frame url:(nullable NSString *)url {
    // Ensure non-zero frame — CEF's compositor aborts on zero-sized views.
    NSRect initialFrame = frame;
    if (initialFrame.size.width < 1) initialFrame.size.width = 800;
    if (initialFrame.size.height < 1) initialFrame.size.height = 600;

    self = [super initWithFrame:initialFrame];
    if (!self) return nil;

    self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.wantsLayer = YES;
    self.browserCreated = NO;

    self.pendingURL = url ?: @"about:blank";
    self.afterCreateBlocks = [NSMutableArray array];

#if GHOSTTIES_CEF_AVAILABLE
    [CEFBridgeManager initializeIfNeeded];
    if (![CEFBridgeManager isInitialized]) {
        // CEF failed to init — stub view. Notify the failure asynchronously
        // so the delegate (assigned by the caller right after this
        // initializer returns) is in place by the time it fires.
        self.creationFailed = YES;
        __weak CEFBrowserView *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf _notifyCreationFailed];
        });
        return self;
    }

    _client = new GhosttiesCefClient(self);

    // Creation is deferred to -viewDidMoveToWindow — see that method.
    // `SetAsChild` requires a view that is already in a window; calling it
    // here, before the view has ever been added to a superview, guarantees
    // CreateBrowser fails.
#else
    NSLog(@"[CEFBrowserView] CEF headers not available — running in stub mode.");
    self.creationFailed = YES;
    __weak CEFBrowserView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf _notifyCreationFailed];
    });
#endif

    return self;
}

- (void)dealloc {
    [_creationWatchdogTimer invalidate];
    _creationWatchdogTimer = nil;
#if GHOSTTIES_CEF_AVAILABLE
    if (_browser && [CEFBridgeManager isInitialized]) {
        _appInitiatedClose = YES;
        // NOTE: this view does NOT own the browser-open-attempt sentinel —
        // see CEFBridgeManager. The sentinel is process-global (one CEF
        // process can host several CEFBrowserView tabs at once, via
        // BrowserTabManager.browserViews), but our own measurement shows
        // the profile-downgrade crash kills the process ~0.33s AFTER
        // OnAfterCreated fires (_browser goes live) — so a view reaching
        // this branch and clearing a shared sentinel here would race that
        // exact death window, and would also be wrong with multiple tabs
        // open (one tab closing fast could clear the sentinel while
        // another tab is still mid-creation). The sentinel is cleared
        // solely by CEFBridgeManager's process-level timer, started right
        // after CefInitialize returns.
        _browser->GetHost()->CloseBrowser(true);
        _browser = nullptr;
    }
    _client = nullptr;
#endif
}

+ (void)releasePagesAwaitingCreation {
    [sAwaitingPage removeAllObjects];
}

#if DEBUG
+ (NSUInteger)pagesAwaitingCreation {
    return sAwaitingPage.count;
}

- (BOOL)isAwaitingCreationReport {
    return self.creationWatchdogTimer.isValid;
}
#endif

#pragma mark - Navigation

+ (BOOL)isAllowedURL:(NSString *)url {
    return GhosttiesIsAllowedScheme(url);
}

- (void)loadURL:(NSString *)url {
#if GHOSTTIES_CEF_AVAILABLE
    if (!GhosttiesIsAllowedScheme(url)) {
        NSLog(@"[CEFBrowserView] Blocked loadURL with disallowed scheme: %@", url);
        return;
    }
    if (_browser && _browser->GetMainFrame()) {
        _browser->GetMainFrame()->LoadURL(CefString([url UTF8String]));
    }
#else
    NSLog(@"[CEFBrowserView] loadURL: stub — CEF not available");
#endif
}

- (void)goBack {
#if GHOSTTIES_CEF_AVAILABLE
    if (_browser) _browser->GoBack();
#else
    NSLog(@"[CEFBrowserView] goBack: stub — CEF not available");
#endif
}

- (void)goForward {
#if GHOSTTIES_CEF_AVAILABLE
    if (_browser) _browser->GoForward();
#else
    NSLog(@"[CEFBrowserView] goForward: stub — CEF not available");
#endif
}

- (void)reload {
#if GHOSTTIES_CEF_AVAILABLE
    if (_browser) _browser->Reload();
#else
    NSLog(@"[CEFBrowserView] reload: stub — CEF not available");
#endif
}

- (void)stopLoading {
#if GHOSTTIES_CEF_AVAILABLE
    if (_browser) _browser->StopLoad();
#else
    NSLog(@"[CEFBrowserView] stopLoading: stub — CEF not available");
#endif
}

#pragma mark - DevTools

- (BOOL)isDevToolsOpen {
#if GHOSTTIES_CEF_AVAILABLE
    return _browser && _browser->GetHost()->HasDevTools();
#else
    return NO;
#endif
}

- (void)showDevTools {
#if GHOSTTIES_CEF_AVAILABLE
    if (!_browser) return;
    _browser->GetHost()->ShowDevTools(CefWindowInfo(), _client, CefBrowserSettings(), CefPoint());
#else
    NSLog(@"[CEFBrowserView] showDevTools: stub — CEF not available");
#endif
}

- (void)closeDevTools {
#if GHOSTTIES_CEF_AVAILABLE
    if (_browser) _browser->GetHost()->CloseDevTools();
#else
    NSLog(@"[CEFBrowserView] closeDevTools: stub — CEF not available");
#endif
}

#pragma mark - Lifecycle

- (void)closeBrowser {
    // With no page yet, this is remembered for when it arrives.
    self.closeAsked = YES;
    // A closed page has nothing to report as failing to start.
    [self.creationWatchdogTimer invalidate];
    self.creationWatchdogTimer = nil;
#if GHOSTTIES_CEF_AVAILABLE
    if (_browser && [CEFBridgeManager isInitialized]) {
        self.appInitiatedClose = YES;
        // Tools still opening would outlive the page.
        [self closeDevTools];
        _browser->GetHost()->CloseBrowser(true);
        if (self.outsideCloseAccepted) {
            // DoClose already accepted this close (see the property), so the
            // call above did nothing. CEF's contract for DoClose() == true is
            // that the app completes the close by tearing down the host
            // view hierarchy; OnBeforeClose follows from that.
            for (NSView *child in [self.subviews copy]) {
                [child removeFromSuperview];
            }
        }
        // _browser is nilled in OnBeforeClose callback
    }
#else
    NSLog(@"[CEFBrowserView] closeBrowser: stub — CEF not available");
#endif
}

#pragma mark - DevTools target id

- (void)fetchDevToolsTargetIdWithTimeout:(NSTimeInterval)timeout
                              completion:(void (^)(NSString * _Nullable))completion {
    // Whichever of result / timeout lands first wins; the other is a no-op.
    __block BOOL finished = NO;
    void (^finish)(NSString * _Nullable) = ^(NSString * _Nullable targetId) {
        if (finished) return;
        finished = YES;
        completion(targetId);
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ finish(nil); });
#if GHOSTTIES_CEF_AVAILABLE
    __weak CEFBrowserView *weakSelf = self;
    void (^run)(void) = ^{
        CEFBrowserView *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_browser) { finish(nil); return; }
        CefRefPtr<GhosttiesTargetIdObserver> observer(new GhosttiesTargetIdObserver(finish));
        CefRefPtr<CefRegistration> registration =
            strongSelf->_browser->GetHost()->AddDevToolsMessageObserver(observer);
        strongSelf->_devToolsRegistrations.push_back(registration);
        // CEF can deliver the result before ExecuteDevToolsMethod returns, so
        // the id must be chosen up front rather than read from the return
        // value.
        int messageId = GhosttiesNextDevToolsMessageId();
        observer->SetMessageId(messageId);
        int rc = strongSelf->_browser->GetHost()->ExecuteDevToolsMethod(
                messageId, "Target.getTargetInfo", nullptr);
        if (rc == 0) {
            finish(nil);
        }
    };
    if (_browser) {
        run();
    } else {
        [self.afterCreateBlocks addObject:[run copy]];
    }
#else
    dispatch_async(dispatch_get_main_queue(), ^{ finish(nil); });
#endif
}

#if DEBUG
- (void)simulateSharedClientEventsForTesting:(CEFBrowserView *)other {
#if GHOSTTIES_CEF_AVAILABLE
    if (!_client || !other->_browser) return;
    CefRefPtr<CefLifeSpanHandler> handler = _client->GetLifeSpanHandler();
    handler->OnAfterCreated(other->_browser);
    handler->DoClose(other->_browser);
    handler->OnBeforeClose(other->_browser);
#endif
}

- (BOOL)executeDevToolsMethodForTesting:(NSString *)method {
#if GHOSTTIES_CEF_AVAILABLE
    if (!_browser) return NO;
    return _browser->GetHost()->ExecuteDevToolsMethod(
        GhosttiesNextDevToolsMessageId(), CefString([method UTF8String]), nullptr) != 0;
#else
    return NO;
#endif
}
#endif

#pragma mark - Keyboard focus

// The page view takes the keys for its page, so the panel can hand them to a
// tab whose page does not exist yet (just opened, or never shown). Chromium's
// own view inside holds them once the page exists: becoming first responder
// passes focus down, and so does the page arriving while this view holds it.
- (BOOL)acceptsFirstResponder {
    return YES;
}

- (BOOL)becomeFirstResponder {
#if GHOSTTIES_CEF_AVAILABLE
    if (_browser) {
        _browser->GetHost()->SetFocus(true);
    }
#endif
    return YES;
}

#pragma mark - Layout

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
#if GHOSTTIES_CEF_AVAILABLE
    [self _syncCefChildBounds];
#endif
}

- (void)layout {
    [super layout];
}

/// Resize CEF's internal child view to match our bounds and notify the compositor.
- (void)_syncCefChildBounds {
#if GHOSTTIES_CEF_AVAILABLE
    // CEF inserts its own NSView as a child. It doesn't auto-resize with us,
    // so we must explicitly set its frame to fill our bounds.
    BOOL boundsChanged = NO;
    for (NSView *child in self.subviews) {
        if (child != self && ![child isKindOfClass:[NSTextField class]]) {
            if (!NSEqualRects(child.frame, self.bounds)) {
                child.frame = self.bounds;
                boundsChanged = YES;
            }
        }
    }
    if (boundsChanged && _browser) {
        _browser->GetHost()->WasResized();
    }
#endif
}

- (void)viewDidEndLiveResize {
    [super viewDidEndLiveResize];
#if GHOSTTIES_CEF_AVAILABLE
    // Final notification after the user finishes dragging the window edge.
    // Guarantees the compositor settles on the correct size even if
    // intermediate WasResized() calls were coalesced during the drag.
    if (_browser) {
        _browser->GetHost()->WasResized();
    }
#endif
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
#if GHOSTTIES_CEF_AVAILABLE
    if (_browser && self.window) {
        _browser->GetHost()->WasResized();
    }
    // Create the browser the first time this view lands in a real window.
    // `browserCreated` guards against a second attempt if the view is later
    // removed from its window and re-added (e.g. re-parented into a
    // different panel) — it is only cleared by an explicit retry.
    if (!self.browserCreated && self.window && _client) {
        [self _createBrowserNow];
    }
#endif
}

#if GHOSTTIES_CEF_AVAILABLE
/// Actually call `CefBrowserHost::CreateBrowser`. Only ever called from a
/// path where `self.window != nil` (either -viewDidMoveToWindow, or
/// -retryCreateBrowser when the view is already attached).
- (void)_createBrowserNow {
    if (self.browserCreated || self.closeAsked) return;

    // Sentinel-based crash recovery: the CEF-profile-poisoning crash kills
    // the process in ~400-650ms — far faster than the 3s creation watchdog
    // below can ever catch, and nothing in-process survives to run recovery
    // code. So this is checked here, on the NEXT launch, instead: if a
    // prior attempt wrote the sentinel and never cleared it (the process
    // never survived 3s past `CefInitialize` — see CEFBridgeManager's
    // process-level clear timer, not this view's watchdog), that attempt
    // almost certainly killed the process. Do NOT attempt creation again
    // blind — surface the failure state and let the user choose to reset
    // the profile.
    //
    // This reads the SNAPSHOT captured by +[CEFBridgeManager
    // initializeIfNeeded], not the live sentinel file: the sentinel is now
    // written before CefInitialize, so by the time this method runs the
    // file always exists as THIS launch's own in-flight attempt.
    if ([CEFBridgeManager priorLaunchLeftUnclearedAttempt]) {
        self.browserCreated = YES;
        self.creationFailedDueToPreviousCrash = YES;
#if DEBUG
        os_log(OS_LOG_DEFAULT, "[CEFDiag] Prior launch left the browser-open-attempt sentinel uncleared — "
               "skipping CreateBrowser, surfacing failure state instead.");
#endif
        [self _notifyCreationFailed];
        return;
    }

    self.browserCreated = YES;
    self.creationAttemptCount += 1;

    CefWindowInfo windowInfo;
    CefRect cefRect(0, 0, (int)self.frame.size.width, (int)self.frame.size.height);
    windowInfo.SetAsChild((__bridge CefWindowHandle)self, cefRect);

    CefBrowserSettings settings;
    NSString *urlStr = self.pendingURL ?: @"about:blank";
    CefString cefURL([urlStr UTF8String]);

#if DEBUG
    // Diagnostic 4: the view's window state at the exact moment CreateBrowser
    // is called. Now guaranteed non-nil by the -viewDidMoveToWindow guard.
    // NSLog does not honor `{public}` (that annotation only means something
    // to os_log()/os_trace() — clang warns on the NSLog call site, and the
    // unified log corrupts the argument decode instead of un-redacting it).
    // os_log() is the mechanism that actually makes these values visible.
    os_log(OS_LOG_DEFAULT,
           "[CEFDiag] Pre-CreateBrowser window state: window=%{public}@ superview=%{public}@ frame=%{public}@",
           self.window, self.superview, NSStringFromRect(self.frame));
    os_log(OS_LOG_DEFAULT, "[CEFDiag] Calling CefBrowserHost::CreateBrowser (async) for url=%{public}@", urlStr);
#endif
    if (!sAwaitingPage) sAwaitingPage = [NSCountedSet set];
    [sAwaitingPage addObject:self];
    if (!CefBrowserHost::CreateBrowser(windowInfo, _client, cefURL, settings,
                                       nullptr, nullptr)) {
        // Refused outright, so no pointer was kept. The watchdog reports it.
        [sAwaitingPage removeObject:self];
    }

#if DEBUG
    // Diagnostic 3: log-only watchdog, independent of the production one
    // below. Reports whether OnAfterCreated has fired yet, plus the view's
    // window hierarchy state at each tick.
    __weak CEFBrowserView *diagWeakSelf = self;
    for (NSNumber *delaySeconds in @[@2.0, @5.0]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                      (int64_t)(delaySeconds.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            CEFBrowserView *strongSelf = diagWeakSelf;
            if (!strongSelf) {
                os_log(OS_LOG_DEFAULT, "[CEFDiag] CreateBrowser watchdog (%{public}@s): view deallocated",
                       delaySeconds);
                return;
            }
            os_log(OS_LOG_DEFAULT,
                   "[CEFDiag] CreateBrowser watchdog (%{public}@s): OnAfterCreated fired=%{public}@ "
                   "window=%{public}@ superview=%{public}@ frame=%{public}@",
                   delaySeconds, strongSelf.diagAfterCreatedFired ? @"YES" : @"NO",
                   strongSelf.window, strongSelf.superview,
                   NSStringFromRect(strongSelf.frame));
        });
    }
#endif

    [self _startCreationWatchdog];
}

/// Ships in Release — this is the real safety net, not a diagnostic. If
/// `OnAfterCreated` hasn't fired within 3s of calling `CreateBrowser`,
/// treat creation as failed so nothing downstream waits on a browser that
/// will never materialise.
///
/// Does NOT own the browser-open-attempt sentinel (see CEFBridgeManager) —
/// that is process-global and cleared solely by CEFBridgeManager's own
/// process-level timer, started right after `CefInitialize` returns. This
/// watchdog is per-VIEW and per-tab-creation-attempt; several
/// CEFBrowserViews can be alive at once (BrowserTabManager.browserViews),
/// so a per-view clear here would be wrong the moment more than one tab is
/// open, and would also race the profile-downgrade crash itself: our own
/// measurement shows the process dies ~0.33s AFTER `OnAfterCreated` fires
/// (i.e. after `_browser` goes live), so clearing on materialisation here
/// — even at this 3s remove — was still scoped to the wrong lifetime.
- (void)_startCreationWatchdog {
    [self.creationWatchdogTimer invalidate];
    self.creationFailed = NO;
    __weak CEFBrowserView *weakSelf = self;
    self.creationWatchdogTimer = [NSTimer scheduledTimerWithTimeInterval:3.0
                                                                  repeats:NO
                                                                    block:^(NSTimer *timer) {
        CEFBrowserView *strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf->_browser) {
            // Already materialised — nothing left for this watchdog to do.
            strongSelf.creationWatchdogTimer = nil;
            return;
        }
#if DEBUG
        NSLog(@"[CEFDiag] Creation watchdog: OnAfterCreated did not fire within "
              @"3.0s — treating creation as failed.");
#endif
        [strongSelf _notifyCreationFailed];
    }];
}
#endif // GHOSTTIES_CEF_AVAILABLE

- (void)retryCreateBrowser {
#if GHOSTTIES_CEF_AVAILABLE
    if (_browser) return;  // already succeeded
    [self.creationWatchdogTimer invalidate];
    self.creationWatchdogTimer = nil;
    self.browserCreated = NO;
    self.creationFailed = NO;
    self.creationFailedDueToPreviousCrash = NO;
    if (self.window && _client) {
        [self _createBrowserNow];
    }
    // Else: -viewDidMoveToWindow will pick it up once the view lands in a
    // window again.
#else
    // No CEF headers at all — nothing to retry. Re-notify so the caller's
    // failure UI stays consistent.
    __weak CEFBrowserView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf _notifyCreationFailed];
    });
#endif
}

- (void)resetProfileDataAndRetry:(void (^)(NSString * _Nullable movedToPath, NSError * _Nullable error))completion {
#if GHOSTTIES_CEF_AVAILABLE
    // Moved before CEF started, as it is in use by now. This reports it.
    NSError *error = nil;
    NSString *movedToPath = [CEFBridgeManager profileMovedAsideAfterPriorLaunch:&error];

    if (error) {
        // The move failed (permissions, file busy, etc.) — the profile is
        // STILL poisoned. Do NOT retry creation against it (that would just
        // die again in ~0.4s, too fast for anyone to read the notice), do
        // NOT acknowledge the prior-launch snapshot. Leaving the sentinel
        // set is correct: the next launch will attempt this same reset
        // again, which is safe because it never retries CreateBrowser
        // against a profile it failed to move.
        if (completion) completion(nil, error);
        return;
    }

    // The move succeeded — the prior-crash snapshot has been handled.
    // Acknowledge it so the -_createBrowserNow call a few lines below (same
    // launch) doesn't re-read the ORIGINAL launch-time "prior launch
    // crashed" snapshot and immediately re-fail, looping within this one
    // process. NOTE: this does NOT clear the on-disk sentinel — that is
    // now owned entirely by CEFBridgeManager's process-level 3s-after-
    // CefInitialize timer (see CEFBridge.mm), not by this view.
    [CEFBridgeManager acknowledgePriorLaunchAttemptHandled];

    [self.creationWatchdogTimer invalidate];
    self.creationWatchdogTimer = nil;
    self.browserCreated = NO;
    self.creationFailed = NO;
    self.creationFailedDueToPreviousCrash = NO;

    if (completion) completion(movedToPath, nil);

    if (self.window && _client) {
        [self _createBrowserNow];
    }
    // Else: -viewDidMoveToWindow will pick it up once the view lands in a
    // window again.
#else
    if (completion) completion(nil, nil);
    __weak CEFBrowserView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf _notifyCreationFailed];
    });
#endif
}

#pragma mark - Internal callbacks (called from C++ handlers)

- (void)_didChangeURL:(NSString *)url {
    self.currentURL = url;
    if ([self.delegate respondsToSelector:@selector(browserView:didChangeURL:)]) {
        [self.delegate browserView:self didChangeURL:url];
    }
}

- (void)_didChangeTitle:(NSString *)title {
    self.currentTitle = title;
    if ([self.delegate respondsToSelector:@selector(browserView:didChangeTitle:)]) {
        [self.delegate browserView:self didChangeTitle:title];
    }
}

- (void)_didChangeLoadingState:(BOOL)loading
                      canGoBack:(BOOL)back
                   canGoForward:(BOOL)forward {
    self.isLoading = loading;
    self.canGoBack = back;
    self.canGoForward = forward;
#if GHOSTTIES_CEF_AVAILABLE
    // Handed the keys mid-navigation, when Chromium had no view to take
    // them yet: pass them on once the page has settled.
    if (!loading && _browser && self.window.firstResponder == self) {
        _browser->GetHost()->SetFocus(true);
    }
#endif
    if ([self.delegate respondsToSelector:
             @selector(browserView:didChangeLoadingState:canGoBack:canGoForward:)]) {
        [self.delegate browserView:self didChangeLoadingState:loading
                         canGoBack:back canGoForward:forward];
    }
}

- (void)_notifyCreationFailed {
    self.creationFailed = YES;
    if ([self.delegate respondsToSelector:@selector(browserViewDidFailToCreate:)]) {
        [self.delegate browserViewDidFailToCreate:self];
    }
}

#if GHOSTTIES_CEF_AVAILABLE
- (void)_browserDidCreate:(CefRefPtr<CefBrowser>)browser {
#if DEBUG
    self.diagAfterCreatedFired = YES;
#endif
    // This view no longer owns the browser-open-attempt sentinel (see
    // CEFBridgeManager and the doc comment on -_startCreationWatchdog), so
    // there is nothing left for the watchdog to wait for once creation has
    // materialised — invalidate it now.
    [self.creationWatchdogTimer invalidate];
    self.creationWatchdogTimer = nil;
    self.creationFailed = NO;
    self.creationFailedDueToPreviousCrash = NO;
    _browser = browser;
    if (self.closeAsked) {
        // Not from inside OnAfterCreated: CEF isn't done with the page there.
        dispatch_async(dispatch_get_main_queue(), ^{ [self closeBrowser]; });
        return;
    }
    // Record which Chromium major version this profile was just opened
    // successfully by, so the downgrade guard on the NEXT launch has a
    // record even for profiles that predate it.
    [CEFBridgeManager recordChromiumVersionStamp];
    // Sync CEF's internal child view and compositor to our current bounds.
    [self _syncCefChildBounds];
    // The keys were handed to this view before its page existed: pass them on.
    if (self.window.firstResponder == self) {
        _browser->GetHost()->SetFocus(true);
    }
    if ([self.delegate respondsToSelector:@selector(browserViewDidCreate:)]) {
        [self.delegate browserViewDidCreate:self];
    }
    NSArray<void (^)(void)> *waiting = [self.afterCreateBlocks copy];
    [self.afterCreateBlocks removeAllObjects];
    for (void (^block)(void) in waiting) block();
}

- (void)_pageArrived {
    // Later, so that a view nobody else holds isn't torn down under CEF's call.
    dispatch_async(dispatch_get_main_queue(), ^{
        [sAwaitingPage removeObject:self];
    });
}

- (BOOL)_hasMainBrowser {
    return _browser != nullptr;
}

/// The page's browser, or any browser before the page's own exists (its
/// loading events can precede OnAfterCreated). Excludes DevTools,
/// which shares the client.
- (BOOL)_isPageBrowser:(CefRefPtr<CefBrowser>)browser {
    return !_browser || [self _isMainBrowser:browser];
}

- (BOOL)_isMainBrowser:(CefRefPtr<CefBrowser>)browser {
    return _browser && browser && _browser->GetIdentifier() == browser->GetIdentifier();
}

- (BOOL)_isAppInitiatedClose {
    return self.appInitiatedClose;
}

- (void)_noteOutsideCloseAccepted {
    self.outsideCloseAccepted = YES;
}

- (void)_browserDidRequestClose {
    if ([self.delegate respondsToSelector:@selector(browserViewDidRequestClose:)]) {
        [self.delegate browserViewDidRequestClose:self];
    }
}

- (void)_browserDidClose {
    _browser = nullptr;
    _devToolsRegistrations.clear();
    [self removeFromSuperview];
}
#endif

@end
