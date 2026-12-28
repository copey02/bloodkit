#!/usr/bin/env bash
# Read the events emitted by real hosted controls without opening a window.
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(mktemp -d /tmp/bk_controls.XXXXXX)"
trap 'rm -rf "$dir"' EXIT
cat > "$dir/test.m" <<'OBJC'
#include <assert.h>
#include <TargetConditionals.h>
#include <sys/stat.h>
#if TARGET_OS_MACCATALYST
#define BK_IOS_NO_MAIN
#import "ios/bloodkit_uikit.m"
uint64_t bk_ios_app_open(uint64_t) { abort(); }
uint32_t bk_ios_app_tick(uint64_t, uint64_t, double) { abort(); }
void bk_ios_app_close(uint64_t) { abort(); }

typedef BKIOSCanvasView Canvas;
static void emit(Canvas *canvas, uint32_t kind, double value) {
    BKIOSHostedControlEntry *entry = [BKIOSHostedControlEntry new];
    entry.kind = kind;
    entry.controlId = 42;
    UIControl<BKIOSHostedControlProtocol> *ctrl = [canvas dequeueHostedControlOfKind:kind];
    ctrl.bkControlId = entry.controlId;
    entry.controlView = ctrl;
    [canvas setValue:[@{@42: entry} mutableCopy] forKey:@"hostedControls"];
    NSArray *options = @[@"Zero", @"One", @"Two"];
    if (kind == BK_NCTL_KIND_MENU_BUTTON) {
        BKIOSHostedMenuButton *button = (id)ctrl;
        entry.menuOptions = options;
        [canvas configureHostedMenuButton:button entry:entry options:options selectedIdx:0 tintCol:nil];
        [button sendAction:(UIAction *)button.menu.children[(NSUInteger)value]];
    } else {
        if (kind == BK_NCTL_KIND_SWITCH) {
            ((UISwitch *)ctrl).on = value != 0;
        } else if (kind == BK_NCTL_KIND_SEGMENTED) {
            UISegmentedControl *seg = (id)ctrl;
            for (NSString *title in options) [seg insertSegmentWithTitle:title atIndex:seg.numberOfSegments animated:NO];
            seg.selectedSegmentIndex = (NSInteger)value;
        } else if (kind == BK_NCTL_KIND_STEPPER) {
            ((UIStepper *)ctrl).maximumValue = 1e9;
            ((UIStepper *)ctrl).stepValue = 0.25;
            ((UIStepper *)ctrl).value = value;
        } else if (kind == BK_NCTL_KIND_COLOR_WELL) {
            ((UIColorWell *)ctrl).selectedColor = bk_unpack_uicolor((uint32_t)value);
        } else if (kind == BK_NCTL_KIND_DATE_PICKER) {
            ((UIDatePicker *)ctrl).date = [NSDate dateWithTimeIntervalSince1970:value];
        }
        [canvas onHostedControlValueChanged:ctrl];
    }
    // The user may change the control again before the event is polled.
    if (kind == BK_NCTL_KIND_SWITCH) ((UISwitch *)ctrl).on = NO;
}
#else
#import "mac/bloodkit_appkit.m"
typedef BKCanvasView Canvas;
static void emit(Canvas *canvas, uint32_t kind, double value) {
    BKMacHostedControlEntry *entry = [BKMacHostedControlEntry new];
    entry.kind = kind;
    entry.controlId = 42;
    NSArray *options = @[@"Zero", @"One", @"Two"];
    if (kind == BK_NCTL_KIND_SWITCH) {
        NSSwitch *sw = [NSSwitch new];
        sw.state = value ? NSControlStateValueOn : NSControlStateValueOff;
        entry.control = sw;
    } else if (kind == BK_NCTL_KIND_SEGMENTED) {
        NSSegmentedControl *seg = [NSSegmentedControl segmentedControlWithLabels:options
            trackingMode:NSSegmentSwitchTrackingSelectOne target:nil action:NULL];
        seg.selectedSegment = (NSInteger)value;
        entry.control = seg;
    } else if (kind == BK_NCTL_KIND_MENU_BUTTON) {
        NSPopUpButton *popup = [NSPopUpButton new];
        [popup addItemsWithTitles:options];
        [popup selectItemAtIndex:(NSInteger)value];
        entry.control = popup;
    } else if (kind == BK_NCTL_KIND_STEPPER) {
        NSStepper *step = [NSStepper new];
        step.maxValue = 1e9;
        step.increment = 0.25;
        step.doubleValue = value;
        entry.control = step;
    } else if (kind == BK_NCTL_KIND_COLOR_WELL) {
        NSColorWell *well = [NSColorWell new];
        well.color = bk_unpack_nscolor((uint32_t)value);
        entry.control = well;
    } else if (kind == BK_NCTL_KIND_DATE_PICKER) {
        NSDatePicker *picker = [NSDatePicker new];
        picker.dateValue = [NSDate dateWithTimeIntervalSince1970:value];
        entry.control = picker;
    }
    [canvas setValue:[@{@42: entry} mutableCopy] forKey:@"hostedControls"];
    [canvas onHostedControlAction:entry.control];
    if (kind == BK_NCTL_KIND_SWITCH) ((NSSwitch *)entry.control).state = NSControlStateValueOff;
}
#endif

