// Linked into WidthParity. Drive the hosted controls and VoiceOver elements of the real app.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static FILE *out;
static int failures;
static NSString *item;
static CGFloat anchor;
static __weak UITextField *previousField;

static void check(BOOL ok, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);
static void check(BOOL ok, NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    if (!ok) failures++;
    fprintf(out, "%s %s\n", ok ? "ok " : "BAD", line.UTF8String);
    fflush(out);
}

static void onMain(dispatch_block_t body) { dispatch_sync(dispatch_get_main_queue(), body); }

// Wait for the actual hierarchy. A size change can take several turns of the run loop.
static BOOL until(BOOL (^ready)(void)) {
    __block BOOL done = NO;
    for (int i = 0; i < 80 && !done; i++) {
        usleep(40000);
        onMain(^{ done = ready(); });
    }
    return done;
}

static UIWindow *window(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows)
            if ([w.rootViewController isKindOfClass:NSClassFromString(@"BKIOSViewController")]) return w;
    }
    return nil;
}

static id controller(UIViewController *vc, Class type) {
    if (!vc.viewIfLoaded.window) return nil;
    if ([vc isKindOfClass:type]) return vc;
    for (UIViewController *child in vc.childViewControllers) {
        id found = controller(child, type);
        if (found) return found;
    }
    return nil;
}

static UISplitViewController *split(void) {
    return controller(window().rootViewController, UISplitViewController.class);
}

static UINavigationController *detail(void) {
    return split() ? (id)[split() viewControllerForColumn:UISplitViewControllerColumnSecondary]
                   : controller(window().rootViewController, UINavigationController.class);
}

static id findView(UIView *view, Class type) {
    if (!view.window || view.hidden || view.alpha < 0.01) return nil;
    if ([view isKindOfClass:type]) return view;
    for (UIView *child in view.subviews) {
        id found = findView(child, type);
        if (found) return found;
    }
    return nil;
}

static UITextField *field(void) { return findView(detail().topViewController.view, UITextField.class); }
static NSString *title(void) { return detail().topViewController.navigationItem.title; }
static UIScrollView *list(void) {
    UIViewController *primary = [split() viewControllerForColumn:UISplitViewControllerColumnPrimary];
    return findView(primary.view, NSClassFromString(@"BKIOSHostedScrollView"));
}

// Pick a fully visible row well below the toolbar. Compare this very row's position
// relative to the visible top, even when UIKit changes the insets during rotation.
static UIAccessibilityElement *row(CGFloat *y) {
    UIScrollView *sv = list();
    UIView *canvas = [sv valueForKey:@"bkCanvasView"];
    for (UIAccessibilityElement *el in canvas.accessibilityElements) {
        if (![el isKindOfClass:UIAccessibilityElement.class] || ![el.accessibilityLabel hasPrefix:@"Item "]) continue;
        CGRect r = [sv convertRect:el.accessibilityFrameInContainerSpace fromView:canvas];
        CGFloat top = r.origin.y - sv.contentOffset.y - sv.adjustedContentInset.top;
        if (top < 0 || top + r.size.height > sv.bounds.size.height - sv.adjustedContentInset.top - sv.adjustedContentInset.bottom) continue;
        if (item ? ![el.accessibilityLabel isEqual:item] : top < 100) continue;
        *y = top;
        return el;
    }
    return nil;
}

static void checkAnchor(void) {
    CGFloat y = NAN;
    UIAccessibilityElement *el = row(&y);
    CGFloat offset = list().contentOffset.y + list().adjustedContentInset.top;
    check(el && offset > 0 && fabs(y - anchor) < 1.1, @"scroll: %@ at %.1f pt (expected %.1f), offset %.1f", item, y, anchor, offset);
    check((el.accessibilityTraits & UIAccessibilityTraitSelected) != 0,
          @"VoiceOver: %@ traits=%llu, required selected bit=%llu", item,
          (unsigned long long)el.accessibilityTraits, (unsigned long long)UIAccessibilityTraitSelected);
}

static void press(NSString *name) {
    onMain(^{
        UIView *canvas = findView(detail().topViewController.view, NSClassFromString(@"BKIOSCanvasView"));
        for (id el in canvas.accessibilityElements) {
            if (![[el accessibilityLabel] isEqual:name]) continue;
            if ([el isKindOfClass:UIButton.class]) [(UIButton *)el sendActionsForControlEvents:UIControlEventTouchUpInside];
            else check([el accessibilityActivate], @"activate %@", name);
            return;
        }
        check(NO, @"no %@ button in detail", name);
    });
}

