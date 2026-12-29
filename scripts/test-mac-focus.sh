#!/usr/bin/env bash
# Text fields and the keyboard in a Mac window with a sidebar, a form, an inspector and a search field, against real AppKit:
#   (1) Tab goes from the sidebar through the form, the inspector and the search field round to the sidebar, and back
#   (2) `bk_native_text_set_focus` selects a field's text and scrolls to it; an id without a field, or with a field that
#       can't be seen, and the field that has the keyboard already, change nothing
#   (3) what an input method is still composing stays in its field when the keyboard goes, and the app gets it
#   (4) the keyboard goes from a field that is gone to the page, and new panes leave a field's selection alone
#   (5) a password shows dots, is not given to VoiceOver and can't be copied
#   (6) the caret blinks without a frame of the app
#   (7) the menu's Undo takes the field's typing and then the app's steps, and is dimmed when there are none
#   (8) Control+Tab leaves a text area
#   (9) Return selects the text of a field and Escape leaves it alone: both keep the keyboard there
#   (10) with the system's keyboard navigation on, Tab goes to switches and buttons too, and scrolls to them
#   (11) Control+Down is for a list that has the keyboard, and a page down without one
#   (12) a docked field leaves the list alone and the last field in the list scrolls no further than the end
# The test never comes to the front and never touches the clipboard.
set -euo pipefail
. "$(dirname "$0")/lib-test-harness.sh"
test_harness_init bk_focus_mac

cat > "$TMP_DIR/harness.m" <<'EOF'
#import <objc/runtime.h>
#define BK_HARNESS_FAIL_PREFIX "FOCUS_MAC_FAIL"
#include "mac_harness.h"
#define PASS(msg) fprintf(stderr, "PASS: %s\n", msg)

enum { ONE = 1, TWO, PASSWORD, AREA, FAR, INSP, FIELDS }; // ids; FAR lies below the window, INSP in the inspector
enum { FORM = 77, INSPECTOR = 78 };
static const float kY[FIELDS] = {0, 40, 80, 120, 160, 1200, 40};

static uint64_t h;
static NSWindow *win;
static NSView *canvas;
static NSString *text[FIELDS];
static uint32_t rev[FIELDS];
static BOOL gone[FIELDS], covered[FIELDS];
static uint32_t drawn, submitted, switched;
static BOOL controls, fullKeys; // a switch below the window and a button in the inspector; keyboard navigation is on
enum { SWITCH = 201, BUTTON };

static void spin(double s) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }

static NSView *find(NSView *root, NSString *cls) {
    if ([root.className isEqualToString:cls]) return root;
    for (NSView *v in root.subviews) { NSView *f = find(v, cls); if (f) return f; }
    return nil;
}

static BkNativeScrollRegion region(uint32_t id, float x, float w, float content) {
    BkNativeScrollRegion r = {0};
    r.scroll_id = id; r.flags = BK_NSV_BOUNCE_Y | BK_NSV_SHOW_IND_Y;
    r.x = r.clip_x = x; r.w = r.clip_w = r.content_w = w; r.h = r.clip_h = 500.0f; r.content_h = content;
    return r;
}

static double offset(void) { double y = 0.0; bk_native_scroll_poll(h, FORM, NULL, &y, NULL, NULL); return y; }