static BkEvent change(Canvas *canvas, uint32_t kind, double value) {
    emit(canvas, kind, value);
    BkEvent ev;
    do {
        assert(bk_poll_events(canvas.bkHandle, &ev, 1, 0) == 1);
    } while (ev.kind == BK_EV_WAKE || ev.kind == BK_EV_FRAME_TICK);
    assert(ev.kind == BK_EV_NATIVE_CONTROL_CHANGED && ev.a == 42 && ev.b == kind && ev.d == 7);
    assert(ev.x == (float)value);
    assert(ev.y == 0 && ev.mods == 0 && ev.timestamp_s > 0);
    return ev;
}

static void syncSwitch(Canvas *canvas, uint32_t flags) {
    BkNativeControl control = {.control_id = 77, .kind = BK_NCTL_KIND_SWITCH, .flags = flags,
        .x = 8, .y = 8, .w = 60, .h = 32, .clip_w = 300, .clip_h = 200};
    [canvas syncNativeControls:&control count:1 occluders:NULL occluderCount:0 strings:NULL stringsLen:0];
}

#if TARGET_OS_MACCATALYST
typedef BKIOSHostedControlEntry Entry;
static BOOL checked(Entry *e) { return ((UISwitch *)e.controlView).isOn; }
static void flip(Canvas *canvas, Entry *e) {
    ((UISwitch *)e.controlView).on = !checked(e);
    [canvas onHostedControlValueChanged:e.controlView];
}
#else
typedef BKMacHostedControlEntry Entry;
static BOOL checked(Entry *e) { return ((NSSwitch *)e.control).state == NSControlStateValueOn; }
static void flip(Canvas *canvas, Entry *e) {
    ((NSSwitch *)e.control).state = checked(e) ? NSControlStateValueOff : NSControlStateValueOn;
    [canvas onHostedControlAction:e.control];
}
#endif

static BkEvent drainChange(Canvas *canvas, uint32_t control, uint32_t kind) {
    BkEvent ev, change = {0};
    unsigned changes = 0;
    while (bk_poll_events(canvas.bkHandle, &ev, 1, 0)) {
        if (ev.kind != BK_EV_NATIVE_CONTROL_CHANGED) continue;
        assert(ev.a == control && ev.b == kind && ev.d == canvas.bkSurfaceId);
        change = ev;
        ++changes;
    }
    assert(changes == 1);
    return change;
}

