// Linked into the iPhone host of an app that lib-catalyst.sh builds for this Mac, by `bk preview --ios` and `bk look ios
// --catalyst`. Puts the app's window through poses and writes a picture of each at two pixels to a point: BloodKit's own
// drawing, UIKit's bars and controls, and the glass, as they lie over each other. Needs no simulator and no permission. The
// window stays behind the others.
//
// BK_LOOK_DIR=DIR       where the pictures go, as <name>.png
// BK_LOOK_POSES="NAME:light|dark:WxH:default|largest ..."
//
// This is UIKit on the Mac: it has no status bar and no home indicator, the bars are a little different, and a Mac has no text
// sizes, so `largest` gives BloodKit the fonts of the largest one, and the bars and buttons of UIKit stay small. The simulator
// has the last word.
#import <UIKit/UIKit.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <objc/runtime.h>

static BOOL g_largest = NO;
static double g_drawn = 0; // when the app asked for a drawable last
static const double QUIET = 0.15;

static void stop(int code, NSString *why) {
    if (why) fprintf(stderr, "bk look: %s\n", why.UTF8String);
    fflush(NULL);
    _exit(code);
}
static void onMain(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }
static void rest(double s) { usleep((useconds_t)(s * 1e6)); }

@implementation UIFont (BKLook)
+ (UIFont *)bkLook_preferredFontForTextStyle:(UIFontTextStyle)style {
    UIFont *font = [self bkLook_preferredFontForTextStyle:style];
    if (!g_largest) return font;
    // Apple's Human Interface Guidelines, Typography, AX5. The Mac gives the same font for every text size.
    NSDictionary<UIFontTextStyle, NSNumber *> *points = @{
        UIFontTextStyleLargeTitle: @60, UIFontTextStyleTitle1: @58, UIFontTextStyleTitle2: @56, UIFontTextStyleTitle3: @55,
        UIFontTextStyleHeadline: @53, UIFontTextStyleBody: @53, UIFontTextStyleCallout: @51, UIFontTextStyleSubheadline: @49,
        UIFontTextStyleFootnote: @44, UIFontTextStyleCaption1: @43, UIFontTextStyleCaption2: @40 };
    return points[style] ? [font fontWithSize:points[style].doubleValue] : font;
}
@end

static char kFrame, kCopy;
@implementation CAMetalLayer (BKLook)
- (void)bkLook_setFramebufferOnly:(BOOL)on { (void)on; [self bkLook_setFramebufferOnly:NO]; } // so that it can be read
- (id<CAMetalDrawable>)bkLook_nextDrawable {
    g_drawn = CACurrentMediaTime();
    id<CAMetalDrawable> drawable = [self bkLook_nextDrawable];
    objc_setAssociatedObject(self, &kFrame, drawable.texture, OBJC_ASSOCIATION_RETAIN);
    return drawable;
}
@end

