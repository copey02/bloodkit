// Only for the short-lived gallery and recorder fixture. No Dock entry while
// the captures run, including when several copies start at once.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>

__attribute__((constructor)) static void prepareCapture(void) {
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserverForName:NSApplicationWillFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        (void)n;
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    }];
    [nc addObserverForName:NSWindowDidUpdateNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        NSWindow *window = n.object;
        // A preview behind the user's work must never take a click.
        if (!window.ignoresMouseEvents) window.ignoresMouseEvents = YES;
        CALayer *layer = window.contentView.layer;
        if (!layer || [layer animationForKey:@"bkCapture"]) return;
        // macOS 27 can flatten an idle window between captures. Even with no
        // drawing, this changes corner coverage and colour rounding. Keep it
        // composited by adding zero to the layer's opacity throughout the shot.
        CABasicAnimation *hold = [CABasicAnimation animationWithKeyPath:@"opacity"];
        hold.additive = YES;
        hold.fromValue = hold.toValue = @0;
        hold.duration = 1;
        hold.repeatCount = HUGE_VALF;
        [layer addAnimation:hold forKey:@"bkCapture"];
    }];
}