static void delivery(BkWindowSlot *slot) {
    Canvas *canvas = [[Canvas alloc] initWithFrame:CGRectMake(0, 0, 300, 200) handle:slot->handle];
    canvas.bkSurfaceId = 7;
    const uint32_t events = BK_NCTL_EVENT_DRIVEN;
#if TARGET_OS_MACCATALYST
    // VoiceOver activates the drawn button through its accessibility
    // element, without an intervening pointer event to supply the owner.
    BKIOSA11yElement *button = [[BKIOSA11yElement alloc] initWithAccessibilityContainer:canvas];
    button.bkOwner = canvas;
    button.bkNodeId = 93;
    assert([button accessibilityActivate]);
    BkEvent action = {0};
    assert(bk_poll_events(slot->handle, &action, 1, 0) == 1);
    assert(action.kind == BK_EV_AX_PRESS && action.a == 93 && action.d == canvas.bkSurfaceId);
#endif
    syncSwitch(canvas, events);
    Entry *entry = [canvas valueForKey:@"hostedControls"][@77];
    assert(entry && !checked(entry));

    // Change -> Confirm -> reset to the previous model value in the same frame.
    flip(canvas, entry);
    assert(drainChange(canvas, 77, BK_NCTL_KIND_SWITCH).c == 1);
    double value = 0;
    assert([canvas pollNativeControl:77 outValue:&value] == BK_NCTL_POLL_ACTIVE);
    syncSwitch(canvas, events);
    assert(!checked(entry));
    assert([canvas pollNativeControl:77 outValue:&value] == BK_NCTL_POLL_ACTIVE && value == 0);
    syncSwitch(canvas, events);
    assert(!checked(entry));

    // A newer edit, even to the same value, must survive the 64-event poll
    // boundary and then a render before its queued Blood pass.
    flip(canvas, entry);
    for (int i = 0; i < 64; ++i) bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_NET_DONE});
    flip(canvas, entry);
    flip(canvas, entry);
    BkEvent batch[64];
    assert(bk_poll_events(slot->handle, batch, 64, 0) == 64);
    assert(batch[0].kind == BK_EV_NATIVE_CONTROL_CHANGED && batch[0].c == 1);
    syncSwitch(canvas, events);
    assert(checked(entry));
    int i = 0;
    BkEvent ev;
    while (bk_poll_events(slot->handle, &ev, 1, 0)) {
        if (ev.kind == BK_EV_NATIVE_CONTROL_CHANGED) { assert(ev.c == (uint32_t)i); ++i; }
    }
    assert(i == 2);
    syncSwitch(canvas, events | BK_NCTL_DEFER_VALUE);
    assert(checked(entry));
    entry.isTracking = YES;
    syncSwitch(canvas, events);
    assert(checked(entry));
    entry.isTracking = NO;
    bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_NATIVE_CONTROL_CHANGED, .a = 77,
        .b = BK_NCTL_KIND_SWITCH, .d = 8, .c = 1});
    syncSwitch(canvas, events);
    assert(!checked(entry));
    assert(bk_poll_events(slot->handle, &ev, 1, 0) == 1 && ev.d == 8);

    // Low-level callers still get an independent, one-shot change from poll.
    syncSwitch(canvas, 0);
    flip(canvas, entry);
    assert(drainChange(canvas, 77, BK_NCTL_KIND_SWITCH).c == 1);
    assert([canvas pollNativeControl:77 outValue:&value] == (BK_NCTL_POLL_ACTIVE | BK_NCTL_POLL_CHANGED));
    assert(value == 1);
    assert([canvas pollNativeControl:77 outValue:&value] == BK_NCTL_POLL_ACTIVE);

    // Check the actual thumb as well as the value returned to Blood.
    // Reset a tiny change both on delivery and on the next frame.
    BkNativeControl level = {.control_id = 87, .kind = BK_NCTL_KIND_SLIDER, .flags = events,
        .w = 120, .h = 32, .clip_w = 300, .clip_h = 200, .max_val = 1, .value = 0.5};
    [canvas syncNativeControls:&level count:1 occluders:NULL occluderCount:0 strings:NULL stringsLen:0];
    Entry *volume = [canvas valueForKey:@"hostedControls"][@87];
    assert(volume);
    for (int later = 0; later <= 1; ++later) {
#if TARGET_OS_MACCATALYST
        UISlider *slider = (id)volume.controlView;
        [canvas onHostedControlTouchDown:volume.controlView];
        slider.value = 0.5002f;
        [canvas onHostedControlValueChanged:volume.controlView];
#else
        NSSlider *slider = (id)volume.control;
        ((BKMacFormSlider *)slider).trackingMouse = YES;
        slider.doubleValue = 0.50005;
        [canvas onHostedControlAction:slider];
#endif
        ev = drainChange(canvas, 87, BK_NCTL_KIND_SLIDER);
        assert(ev.x > 0.5f && ev.c == 0);
        float last = ev.x;
#if TARGET_OS_MACCATALYST
        [canvas onHostedControlTouchEnd:volume.controlView];
        [canvas onHostedControlValueChanged:volume.controlView]; // UIKit's trailing repeat
#else
        assert([slider isKindOfClass:BKMacFormSlider.class]);
        ((BKMacFormSlider *)slider).trackingMouse = NO;
        [canvas onHostedControlAction:slider];
#endif
        ev = drainChange(canvas, 87, BK_NCTL_KIND_SLIDER);
        assert(ev.c == 1 && ev.x == last);
        if (later) {
            level.value = ev.x;
            [canvas syncNativeControls:&level count:1 occluders:NULL occluderCount:0 strings:NULL stringsLen:0];
            level.value = 0.5;
        }
        [canvas syncNativeControls:&level count:1 occluders:NULL occluderCount:0 strings:NULL stringsLen:0];
#if TARGET_OS_MACCATALYST
        assert(slider.value == level.value);
#else
        assert(slider.doubleValue == level.value);
#endif
        assert([canvas pollNativeControl:87 outValue:&value] == BK_NCTL_POLL_ACTIVE && value == level.value);
    }