/// The last frame of a layer of BloodKit's.
static CGImageRef frameOf(CAMetalLayer *layer) CF_RETURNS_RETAINED {
    static id<MTLCommandQueue> queue;
    id<MTLTexture> t = objc_getAssociatedObject(layer, &kFrame);
    if (!t || t.pixelFormat != MTLPixelFormatBGRA8Unorm) return NULL;
    if (!queue) queue = [t.device newCommandQueue];
    NSUInteger stride = t.width * 4;
    id<MTLBuffer> bytes = [t.device newBufferWithLength:stride * t.height options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> work = [queue commandBuffer];
    id<MTLBlitCommandEncoder> copy = [work blitCommandEncoder];
    [copy copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(t.width, t.height, 1)
                 toBuffer:bytes destinationOffset:0 destinationBytesPerRow:stride destinationBytesPerImage:stride * t.height];
    [copy endEncoding];
    [work commit];
    [work waitUntilCompleted];
    CGDataProviderRef data = CGDataProviderCreateWithCFData((__bridge CFDataRef)[NSData dataWithBytes:bytes.contents length:stride * t.height]);
    CGColorSpaceRef space = layer.colorspace ? CGColorSpaceRetain(layer.colorspace) : CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef image = CGImageCreate(t.width, t.height, 8, 32, stride, space, kCGBitmapByteOrder32Little | (uint32_t)(layer.opaque ? kCGImageAlphaNoneSkipFirst : kCGImageAlphaPremultipliedFirst),
                                     data, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(data);
    return image;
}

/// Puts the last frame of each layer of BloodKit's over it as plain contents. A window that is behind others shows a drawable
/// late or never, and the picture would have the one before it.
static void layFrames(CALayer *layer) {
    if (layer.hidden) return;
    for (CALayer *inner in layer.sublayers.copy) layFrames(inner);
    if (![layer isKindOfClass:CAMetalLayer.class]) return;
    CGImageRef image = frameOf((CAMetalLayer *)layer);
    if (!image) return;
    CALayer *copy = objc_getAssociatedObject(layer, &kCopy);
    if (!copy) {
        copy = [CALayer layer];
        objc_setAssociatedObject(layer, &kCopy, copy, OBJC_ASSOCIATION_RETAIN);
    }
    if (copy.superlayer != layer || layer.sublayers.firstObject != copy) [layer insertSublayer:copy atIndex:0];
    copy.frame = layer.bounds;
    copy.contents = CFBridgingRelease(image);
}

/// UIKit on the Mac takes a sheet out of the app's window and gives it one of AppKit's. On an iPhone it stays in.
static BOOL never(id self, SEL _cmd) { (void)self; (void)_cmd; return NO; }
static void keepSheetsInside(void) {
    SEL separate = NSSelectorFromString(@"_canPresentInSeparateScene");
    for (Class cls in @[UIPresentationController.class, UISheetPresentationController.class]) {
        Method m = class_getInstanceMethod(cls, separate);
        if (m) class_replaceMethod(cls, separate, (IMP)never, method_getTypeEncoding(m));
    }
}

static UIWindow *appWindow(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) if (w.rootViewController && !w.hidden) return w;
    }
    return nil;
}

/// What is in the window, from the corner to `size`. Asking the window server for it gives an empty page.
static CGImageRef picture(UIWindow *w, CGSize size) CF_RETURNS_RETAINED {
    [CATransaction begin];
    CATransaction.disableActions = YES;
    layFrames(w.layer);
    [CATransaction commit];
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat new];
    format.scale = 2.0;
    format.opaque = YES;
    format.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    __block BOOL ok = NO;
    UIImage *image = [[[UIGraphicsImageRenderer alloc] initWithSize:size format:format] imageWithActions:^(UIGraphicsImageRendererContext *c) {
        (void)c;
        ok = [w drawViewHierarchyInRect:w.bounds afterScreenUpdates:YES];
    }];
    return ok ? CGImageRetain(image.CGImage) : NULL;
}

/// Whether a sheet is on its way in or out.
static BOOL sliding(UIWindow *w) {
    for (UIViewController *v = w.rootViewController.presentedViewController; v; v = v.presentedViewController) if (v.beingPresented || v.beingDismissed) return YES;
    return NO;
}

static BOOL same(CGImageRef a, CGImageRef b) {
    if (!a || !b || CGImageGetWidth(a) != CGImageGetWidth(b) || CGImageGetHeight(a) != CGImageGetHeight(b)) return NO;
    NSData *x = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(a))), *y = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(b)));
    return [x isEqual:y];
}

static void save(CGImageRef image, NSString *path) {
    CGImageDestinationRef file = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], CFSTR("public.png"), 1, NULL);
    if (file) CGImageDestinationAddImage(file, image, NULL);
    if (!file || !CGImageDestinationFinalize(file)) stop(3, [@"cannot write " stringByAppendingString:path]);
    CFRelease(file);
}

