// Loaded into the app by scripts/test-ios-large-title-text-size-sim.sh. Says how the navigation bar with the large title
// stands after the launch and after every change of the text size, once that has settled:
//   SIZE bar HEIGHT wanted HEIGHT cut POINTS drawn PERCENT of PERCENT
// `wanted` is what UIKit asks for at that size, and `cut` how much of the title lies above the part of the bar that shows it.
// `drawn` is the text size the app drew its canvas for, and after `of` is the one it should have.
#import <UIKit/UIKit.h>

static void each(UIView *v, void (^f)(UIView *)) {
    f(v);
    for (UIView *sub in v.subviews) each(sub, f);
}
/// The number in the label "Drawn at N" of the app's canvas.
static int drawn(UIView *window) {
    __block int percent = 0;
    each(window, ^(UIView *v) {
        for (id e in v.accessibilityElements) {
            NSString *label = [e accessibilityLabel];
            if ([label hasPrefix:@"Drawn at "]) percent = [label substringFromIndex:9].intValue;
        }
    });
    return percent;
}
static void measure(void) {
    NSString *size = UIApplication.sharedApplication.preferredContentSizeCategory;
    for (UIWindowScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in scene.windows) each(window, ^(UIView *v) {
            UINavigationBar *bar = [v isKindOfClass:UINavigationBar.class] ? (id)v : nil;
            UINavigationController *nav = (id)bar.delegate;
            if (![nav isKindOfClass:UINavigationController.class] || !bar.prefersLargeTitles) return;
            __block CGFloat cut = -1.0;
            each(bar, ^(UIView *sub) {
                UILabel *l = [sub isKindOfClass:UILabel.class] ? (id)sub : nil;
                if (![l.text isEqualToString:nav.topViewController.title ?: nav.topViewController.navigationItem.title] || l.font.pointSize < 30.0) return;
                cut = 0.0;
                CGFloat top = 0.0; // of the title, in each view around it
                for (UIView *at = l; at != bar; at = at.superview) {
                    top += at.frame.origin.y;
                    if (at.superview.clipsToBounds) cut = MAX(cut, -top);
                }
            });
            fprintf(stderr, "MEASURED %s bar %.0f wanted %.0f cut %.0f drawn %d of %d\n", size.UTF8String, bar.bounds.size.height,
                    [bar sizeThatFits:CGSizeMake(bar.bounds.size.width, 0.0)].height, cut,
                    drawn(window), (int)([UIFont preferredFontForTextStyle:UIFontTextStyleBody].pointSize / 17.0 * 100.0));
        });
    }
}
static void after(double s, dispatch_block_t b) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(s * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
}
__attribute__((constructor)) static void load(void) {
    after(2.0, ^{ measure(); });
    [NSNotificationCenter.defaultCenter addObserverForName:UIContentSizeCategoryDidChangeNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *n) { (void)n; after(1.0, ^{ measure(); }); }];
}