#if TARGET_OS_MACCATALYST
    // A non-touch edit has no subsequent touch-up action.
    ((UISlider *)volume.controlView).value = 0.6f;
    [canvas onHostedControlValueChanged:volume.controlView];
#else
    [volume.control accessibilityPerformIncrement];
#endif
    ev = drainChange(canvas, 87, BK_NCTL_KIND_SLIDER);
    assert(ev.c == 1 && ev.x > 0.5f);

#if !TARGET_OS_MACCATALYST
    // The same ID can go from a polled slider to a bound one and back. Only the bound class reports releases.
    level.control_id = 89;
    for (int pass = 0; pass < 4; ++pass) {
        BOOL bound = pass % 2 != 0;
        level.flags = bound ? events : 0;
        level.value = 0.25 * pass;
        [canvas syncNativeControls:&level count:1 occluders:NULL occluderCount:0 strings:NULL stringsLen:0];
        Entry *swapped = [canvas valueForKey:@"hostedControls"][@89];
        assert([swapped.control isKindOfClass:BKMacFormSlider.class] == bound);
        assert(((NSSlider *)swapped.control).doubleValue == level.value);
        [canvas syncNativeControls:&level count:1 occluders:NULL occluderCount:0 strings:NULL stringsLen:0];
        assert([canvas valueForKey:@"hostedControls"][@89] == swapped); // Kept while nothing changes
        if (!bound) continue;
        [canvas onHostedControlAction:swapped.control];
        assert(drainChange(canvas, 89, BK_NCTL_KIND_SLIDER).c == 1);
    }
#endif

    // Confirm can arrive a frame later. Even a very small step must
    // then reset to the model before the user makes the next increment.
    BkNativeControl step = {.control_id = 88, .kind = BK_NCTL_KIND_STEPPER, .flags = events,
        .w = 120, .h = 32, .clip_w = 300, .clip_h = 200, .max_val = 1, .step_val = 0.00005};
    [canvas syncNativeControls:&step count:1 occluders:NULL occluderCount:0 strings:NULL stringsLen:0];
    Entry *num = [canvas valueForKey:@"hostedControls"][@88];
    assert(num);
#if TARGET_OS_MACCATALYST
    UIStepper *stepper = (id)num.controlView;
    assert(stepper.stepValue == step.step_val);
    stepper.value += stepper.stepValue;
    [canvas onHostedControlValueChanged:num.controlView];
#else
    NSStepper *stepper = (id)num.control;
    assert(stepper.increment == step.step_val);
    stepper.doubleValue += stepper.increment;
    [canvas onHostedControlAction:stepper];
