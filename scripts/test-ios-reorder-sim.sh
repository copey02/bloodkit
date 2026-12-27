#!/usr/bin/env bash
set -euo pipefail

# Live iOS Simulator regression test for hosted native UICollectionView drag-to-reorder:
# 1. Normal mode: dragInteractionEnabled=YES, 0 grabbers (matches SwiftUI List + onMove)
# 2. Hold-menu coexistence: canvas yields to UICollectionViewDelegate, which returns real UIContextMenuConfiguration
# 3. Native drag session: itemsForBeginningDragSession returns UIDragItem + rounded preview;
#    dropSessionDidUpdate returns UIDropOperationMove + UICollectionViewDropIntentInsertAtDestinationIndexPath
# 4. Edit mode (BK_REORDER_ROW_EDIT_MODE): attaches real UICellAccessoryReorder grabbers, whose touch area grows with the
#    text, at the row's end whichever way it runs
# 5. VoiceOver accessibilityCustomActions: "Move Up" / "Move Down" emit BK_EV_ROW_REORDERED with the row's own section
# 6. A row held at the bottom edge scrolls the page, the section grows with the rows that come on screen, and the drop
#    lands on one that was not there at the lift

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
UDID="${1:-$(xcrun simctl list devices booted -j | python3 -c "import json,sys; d=json.load(sys.stdin)['devices']; print(next((x['udid'] for v in d.values() for x in v if x['state']=='Booted' and 'iPhone' in x['name']), ''))")}"
if [[ -z "$UDID" ]]; then
    echo "FAIL: no booted iPhone simulator found" >&2
    exit 1
fi

TMPW="$(mktemp -d /tmp/bk_ios_reorder_test.XXXXXX)"
trap 'rm -rf "$TMPW"' EXIT

APP="$TMPW/BKReorderTest.app"
mkdir -p "$APP"
cp "$ROOT/bloodkit/ios/shaders_iossim.metallib" "$APP/"

cat > "$APP/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>BKReorderTest</string>
<key>CFBundleIdentifier</key><string>dev.bloodkit.test.reorder</string>
<key>CFBundleName</key><string>BKReorderTest</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
<key>UILaunchScreen</key><dict/>
<key>UIApplicationSceneManifest</key><dict>
  <key>UIApplicationSupportsMultipleScenes</key><false/>
  <key>UISceneConfigurations</key><dict>
    <key>UIWindowSceneSessionRoleApplication</key><array><dict>
      <key>UISceneConfigurationName</key><string>Default Configuration</string>
      <key>UISceneDelegateClassName</key><string>BKIOSSceneDelegate</string>
    </dict></array>
  </dict>
</dict>
</dict></plist>
EOF

cat > "$TMPW/main.m" <<'EOF'
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <stdio.h>
#import <string.h>
#import "bloodkit/mac/bloodkit_abi.h"

@interface BKFakeDropSession : NSObject
@property (nonatomic, assign) CGPoint windowPt;
- (id)localDragSession;
@end
@implementation BKFakeDropSession
- (id)localDragSession { return self; }
- (CGPoint)locationInView:(UIView *)view { return [view convertPoint:self.windowPt fromView:nil]; }
@end

@interface BKFakeDropItem : NSObject
@property (nonatomic, strong) UIDragItem *dragItem;
@property (nonatomic, strong) NSIndexPath *sourceIndexPath;
@end
@implementation BKFakeDropItem
@end

@interface BKFakeDropCoordinator : NSObject
@property (nonatomic, strong) NSArray *items;
@property (nonatomic, strong) NSIndexPath *destinationIndexPath;
@property (nonatomic, strong) BKFakeDropSession *session;
- (id)dropItem:(UIDragItem *)item toItemAtIndexPath:(NSIndexPath *)ip;
@end
@implementation BKFakeDropCoordinator
- (id)dropItem:(UIDragItem *)item toItemAtIndexPath:(NSIndexPath *)ip { (void)item; (void)ip; return nil; }
@end

/// Whether the page may scroll with a finger that came down at `at`, a point of the window, and went 12 points up at once.
/// Asks what UIKit asks: it calls no `shouldReceiveTouch:` for a scroll view's own pan.
static CGPoint g_finger;
static CGPoint finger_at(id g, SEL s, UIView *v) { (void)g; (void)s; return [v convertPoint:CGPointMake(g_finger.x, g_finger.y - 12.0) fromView:nil]; }
static CGPoint finger_way(id g, SEL s, UIView *v) { (void)g; (void)s; (void)v; return CGPointMake(0.0, -12.0); }
static CGPoint finger_speed(id g, SEL s, UIView *v) { (void)g; (void)s; (void)v; return CGPointMake(0.0, -900.0); }
static BOOL page_takes(UIScrollView *page, CGPoint at) {
    g_finger = at;
    UIPanGestureRecognizer *pan = page.panGestureRecognizer;
    Class was = object_getClass(pan), fake = objc_getClass("BKFakePan");
    if (!fake) {
        fake = objc_allocateClassPair(was, "BKFakePan", 0);
        class_addMethod(fake, @selector(locationInView:), (IMP)finger_at, "{CGPoint=dd}@:@");
        class_addMethod(fake, @selector(translationInView:), (IMP)finger_way, "{CGPoint=dd}@:@");
        class_addMethod(fake, @selector(velocityInView:), (IMP)finger_speed, "{CGPoint=dd}@:@");
        objc_registerClassPair(fake);
    }
    object_setClass(pan, fake);
    BOOL takes = [(id<UIGestureRecognizerDelegate>)page gestureRecognizerShouldBegin:pan];
    object_setClass(pan, was);
    return takes;
}