#if TARGET_OS_MACCATALYST
// As in page-stack, AppKit can give the toolbar separator a NaN x or width while collapsing.
static void (*place)(CALayer *, SEL, CGRect);
static unsigned toolbarFrames;
static void finiteFrame(CALayer *layer, SEL cmd, CGRect frame) {
    if ((isnan(frame.origin.x) || isnan(frame.size.width)) &&
        [layer.delegate isKindOfClass:NSClassFromString(@"NSToolbarItemViewer")]) {
        toolbarFrames++;
        return;
    }
    place(layer, cmd, frame);
}
#endif

static BOOL layout(BOOL compact, BOOL landscape) {
    CGSize size = window().bounds.size;
    if (landscape ? size.width <= size.height : size.height <= size.width) return NO;
    if (window().traitCollection.horizontalSizeClass != (compact ? UIUserInterfaceSizeClassCompact : UIUserInterfaceSizeClassRegular)) return NO;
    UINavigationController *nav = detail();
    if (!nav.topViewController.viewIfLoaded.window || nav.transitionCoordinator) return NO;
    if (compact) return !split() && nav.viewControllers.count == 2;
    return split() && !split().isCollapsed && nav.viewControllers.count == 1 && list().contentSize.height > 4000;
}

static void resize(BOOL compact, BOOL landscape) {
    onMain(^{
        UIWindowScene *scene = window().windowScene;
        window().traitOverrides.horizontalSizeClass = compact ? UIUserInterfaceSizeClassCompact : UIUserInterfaceSizeClassRegular;
#if TARGET_OS_MACCATALYST
        CGRect frame = scene.effectiveGeometry.systemFrame;
        frame.size = compact ? (landscape ? CGSizeMake(780, 480) : CGSizeMake(520, 760))
                             : (landscape ? CGSizeMake(1080, 680) : CGSizeMake(740, 850));
        id prefs = [[UIWindowSceneGeometryPreferencesMac alloc] initWithSystemFrame:frame];
#else
        id prefs = [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:
                    landscape ? UIInterfaceOrientationMaskLandscapeRight : UIInterfaceOrientationMaskPortrait];
#endif
        [scene requestGeometryUpdateWithPreferences:prefs errorHandler:^(NSError *error) {
            check(NO, @"geometry: %@", error.localizedDescription);
        }];
    });
    until(^BOOL{ return layout(compact, landscape); });
    // UIKit finishes animating the bar insets after the nav stack is in place.
    usleep(600000);
    onMain(^{
        CGSize size = window().bounds.size;
        check(layout(compact, landscape), @"%@ %@ %.0fx%.0f, split=%d depth=%lu",
              compact ? @"compact" : @"regular", landscape ? @"landscape" : @"portrait",
              size.width, size.height, split() != nil, (unsigned long)detail().viewControllers.count);
        if (!item) return;
        check([title() hasPrefix:[item stringByAppendingString:@"|"]], @"selection: expecting %@, showing %@", item, title());
        if (!compact) checkAnchor();
        UITextField *now = field();
        BOOL stale = now != previousField && previousField.isFirstResponder;
        check([now.text isEqual:@"draft"] && [title() containsString:@"|draft|"] && !stale,
              @"note: %@, focus %@", now.text, stale ? @"stale" : now.isFirstResponder ? @"retained" : @"resigned");
        previousField = now;
        check([title() hasSuffix:@"|marked"], @"edit: %@", title());
    });
}

static void undoEdit(void) {
    onMain(^{
        [window() endEditing:YES];
        NSUndoManager *manager = window().rootViewController.undoManager;
        check(manager.canUndo && [manager.undoActionName isEqual:@"Mark Item"], @"undo available: %@", manager.undoActionName);
        if (manager.canUndo) [manager undo];
    });
    NSString *expected = [item stringByAppendingString:@"|draft|plain"];
    until(^BOOL{ return [title() isEqual:expected]; });
    onMain(^{
        check([title() isEqual:expected] && [field().text isEqual:@"draft"] && window().rootViewController.undoManager.canRedo,
              @"undo: expected %@, got %@", expected, title());
    });
}