#endif
    ev = drainChange(canvas, 88, BK_NCTL_KIND_STEPPER);
    step.value = (double)ev.x + (double)ev.dx + (double)ev.dy;
    assert(step.value == step.step_val);
    [canvas syncNativeControls:&step count:1 occluders:NULL occluderCount:0 strings:NULL stringsLen:0];
    step.value = 0;
    [canvas syncNativeControls:&step count:1 occluders:NULL occluderCount:0 strings:NULL stringsLen:0];
#if TARGET_OS_MACCATALYST
    assert(stepper.value == 0);
#else
    assert(stepper.doubleValue == 0);
#endif
    // Reusing the control must not round two distinct steps to one style.
    const double increments[] = {0.000025, 0.000001, 0.0000005, 0, -1, INFINITY, NAN};
    for (size_t i = 0; i < sizeof increments / sizeof *increments; ++i) {
        step.step_val = increments[i];
        double expected = i < 3 ? increments[i] : 1.0;
        [canvas syncNativeControls:&step count:1 occluders:NULL occluderCount:0 strings:NULL stringsLen:0];
#if TARGET_OS_MACCATALYST
        assert(stepper.stepValue == expected);
#else
        assert(stepper.increment == expected);
#endif
    }
}

static BOOL isExcluded(NSURL *url) {
    NSNumber *excluded = nil;
    // A new URL, because each one caches the values it has read.
    assert([[NSURL fileURLWithPath:url.path] getResourceValue:&excluded forKey:NSURLIsExcludedFromBackupKey error:nil]);
    return excluded.boolValue;
}

static uint32_t exclude(NSString *path) {
    return bk_exclude_from_backup((const uint8_t *)path.UTF8String, strlen(path.UTF8String));
}

/// Real files and directories in `dir` are excluded. Links and special files are refused and their targets kept.
/// `prefix` is what goes before a name: nothing for app storage, or the path of `dir`.
static void backupLinks(NSURL *dir, NSString *prefix) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *outside = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
    assert([fm createDirectoryAtURL:outside withIntermediateDirectories:NO attributes:nil error:nil]);
    NSURL *target = [outside URLByAppendingPathComponent:@"target.json"];
    assert([fm createFileAtPath:target.path contents:nil attributes:nil]);
    NSURL *link = [dir URLByAppendingPathComponent:@"episode.json"];
    for (NSURL *to in @[target, outside]) {
        assert([fm createSymbolicLinkAtURL:link withDestinationURL:to error:nil]);
        assert(!exclude([prefix stringByAppendingString:@"episode.json"]));
        assert(!exclude([prefix stringByAppendingString:@"episode.json/"]));
        assert(!isExcluded(to));
        assert([fm removeItemAtURL:link error:nil]);
    }
    assert(mkfifo(link.fileSystemRepresentation, 0600) == 0);
    assert(!exclude([prefix stringByAppendingString:@"episode.json"]));
    assert([fm removeItemAtURL:link error:nil]);

    assert([fm createFileAtPath:link.path contents:nil attributes:nil]);
    assert(exclude([prefix stringByAppendingString:@"episode.json"]) == 1 && isExcluded(link));
    NSURL *folder = [dir URLByAppendingPathComponent:@"episodes"];
    assert([fm createDirectoryAtURL:folder withIntermediateDirectories:NO attributes:nil error:nil]);
    assert(exclude([prefix stringByAppendingString:@"episodes"]) == 1 && isExcluded(folder));
    assert([fm removeItemAtURL:link error:nil]);
    assert([fm removeItemAtURL:folder error:nil]);
    assert([fm removeItemAtURL:outside error:nil]);
}