static void look(void) {
    const char *dir = getenv("BK_LOOK_DIR"), *poses = getenv("BK_LOOK_POSES");
    if (!dir || !poses) stop(3, @"BK_LOOK_DIR and BK_LOOK_POSES are missing.");
    __block UIWindow *win = nil;
    for (int i = 0; i < 400 && !win; i++) {
        onMain(^{ win = appWindow(); });
        if (!win) rest(0.025);
    }
    if (!win) stop(3, @"the app showed no window in 10 seconds.");
    onMain(^{
        [UIView setAnimationsEnabled:NO];
        // The Mac pointer can highlight a choice in the iPhone gallery.
        if (getenv("GALLERY_PICTURES")) win.userInteractionEnabled = NO;
    });

    for (NSString *pose in [@(poses) componentsSeparatedByString:@" "]) {
        NSArray<NSString *> *part = [pose componentsSeparatedByString:@":"], *size = part.count == 4 ? [part[2] componentsSeparatedByString:@"x"] : nil;
        if (size.count != 2) stop(3, [@"a pose is NAME:light|dark:WxH:default|largest, not " stringByAppendingString:pose]);
        CGSize want = CGSizeMake(size[0].doubleValue, size[1].doubleValue);
        __block double before = 0;
        onMain(^{
            before = CACurrentMediaTime();
            win.windowScene.titlebar.titleVisibility = UITitlebarTitleVisibilityHidden;
            win.windowScene.titlebar.toolbar = nil;
            UISceneSizeRestrictions *r = win.windowScene.sizeRestrictions;
            r.minimumSize = r.maximumSize = want;
            win.overrideUserInterfaceStyle = [part[1] isEqual:@"dark"] ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight;
            BOOL largest = [part[3] isEqual:@"largest"];
            if (largest != g_largest) {
                g_largest = largest;
                win.traitOverrides.preferredContentSizeCategory = largest ? UIContentSizeCategoryAccessibilityExtraExtraExtraLarge : UIContentSizeCategoryLarge;
                [NSNotificationCenter.defaultCenter postNotificationName:UIContentSizeCategoryDidChangeNotification object:UIApplication.sharedApplication];
            }
        });
        // Done when the window has its size, a frame of this pose has come and no other one follows, and two pictures are the
        // same. An app whose page needs no new frame for a pose gets a second to show that.
        __block CGImageRef last = NULL;
        __block BOOL still = NO;
        double most = 6.0;
        while (!still && CACurrentMediaTime() - before < most) {
            rest(1.0 / 60.0);
            onMain(^{
                double now = CACurrentMediaTime();
                CGSize is = win.bounds.size;
                if (fabs(is.width - want.width) > 1.0 || fabs(is.height - want.height) > 1.0) return;
                if ((g_drawn < before && now - before < 1.0) || now - g_drawn < QUIET || sliding(win)) return;
                CGImageRef next = picture(win, want);
                if (!next) return;
                still = same(last, next);
                if (last) CGImageRelease(last);
                last = next;
            });
        }
        if (!last) stop(3, [NSString stringWithFormat:@"%@: no picture could be taken: the window is %.0f x %.0f.", part[0], win.bounds.size.width, win.bounds.size.height]);
        if (!still) fprintf(stderr, "bk look: %s: the picture is still moving, so this is one moment of it.\n", part[0].UTF8String);
        save(last, [NSString stringWithFormat:@"%s/%@.png", dir, part[0]]);
        CGImageRelease(last);
        printf("%s %.0fx%.0f\n", part[0].UTF8String, want.width, want.height);
    }
    stop(0, nil);
}

static void swap(Class cls, SEL a, SEL b) { method_exchangeImplementations(class_getInstanceMethod(cls, a), class_getInstanceMethod(cls, b)); }

__attribute__((constructor)) static void start(void) {
    swap(object_getClass(UIFont.class), @selector(preferredFontForTextStyle:), @selector(bkLook_preferredFontForTextStyle:));
    swap(CAMetalLayer.class, @selector(nextDrawable), @selector(bkLook_nextDrawable));
    swap(CAMetalLayer.class, @selector(setFramebufferOnly:), @selector(bkLook_setFramebufferOnly:));
    keepSheetsInside();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ look(); });
}