static UIView *find_canvas(UIView *v) {
    if ([NSStringFromClass([v class]) isEqualToString:@"BKIOSCanvasView"]) return v;
    for (UIView *sub in v.subviews) {
        UIView *c = find_canvas(sub);
        if (c) return c;
    }
    return nil;
}

static UICollectionView *find_cv(UIView *v) {
    if ([v isKindOfClass:[UICollectionView class]]) return (UICollectionView *)v;
    for (UIView *sub in v.subviews) {
        UICollectionView *c = find_cv(sub);
        if (c) return c;
    }
    return nil;
}

static BOOL g_ran = NO;

static void sync_scene_total(uint64_t win, uint32_t reorderFlags, uint32_t totalRows) {
    BkFrameHeader hdr = {0};
    hdr.width_pt = 393.0f; hdr.height_pt = 852.0f;
    hdr.backing_scale = 3.0f;
    hdr.is_light_mode = 1.0f;
    bk_present_frame(win, &hdr, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0);

    BkNativeScrollRegion sr = {0};
    sr.scroll_id = 777u;
    sr.flags = 1u;
    sr.x = 0; sr.y = 0; sr.w = 393; sr.h = 852;
    sr.clip_w = 393; sr.clip_h = 852;
    sr.content_w = 393; sr.content_h = 2700;
    sr.nav_level = -1;
    bk_native_scroll_sync(win, &sr, 1, NULL, 0);

    // Context menu on row 1 (index 1)
    const char *mStr = "Play Next";
    BkContextMenuItem mi = {0};
    mi.item_id = 55u;
    mi.title_off = 0; mi.title_len = (uint32_t)strlen(mStr);
    BkContextMenuRegion reg = {0};
    reg.region_id = 88u;
    reg.item_off = 0; reg.item_count = 1;
    reg.x = 16; reg.y = 180; reg.w = 361; reg.h = 60;
    reg.clip_w = 393; reg.clip_h = 852;
    reg.corner_radius = 12;
    bk_context_menu_regions_sync(win, &reg, 1, &mi, 1, (const uint8_t *)mStr, strlen(mStr));

    BkNativeReorderRow rows[5];
    BkAxNode ax[5];
    char strBuf[256];
    uint32_t strOff = 0;
    for (uint32_t i = 0; i < 5; i++) {
        memset(&rows[i], 0, sizeof(rows[i]));
        rows[i].row_id = 1000u + i;
        rows[i].col_id_hash = 0x12345678u;
        rows[i].section_hash = 0x5EC70002u;
        rows[i].row_index = i;
        rows[i].total_rows = totalRows;
        rows[i].flags = reorderFlags;
        rows[i].z_index = 20;
        rows[i].x = 16; rows[i].y = 120 + (float)i * 60.0f; rows[i].w = 361; rows[i].h = 60;
        rows[i].clip_w = 393; rows[i].clip_h = 852;

        memset(&ax[i], 0, sizeof(ax[i]));
        int n = snprintf(strBuf + strOff, sizeof(strBuf) - strOff, "Row %u", i);
        ax[i].id = 1000u + i;
        ax[i].role = 15u;
        ax[i].z_index = 20;
        ax[i].x = 16; ax[i].y = 120 + (float)i * 60.0f; ax[i].w = 361; ax[i].h = 60;
        ax[i].label_off = strOff; ax[i].label_len = (uint32_t)n;
        strOff += (uint32_t)n;
    }
    bk_set_a11y_nodes(win, ax, 5, (const uint8_t *)strBuf, strOff);
    bk_native_reorder_sync(win, rows, 5);
}

static void sync_scene(uint64_t win, uint32_t reorderFlags) {
    sync_scene_total(win, reorderFlags, 40u);
}

uint64_t bk_ios_app_open(uint64_t win_handle) { return win_handle; }