// One frame, the way ui_runtime_mac_render.blood makes it.
static void draw(void) {
    drawn++;
    BkNativeScrollRegion r[2] = { region(FORM, 200, 400, 1400), region(INSPECTOR, 610, 280, 300) };
    bk_native_scroll_sync(h, r, 2, NULL, 0);
    BkNativeTextField f[FIELDS] = {0};
    NSMutableData *sb = [NSMutableData dataWithBytes:"Name" length:4];
    size_t n = 0;
    for (uint32_t i = ONE; i < FIELDS; i++) {
        if (gone[i]) continue;
        BkNativeTextField *t = &f[n++];
        t->field_id = i;
        t->flags = i == PASSWORD ? BK_NTF_PLAIN | BK_NTF_SECURE : (i == AREA ? BK_NTF_MULTILINE : BK_NTF_PLAIN);
        t->x = i == INSP ? 650.0f : 250.0f; t->y = kY[i] - (float)(i == INSP ? 0.0 : offset()); t->w = 200.0f; t->h = i == AREA ? 80.0f : 20.0f;
        if (covered[i] || t->y + t->h <= 0.0f || t->y >= 500.0f) t->flags |= BK_NTF_OCCLUDED;
        else { t->clip_x = t->x; t->clip_y = t->y; t->clip_w = t->w; t->clip_h = t->h; }
        t->font_size_pt = 13.0f; t->label_len = 4u; t->edit_rev = rev[i];
        NSData *d = [text[i] dataUsingEncoding:NSUTF8StringEncoding];
        t->text_off = (uint32_t)sb.length; t->text_len = (uint32_t)d.length;
        [sb appendData:d];
    }
    bk_native_text_sync(h, f, n, NULL, 0, sb.bytes, sb.length);
    BkNativeControl c[2] = {0};
    c[0].control_id = SWITCH; c[0].kind = BK_NCTL_KIND_SWITCH; c[0].x = 250.0f; c[0].y = 1300.0f - (float)offset();
    c[1].control_id = BUTTON; c[1].kind = BK_NCTL_KIND_BUTTON; c[1].x = 650.0f; c[1].y = 200.0f;
    for (int i = 0; i < 2; i++) {
        c[i].w = 60.0f; c[i].h = 24.0f; c[i].label_len = 4u;
        if (c[i].y >= 500.0f || c[i].y <= -24.0f) c[i].flags |= BK_NCTL_OCCLUDED;
        else { c[i].clip_x = c[i].x; c[i].clip_y = c[i].y; c[i].clip_w = c[i].w; c[i].clip_h = c[i].h; }
    }
    bk_native_controls_sync(h, c, controls ? 2 : 0, NULL, 0, (const uint8_t *)"Name", 4);
    BkFrameHeader hdr = {0};
    hdr.width_pt = 900; hdr.height_pt = 500; hdr.backing_scale = 2.0f;
    bk_present_frame(h, &hdr, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
}

static uint32_t readEvents(void) {
    BkEvent evs[256];
    uint32_t n = bk_poll_events(h, evs, 256, 0);
    for (uint32_t i = 0; i < n; i++) {
        if (evs[i].kind == BK_EV_NATIVE_TEXT_SUBMITTED) submitted++;
        if (evs[i].kind == BK_EV_NATIVE_CONTROL_CHANGED && evs[i].a == SWITCH) switched++;
        if (evs[i].kind != BK_EV_NATIVE_TEXT_CHANGED || evs[i].a >= FIELDS) continue;
        char buf[256];
        buf[bk_event_text_copy(h, evs[i].text_off, evs[i].text_len, (uint8_t *)buf, sizeof(buf) - 1)] = 0;
        text[evs[i].a] = @(buf);
        rev[evs[i].a] = evs[i].c & BK_NTF_POLL_REV_MASK;
    }
    return n;
}
static void frames(void) { draw(); for (int i = 0; i < 5; i++) { spin(0.02); if (readEvents()) draw(); } }

static NSTextView *editor(void) { return [win.firstResponder isKindOfClass:[NSTextView class]] ? (NSTextView *)win.firstResponder : nil; }

// Who has the keyboard: the text of the field, or a class.
static NSString *who(void) {
    NSTextView *e = editor();
    if (e) return e.isFieldEditor ? ((NSTextField *)e.delegate).stringValue : e.string;
    return win.firstResponder.className;
}
static NSString *sel(void) { return NSStringFromRange(editor().selectedRange); }
static void focus(uint32_t id) { bk_native_text_set_focus(h, id, 1u); frames(); }

static void press(unsigned short code, unichar ch, NSEventModifierFlags mods) {
    NSString *s = [NSString stringWithCharacters:&ch length:1];
    [win sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                   timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:win.windowNumber context:nil
                                  characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:code]];
    frames();
}
static void tab(BOOL back) { press(48, back ? 0x19 : '\t', back ? NSEventModifierFlagShift : 0); }

static void keyboardNavigation(void) {
    method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(isFullKeyboardAccessEnabled)), imp_implementationWithBlock(^BOOL(id a) { return fullKeys; }));
    // AppKit asks the system itself for its own controls
    for (Class c in @[[NSButton class], [NSSwitch class]]) {
        class_replaceMethod(c, @selector(canBecomeKeyView), imp_implementationWithBlock(^BOOL(NSControl *v) {
            return fullKeys && v.acceptsFirstResponder && v.window && !v.hiddenOrHasHiddenAncestor;
        }), "c@:");
    }
}

