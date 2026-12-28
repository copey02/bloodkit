// Loaded into the app by scripts/test-ios-search-text-size-sim.sh. Says how the navigation bar with the search field stands
// after the launch and after every change of the text size, once that has settled:
//   SIZE bar HEIGHT search HEIGHT field HEIGHT placeholder ALPHA offset Y
// With SCROLL_TO=Y it scrolls the list there first.
#import <UIKit/UIKit.h>

static void each(UIView *v, void (^f)(UIView *)) {
    f(v);
    for (UIView *sub in v.subviews) each(sub, f);
}
static void withSearch(void (^f)(UINavigationBar *, UISearchBar *, UIScrollView *)) {
    for (UIWindowScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in scene.windows) each(window, ^(UIView *v) {
            UINavigationController *nav = [v isKindOfClass:UINavigationBar.class] ? (id)((UINavigationBar *)v).delegate : nil;
            if (![nav isKindOfClass:UINavigationController.class]) return;
            UIViewController *page = nav.topViewController;
            UISearchBar *search = page.navigationItem.searchController.searchBar;
            if (search) f((UINavigationBar *)v, search, [page contentScrollViewForEdge:NSDirectionalRectEdgeTop]);
        });
    }
}
static void measure(void) {
    NSString *size = UIApplication.sharedApplication.preferredContentSizeCategory;
    withSearch(^(UINavigationBar *bar, UISearchBar *search, UIScrollView *list) {
        __block CGFloat placeholder = 0.0;
        each(search.searchTextField, ^(UIView *v) { if ([v isKindOfClass:UILabel.class]) placeholder = v.alpha; });
        fprintf(stderr, "MEASURED %s bar %.0f search %.0f field %.0f placeholder %.1f offset %.0f\n", size.UTF8String, bar.bounds.size.height,
                search.bounds.size.height, search.searchTextField.bounds.size.height, placeholder, list.contentOffset.y);
    });
}
static void after(double s, dispatch_block_t b) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(s * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
}
__attribute__((constructor)) static void load(void) {
    const char *to = getenv("SCROLL_TO");
    double y = to ? atof(to) : 0.0;
    after(2.0, ^{
        if (y > 0.0) withSearch(^(UINavigationBar *bar, UISearchBar *search, UIScrollView *list) {
            (void)bar; (void)search;
            [list setContentOffset:CGPointMake(0.0, y) animated:YES];
        });
        after(1.0, ^{ measure(); });
    });
    [NSNotificationCenter.defaultCenter addObserverForName:UIContentSizeCategoryDidChangeNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *n) { (void)n; after(1.0, ^{ measure(); }); }];
}