uint32_t bk_ios_app_tick(uint64_t app_handle, uint64_t win_handle, double now_s) {
    (void)app_handle; (void)now_s;
    if (g_ran) return 0u;
    g_ran = YES;

    sync_scene(win_handle, BK_REORDER_ROW_LIGHT_MODE);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIWindow *w = nil;
        for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
            if ([sc isKindOfClass:[UIWindowScene class]]) {
                w = ((UIWindowScene *)sc).windows.firstObject;
                if (w) break;
            }
        }
        UICollectionView *cv = find_cv(w);
        if (!cv || !cv.dragInteractionEnabled || !cv.dragDelegate || !cv.dropDelegate) {
            fprintf(stderr, "FAIL: UICollectionView drag host not configured (cv=%p drag=%d)\n", cv, (int)cv.dragInteractionEnabled);
            fflush(stderr); _exit(2);
        }

        // Trigger lazy layout via hitTest (just like a finger touching row 1)
        CGPoint hitPt = [w convertPoint:CGPointMake(180, 210) toView:cv.superview];
        (void)[cv.superview hitTest:hitPt withEvent:nil];
        [cv layoutIfNeeded];

        UICollectionViewListCell *cell1 = (UICollectionViewListCell *)[cv cellForItemAtIndexPath:[NSIndexPath indexPathForItem:1 inSection:0]];
        if (!cell1 || cell1.accessories.count != 0) {
            fprintf(stderr, "FAIL: normal mode must have 0 grabber accessories (cell=%p acc=%lu)\n", cell1, (unsigned long)cell1.accessories.count);
            fflush(stderr); _exit(3);
        }

        // Check hold-menu coexistence via UICollectionViewDelegate (modern iOS 16+ selector)
        UIView *canvas = find_canvas(w);
        UIScrollView *page = (UIScrollView *)cv.superview;
        NSIndexPath *ip1 = [NSIndexPath indexPathForItem:1 inSection:0];
        UIContextMenuConfiguration *cfg = [cv.delegate collectionView:cv
                           contextMenuConfigurationForItemsAtIndexPaths:@[ip1]
                                                                  point:CGPointMake(180, 90)];
        if (!cfg) {
            fprintf(stderr, "FAIL: UICollectionViewDelegate did not return hold-menu config for reorderable row\n");
            fflush(stderr); _exit(4);
        }
        // Row context menu must NOT place a separate _liftedPreviewView on _contextMenuHost (which aborted
        // UICollectionView hold-menus and leaked phantom row 0!); it must use the real cell via highlightPreview.
        if ([canvas valueForKey:@"_liftedPreviewView"] != nil) {
            fprintf(stderr, "FAIL: row hold-menu created _liftedPreviewView on _contextMenuHost instead of using cell preview\n");
            fflush(stderr); _exit(15);
        }
        UITargetedPreview *hlPrev = [cv.delegate collectionView:cv
                                       contextMenuConfiguration:cfg
                             highlightPreviewForItemAtIndexPath:ip1];
        if (!hlPrev || hlPrev.view != cell1) {
            fprintf(stderr, "FAIL: highlightPreviewForItemAtIndexPath did not target the real cell (prev=%p view=%p cell=%p)\n",
                    hlPrev, hlPrev.view, cell1);
            fflush(stderr); _exit(16);
        }
        // Ending the context menu interaction must clear the cell cleanly
        if (![cv.delegate respondsToSelector:@selector(collectionView:willEndContextMenuInteractionWithConfiguration:animator:)]) {
            fprintf(stderr, "FAIL: UICollectionViewDelegate missing willEndContextMenuInteractionWithConfiguration:animator:\n");
            fflush(stderr); _exit(14);
        }
        [cv.delegate collectionView:cv willEndContextMenuInteractionWithConfiguration:cfg animator:nil];
        UIImageView *cellPic = [cell1 valueForKey:@"picture"];
        if (cellPic.image != nil) {
            fprintf(stderr, "FAIL: cell picture was not cleared after context menu ended\n");
            fflush(stderr); _exit(18);
        }

        // Outer scroll view must not recognize simultaneously with UICollectionView's long-press recognizer
        UILongPressGestureRecognizer *fakeLP = [[UILongPressGestureRecognizer alloc] init];
        [cv addGestureRecognizer:fakeLP];
        BOOL simLP = [(id<UIGestureRecognizerDelegate>)page gestureRecognizer:page.panGestureRecognizer
                            shouldRecognizeSimultaneouslyWithGestureRecognizer:fakeLP];
        [cv removeGestureRecognizer:fakeLP];
        if (simLP) {
            fprintf(stderr, "FAIL: outer scroll pan recognized simultaneously with collectionView long-press\n");
            fflush(stderr); _exit(17);
        }

        // Check native drag delegate returns a UIDragItem, populates the lifted cell, and supplies rounded preview params
        NSArray<UIDragItem *> *dragItems = [cv.dragDelegate collectionView:cv
                                             itemsForBeginningDragSession:(id<UIDragSession>)[NSObject new]
                                                              atIndexPath:ip1];
        UIDragPreviewParameters *dpParams = [cv.dragDelegate collectionView:cv dragPreviewParametersForItemAtIndexPath:ip1];
        if (dragItems.count != 1 || !dpParams || !dpParams.visiblePath) {
            fprintf(stderr, "FAIL: dragDelegate did not return 1 UIDragItem + rounded preview params (count=%lu params=%p)\n",
                    (unsigned long)dragItems.count, dpParams);
            fflush(stderr); _exit(8);
        }
        BKFakeDropSession *lift = [BKFakeDropSession new];
        [cv.dragDelegate collectionView:cv dragSessionWillBegin:(id<UIDragSession>)lift];
        if ([(id<UIGestureRecognizerDelegate>)page gestureRecognizerShouldBegin:page.panGestureRecognizer]) {
            fprintf(stderr, "FAIL: outer scroll pan allowed to begin while reorder drag is active\n");
            fflush(stderr); _exit(19);
        }
        UICollectionViewDropProposal *prop = [cv.dropDelegate collectionView:cv
                                                        dropSessionDidUpdate:(id<UIDropSession>)lift
                                                    withDestinationIndexPath:[NSIndexPath indexPathForItem:3 inSection:0]];
        if (prop.operation != UIDropOperationMove || prop.intent != UICollectionViewDropIntentInsertAtDestinationIndexPath) {
            fprintf(stderr, "FAIL: dropDelegate proposal op=%ld intent=%ld (expected Move + InsertAtDestinationIndexPath)\n",
                    (long)prop.operation, (long)prop.intent);
            fflush(stderr); _exit(9);
        }
        // Cancel drag (dragSessionDidEnd without drop) -> outer pan re-enabled & backdrop removed
        [cv.dragDelegate collectionView:cv dragSessionDidEnd:(id<UIDragSession>)lift];
        if ([[page valueForKey:@"bkDragActive"] boolValue]) {
            fprintf(stderr, "FAIL: bkDragActive stuck YES after drag cancelled\n");
            fflush(stderr); _exit(20);
        }

        // App going to background mid-drag must clean up drag & any preview
        dragItems = [cv.dragDelegate collectionView:cv
                       itemsForBeginningDragSession:(id<UIDragSession>)lift
                                        atIndexPath:[NSIndexPath indexPathForItem:1 inSection:0]];
        [cv.dragDelegate collectionView:cv dragSessionWillBegin:(id<UIDragSession>)lift];
        [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationWillResignActiveNotification object:nil];
        if ([[page valueForKey:@"bkDragActive"] boolValue] || [canvas valueForKey:@"_liftedPreviewView"] != nil) {
            fprintf(stderr, "FAIL: backgrounding mid-drag did not clean up reorder state\n");
            fflush(stderr); _exit(21);
        }

        // List emptied mid-drag must clean up drag state cleanly
        dragItems = [cv.dragDelegate collectionView:cv
                       itemsForBeginningDragSession:(id<UIDragSession>)lift
                                        atIndexPath:[NSIndexPath indexPathForItem:1 inSection:0]];
        [cv.dragDelegate collectionView:cv dragSessionWillBegin:(id<UIDragSession>)lift];
        bk_native_reorder_sync(win_handle, NULL, 0);
        if ([[page valueForKey:@"bkDragActive"] boolValue]) {
            fprintf(stderr, "FAIL: emptying list mid-drag left bkDragActive=YES\n");
            fflush(stderr); _exit(22);
        }
        sync_scene(win_handle, BK_REORDER_ROW_LIGHT_MODE);
        (void)[page hitTest:[w convertPoint:CGPointMake(180, 210) toView:page] withEvent:nil];
        [cv layoutIfNeeded];

        // Check edit mode attaches real UICellAccessoryReorder grabber
        sync_scene(win_handle, BK_REORDER_ROW_LIGHT_MODE | BK_REORDER_ROW_EDIT_MODE);
        [cv layoutIfNeeded];
        UICollectionViewListCell *editCell = (UICollectionViewListCell *)[cv cellForItemAtIndexPath:[NSIndexPath indexPathForItem:1 inSection:0]];
        BOOL hasReorderAcc = NO;
        for (UICellAccessory *a in editCell.accessories) {
            if ([a isKindOfClass:[UICellAccessoryReorder class]]) hasReorderAcc = YES;
        }
        if (!hasReorderAcc) {
            fprintf(stderr, "FAIL: edit mode did not attach UICellAccessoryReorder (count=%lu)\n", (unsigned long)editCell.accessories.count);
            fflush(stderr); _exit(5);
        }
        // A finger on the grabber moves the row, also when it goes up at once. Beside it, the finger scrolls.
        CGPoint onGrabber = [editCell convertPoint:CGPointMake(editCell.bounds.size.width - 20.0, 30.0) toView:nil];
        CGPoint onText = [editCell convertPoint:CGPointMake(100.0, 30.0) toView:nil];
        if (page_takes(page, onGrabber) || !page_takes(page, onText)) {
            fprintf(stderr, "FAIL: the page scrolls with a finger on the grabber (%d), beside it (%d)\n",
                    page_takes(page, onGrabber), page_takes(page, onText));
            fflush(stderr); _exit(30);
        }
        // So does one on any part of a grabber that has grown with the text, at either end of the row
        for (NSNumber *way in @[@(UITraitEnvironmentLayoutDirectionLeftToRight), @(UITraitEnvironmentLayoutDirectionRightToLeft)])
        for (UIContentSizeCategory size in @[UIContentSizeCategoryLarge, UIContentSizeCategoryExtraExtraExtraLarge,
                                             UIContentSizeCategoryAccessibilityMedium, UIContentSizeCategoryAccessibilityExtraExtraExtraLarge]) {
            BOOL rtl = way.integerValue == UITraitEnvironmentLayoutDirectionRightToLeft;
            w.traitOverrides.layoutDirection = way.integerValue;
            w.traitOverrides.preferredContentSizeCategory = size;
            [w layoutIfNeeded];
            [editCell setNeedsLayout];
            [editCell layoutIfNeeded];
            UIView *grabber = nil;
            for (UIView *v in editCell.subviews) if ([NSStringFromClass(v.class) containsString:@"ReorderControl"]) grabber = v;
            CGRect gr = grabber ? [grabber convertRect:grabber.bounds toView:editCell] : CGRectZero;
            CGFloat start = rtl ? CGRectGetMaxX(gr) : CGRectGetMinX(gr), in = rtl ? -1.0 : 1.0, wide = editCell.bounds.size.width;
            CGPoint first = [editCell convertPoint:CGPointMake(start + in * 0.5, 30.0) toView:nil];
            CGPoint before = [editCell convertPoint:CGPointMake(start - in * 4.0, 30.0) toView:nil];
            CGPoint across = [editCell convertPoint:CGPointMake(rtl ? wide - 20.0 : 20.0, 30.0) toView:nil];
            fprintf(stderr, "grabber at %s, %s: %.1f to %.1f of %.1f\n", size.UTF8String, rtl ? "right to left" : "left to right",
                    CGRectGetMinX(gr), CGRectGetMaxX(gr), wide);
            if (!grabber || rtl != (CGRectGetMidX(gr) < wide * 0.5) || page_takes(page, first) || !page_takes(page, before) || !page_takes(page, across)) {
                fprintf(stderr, "FAIL: at %s the page scrolls with a finger on the grabber's start (%d), before it (%d), at the row's other end (%d)\n",
                        size.UTF8String, page_takes(page, first), page_takes(page, before), page_takes(page, across));
                fflush(stderr); _exit(33);
            }
        }
        [w.traitOverrides removeTrait:UITraitPreferredContentSizeCategory.class];
        [w.traitOverrides removeTrait:UITraitLayoutDirection.class];
        [w layoutIfNeeded];
        // Leaving edit mode takes the grabbers away without a touch
        sync_scene(win_handle, BK_REORDER_ROW_LIGHT_MODE);
        [cv layoutIfNeeded];
        for (UICollectionViewListCell *c in cv.visibleCells) {
            if (c.accessories.count == 0) continue;
            fprintf(stderr, "FAIL: a grabber stayed after edit mode\n");
            fflush(stderr); _exit(31);
        }
        if (!page_takes(page, onGrabber)) {
            fprintf(stderr, "FAIL: the page does not scroll where a grabber was\n");
            fflush(stderr); _exit(32);
        }
        sync_scene(win_handle, BK_REORDER_ROW_LIGHT_MODE | BK_REORDER_ROW_EDIT_MODE);
        [cv layoutIfNeeded];

        // Edit-mode drag regression: a sync_scene tick between itemsForBeginningDragSession and dragSessionWillBegin
        // must NOT cause performDropWithCoordinator to fail with NSNotFound, and cells must keep dynamic rounded corners.
        BKFakeDropSession *editSess = [BKFakeDropSession new];
        editSess.windowPt = CGPointMake(180, 210);
        NSIndexPath *editIP = [NSIndexPath indexPathForItem:1 inSection:0];
        UIDragItem *editItem = [cv.dragDelegate collectionView:cv itemsForBeginningDragSession:(id<UIDragSession>)editSess atIndexPath:editIP].firstObject;
        if (!editItem) {
            fprintf(stderr, "FAIL: edit mode drag did not return UIDragItem\n");
            fflush(stderr); _exit(23);
        }
        // Tick sync_scene while lift is starting (previously replaced _sections pointers before dragSessionWillBegin!)
        sync_scene(win_handle, BK_REORDER_ROW_LIGHT_MODE | BK_REORDER_ROW_EDIT_MODE);
        [cv.dragDelegate collectionView:cv dragSessionWillBegin:(id<UIDragSession>)editSess];
        UICollectionViewListCell *draggedEditCell = (UICollectionViewListCell *)[cv cellForItemAtIndexPath:[NSIndexPath indexPathForItem:2 inSection:0]];
        if (draggedEditCell && !draggedEditCell.automaticallyUpdatesBackgroundConfiguration) {
            fprintf(stderr, "FAIL: dragged edit cell froze automaticallyUpdatesBackgroundConfiguration=NO (square gap corners)\n");
            fflush(stderr); _exit(24);
        }
        editSess.windowPt = [page convertPoint:CGPointMake(180, 120.0 + 60.0 * 3.0 + 30.0) toView:nil];
        BKFakeDropItem *editDropItem = [BKFakeDropItem new];
        editDropItem.dragItem = editItem;
        editDropItem.sourceIndexPath = editIP;
        BKFakeDropCoordinator *editDrop = [BKFakeDropCoordinator new];
        editDrop.items = @[editDropItem];
        editDrop.session = editSess;
        editDrop.destinationIndexPath = [NSIndexPath indexPathForItem:3 inSection:0];
        [cv.dropDelegate collectionView:cv performDropWithCoordinator:(id<UICollectionViewDropCoordinator>)editDrop];
        BkEvent editEvs[32];
        uint32_t editN = bk_poll_events(win_handle, editEvs, 32, 0);
        BOOL editMoved = NO;
        for (uint32_t i = 0; i < editN; i++) {
            if (editEvs[i].kind == BK_EV_ROW_REORDERED && editEvs[i].b == 1u && editEvs[i].c == 3u &&
                editEvs[i].text_off == 0x5EC70002u && editEvs[i].text_len == 1001u) editMoved = YES;
        }
        if (!editMoved) {
            fprintf(stderr, "FAIL: edit mode drag drop did not emit BK_EV_ROW_REORDERED(1->3) after mid-lift sync\n");
            fflush(stderr); _exit(25);
        }
        // Reset drag settling cleanly before VoiceOver + edge auto-scroll checks
        bk_native_reorder_sync(win_handle, NULL, 0);
        sync_scene(win_handle, BK_REORDER_ROW_LIGHT_MODE | BK_REORDER_ROW_EDIT_MODE);
        [cv layoutIfNeeded];

        // Check VoiceOver accessibilityCustomActions ("Move Up" / "Move Down") and invoke "Move Down"
        NSArray *axEls = [canvas accessibilityElements];
        UIAccessibilityCustomAction *moveDown = nil;
        BOOL hasMoveUp = NO;
        for (id el in axEls) {
            if ([[el accessibilityLabel] isEqualToString:@"Row 1"]) {
                for (UIAccessibilityCustomAction *act in [el accessibilityCustomActions]) {
                    if ([act.name isEqualToString:@"Move Up"]) hasMoveUp = YES;
                    if ([act.name isEqualToString:@"Move Down"]) moveDown = act;
                }
            }
        }
        if (!hasMoveUp || !moveDown) {
            fprintf(stderr, "FAIL: VoiceOver missing Move Up/Down custom actions (up=%d down=%p)\n", (int)hasMoveUp, moveDown);
            fflush(stderr); _exit(6);
        }
        if (moveDown.actionHandler) moveDown.actionHandler(moveDown);

        BkEvent evs[32];
        uint32_t n = bk_poll_events(win_handle, evs, 32, 0);
        BOOL gotReorderEv = NO;
        for (uint32_t i = 0; i < n; i++) {
            if (evs[i].kind == BK_EV_ROW_REORDERED && evs[i].a == 0x12345678u && evs[i].b == 1u && evs[i].c == 2u &&
                evs[i].text_off == 0x5EC70002u && evs[i].text_len == 1001u) {
                gotReorderEv = YES;
            }
        }
        if (!gotReorderEv) {
            fprintf(stderr, "FAIL: VoiceOver Move Down did not emit BK_EV_ROW_REORDERED(1->2) with its section and row\n");
            fflush(stderr); _exit(7);
        }

        // Hold row 1 at the bottom edge: rows come on screen that were not there at the lift, and it lands on one of them
        sync_scene(win_handle, BK_REORDER_ROW_LIGHT_MODE);
        (void)[page hitTest:[w convertPoint:CGPointMake(180, 210) toView:page] withEvent:nil];
        [cv layoutIfNeeded];
        NSInteger rowsAtLift = [cv numberOfItemsInSection:0];
        static BKFakeDropSession *finger;
        finger = [BKFakeDropSession new];
        finger.windowPt = CGPointMake(180, 210);
        UIDragItem *held = [cv.dragDelegate collectionView:cv itemsForBeginningDragSession:(id<UIDragSession>)finger
                                               atIndexPath:[NSIndexPath indexPathForItem:1 inSection:0]].firstObject;
        if (!held) { fprintf(stderr, "FAIL: could not lift row 1 again\n"); fflush(stderr); _exit(10); }
        [cv.dragDelegate collectionView:cv dragSessionWillBegin:(id<UIDragSession>)finger];
        finger.windowPt = [page convertPoint:CGPointMake(180, CGRectGetMaxY(page.bounds) - page.adjustedContentInset.bottom - 6.0) toView:nil];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSInteger rowsNow = [cv numberOfItemsInSection:0];
            if (page.contentOffset.y < 100.0 || rowsNow <= rowsAtLift + 5) {
                fprintf(stderr, "FAIL: a row held at the edge did not take the page along (offset %.0f, rows %ld -> %ld)\n",
                        page.contentOffset.y, (long)rowsAtLift, (long)rowsNow);
                fflush(stderr); _exit(11);
            }
            for (NSInteger i = 0; i < rowsNow; i++) {
                UICollectionViewCell *c = [cv cellForItemAtIndexPath:[NSIndexPath indexPathForItem:i inSection:0]];
                CGRect at = c ? [c convertRect:c.bounds toView:page] : CGRectNull;
                if (!c || fabs(at.origin.y - (120.0 + 60.0 * (double)i)) > 1.0 || fabs(at.size.height - 60.0) > 1.0) {
                    fprintf(stderr, "FAIL: row %ld is at %.1f, %.1f high\n", (long)i, at.origin.y, at.size.height);
                    fflush(stderr); _exit(12);
                }
            }
            NSInteger want = rowsNow - 3;
            finger.windowPt = [page convertPoint:CGPointMake(180, 120.0 + 60.0 * (double)want + 30.0) toView:nil];
            BKFakeDropItem *dropItem = [BKFakeDropItem new];
            dropItem.dragItem = held;
            dropItem.sourceIndexPath = [NSIndexPath indexPathForItem:1 inSection:0];
            BKFakeDropCoordinator *drop = [BKFakeDropCoordinator new];
            drop.items = @[dropItem];
            drop.session = finger;
            drop.destinationIndexPath = [NSIndexPath indexPathForItem:want inSection:0];
            [cv.dropDelegate collectionView:cv performDropWithCoordinator:(id<UICollectionViewDropCoordinator>)drop];
            BkEvent got[256];
            uint32_t count = bk_poll_events(win_handle, got, 256, 0);
            BOOL landed = NO;
            for (uint32_t i = 0; i < count; i++) {
                if (got[i].kind == BK_EV_ROW_REORDERED && got[i].b == 1u && got[i].c == (uint32_t)want &&
                    got[i].text_off == 0x5EC70002u && got[i].text_len == 1001u) landed = YES;
            }
            if (!landed) { fprintf(stderr, "FAIL: the held row did not land at %ld\n", (long)want); fflush(stderr); _exit(13); }

            // Section-bound auto-scroll + drop clamp regression:
            // Section has 16 rows (y=120..1080) inside a 2700pt scroll view (another section sits below).
            // Holding at the bottom edge must stop cleanly at section end (not overshoot past y=1080)
            // and dropping in the blank margin below row 15 must clamp to index 15.
            bk_native_reorder_sync(win_handle, NULL, 0);
            [page setContentOffset:CGPointZero animated:NO];
            sync_scene_total(win_handle, BK_REORDER_ROW_LIGHT_MODE, 16u);
            (void)[page hitTest:[w convertPoint:CGPointMake(180, 210) toView:page] withEvent:nil];
            [cv layoutIfNeeded];
            static BKFakeDropSession *secFinger;
            secFinger = [BKFakeDropSession new];
            secFinger.windowPt = CGPointMake(180, 210);
            UIDragItem *secHeld = [cv.dragDelegate collectionView:cv itemsForBeginningDragSession:(id<UIDragSession>)secFinger
                                                      atIndexPath:[NSIndexPath indexPathForItem:1 inSection:0]].firstObject;
            if (!secHeld) { fprintf(stderr, "FAIL: could not lift row 1 for section clamp test\n"); fflush(stderr); _exit(26); }
            [cv.dragDelegate collectionView:cv dragSessionWillBegin:(id<UIDragSession>)secFinger];
            secFinger.windowPt = [page convertPoint:CGPointMake(180, CGRectGetMaxY(page.bounds) - page.adjustedContentInset.bottom - 6.0) toView:nil];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                CGFloat expectedMax = 1080.0 - page.bounds.size.height + page.adjustedContentInset.bottom + 16.0;
                if (page.contentOffset.y < expectedMax - 24.0 || page.contentOffset.y > expectedMax + 6.0) {
                    fprintf(stderr, "FAIL: edge auto-scroll did not stop at dragged section end (offset=%.1f expected~%.1f)\n",
                            page.contentOffset.y, expectedMax);
                    fflush(stderr); _exit(27);
                }
                UICollectionViewDropProposal *nilProp = [cv.dropDelegate collectionView:cv
                                                                   dropSessionDidUpdate:(id<UIDropSession>)secFinger
                                                               withDestinationIndexPath:nil];
                if (nilProp.operation != UIDropOperationMove) {
                    fprintf(stderr, "FAIL: drop past section end returned op=%ld (expected Move)\n", (long)nilProp.operation);
                    fflush(stderr); _exit(28);
                }
                secFinger.windowPt = [page convertPoint:CGPointMake(180, 1110.0) toView:nil];
                BKFakeDropItem *sDropItem = [BKFakeDropItem new];
                sDropItem.dragItem = secHeld;
                sDropItem.sourceIndexPath = [NSIndexPath indexPathForItem:1 inSection:0];
                BKFakeDropCoordinator *sDrop = [BKFakeDropCoordinator new];
                sDrop.items = @[sDropItem];
                sDrop.session = secFinger;
                sDrop.destinationIndexPath = nil;
                [cv.dropDelegate collectionView:cv performDropWithCoordinator:(id<UICollectionViewDropCoordinator>)sDrop];
                BkEvent sGot[64];
                uint32_t sCount = bk_poll_events(win_handle, sGot, 64, 0);
                BOOL sLanded = NO;
                for (uint32_t i = 0; i < sCount; i++) {
                    if (sGot[i].kind == BK_EV_ROW_REORDERED && sGot[i].b == 1u && sGot[i].c == 15u &&
                        sGot[i].text_off == 0x5EC70002u && sGot[i].text_len == 1001u) sLanded = YES;
                }
                if (!sLanded) {
                    fprintf(stderr, "FAIL: dropping past section end did not clamp to row 15\n");
                    fflush(stderr); _exit(29);
                }
                printf("IOS_REORDER_TEST_PASS normal_no_grabber=ok hold_menu=ok drag_preview=ok drop_gap=ok edit_accessory=ok grabber_touch=ok grabbers_gone=ok vo_move=ok past_the_screen=ok section_clamp=ok\n");
                fflush(stdout);
                _exit(0);
            });
        });
    });
    return 0u;
}