static void panes(BOOL inspector) {
    BkMacSplitConfig c = {0};
    c.flags = BK_MSPLIT_ENABLED | BK_MSPLIT_HAS_SIDEBAR | BK_MSPLIT_SIDEBAR_OPEN | (inspector ? BK_MSPLIT_HAS_INSPECTOR | BK_MSPLIT_INSPECTOR_OPEN : 0u);
    bk_mac_split_sync(h, &c, NULL, 0);
}

static void chrome(void) {
    BkMacSidebarItem item = {0};
    item.item_id = 1u; item.kind = BK_MSBL_ITEM_ROW; item.label_len = 3u;
    BkMacSidebarConfig sc = {0};
    sc.flags = BK_MSBL_ENABLED; sc.selected_id = 1u;
    bk_mac_sidebar_sync(h, &sc, &item, 1, NULL, 0, (const uint8_t *)"One", 3);
    BkMacToolbarItem search = {0};
    search.kind = BK_MTB_ITEM_SEARCH; search.item_id = 31u; search.label_len = 6u; search.preferred_w = 180.0f;
    BkMacToolbarConfig tc = {0};
    tc.flags = BK_MTB_ENABLED;
    bk_mac_toolbar_sync(h, &tc, &search, 1, NULL, 0, (const uint8_t *)"Search", 6);
}

