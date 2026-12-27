// Include the host so the test can supply a window slot without creating a real window.
#import <TargetConditionals.h>
#include <assert.h>
#if TARGET_OS_MACCATALYST
#define BK_IOS_NO_MAIN
#import "ios/bloodkit_uikit.m"
uint64_t bk_ios_app_open(uint64_t) { abort(); }
uint32_t bk_ios_app_tick(uint64_t, uint64_t, double) { abort(); }
void bk_ios_app_close(uint64_t) { abort(); }
#else
#import "mac/bloodkit_appkit.m"
#endif

static NSString *answer(BkWindowSlot *slot, uint32_t request, BOOL picked) {
    uint32_t kind, ok, rid, count;
    assert(bk_async_pop_next(slot->handle, &kind, &ok, &rid, &count));
    assert(kind == BK_ASYNC_PANEL && rid == request && ok == picked && count == (uint32_t)picked);
    assert(bk_async_pending(slot->handle) == 0);
    assert(slot->ev_head != slot->ev_tail);
    BkEvent event = bk_ring_pop(slot);
    assert(slot->ev_head == slot->ev_tail);
    assert(event.kind == BK_EV_PANEL_RESULT && event.a == ok && event.b == rid);
    if (!picked) return nil;
    uint8_t bytes[4096];
    uint32_t n = bk_async_current_bytes(0, bytes, sizeof(bytes));
    assert(n > 0 && n < sizeof(bytes));
    return [[NSString alloc] initWithBytes:bytes length:n encoding:NSUTF8StringEncoding];
}

#if TARGET_OS_MACCATALYST
@interface TestPicker : NSObject
@end
@implementation TestPicker
- (void)dismissViewControllerAnimated:(BOOL)animated completion:(void (^)(void))done {
    (void)animated;
    if (done) done();
}
@end

@interface TestResult : NSObject
@property(nonatomic, strong) NSURL *url;
@property(nonatomic) BOOL delayed;
@property(nonatomic, copy) void (^reply)(NSURL *, NSError *);
@end
@implementation TestResult
- (NSItemProvider *)itemProvider { return (id)self; }
- (BOOL)hasItemConformingToTypeIdentifier:(NSString *)type { return [type isEqual:UTTypeImage.identifier]; }
- (NSProgress *)loadFileRepresentationForTypeIdentifier:(NSString *)type
                                     completionHandler:(void (^)(NSURL *, NSError *))completion {
    assert([type isEqual:UTTypeImage.identifier]);
    if (self.delayed) self.reply = completion;
    else completion(self.url, nil);
    return nil;
}
@end

// Run the main queue through the copy completion after TestResult replies.
static void drain(void) {
    __block BOOL drained = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ drained = YES; });
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:1];
    while (!drained && end.timeIntervalSinceNow > 0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    assert(drained);
}

static TestPicker *acceptPicker(BkWindowSlot *slot, uint32_t rid) {
    TestPicker *picker = [TestPicker new];
    bk_accept_photo_picker(slot, (id)picker, rid);
    return picker;
}

// A unique extension identifies the exact copy before the main queue can deliver it.
static NSString *copyPath(TestResult *result) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = fm.temporaryDirectory.path;
    for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:NULL]) {
        if ([name hasPrefix:@"bk_picked_"] && [name.pathExtension isEqual:result.url.pathExtension])
            return [dir stringByAppendingPathComponent:name];
    }
    abort();
}