static void share(void) {
    onMain(^{
        check(layout(NO, NO), @"share from regular split view");
#if TARGET_OS_SIMULATOR
        check(window().traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPad, @"running on iPad");
#endif
    });
    press(@"Share");
    until(^BOOL{
        UIViewController *vc = window().rootViewController.presentedViewController;
        return vc && !vc.isBeingPresented;
    });
    onMain(^{
        UIViewController *vc = window().rootViewController.presentedViewController;
        BOOL activity = [vc isKindOfClass:UIActivityViewController.class] && !vc.isBeingPresented &&
                        vc.presentingViewController && vc.viewIfLoaded.window;
        check(activity, @"share presented: %@", vc.class);
        UIPopoverPresentationController *pop = vc.popoverPresentationController;
#if TARGET_OS_MACCATALYST
        // Catalyst can use an over-full-screen presentation without a popover.
        if (!pop) {
            UIPresentationController *actual = vc.presentationController;
            check(activity && actual && ![actual isKindOfClass:UIPopoverPresentationController.class],
                  @"Catalyst share presentation: %@", actual.class);
        } else
#endif
        {
            UIView *source = pop.sourceView;
            CGRect rect = pop.sourceRect;
            BOOL anchored = source.window == window() && CGRectIntersectsRect(source.bounds, rect) &&
                            CGRectIntersectsRect(window().bounds, [source convertRect:rect toView:window()]);
            check(activity && pop && (pop.sourceItem || anchored), @"share anchor: %@ %@, source item %@",
                  source.class, NSStringFromCGRect(rect), pop.sourceItem);
        }
        [vc dismissViewControllerAnimated:YES completion:nil];
    });
    BOOL dismissed = until(^BOOL{
        return !window().rootViewController.presentedViewController && field() && [title() hasPrefix:[item stringByAppendingString:@"|"]];
    });
    check(dismissed, @"share dismissed");
}

static void run(void) {
    if (!until(^BOOL{ return window().rootViewController.viewIfLoaded.window != nil; })) {
        check(NO, @"no BloodKit window");
        return;
    }
#if TARGET_OS_MACCATALYST
    // Catalyst can restore the saved window frame after the scene is active. Wait for
    // both sizes to settle so a restored landscape frame cannot replace our portrait request.
    __block CGSize frame = CGSizeZero, bounds = CGSizeZero;
    __block unsigned stable = 0;
    if (!until(^BOOL{
        UIWindow *w = window();
        CGSize current = w.windowScene.effectiveGeometry.systemFrame.size;
        if (!CGSizeEqualToSize(frame, current) || !CGSizeEqualToSize(bounds, w.bounds.size)) {
            frame = current;
            bounds = w.bounds.size;
            stable = 0;
        }
        return w && ++stable >= 5;
    })) {
        check(NO, @"window size did not settle at launch");
        return;
    }
#endif
    resize(NO, NO);
    onMain(^{
        UIScrollView *sv = list();
        sv.contentOffset = CGPointMake(0, 2400 - sv.adjustedContentInset.top);
        [sv.delegate scrollViewDidEndDecelerating:sv];
    });
    BOOL scrolled = until(^BOOL{
        CGFloat y;
        return list().contentOffset.y + list().adjustedContentInset.top > 2300 && row(&y) != nil;
    });
    check(scrolled, @"primary list scrolled to a visible row");
    onMain(^{
        UIAccessibilityElement *el = row(&anchor);
        item = el.accessibilityLabel;
        check(item && [el accessibilityActivate], @"pick %@ at %.1f", item, anchor);
    });
    if (!item) return;
    until(^BOOL{ return field() && [title() hasPrefix:item]; });
    onMain(^{
        check([title() isEqual:[item stringByAppendingString:@"||plain"]], @"selected detail: %@", title());
        checkAnchor();
        previousField = field();
        check([previousField becomeFirstResponder], @"focus note");
    });
    until(^BOOL{ return previousField.isFirstResponder; });
    onMain(^{
        check(previousField.isFirstResponder, @"typing into focused field");
        [previousField insertText:@"draft"];
    });
    BOOL typed = until(^BOOL{ return [title() isEqual:[item stringByAppendingString:@"|draft|plain"]]; });
    check(typed, @"draft reached Blood before Mark Item");
    press(@"Mark Item");
    until(^BOOL{ return [title() hasSuffix:@"|marked"]; });
    onMain(^{
        check(previousField.isFirstResponder && [title() isEqual:[item stringByAppendingString:@"|draft|marked"]],
              @"focused before fold: %@", title());
    });
    resize(YES, NO);
    resize(YES, YES);
    resize(NO, YES);
    resize(NO, NO);
    undoEdit();
    share();
}

__attribute__((constructor)) static void start(void) {
    NSArray *args = NSProcessInfo.processInfo.arguments;
    NSUInteger i = [args indexOfObject:@"--test-out"];
    if (i == NSNotFound || i + 1 >= args.count) return;
    out = fopen([args[i + 1] fileSystemRepresentation], "w");
    if (!out) exit(1);
#if TARGET_OS_MACCATALYST
    place = (void (*)(CALayer *, SEL, CGRect))method_setImplementation(
        class_getInstanceMethod(CALayer.class, @selector(setFrame:)), (IMP)finiteFrame);
#endif
    [NSThread detachNewThreadWithBlock:^{
        run();
        onMain(^{
#if TARGET_OS_MACCATALYST
            fprintf(out, "NSToolbarItemViewer NaN frames ignored: %u\n", toolbarFrames);
#endif
            fprintf(out, "WIDTH_PARITY_%s\n", failures ? "FAIL" : "PASS");
            fclose(out);
            exit(failures ? 1 : 0);
        });
    }];
}
