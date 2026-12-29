// Compiled together with a host by scripts/test-v080-canvas-and-fixes.sh, for the Mac and for iOS (Catalyst): what a process
// without a window copies stays in it, and the person's clipboard isn't even asked for. A process that has one uses the
// system's, for which a private one stands in here.
#import <TargetConditionals.h>
#include <assert.h>
#include <objc/runtime.h>
#if TARGET_OS_MACCATALYST
#define BK_IOS_NO_MAIN
#import "ios/bloodkit_uikit.m"
#define BOARD UIPasteboard
uint64_t bk_ios_app_open(uint64_t h) { (void)h; abort(); }
uint32_t bk_ios_app_tick(uint64_t h, uint64_t w, double t) { (void)h; (void)w; (void)t; abort(); }
void bk_ios_app_close(uint64_t h) { (void)h; abort(); }
#else
#import "mac/bloodkit_appkit.m"
#define BOARD NSPasteboard
#endif

static int asked;
static BOARD *stands;

/// Copies a text and pastes it, in both of the ways that BloodKit does.
static void roundTrip(const char *text) {
    uint8_t out[64];
    size_t n = strlen(text);
    bk_clipboard_set_text((const uint8_t *)text, n);
    assert(bk_clipboard_get_text(out, sizeof out) == n && !memcmp(out, text, n));
    uint32_t length = 0;
    uint64_t token = bk_clipboard_read_begin(&length);
    assert(token && length == n && bk_clipboard_read_finish(token, out, sizeof out) == n && !memcmp(out, text, n));
}

int main(void) {
    @autoreleasepool {
        BOARD *real = BOARD.generalPasteboard;
        NSInteger before = real.changeCount;
        Method m = class_getClassMethod(BOARD.class, @selector(generalPasteboard));
        method_setImplementation(m, imp_implementationWithBlock(^id(id me) { (void)me; asked++; return stands; }));

        const char *title = "Test";
        assert(bk_window_create((const uint8_t *)title, 4, 400.0f, 300.0f, 100.0f, 100.0f, BK_WIN_HEADLESS, 0u));
        roundTrip("copied by a test");
        roundTrip("and again");
#if !TARGET_OS_MACCATALYST
        // Copying nothing empties it. On iOS that has always changed nothing.
        uint8_t out[8];
        bk_clipboard_set_text(NULL, 0);
        assert(!bk_clipboard_get_text(out, sizeof out));
#endif
        assert(asked == 0 && real.changeCount == before);
        printf("ok   without a window the clipboard is the process's own: the system's was asked for %d times and has changed %ld times\n", asked, (long)(real.changeCount - before));

        // BK_TEST_CLIPBOARD=1 has the same with a window, and without that variable the system's is used
        const char *own = getenv("BK_TEST_CLIPBOARD");
        stands = [BOARD pasteboardWithUniqueName];
#if TARGET_OS_MACCATALYST
        bk_clipboard_had_window = YES; // a scene would need the whole app
#else
        assert(bk_window_create((const uint8_t *)title, 4, 400.0f, 300.0f, 100.0f, 100.0f, BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE));
#endif
        asked = 0;
        roundTrip("with a window");
        assert(own ? asked == 0 : asked >= 3);
        assert(real.changeCount == before);
        printf("ok   with a window %s: the system's was asked for %d times\n", own ? "and BK_TEST_CLIPBOARD=1 it is too" : "it is the system's", asked);
        puts("CLIPBOARD_PASS");
#if TARGET_OS_MACCATALYST
        [UIPasteboard removePasteboardWithName:stands.name];
#else
        [stands releaseGlobally];
#endif
        fflush(stdout);
        _exit(0);
    }
}
