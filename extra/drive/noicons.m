// PROBE ONLY: works around two faults of this Mac (its icon service never
// answers, its animations never finish) and logs who takes the keys.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
static NSImage *blank(void) { NSImage *i = [[NSImage alloc] initWithSize:NSMakeSize(32, 32)]; [i lockFocus]; [NSColor.grayColor setFill]; NSRectFill(NSMakeRect(4, 4, 24, 24)); [i unlockFocus]; return i; }
static void put(Class c, SEL s, id block) { Method m = class_getInstanceMethod(c, s); if (m) method_setImplementation(m, imp_implementationWithBlock(block)); }
static NSMutableSet *said;
static void settle(CALayer *l, int depth) {
    NSArray *keys = l.animationKeys;
    if (keys.count) {
        CALayer *p = l.presentationLayer;
        NSString *line = [NSString stringWithFormat:@"stuck %@ %@ model %@ shown %@", NSStringFromClass([l.delegate class]), [keys componentsJoinedByString:@","], NSStringFromRect(l.frame), NSStringFromRect(p.frame)];
        BOOL moving = !NSEqualRects(l.frame, p ? p.frame : l.frame) || (p && fabs(p.opacity - l.opacity) > 0.01);
        if (![said containsObject:line] && said.count < 60) { [said addObject:line]; fprintf(stderr, "@@ %s\n", line.UTF8String); }
        if (moving) [l removeAllAnimations];
    }
    for (CALayer *s in l.sublayers.copy) settle(s, depth + 1);
}
static void frames(NSView *v) {
    NSString *n = NSStringFromClass(v.class);
    if (([n containsString:@"Shadow"] || [n containsString:@"BrowserPanel"] || [n containsString:@"CEFBrowser"] || [n containsString:@"Transparent"]) && !v.hiddenOrHasHiddenAncestor)
        fprintf(stderr, "@@ frame %s %s alpha %.2f\n", n.UTF8String, NSStringFromRect([v convertRect:v.bounds toView:nil]).UTF8String, v.alphaValue);
    for (NSView *s in v.subviews) frames(s);
}
// A card whose holder was left behind by an animation that never ticked.
static BOOL behind(NSView *v) {
    if ([NSStringFromClass(v.class) containsString:@"CardShadowHost"]) for (NSView *s in v.subviews) if (fabs(s.frame.size.width - v.frame.size.width) > 1 && [NSStringFromClass(s.class) containsString:@"BrowserPanel"]) return YES;
    for (NSView *s in v.subviews) if (behind(s)) return YES;
    return NO;
}
static void again(NSView *v) { v.needsLayout = YES; for (NSView *s in v.subviews) again(s); }
__attribute__((constructor)) static void go(void) {
    if (![NSProcessInfo.processInfo.processName isEqual:@"ghostty"]) { put(object_getClass(NSClassFromString(@"ISIconManager")), NSSelectorFromString(@"sharedInstance"), ^id(id me) { return nil; }); return; }
    said = [NSMutableSet set];
    for (NSString *n in @[@"iconForFile:", @"iconForFiles:", @"iconForFileType:", @"iconForContentType:", @"_iconForURL:"])
        put(NSWorkspace.class, NSSelectorFromString(n), ^id(id me, id x) { return blank(); });
    put(object_getClass(NSClassFromString(@"ISIconManager")), NSSelectorFromString(@"sharedInstance"), ^id(id me) { return nil; });
    put(NSWorkspace.class, NSSelectorFromString(@"accessibilityDisplayShouldReduceMotion"), ^BOOL(id me) { return YES; });
    Method m = class_getInstanceMethod(NSWindow.class, @selector(makeFirstResponder:));
    BOOL (*was)(id, SEL, id) = (void *)method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^BOOL(NSWindow *w, id r) {
        BOOL ok = was(w, @selector(makeFirstResponder:), r);
        NSMutableArray *from = [NSMutableArray array];
        for (NSString *f in [NSThread.callStackSymbols subarrayWithRange:NSMakeRange(1, MIN(9, NSThread.callStackSymbols.count - 1))]) [from addObject:[f substringFromIndex:MIN(59, f.length)]];
        fprintf(stderr, "@@ keys %.2f to %s ok %d now %s | %s\n", CACurrentMediaTime(), NSStringFromClass([r class]).UTF8String, ok, NSStringFromClass([w.firstResponder class]).UTF8String, [from componentsJoinedByString:@" < "].UTF8String);
        return ok;
    }));
    dispatch_async(dispatch_get_main_queue(), ^{
        __block int n = 0;
        [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
            for (NSWindow *w in NSApp.windows) if (w.visible && w.contentView.layer) { settle(w.contentView.superview.layer ?: w.contentView.layer, 0); if (behind(w.contentView)) {
                static int k = 0; k++;
                if (k == 4) { fprintf(stderr, "@@ frame BEHIND, laying out again\n"); frames(w.contentView); [CATransaction begin]; [CATransaction setDisableActions:YES]; [NSAnimationContext beginGrouping]; NSAnimationContext.currentContext.duration = 0; NSAnimationContext.currentContext.allowsImplicitAnimation = NO; again(w.contentView); [w.contentView layoutSubtreeIfNeeded]; [NSAnimationContext endGrouping]; [CATransaction commit]; fprintf(stderr, "@@ frame AFTER\n"); frames(w.contentView); }
                if (k == 8) { fprintf(stderr, "@@ frame STILL BEHIND, a resize\n"); NSRect f = w.frame; f.size.width += 24; [w setFrame:f display:YES]; frames(w.contentView); }
              } if (++n % 40 == 0) frames(w.contentView); }
        }];
    });
    fprintf(stderr, "no icons\n");
}