void bk_ios_app_close(uint64_t app_handle) { (void)app_handle; }
EOF

SIM_SDK="$(xcrun --sdk iphonesimulator --show-sdk-path)"
echo "[test-ios-reorder-sim] Compiling native host + reorder test harness (arm64-apple-ios17.4-simulator, -Werror)..."
xcrun clang -fobjc-arc -isysroot "$SIM_SDK" -target arm64-apple-ios17.4-simulator \
    -Wall -Wextra -Werror -Wno-c23-extensions \
    -I"$ROOT" -I"$ROOT/bloodkit/mac" \
    "$TMPW/main.m" "$ROOT/bloodkit/ios/bloodkit_uikit.m" "$ROOT/bloodkit/mac/bloodkit_metal.m" \
    "$ROOT/bloodkit/mac/bloodkit_audio.m" "$ROOT/bloodkit/mac/bloodkit_net.m" \
    -framework UIKit -framework Foundation -framework Metal -framework QuartzCore \
    -framework CoreText -framework CoreGraphics -framework ImageIO -framework IOSurface \
    -framework UniformTypeIdentifiers -framework Security -framework UserNotifications \
    -framework LocalAuthentication -framework SafariServices -framework PhotosUI \
    -framework AVFoundation -framework AVFAudio -framework CoreVideo -framework CoreMedia -framework MediaPlayer \
    -o "$APP/BKReorderTest"

xcrun simctl install "$UDID" "$APP"
xcrun simctl terminate "$UDID" dev.bloodkit.test.reorder 2>/dev/null || true
echo "[test-ios-reorder-sim] Running on Simulator $UDID..."
LOG_FILE="$TMPW/run.log"
xcrun simctl launch --console-pty "$UDID" dev.bloodkit.test.reorder > "$LOG_FILE" 2>&1 &
LPID=$!
PASSED=0
for _ in $(seq 1 40); do
    if grep -q "IOS_REORDER_TEST_PASS" "$LOG_FILE" 2>/dev/null; then
        PASSED=1
        break
    fi
    if grep -q "FAIL:" "$LOG_FILE" 2>/dev/null; then
        break
    fi
    sleep 0.25
done
kill "$LPID" 2>/dev/null || true
wait "$LPID" 2>/dev/null || true
cat "$LOG_FILE"
xcrun simctl terminate "$UDID" dev.bloodkit.test.reorder 2>/dev/null || true
xcrun simctl uninstall "$UDID" dev.bloodkit.test.reorder 2>/dev/null || true
if [[ "$PASSED" -ne 1 ]]; then
    echo "error: iOS reorder simulator test failed!" >&2
    exit 1
fi
