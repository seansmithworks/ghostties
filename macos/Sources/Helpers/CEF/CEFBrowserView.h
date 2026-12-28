#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

@class CEFBrowserView;

@protocol CEFBrowserViewDelegate <NSObject>
@optional
- (void)browserView:(CEFBrowserView *)view didChangeURL:(NSString *)url;
- (void)browserView:(CEFBrowserView *)view didChangeTitle:(NSString *)title;
- (void)browserView:(CEFBrowserView *)view didChangeLoadingState:(BOOL)isLoading
         canGoBack:(BOOL)canGoBack canGoForward:(BOOL)canGoForward;
/// Fired when browser creation could not be completed — either CEF itself
/// never initialized, or `CefBrowserHost::CreateBrowser` was called but
/// `OnAfterCreated` never fired within the creation watchdog window.
- (void)browserViewDidFailToCreate:(CEFBrowserView *)view;
/// Fired when the browser successfully materialises (`OnAfterCreated`).
/// Lets UI that showed an inline failure state (including after a retry)
/// know it can dismiss it.
- (void)browserViewDidCreate:(CEFBrowserView *)view;
/// Fired when the page asks to close itself or is closed from outside the
/// app (DevTools `Target.closeTarget`, `Page.close`, `window.close()`).
/// Never fired for closes the app started via `-closeBrowser` or dealloc.
/// The delegate decides what closing means; CEF is told the close is handled
/// either way (see `DoClose` in CEFBrowserView.mm).
- (void)browserViewDidRequestClose:(CEFBrowserView *)view;
@end

/// Hosts a single CEF browser instance as an NSView.
/// Each instance is a separate Chromium renderer process.
@interface CEFBrowserView : NSView

@property (nonatomic, weak, nullable) id<CEFBrowserViewDelegate> delegate;
@property (nonatomic, readonly) BOOL isLoading;
@property (nonatomic, readonly) BOOL canGoBack;
@property (nonatomic, readonly) BOOL canGoForward;
@property (nonatomic, readonly, nullable) NSString *currentURL;
@property (nonatomic, readonly, nullable) NSString *currentTitle;
/// Whether this page's developer tools are open. Asked of CEF each time, since
/// their window has a close button of its own.
@property (nonatomic, readonly) BOOL isDevToolsOpen;
/// YES once browser creation has been attempted (successfully or not) for
/// the current attempt. Attempting again after a failure requires
/// `-retryCreateBrowser`, which resets this before trying again.
@property (nonatomic, readonly) BOOL browserCreated;
/// Number of times `CefBrowserHost::CreateBrowser` has actually been
/// invoked. Used to prove the window-attach guard never double-creates.
@property (nonatomic, readonly) NSInteger creationAttemptCount;
/// YES if the most recent creation attempt failed — either CEF is
/// unavailable, or the creation watchdog timed out.
@property (nonatomic, readonly) BOOL creationFailed;
/// YES if the most recent creation failure was detected via the
/// browser-open-attempt sentinel — i.e. a PRIOR launch's attempt left an
/// uncleared sentinel, meaning it almost certainly killed the process
/// before `OnAfterCreated` could fire. `-retryCreateBrowser` is unsafe to
/// call blind in this state; offer `-resetProfileDataAndRetry:` instead.
@property (nonatomic, readonly) BOOL creationFailedDueToPreviousCrash;

- (instancetype)initWithFrame:(NSRect)frame url:(nullable NSString *)url;
- (void)loadURL:(NSString *)url;
- (void)goBack;
- (void)goForward;
- (void)reload;
- (void)stopLoading;
/// Opens this page's developer tools in a window of their own. Never inside a
/// view of ours: CEF's developer tools are a Chrome-style window, and giving
/// them a parent view kills the process.
- (void)showDevTools;
/// Closes them. They also close with their page.
- (void)closeDevTools;
- (void)closeBrowser;
/// Closes every page's developer tools and waits for their windows to go. NO
/// if one is still there after five seconds: CEF cannot shut down then.
+ (BOOL)closeAllDevTools;
/// YES for the URL schemes `-loadURL:` accepts (http, https, about). Lets a
/// caller reject a URL before creating anything for it.
+ (BOOL)isAllowedURL:(NSString *)url;
/// Lets go of every view still waiting for its page. Only for after CEF has
/// shut down, when no page can arrive.
+ (void)releasePagesAwaitingCreation;
/// Asks Chromium for this browser's DevTools target id (the id CDP clients
/// see in `/json/list` and `Target.getTargets`). Waits for the browser to
/// materialise, then runs `Target.getTargetInfo` in-process. Calls
/// `completion` on the main thread with the id, or nil if it could not be
/// determined within `timeout` seconds.
- (void)fetchDevToolsTargetIdWithTimeout:(NSTimeInterval)timeout
                              completion:(void (^)(NSString * _Nullable targetId))completion;
/// Attempt browser creation again after a failure. No-op if a browser
/// already exists or is already pending. Unsafe to rely on alone when
/// `creationFailedDueToPreviousCrash` is YES — it will simply re-detect the
/// same uncleared sentinel and fail again without risking another crash,
/// but it will not recover. Use `-resetProfileDataAndRetry:` in that case.
- (void)retryCreateBrowser;

#if DEBUG
/// TEST-ONLY. How many page creations CEF has yet to answer.
@property (class, nonatomic, readonly) NSUInteger pagesAwaitingCreation;
/// TEST-ONLY. YES while the "couldn't start" timer is still running.
@property (nonatomic, readonly) BOOL isAwaitingCreationReport;
/// TEST-ONLY. Runs a parameterless DevTools method on this browser in-process
/// (e.g. `Page.close`), standing in for an agent's CDP call. Returns NO if the
/// browser does not exist yet or CEF rejected the message.
- (BOOL)executeDevToolsMethodForTesting:(NSString *)method;

/// TEST-ONLY. Delivers the life-span callbacks (created, DoClose,
/// OnBeforeClose) for `other`'s browser to THIS view's handler, exactly what
/// happens when DevTools, which shares this view's CEF client, opens and
/// closes.
- (void)simulateSharedClientEventsForTesting:(CEFBrowserView *)other;
#endif

/// Reports how the CEF profile directory was moved aside before CEF started
/// (never deleted — cookies/logins are preserved at the new path), then
/// retries creation once. `completion` is called on the main thread with the
/// path the old profile was moved to (nil if there was nothing to move) and
/// any filesystem error, before the retry attempt is made.
- (void)resetProfileDataAndRetry:(void (^_Nullable)(NSString * _Nullable movedToPath, NSError * _Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
