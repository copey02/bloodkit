// The existing picture viewer handles images. Route a single other file to the platform's Quick Look.
// The preview holds an NSURL for as long as the viewer needs it, independent of the next draft.
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
static NSURL *composer_document(NSArray<NSString *> *paths) {
    if (paths.count != 1) return nil;
    NSString *path = paths.firstObject;
    if ([[UTType typeWithFilenameExtension:path.pathExtension] conformsToType:UTTypeImage]) return nil;
    return [NSURL fileURLWithPath:path];
}

#if TARGET_OS_OSX
#import <Quartz/Quartz.h>
@interface BKComposerPreview : NSPanel
@end
@implementation BKComposerPreview
- (void)cancelOperation:(id)sender { [self close]; }
- (void)close {
    [(QLPreviewView *)self.contentView close];
    self.contentView = nil;
    [super close];
}
@end

static void composer_preview(NSWindow *parent, NSURL *url) {
    static char key;
    NSPanel *previous = objc_getAssociatedObject(parent, &key);
    [previous close];
    NSRect frame = NSMakeRect(0, 0, MIN(720.0, parent.frame.size.width), MIN(680.0, parent.frame.size.height));
    NSPanel *panel = [[BKComposerPreview alloc] initWithContentRect:frame
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO];
    panel.title = url.lastPathComponent;
    panel.releasedWhenClosed = NO;
    QLPreviewView *view = [[QLPreviewView alloc] initWithFrame:frame style:QLPreviewViewStyleNormal];
    panel.contentView = view;
    view.previewItem = url;
    objc_setAssociatedObject(parent, &key, panel, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [panel center];
    [panel makeKeyAndOrderFront:nil];
}
#else
#import <QuickLook/QuickLook.h>
@interface BKComposerDocument : NSObject <QLPreviewControllerDataSource>
@property (nonatomic, strong) NSURL *url;
@end
@implementation BKComposerDocument
- (NSInteger)numberOfPreviewItemsInPreviewController:(QLPreviewController *)controller { return 1; }
- (id<QLPreviewItem>)previewController:(QLPreviewController *)controller previewItemAtIndex:(NSInteger)index { return self.url; }
@end

static void composer_preview(UIViewController *parent, NSURL *url) {
    static char key;
    BKComposerDocument *source = [BKComposerDocument new];
    source.url = url;
    QLPreviewController *controller = [QLPreviewController new];
    objc_setAssociatedObject(controller, &key, source, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    controller.dataSource = source;
    [parent presentViewController:controller animated:YES completion:nil];
}
#endif