static void replacements(BkWindowSlot *slot, BKIOSViewController *root, TestResult *result, NSData *contents) {
    NSFileManager *fm = NSFileManager.defaultManager;
    result.url = [result.url URLByAppendingPathExtension:NSUUID.UUID.UUIDString];
    assert([contents writeToURL:result.url atomically:YES]);
    result.delayed = YES;
    [root picker:(id)acceptPicker(slot, 5) didFinishPicking:@[result]];
    TestPicker *newer = acceptPicker(slot, 6);
    assert(!bk_photo_picker_async(slot->handle, 7)); // No window, so 6 must still own the answer.
    [root picker:(id)newer didFinishPicking:@[]];
    answer(slot, 6, NO);
    result.reply(result.url, nil);
    result.reply = nil;
    result.delayed = NO;
    NSString *late = copyPath(result);
    drain();
    assert(![fm fileExistsAtPath:late]);
    assert(!bk_async_pending(slot->handle) && slot->ev_head == slot->ev_tail);

    // Replacing an answer still in the queue must leave other panels alone.
    [root picker:(id)acceptPicker(slot, 8) didFinishPicking:@[result]];
    NSString *queued = copyPath(result);
    drain();
    assert(bk_async_pending(slot->handle) == 1 && [fm fileExistsAtPath:queued]);
    assert(bk_ring_pop(slot).kind == BK_EV_PANEL_RESULT); // The queued path is separate.
    bk_answer_panel(slot, 80, @[result.url.path]);
    TestPicker *next = acceptPicker(slot, 9);
    assert(![fm fileExistsAtPath:queued]);
    assert([answer(slot, 80, YES) isEqual:result.url.path]);

    // A delivered file belongs to the app. The raw picker also keeps its drop.
    [root picker:(id)next didFinishPicking:@[result]];
    drain();
    NSString *claimed = answer(slot, 9, YES);
    TestPicker *last = acceptPicker(slot, 10);
    [root picker:(id)acceptPicker(slot, 0) didFinishPicking:@[result]];
    drain();
    BkEvent drop;
    assert(bk_poll_events(slot->handle, &drop, 1, 0) == 1);
    assert(drop.kind == BK_EV_FILE_DROP && !bk_async_pending(slot->handle));
    uint8_t path[4096];
    assert(bk_event_text_copy(slot->handle, drop.text_off, drop.text_len, path, sizeof path) == drop.text_len);
    NSString *raw = [[NSString alloc] initWithBytes:path length:drop.text_len encoding:NSUTF8StringEncoding];

    // Teardown drops the unclaimed copy, leaving the source and delivered paths intact.
    [root picker:(id)last didFinishPicking:@[result]];
    drain();
    NSString *abandoned = slot->queued_photo_path;
    assert(bk_async_pending(slot->handle) == 1 && [fm fileExistsAtPath:abandoned]);
    bk_window_destroy(slot->handle);
    assert(![fm fileExistsAtPath:abandoned]);
    assert([[NSData dataWithContentsOfFile:claimed] isEqual:contents]);
    assert([fm removeItemAtPath:claimed error:NULL]);
    assert([fm removeItemAtURL:result.url error:NULL]);
    assert([[NSData dataWithContentsOfFile:raw] isEqual:contents]);
    assert([fm removeItemAtPath:raw error:NULL]);
}

static void saveFolder(BkWindowSlot *slot) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *folder = [fm.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    assert([fm createDirectoryAtURL:folder withIntermediateDirectories:NO attributes:nil error:NULL]);
    NSURL *report = [folder URLByAppendingPathComponent:@"report.txt"];
    NSData *original = [@"original" dataUsingEncoding:NSUTF8StringEncoding];
    assert([original writeToURL:report atomically:YES]);

    BKIOSAsyncSaveFolderDelegate *delegate = [BKIOSAsyncSaveFolderDelegate new];
    delegate.bkHandle = slot->handle;
    NSDictionary *names = @{@"report.txt": @"report.txt", @"../evil.txt": @"evil.txt",
                            @"sub/report.txt": @"report.txt", @"/": @"export.dat", @"": @"export.dat",
                            @".": @"export.dat", @"..": @"export.dat"};
    for (NSString *name in names) {
        delegate.requestId++;
        delegate.defaultName = name;
        [delegate documentPicker:(id)[TestPicker new] didPickDocumentsAtURLs:@[folder]];
        NSString *path = answer(slot, delegate.requestId, YES);
        assert([path isEqual:[folder.path stringByAppendingPathComponent:names[name]]]);
    }
    assert([[NSData dataWithContentsOfURL:report] isEqual:original]);
    assert([fm removeItemAtURL:folder error:NULL]);
    puts("PASS Catalyst save folder confines suggested names and preserves existing files");
}