static void testFocusScrollOwner(void) {
    BkNativeScrollRegion r = region(FORM, 200, 400, 900);
    r.y = r.clip_y = 60;
    r.h = r.clip_h = 300;
    r.flags |= BK_NSV_SET_OFFSET;
    bk_native_scroll_sync(h, &r, 1, NULL, 0);
    BkNativeTextField f[3] = {0};
    for (int i = 0; i < 3; i++) {
        f[i].field_id = 101 + i;
        f[i].x = f[i].clip_x = 250;
        f[i].w = f[i].clip_w = 200;
        f[i].h = f[i].clip_h = 20;
        f[i].font_size_pt = 13;
    }
    f[0].y = f[0].clip_y = 400; // below the viewport, in the same column
    f[1].y = f[1].clip_y = 340; // over the last visible row
    f[1].flags = BK_NTF_DOCKED;
    f[2].y = 940; // last 20 points of the 900-point document
    f[2].flags = BK_NTF_OCCLUDED;
    f[2].clip_w = f[2].clip_h = 0;
    bk_native_text_sync(h, f, 3, NULL, 0, NULL, 0);
    BkFrameHeader hdr = {.width_pt = 900, .height_pt = 500, .backing_scale = 2};
    bk_present_frame(h, &hdr, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
    for (uint32_t field = 101; field <= 103; field++) {
        bk_native_text_set_focus(h, field, 1);
        CHECK(bk_native_text_is_focused(h, field), "(12) field %u never took focus", field);
        double expected = field == 103 ? 600.0 : 0.0;
        CHECK(fabs(offset() - expected) < 0.5, "(12) field %u left the list at %.1f, expected %.1f", field, offset(), expected);
    }
    PASS("focus leaves the list still below and over it, and stops at its last row");
}

int main(void) {
    @autoreleasepool {
        setenv("BK_BACKGROUND", "1", 1);
        [NSApplication sharedApplication];
        // With no other window in front, the system itself brings a regular app forward
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(setActivationPolicy:)), imp_implementationWithBlock(^BOOL(id a, NSApplicationActivationPolicy p) { (void)a; (void)p; return YES; }));
        h = bk_window_create((const uint8_t *)"Focus", 5, 900, 500, 400, 300, 0u, BK_WINF_NO_ACTIVATE);
        CHECK(h != 0, "no window");
        win = NSApp.windows.firstObject;
        // AppKit asks for the key window before it moves the keyboard, and the real one would be in front
        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(keyWindow)), imp_implementationWithBlock(^NSWindow *(id a) { return win; }));
        // The keys scroll the list under the pointer, and the real one may be anywhere, above the inspector too
        method_setImplementation(class_getInstanceMethod([NSWindow class], @selector(mouseLocationOutsideOfEventStream)), imp_implementationWithBlock(^NSPoint(id a) { return NSMakePoint(-100.0, -100.0); }));
        text[ONE] = @"one"; text[TWO] = @"two"; text[PASSWORD] = @"secret"; text[AREA] = @"area"; text[FAR] = @"far"; text[INSP] = @"insp";
        panes(YES); chrome();
        bk_mac_page_keys(h, 0u);
        frames();
        [win orderBack:nil];
        frames();
        canvas = find(win.contentView, @"BKCanvasView");
        NSString *side = @"BKMacSourceListOutlineView";
        NSSearchField *search = nil;
        for (NSToolbarItem *t in win.toolbar.items) if ([t isKindOfClass:[NSSearchToolbarItem class]]) search = ((NSSearchToolbarItem *)t).searchField;
        CHECK(canvas && search && [who() isEqual:side], "the window starts with the keyboard in %@", who());

        // (1) A text area takes Tab as a letter, so it comes last here
        gone[AREA] = YES; frames();
        for (NSString *w in @[@"one", @"two", @"secret", @"far", @"insp", @"", side, @"one"]) { tab(NO); CHECK([who() isEqual:w], "(1) Tab went to %@, not %@", who(), w); }
        for (NSString *w in @[side, @"", @"insp", @"far", @"secret", @"two", @"one"]) { tab(YES); CHECK([who() isEqual:w], "(1) Shift+Tab went to %@, not %@", who(), w); }
        gone[AREA] = NO; frames();
        PASS("Tab goes round the window");

        // (2)
        focus(TWO);
        CHECK([who() isEqual:@"two"] && [sel() isEqual:@"{0, 3}"], "(2) %@ %@", who(), sel());
        editor().selectedRange = NSMakeRange(1, 1);
        focus(TWO); focus(99u);
        CHECK([who() isEqual:@"two"] && [sel() isEqual:@"{1, 1}"], "(2) asked again: %@ %@", who(), sel());
        covered[ONE] = YES; frames(); focus(ONE); covered[ONE] = NO;
        CHECK([who() isEqual:@"two"], "(2) a covered field got the keyboard");
        focus(AREA);
        CHECK([who() isEqual:@"area"] && [sel() isEqual:@"{4, 0}"], "(2) %@ %@", who(), sel());
        focus(FAR);
        CHECK([who() isEqual:@"far"] && offset() >= 1200 + 20 - 500 && offset() < 1200, "(2) %@ with the form at %.0f", who(), offset());
        focus(ONE);
        CHECK(offset() <= 40.0, "(2) the form is still at %.0f", offset());
        [win makeFirstResponder:search];
        bk_native_text_set_focus(h, 0u, 0u);
        CHECK(win.firstResponder == canvas, "(2) unfocus left the keyboard with %@", who());
        [win makeFirstResponder:find(win.contentView, side)];
        bk_native_text_set_focus(h, 0u, 0u);
        CHECK([who() isEqual:side], "(2) unfocus took the keyboard from the sidebar");
        PASS("focus and unfocus");

        // (3)
        for (NSNumber *from in @[@(ONE), @(AREA)]) {
            int f = from.intValue;
            focus((uint32_t)f);
            editor().selectedRange = NSMakeRange(editor().string.length, 0);
            [editor() setMarkedText:@"ni" selectedRange:NSMakeRange(2, 0) replacementRange:NSMakeRange(NSNotFound, 0)];
            CHECK(editor().hasMarkedText, "(3) not composing");
            frames();
            focus(TWO);
            CHECK([text[f] hasSuffix:@"ni"], "(3) the app has '%@'", text[f]);
            CHECK([who() isEqual:@"two"] && [sel() isEqual:@"{0, 3}"] && !editor().hasMarkedText, "(3) %@ %@", who(), sel());
            focus((uint32_t)f);
            CHECK(!editor().hasMarkedText, "(3) field %d is still composing", f);
        }
        PASS("composed text stays in its field");

        // (4)
        focus(TWO);
        editor().selectedRange = NSMakeRange(2, 0);
        panes(NO); frames();
        CHECK([who() isEqual:@"two"] && [sel() isEqual:@"{2, 0}"], "(4) after the panes: %@ %@", who(), sel());
        panes(YES); frames();
        CHECK([who() isEqual:@"two"] && [sel() isEqual:@"{2, 0}"], "(4) after the panes: %@ %@", who(), sel());
        gone[TWO] = YES; frames(); gone[TWO] = NO; frames();
        CHECK(win.firstResponder == canvas, "(4) a field that is gone left the keyboard with %@", who());
        PASS("a field that goes, and new panes");

        // (5)
        focus(PASSWORD);
        NSSecureTextField *pw = (NSSecureTextField *)find(win.contentView, @"BKMacHostedSecureField");
        CHECK([pw isKindOfClass:[NSSecureTextField class]] && [pw.cell isKindOfClass:[NSSecureTextFieldCell class]] && [who() isEqual:@"secret"], "(5) %@", pw);
        for (id e in @[pw, pw.cell, editor()]) {
            id v = [e accessibilityValue];
            CHECK(![[v description] containsString:@"secret"], "(5) %@ gives VoiceOver '%@'", [e className], v);
        }
        NSPasteboard *own = [NSPasteboard pasteboardWithUniqueName];
        [editor() selectAll:nil];
        for (NSString *a in @[@"copy:", @"cut:"]) {
            NSMenuItem *m = [[NSMenuItem alloc] initWithTitle:@"" action:NSSelectorFromString(a) keyEquivalent:@""];
            CHECK(![editor() validateUserInterfaceItem:m], "(5) %@ is on in a password", a);
        }
        BOOL wrote = [editor() writeSelectionToPasteboard:own types:@[NSPasteboardTypeString]];
        CHECK(!wrote || ![[own stringForType:NSPasteboardTypeString] containsString:@"secret"], "(5) the password can be copied");
        [own releaseGlobally];
        PASS("password");

        // (6)
        focus(ONE); frames(); spin(0.5); readEvents();
        uint32_t least = UINT32_MAX;
        // Other apps' windows wake the app now and then, a caret would in every try
        for (int try = 0; try < 5 && least > 1u; try++) {
            uint32_t before = drawn;
            for (int i = 0; i < 100; i++) { spin(0.02); if (readEvents()) draw(); }
            least = MIN(least, drawn - before);
        }
        CHECK(least <= 1u, "(6) %u frames in 2 s with a caret", least);
        PASS("no frames for the caret");

        // (7)
        NSMenuItem *undo = [[NSMenuItem alloc] initWithTitle:@"" action:@selector(undo:) keyEquivalent:@""];
        for (NSNumber *n in @[@(FAR), @(TWO), @(AREA)]) {
            focus(n.unsignedIntValue);
            [(id)canvas validateUserInterfaceItem:undo];
            CHECK([undo.title hasPrefix:@"Undo"], "(7) '%@'", undo.title);
        }
        PASS("Undo has a title");
        bk_undo_register(h, 1u, (const uint8_t *)"Rename", 6);
        bk_native_text_set_focus(h, 0u, 0u); frames();
        CHECK([(id)canvas validateUserInterfaceItem:undo] && [undo.title isEqualToString:@"Undo Rename"], "(7) the page gives '%@'", undo.title);
        for (NSNumber *n in @[@(FAR), @(AREA)]) {
            focus(n.unsignedIntValue);
            // What the tests above typed there
            while ([editor().undoManager.undoMenuItemTitle isEqualToString:@"Undo Typing"]) [canvas tryToPerform:@selector(undo:) with:nil];
            CHECK([(id)canvas validateUserInterfaceItem:undo] && [undo.title isEqualToString:@"Undo Rename"], "(7) an untouched field gives '%@'", undo.title);
            [editor() insertText:@"typed" replacementRange:editor().selectedRange]; spin(0.1);
            CHECK([(id)canvas validateUserInterfaceItem:undo] && [undo.title isEqualToString:@"Undo Typing"], "(7) after typing '%@'", undo.title);
            [canvas tryToPerform:@selector(undo:) with:nil]; frames();
            CHECK(bk_undo_can_undo(h), "(7) Undo took the app's step before the typing");
        }
        [canvas tryToPerform:@selector(undo:) with:nil];
        CHECK(!bk_undo_can_undo(h), "(7) Undo left the app's step");
        PASS("Undo takes the typing and then the app's steps");

        // (8)
        focus(AREA);
        press(48, '\t', NSEventModifierFlagControl);
        CHECK(!text[AREA] || ![text[AREA] containsString:@"\t"], "(8) the area has '%@'", text[AREA]);
        CHECK(editor().isFieldEditor && [who() isEqual:text[FAR]], "(8) Control+Tab went to %@", who());
        focus(AREA);
        press(48, 0x19, NSEventModifierFlagControl | NSEventModifierFlagShift);
        CHECK([who() isEqual:@"secret"], "(8) Control+Shift+Tab went to %@", who());
        PASS("Control+Tab out of a text area");

        // (9)
        text[ONE] = @"one"; frames();
        focus(ONE);
        editor().selectedRange = NSMakeRange(1, 0);
        press(53, 27, 0);
        CHECK([who() isEqual:@"one"] && [sel() isEqual:@"{1, 0}"], "(9) after Escape: %@ %@", who(), sel());
        submitted = 0u;
        press(36, '\r', 0);
        CHECK([who() isEqual:@"one"] && [sel() isEqual:@"{0, 3}"] && submitted == 1u, "(9) after Return: %@ %@, %u", who(), sel(), submitted);
        text[ONE] = @""; frames(); // as a chat's field does it
        CHECK(editor().isFieldEditor && [who() isEqual:@""], "(9) emptied after Return: %@", who());
        PASS("Return and Escape in a field");

        // (10)
        keyboardNavigation();
        controls = YES; frames();
        focus(FAR);
        tab(NO);
        CHECK([who() isEqual:text[INSP]], "(10) without keyboard navigation Tab went to %@", who());
        fullKeys = YES; controls = NO; frames(); controls = YES; frames();
        focus(ONE); focus(FAR);
        double was = offset();
        tab(NO);
        CHECK([win.firstResponder isKindOfClass:[NSSwitch class]], "(10) Tab went to %@", who());
        CHECK(offset() > was && 1324.0 - offset() <= 500.0, "(10) the switch lies at %.0f", 1300.0 - offset());
        press(49, ' ', 0);
        CHECK(switched == 1u, "(10) Space turned the switch %u times", switched);
        tab(NO);
        CHECK([who() isEqual:text[INSP]], "(10) Tab from the switch went to %@", who());
        tab(NO);
        CHECK([win.firstResponder isKindOfClass:[NSButton class]], "(10) Tab from the inspector's field went to %@", who());
        tab(YES); tab(YES);
        CHECK([win.firstResponder isKindOfClass:[NSSwitch class]], "(10) Shift+Tab went to %@", who());
        controls = NO; frames();
        CHECK(win.firstResponder == canvas, "(10) a switch that is gone left the keyboard with %@", who());
        PASS("Tab to switches and buttons");

        // (11)
        focus(ONE); // scrolls to the top
        bk_native_text_set_focus(h, 0u, 0u); frames();
        double top = offset();
        bk_mac_page_keys(h, FORM);
        press(125, NSDownArrowFunctionKey, NSEventModifierFlagControl | NSEventModifierFlagFunction | NSEventModifierFlagNumericPad); spin(0.5);
        CHECK(offset() == top, "(11) Control+Down scrolled a list to %.0f", offset());
        bk_mac_page_keys(h, 0u);
        press(125, NSDownArrowFunctionKey, NSEventModifierFlagControl | NSEventModifierFlagFunction | NSEventModifierFlagNumericPad); spin(0.5);
        CHECK(offset() > top, "(11) Control+Down did not scroll a page");
        PASS("Control+Down");
        testFocusScrollOwner();

        CHECK(!NSApp.active, "the test came to the front");
        bk_window_destroy(h);
        fprintf(stderr, "FOCUS_MAC_PASS\n");
    }
    return 0;
}
EOF

echo "[test-mac-focus] Compiling native macOS host + test harness (-Werror)..."
mac_host_compile "$TMP_DIR/focus_test" "$TMP_DIR/harness.m" \
    -fmodules -O2 -Wno-unused-function -Wno-unused-parameter -Wno-unused-variable -Wno-deprecated-declarations

echo "[test-mac-focus] Running live macOS test..."
OUT="$("$TMP_DIR/focus_test" 2>&1 || true)"
echo "$OUT"
if ! echo "$OUT" | grep -q "FOCUS_MAC_PASS"; then
    echo "error: macOS focus test failed" >&2
    exit 1
fi