int main(void) {
    @autoreleasepool {
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        const uint8_t *bytes = (const uint8_t *)path.UTF8String;
        size_t len = strlen((const char *)bytes);
        assert(!bk_exclude_from_backup(bytes, len));
        assert([[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil]);
        assert(bk_exclude_from_backup(bytes, len));
        NSNumber *excluded = nil;
        assert([[NSURL fileURLWithPath:path] getResourceValue:&excluded forKey:NSURLIsExcludedFromBackupKey error:nil]);
        assert(excluded.boolValue);
        assert([[NSFileManager defaultManager] removeItemAtPath:path error:nil]);
        NSURL *own = [NSURL fileURLWithPath:path];
        assert([[NSFileManager defaultManager] createDirectoryAtURL:own withIntermediateDirectories:NO attributes:nil error:nil]);
        backupLinks(own, [path stringByAppendingString:@"/"]);
        assert([[NSFileManager defaultManager] removeItemAtURL:own error:nil]);
        BkWindowSlot *slot = bk_slot_alloc();
        slot->is_headless = YES;
#if !TARGET_OS_MACCATALYST
        [NSApplication sharedApplication];
        // The command-line test has no bundle ID. Give it a private app data directory.
        NSString *sub = NSUUID.UUID.UUIDString;
        NSProcessInfo.processInfo.processName = sub;
        NSFileManager *fm = NSFileManager.defaultManager;
        NSURL *base = [fm URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
        NSURL *dir = [base URLByAppendingPathComponent:sub isDirectory:YES];
        NSURL *file = [dir URLByAppendingPathComponent:@"episode.json"];
        const uint8_t name[] = "episode.json";
        assert(bk_app_data_write(name, sizeof name - 1, NULL, 0));
        assert(bk_exclude_from_backup(name, sizeof name - 1));
        excluded = nil;
        assert([file getResourceValue:&excluded forKey:NSURLIsExcludedFromBackupKey error:nil]);
        assert(excluded.boolValue);
        assert([fm removeItemAtURL:file error:nil]);
        backupLinks(dir, @"");
        assert([fm removeItemAtURL:dir error:nil]);
#endif
        delivery(slot);
        Canvas *canvas = [[Canvas alloc] initWithFrame:CGRectZero];
        canvas.bkHandle = slot->handle;
        canvas.bkSurfaceId = 7;
        assert(change(canvas, BK_NCTL_KIND_SWITCH, 1).c == 1);
        assert(change(canvas, BK_NCTL_KIND_SEGMENTED, 2).c == 2);
        assert(change(canvas, BK_NCTL_KIND_MENU_BUTTON, 2).c == 2);
#if TARGET_OS_MACCATALYST
        assert(change(canvas, BK_NCTL_KIND_STEPPER, 3).c == 3);
#endif
        BkEvent step = change(canvas, BK_NCTL_KIND_STEPPER, 16777217.25);
        assert((double)step.x + (double)step.dx + (double)step.dy == 16777217.25);
        assert(change(canvas, BK_NCTL_KIND_COLOR_WELL, 0x80123457u).c == 0x80123457u);
        assert(change(canvas, BK_NCTL_KIND_COLOR_WELL, 0).c == 0);
        const double dates[] = {1800000060.0, -86400.5, -100000000.25, 1800000064.123456};
        for (size_t i = 0; i < sizeof dates / sizeof *dates; ++i) {
            BkEvent ev = change(canvas, BK_NCTL_KIND_DATE_PICKER, dates[i]);
            assert((double)ev.x + (double)ev.dx + (double)ev.dy == dates[i]);
        }
        bk_window_destroy(slot->handle);
        puts(TARGET_OS_MACCATALYST ? "PASS control events on Catalyst" : "PASS control events on macOS");
    }
}
OBJC
sdk="$(xcrun --sdk macosx --show-sdk-path)"
flags=(-std=c23 -fobjc-arc -Wall -Wextra -Werror -Wno-c23-extensions -Ibloodkit/mac -Ibloodkit
       "$dir/test.m" bloodkit/mac/bloodkit_{metal,audio,net}.m)
for fw in Foundation Metal QuartzCore CoreText CoreGraphics CoreImage IOSurface AVFoundation AVFAudio \
          UniformTypeIdentifiers UserNotifications ImageIO CoreMedia CoreVideo Security LocalAuthentication; do
    flags+=(-framework "$fw")
done
xcrun --sdk macosx clang "${flags[@]}" -framework AppKit -o "$dir/mac"
"$dir/mac"
xcrun --sdk macosx clang "${flags[@]}" -target "$(uname -m)-apple-ios17.4-macabi" \
    -isystem "$sdk/System/iOSSupport/usr/include" -iframework "$sdk/System/iOSSupport/System/Library/Frameworks" \
    -L"$sdk/System/iOSSupport/usr/lib" -framework UIKit -o "$dir/catalyst"
"$dir/catalyst"