static void run(BkWindowSlot *slot) {
    saveFolder(slot);
    BKIOSViewController *root = [BKIOSViewController new];
    root.bkHandle = slot->handle;
    TestResult *result = [TestResult new];
    result.url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
    // The raw picker must never emit a drop with a nonexistent destination.
    [root picker:(id)[TestPicker new] didFinishPicking:@[result]];
    drain();
    assert(slot->ev_head == slot->ev_tail);
    NSData *contents = [@"test image" dataUsingEncoding:NSUTF8StringEncoding];
    for (uint32_t rid = 1; rid <= 3; ++rid) {
        // Cancel, pick a file that exists, then try the same URL after it disappears.
        if (rid == 2) assert([contents writeToURL:result.url atomically:YES]);
        TestPicker *picker = acceptPicker(slot, rid);
        [root picker:(id)picker didFinishPicking:rid == 1 ? @[] : @[result]];
        drain();
        NSString *path = answer(slot, rid, rid == 2);
        if (rid == 2) {
            assert([NSFileManager.defaultManager removeItemAtURL:result.url error:NULL]);
            assert([[NSData dataWithContentsOfFile:path] isEqual:contents]);
            assert([NSFileManager.defaultManager removeItemAtPath:path error:NULL]);
        }
    }
    replacements(slot, root, result, contents);
    puts("PASS Catalyst photo cancel, copy failure, replacement, raw pick and teardown");
}
#else
static NSModalResponse response;
@interface TestPanel : NSObject
@property(copy) NSString *title;
@property BOOL canChooseFiles, canChooseDirectories, allowsMultipleSelection;
@property(copy) NSArray *allowedContentTypes;
@end
@implementation TestPanel
+ (id)openPanel { return [TestPanel new]; }
- (NSURL *)URL { return [NSURL fileURLWithPath:@"/tmp/Café\ncover.png"]; }
- (void)beginSheetModalForWindow:(NSWindow *)parent completionHandler:(void (^)(NSModalResponse))completion {
    (void)parent;
    assert([self.allowedContentTypes.firstObject isEqual:UTTypeImage]);
    completion(response);
}
@end

@interface TestCanvas : BKCanvasView
@end
@implementation TestCanvas
- (void)requestDisplayLinkWake:(BOOL)immediate { (void)immediate; }
- (void)showPanel:(void (^)(NSWindow *))show { show(nil); }
@end

@interface TestDrop : NSObject
@end
@implementation TestDrop
- (id)draggingPasteboard { return self; }
- (id)availableTypeFromArray:(NSArray *)types { (void)types; return nil; }
- (NSArray *)readObjectsForClasses:(NSArray *)classes options:(NSDictionary *)options {
    (void)classes; (void)options;
    return @[[NSURL fileURLWithPath:@"/tmp/dropped.txt"]];
}
@end

static void run(BkWindowSlot *slot) {
    method_exchangeImplementations(class_getClassMethod(NSOpenPanel.class, @selector(openPanel)),
                                   class_getClassMethod(TestPanel.class, @selector(openPanel)));
    slot->window = (id)[NSObject new];
    slot->canvas = [[TestCanvas alloc] initWithFrame:NSZeroRect];
    slot->canvas.bkHandle = slot->handle;
    response = NSModalResponseCancel;
    assert(bk_photo_picker_async(slot->handle, 41) == 41);
    answer(slot, 41, NO);
    assert([slot->canvas performDragOperation:(id)[TestDrop new]]);
    BkEvent drop = bk_ring_pop(slot);
    assert(drop.kind == BK_EV_FILE_DROP && drop.text_len == strlen("/tmp/dropped.txt"));
    response = NSModalResponseOK;
    assert(bk_photo_picker_async(slot->handle, 42) == 42);
    assert([answer(slot, 42, YES) isEqual:[TestPanel new].URL.path]);
    assert(bk_photo_picker_show(slot->handle) == 1);
    assert(bk_ring_pop(slot).kind == BK_EV_FILE_DROP);
    assert(bk_async_pending(slot->handle) == 0);
    puts("PASS AppKit photo cancel, Finder drop, pick and raw picker");
}
#endif

int main(void) {
    @autoreleasepool {
        BkWindowSlot *slot = bk_slot_alloc();
        assert(slot && !bk_photo_picker_async(slot->handle, 1));
        run(slot);
    }
    return 0;
}
