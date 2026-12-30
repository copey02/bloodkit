
// ----------------------------------------------------------------------------
// Native iOS Services: Haptics, Clipboard, A11y, Alerts, Share, Color Picker
// ----------------------------------------------------------------------------

void bk_set_cursor(uint64_t handle, uint32_t cursor_kind) {
    (void)handle; (void)cursor_kind;
}

static UIFeedbackGenerator *bk_ios_feedback_generator(uint32_t pattern) {
    static UISelectionFeedbackGenerator *s_sel = nil;
    static UINotificationFeedbackGenerator *s_notif = nil;
    static UIImpactFeedbackGenerator *s_imp[5] = {nil, nil, nil, nil, nil};
    switch (pattern) {
        case BK_HAPTIC_LEVEL:
            if (!s_sel) s_sel = [[UISelectionFeedbackGenerator alloc] init];
            return s_sel;
        case BK_HAPTIC_SUCCESS:
        case BK_HAPTIC_WARNING:
        case BK_HAPTIC_ERROR:
            if (!s_notif) s_notif = [[UINotificationFeedbackGenerator alloc] init];
            return s_notif;
        default: {
            int idx = 0;
            UIImpactFeedbackStyle st = UIImpactFeedbackStyleLight;
            if (pattern == BK_HAPTIC_GENERIC) { idx = 1; st = UIImpactFeedbackStyleMedium; }
            else if (pattern == BK_HAPTIC_HEAVY) { idx = 2; st = UIImpactFeedbackStyleHeavy; }
            else if (pattern == BK_HAPTIC_RIGID) { idx = 3; st = UIImpactFeedbackStyleRigid; }
            else if (pattern == BK_HAPTIC_SOFT) { idx = 4; st = UIImpactFeedbackStyleSoft; }
            if (!s_imp[idx]) s_imp[idx] = [[UIImpactFeedbackGenerator alloc] initWithStyle:st];
            return s_imp[idx];
        }
    }
}

// UIKit remains the fallback on devices without a haptic engine. Do not
// load the framework or change the audio session when opening the app.
static BOOL bk_haptics_probed, bk_haptics_started;
static CHHapticEngine *bk_engine;
static id<CHHapticPatternPlayer> bk_players[8][8];
static Class bk_parameter, bk_event, bk_pattern;
static NSString *bk_intensity, *bk_sharpness, *bk_transient;
static double bk_haptic_retry;
static NSString *bk_haptic_constant(void *lib, const char *name) {
    NSString *__unsafe_unretained const *v = (NSString *__unsafe_unretained const *)dlsym(lib, name);
    return v ? *v : nil;
}
static void bk_haptic_reset(void) {
    bk_haptics_started = NO;
    for (int i = 0; i < 8; ++i) for (int j = 0; j < 8; ++j) bk_players[i][j] = nil;
}
// Once, on whichever thread needs it first. Another one that asks meanwhile waits for it.
static void bk_haptic_load(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        bk_haptics_probed = YES;
        void *lib = dlopen("/System/Library/Frameworks/CoreHaptics.framework/CoreHaptics", RTLD_LAZY | RTLD_LOCAL);
        if (!lib) return;
        Class engine = NSClassFromString(@"CHHapticEngine");
        if (![[engine capabilitiesForHardware] supportsHaptics]) return;
        bk_parameter = NSClassFromString(@"CHHapticEventParameter");
        bk_event = NSClassFromString(@"CHHapticEvent");
        bk_pattern = NSClassFromString(@"CHHapticPattern");
        bk_intensity = bk_haptic_constant(lib, "CHHapticEventParameterIDHapticIntensity");
        bk_sharpness = bk_haptic_constant(lib, "CHHapticEventParameterIDHapticSharpness");
        bk_transient = bk_haptic_constant(lib, "CHHapticEventTypeHapticTransient");
        if (!bk_intensity || !bk_sharpness || !bk_transient || !bk_parameter || !bk_event || !bk_pattern) return;
        bk_engine = [(CHHapticEngine *)[engine alloc] initAndReturnError:nil];
        bk_engine.playsHapticsOnly = YES;
        bk_engine.autoShutdownEnabled = YES;
        bk_engine.resetHandler = ^{ dispatch_async(dispatch_get_main_queue(), ^{ bk_haptic_reset(); }); };
        bk_engine.stoppedHandler = ^(CHHapticEngineStoppedReason reason) {
            (void)reason;
            dispatch_async(dispatch_get_main_queue(), ^{ bk_haptics_started = NO; });
        };
    });
}
// Has the engine running before the first tick, which would wait for it otherwise. It shuts down by itself when nothing plays.
static void bk_haptic_warm(void) {
    static BOOL warming; // of the main thread, like the rest
    if (warming || bk_haptics_started || CACurrentMediaTime() < bk_haptic_retry) return;
    warming = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        bk_haptic_load();
        if (!bk_engine) return; // no such engine here, and none to ask for again
        [bk_engine startWithCompletionHandler:^(NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                warming = NO;
                bk_haptics_started = !error;
                if (error) bk_haptic_retry = CACurrentMediaTime() + 2;
            });
        }];
    });
}
static BOOL bk_play_tick(float intensity, float sharpness) {
    bk_haptic_load();
    if (!bk_engine || CACurrentMediaTime() < bk_haptic_retry) return NO;
    if (!bk_haptics_started) {
        bk_haptics_started = [bk_engine startAndReturnError:nil];
        if (!bk_haptics_started) { bk_haptic_retry = CACurrentMediaTime() + 2; return NO; }
    }
    int i = (int)lroundf(fminf(1, fmaxf(0, intensity)) * 7);
    int j = (int)lroundf(fminf(1, fmaxf(0, sharpness)) * 7);
    if (!bk_players[i][j]) {
        NSArray *params = @[
            [(CHHapticEventParameter *)[bk_parameter alloc] initWithParameterID:bk_intensity value:i / 7.f],
            [(CHHapticEventParameter *)[bk_parameter alloc] initWithParameterID:bk_sharpness value:j / 7.f]
        ];
        CHHapticEvent *event = [(CHHapticEvent *)[bk_event alloc] initWithEventType:bk_transient parameters:params relativeTime:0];
        if (!event) return NO;
        CHHapticPattern *pattern = [(CHHapticPattern *)[bk_pattern alloc] initWithEvents:@[event] parameters:@[] error:nil];
        if (pattern) bk_players[i][j] = [bk_engine createPlayerWithPattern:pattern error:nil];
    }
    if ([bk_players[i][j] startAtTime:0 error:nil]) return YES;
    bk_players[i][j] = nil;
    bk_haptic_retry = CACurrentMediaTime() + 2;
    return NO;
}
static void bk_ios_tick(float intensity, float sharpness) {
    if (bk_play_tick(intensity, sharpness)) return;
    UIImpactFeedbackGenerator *gen = (UIImpactFeedbackGenerator *)bk_ios_feedback_generator(
        intensity > 0.5f ? BK_HAPTIC_GENERIC : BK_HAPTIC_ALIGNMENT);
    [gen impactOccurred];
    [gen prepare];
}

void bk_haptic_prepare(uint64_t handle, uint32_t pattern) {
    (void)handle;
    @autoreleasepool {
        UIFeedbackGenerator *gen = bk_ios_feedback_generator(pattern);
        [gen prepare];
        bk_haptic_warm();
    }
}

void bk_haptic(uint64_t handle, uint32_t pattern) {
    (void)handle;
    @autoreleasepool {
        UIFeedbackGenerator *gen = bk_ios_feedback_generator(pattern);
        // Fire first, then re-arm the Taptic Engine for the next impact (prepare before
        // impactOccurred does not shorten that impact's latency).
        switch (pattern) {
            case BK_HAPTIC_LEVEL:
                [(UISelectionFeedbackGenerator *)gen selectionChanged];
                break;
            case BK_HAPTIC_SUCCESS:
            case BK_HAPTIC_WARNING:
            case BK_HAPTIC_ERROR: {
                UINotificationFeedbackType nt = (pattern == BK_HAPTIC_SUCCESS) ? UINotificationFeedbackTypeSuccess :
                                                (pattern == BK_HAPTIC_WARNING) ? UINotificationFeedbackTypeWarning :
                                                UINotificationFeedbackTypeError;
                [(UINotificationFeedbackGenerator *)gen notificationOccurred:nt];
                break;
            }
            default:
                [(UIImpactFeedbackGenerator *)gen impactOccurred];
                break;
        }
        [gen prepare];
    }
}

void bk_clipboard_set_text(const uint8_t *text, size_t text_len) {
    if (!text || text_len == 0) return;
    @autoreleasepool {
        NSString *s = [[NSString alloc] initWithBytes:text length:text_len encoding:NSUTF8StringEncoding];
        if (s) bk_clipboard_put(s);
    }
}

static void bk_clipboard_put(NSString *s) {
    if (bk_clipboard_is_own()) bk_own_clipboard_put(s);
    else [UIPasteboard generalPasteboard].string = s;
}

// UIKit's edit menu asks for the text when it is copied
void bk_canvas_selection(uint64_t handle, const uint8_t *text, size_t text_len) { (void)handle; (void)text; (void)text_len; }

static NSString *bk_clipboard_string(void) {
    if (bk_clipboard_is_own()) return bk_own_clipboard_string();
    return [UIPasteboard generalPasteboard].string;
}

void bk_set_ime_rect(uint64_t handle, float x_pt, float y_pt, float w_pt, float h_pt) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        slot->canvas.imeRectPt = CGRectMake(x_pt, y_pt, w_pt, h_pt);
    }
}

void bk_set_a11y_nodes(uint64_t handle,
                       const BkAxNode *nodes, size_t node_count,
                       const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        [cv updateA11yNodes:nodes count:node_count strings:strings len:strings_len];
    }
}

// Desktop menu bar / file panel stubs on iOS
void bk_menu_bar_begin(void) {}
uint32_t bk_menu_bar_add_menu(const uint8_t *title, size_t title_len) { (void)title; (void)title_len; return 0; }
void bk_menu_bar_add_item(uint32_t menu_idx, uint32_t item_id, const uint8_t *title, size_t title_len, const uint8_t *key_equiv, size_t key_len, uint32_t mods) {
    (void)menu_idx; (void)item_id; (void)title; (void)title_len; (void)key_equiv; (void)key_len; (void)mods;
}
void bk_menu_bar_add_separator(uint32_t menu_idx) { (void)menu_idx; }
uint32_t bk_menu_bar_add_standard_app_menu(const uint8_t *app_name, size_t app_name_len,
                                           uint32_t has_settings, uint32_t settings_id, uint32_t quit_id) {
    (void)app_name; (void)app_name_len; (void)has_settings; (void)settings_id; (void)quit_id;
    return 0u;
}
uint32_t bk_menu_bar_add_standard_edit_menu(void) { return 0u; }
uint32_t bk_menu_bar_add_standard_window_menu(void) { return 0u; }
uint32_t bk_menu_bar_add_standard_help_menu(const uint8_t *app_name, size_t app_name_len) {
    (void)app_name; (void)app_name_len; return 0u;
}
uint32_t bk_menu_bar_add_submenu(uint32_t parent_menu_idx, const uint8_t *title, size_t title_len) {
    (void)parent_menu_idx; (void)title; (void)title_len; return 0;
}
void bk_menu_bar_add_item_ex(uint32_t menu_idx, uint32_t item_id,
                             const uint8_t *title, size_t title_len,
                             const uint8_t *key_equiv, size_t key_len,
                             uint32_t mods,
                             const uint8_t *symbol, size_t sym_len,
                             uint32_t flags) {
    (void)menu_idx; (void)item_id; (void)title; (void)title_len;
    (void)key_equiv; (void)key_len; (void)mods; (void)symbol; (void)sym_len; (void)flags;
}
void bk_menu_bar_finish(uint64_t handle) { (void)handle; }

// Transient UIButton anchor that presents a native iOS UIMenu from any (x, y) point via
// UIControl.performPrimaryAction (iOS 17.4+) and cleans itself up as soon as the menu ends.
@interface BKIOSMenuAnchorButton : UIButton
@end

@implementation BKIOSMenuAnchorButton
- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction
        willEndForConfiguration:(UIContextMenuConfiguration *)configuration
                       animator:(id<UIContextMenuInteractionAnimating>)animator {
    [super contextMenuInteraction:interaction willEndForConfiguration:configuration animator:animator];
    __weak typeof(self) weakSelf = self;
    void (^cleanup)(void) = ^{
        [weakSelf removeFromSuperview];
    };
    if (animator) {
        [animator addCompletion:cleanup];
    } else {
        dispatch_async(dispatch_get_main_queue(), cleanup);
    }
}
@end

static BKIOSMenuAnchorButton *g_activeMenuAnchor = nil;

static void bk_split_menu_title_symbol(const BkContextMenuItem *it, const uint8_t *strings, size_t strings_len,
                                       NSString **outTitle, NSString **outSymbol) {
    *outTitle = @"";
    *outSymbol = nil;
    if (!it || it->title_len == 0 || (size_t)it->title_off + it->title_len > strings_len) return;
    NSString *raw = [[NSString alloc] initWithBytes:strings + it->title_off length:it->title_len encoding:NSUTF8StringEncoding];
    if (!raw) return;
    if (it->flags & 16u) {
        NSRange tab = [raw rangeOfString:@"\t"];
        if (tab.location != NSNotFound) {
            *outTitle = [raw substringToIndex:tab.location];
            *outSymbol = [raw substringFromIndex:tab.location + 1];
            return;
        }
    }
    *outTitle = raw;
}

@interface BKIOSMenuLevel : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, strong) UIImage *image;
@property (nonatomic, strong) NSMutableArray<UIMenuElement *> *current;
@property (nonatomic, strong) NSMutableArray<UIMenu *> *sections;
@property (nonatomic, assign) BOOL hasSeparator;
@end
@implementation BKIOSMenuLevel
@end

static UIMenu *bk_ios_uimenu_finish(BKIOSMenuLevel *level) {
    NSMutableArray<UIMenuElement *> *children = level.current;
    if (level.hasSeparator) {
        if (level.current.count > 0u) {
            [level.sections addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil
                                                    options:UIMenuOptionsDisplayInline
                                                   children:[level.current copy]]];
            [level.current removeAllObjects];
        }
        children = [level.sections mutableCopy];
    }
    return [UIMenu menuWithTitle:(level.title ?: @"") image:level.image identifier:nil options:0 children:children];
}

static UIMenu *bk_build_ios_uimenu(uint64_t handle, const BkContextMenuItem *items, size_t item_count,
                                   const uint8_t *strings, size_t strings_len) {
    BKIOSMenuLevel *root = [[BKIOSMenuLevel alloc] init];
    root.title = @"";
    root.current = [NSMutableArray array];
    root.sections = [NSMutableArray array];
    NSMutableArray<BKIOSMenuLevel *> *stack = [NSMutableArray arrayWithObject:root];

    for (size_t i = 0; i < item_count; i++) {
        const BkContextMenuItem *it = &items[i];
        BKIOSMenuLevel *level = stack.lastObject;
        if (it->flags & 64u) { // SUBMENU_END
            if (stack.count > 1u) {
                BKIOSMenuLevel *child = stack.lastObject;
                [stack removeLastObject];
                BKIOSMenuLevel *parent = stack.lastObject;
                [parent.current addObject:bk_ios_uimenu_finish(child)];
            }
            continue;
        }
        if (it->flags & 1u) { // separator stays inside the current (sub)menu level
            level.hasSeparator = YES;
            if (level.current.count > 0u) {
                [level.sections addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil
                                                        options:UIMenuOptionsDisplayInline
                                                       children:[level.current copy]]];
                [level.current removeAllObjects];
            }
            continue;
        }
        NSString *title = nil;
        NSString *symName = nil;
        bk_split_menu_title_symbol(it, strings, strings_len, &title, &symName);
        UIImage *img = (symName.length > 0) ? [UIImage systemImageNamed:symName] : nil;
        if (it->flags & 32u) { // SUBMENU_BEGIN creates a real nested child UIMenu
            BKIOSMenuLevel *child = [[BKIOSMenuLevel alloc] init];
            child.title = title ?: @"";
            child.image = img;
            child.current = [NSMutableArray array];
            child.sections = [NSMutableArray array];
            [stack addObject:child];
            continue;
        }
        uint32_t itemId = it->item_id;
        UIAction *act = [UIAction actionWithTitle:(title ?: @"")
                                            image:img
                                       identifier:nil
                                          handler:^(UIAction *a) {
            (void)a;
            BkWindowSlot *s = bk_slot_get(handle);
            if (!s) return;
            BkEvent ev = {0};
            ev.kind = BK_EV_MENU_ACTION;
            ev.a = itemId;
            bk_slot_push_event(s, ev);
            [s->canvas requestDisplayLinkWake:YES];
        }];
        UIMenuElementAttributes attrs = 0;
        if (it->flags & 2u) attrs |= UIMenuElementAttributesDisabled;
        if (it->flags & 8u) attrs |= UIMenuElementAttributesDestructive;
        act.attributes = attrs;
        if (it->flags & 4u) act.state = UIMenuElementStateOn;
        [level.current addObject:act];
    }
    // Close any unclosed submenus defensively.
    while (stack.count > 1u) {
        BKIOSMenuLevel *child = stack.lastObject;
        [stack removeLastObject];
        BKIOSMenuLevel *parent = stack.lastObject;
        [parent.current addObject:bk_ios_uimenu_finish(child)];
    }
    return bk_ios_uimenu_finish(root);
}

/// Test seam: builds the nested UIKit UIMenu tree without presenting it.
UIMenu *bk_ios_build_uimenu(uint64_t handle, const BkContextMenuItem *items, size_t item_count,
                            const uint8_t *strings, size_t strings_len) {
    return bk_build_ios_uimenu(handle, items, item_count, strings, strings_len);
}

static void bk_ios_present_context_menu(uint64_t handle, float x_pt, float y_pt,
                                        const BkContextMenuItem *items, size_t item_count,
                                        const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || !items || item_count == 0) return;
    @autoreleasepool {
        BKIOSCanvasView *surface = [slot->canvas activeSurfaceCanvas] ?: slot->canvas;
        if (g_activeMenuAnchor) {
            [g_activeMenuAnchor removeFromSuperview];
            g_activeMenuAnchor = nil;
        }
        UIMenu *menu = bk_build_ios_uimenu(handle, items, item_count, strings, strings_len);
        if (!menu || menu.children.count == 0u) return;
        BKIOSMenuAnchorButton *anchor = [BKIOSMenuAnchorButton buttonWithType:UIButtonTypeSystem];
        CGFloat cx = fmax(1.0, fmin((CGFloat)x_pt, CGRectGetWidth(surface.bounds) - 1.0));
        CGFloat cy = fmax(1.0, fmin((CGFloat)y_pt, CGRectGetHeight(surface.bounds) - 1.0));
        anchor.frame = CGRectMake(cx, cy, 1.0, 1.0);
        anchor.alpha = 0.02;
        anchor.isAccessibilityElement = NO;
        anchor.showsMenuAsPrimaryAction = YES;
        anchor.menu = menu;
        [surface addSubview:anchor];
        g_activeMenuAnchor = anchor;
        // Tests can verify the active-surface anchoring without opening a real modal menu UI.
        if (!getenv("BK_TEST_SKIP_MENU_PRESENT")) [anchor performPrimaryAction];
    }
}

void bk_context_menu_show_from(uint64_t handle, float x_pt, float y_pt, float w_pt, float h_pt,
                               const BkContextMenuItem *items, size_t item_count,
                               const uint8_t *strings, size_t strings_len) {
    bk_ios_present_context_menu(handle, x_pt + w_pt * 0.5f, y_pt + h_pt * 0.5f, items, item_count, strings, strings_len);
}

void bk_context_menu_show(uint64_t handle, float x_pt, float y_pt,
                          const BkContextMenuItem *items, size_t item_count,
                          const uint8_t *strings, size_t strings_len) {
    bk_ios_present_context_menu(handle, x_pt, y_pt, items, item_count, strings, strings_len);
}

uint32_t bk_open_panel(uint64_t handle, const uint8_t *title, size_t title_len, uint32_t allow_dirs, uint8_t *out_path, size_t cap) {
    (void)title; (void)title_len; (void)out_path; (void)cap;
    BkWindowSlot *slot = bk_slot_get(handle);
    UIViewController *vc = bk_top_view_controller(slot);
    if (!vc) return 0;
    @autoreleasepool {
        NSArray<UTType *> *types = allow_dirs ? @[UTTypeFolder, UTTypeItem] : @[UTTypeItem];
        UIDocumentPickerViewController *dp = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
        if ([vc isKindOfClass:[BKIOSViewController class]]) {
            dp.delegate = (BKIOSViewController *)vc;
        }
        [vc presentViewController:dp animated:YES completion:nil];
        // Asynchronous on iOS: picked file paths arrive via BK_EV_FILE_DROP; return 0 bytes written to out_path
        return 0u;
    }
}

/// Answers a file panel: every path whole through the queue, which `App` reads, and as an event for apps that poll events
/// themselves.
static void bk_answer_panel(BkWindowSlot *slot, uint32_t request_id, NSArray<NSString *> *paths) {
    bk_async_enqueue_panel_paths(slot->handle, request_id, paths.count > 0 ? 1u : 0u, paths);
    BkEvent ev = {0};
    ev.kind = BK_EV_PANEL_RESULT;
    ev.a = paths.count > 0 ? 1u : 0u;
    ev.b = request_id;
    ev.d = (uint32_t)slot->handle;
    NSData *utf8 = [[paths componentsJoinedByString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    if (utf8.length > 0) ev.text_off = bk_slot_push_text(slot, (const uint8_t *)utf8.bytes, (uint32_t)utf8.length, &ev.text_len);
    bk_slot_push_event(slot, ev);
    if (slot->canvas) [slot->canvas requestDisplayLinkWake:YES];
}

// The host has no document-close event. A window holds one lease per open
// path, shared across repeated opens and released when its canvas shuts down.
static NSMutableDictionary<NSString *, NSURL *> *bk_scope_urls;
static NSMutableDictionary<NSNumber *, NSMutableSet<NSString *> *> *bk_window_paths;
static NSCountedSet<NSString *> *bk_scope_refs;

static void bk_ios_track_scoped_url(uint64_t handle, NSURL *url) {
    if (!url.isFileURL || !url.path.length) return;
    NSString *path = url.path.stringByStandardizingPath;
    if ([bk_window_paths[@(handle)] containsObject:path]) return;
    if (!bk_scope_urls) {
        bk_scope_urls = [NSMutableDictionary dictionary];
        bk_window_paths = [NSMutableDictionary dictionary];
        bk_scope_refs = [NSCountedSet set];
    }
    if (!bk_scope_urls[path]) {
        if (![url startAccessingSecurityScopedResource]) return;
        bk_scope_urls[path] = url;
    }
    [bk_scope_refs addObject:path];
    if (!bk_window_paths[@(handle)]) bk_window_paths[@(handle)] = [NSMutableSet set];
    [bk_window_paths[@(handle)] addObject:path];
}

static void bk_ios_release_scopes(uint64_t handle) {
    for (NSString *path in bk_window_paths[@(handle)]) {
        [bk_scope_refs removeObject:path];
        if ([bk_scope_refs countForObject:path] == 0) {
            [bk_scope_urls[path] stopAccessingSecurityScopedResource];
            [bk_scope_urls removeObjectForKey:path];
        }
    }
    [bk_window_paths removeObjectForKey:@(handle)];
}

@interface BKIOSAsyncDocDelegate : NSObject <UIDocumentPickerDelegate>
@property (nonatomic, assign) uint64_t bkHandle;
@property (nonatomic, assign) uint32_t requestId;
@property (nonatomic, assign) BOOL needsSecurityScope;
@end

@implementation BKIOSAsyncDocDelegate
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithCapacity:urls.count];
    for (NSURL *u in urls) {
        if (self.needsSecurityScope) bk_ios_track_scoped_url(self.bkHandle, u);
        if (u.path.length > 0) [paths addObject:u.path];
    }
    bk_answer_panel(slot, self.requestId, paths);
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    (void)controller;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    bk_answer_panel(slot, self.requestId, @[]);
}
@end

static const void *kBKIOSDocDelegateKey = &kBKIOSDocDelegateKey;

static NSArray<UTType *> *bk_ios_parse_uttypes_csv(const uint8_t *exts_csv, size_t exts_len) {
    if (!exts_csv || exts_len == 0) return nil;
    NSString *csv = [[NSString alloc] initWithBytes:exts_csv length:exts_len encoding:NSUTF8StringEncoding];
    if (!csv || csv.length == 0) return nil;
    NSMutableArray<UTType *> *out = [NSMutableArray array];
    for (NSString *raw in [csv componentsSeparatedByString:@","]) {
        NSString *ext = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([ext hasPrefix:@"."]) ext = [ext substringFromIndex:1];
        if (ext.length == 0) continue;
        UTType *t = [UTType typeWithFilenameExtension:ext];
        if (t) [out addObject:t];
    }
    return out.count > 0 ? out : nil;
}

uint32_t bk_open_panel_types_async(uint64_t handle,
                                   uint32_t request_id,
                                   const uint8_t *title, size_t title_len,
                                   const uint8_t *exts_csv, size_t exts_len,
                                   uint32_t allow_dirs,
                                   uint32_t allow_multi) {
    (void)title; (void)title_len;
    BkWindowSlot *slot = bk_slot_get(handle);
    UIViewController *vc = bk_top_view_controller(slot);
    if (!vc || !vc.view.window || vc.presentedViewController != nil) return 0u;
    @autoreleasepool {
        NSArray<UTType *> *types = bk_ios_parse_uttypes_csv(exts_csv, exts_len);
        BOOL folderOnly = (allow_dirs != 0u && allow_multi == 0u && (!types || types.count == 0));
        if (folderOnly) {
            types = @[UTTypeFolder];
        } else if (!types || types.count == 0) {
            types = allow_dirs ? @[UTTypeFolder, UTTypeItem] : @[UTTypeItem];
        } else if (allow_dirs) {
            types = [types arrayByAddingObject:UTTypeFolder];
        }
        BOOL asCopy = (allow_dirs == 0u);
        UIDocumentPickerViewController *dp = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:asCopy];
        dp.allowsMultipleSelection = (allow_multi != 0u);
        BKIOSAsyncDocDelegate *del = [[BKIOSAsyncDocDelegate alloc] init];
        del.bkHandle = handle;
        del.requestId = request_id;
        del.needsSecurityScope = !asCopy;
        dp.delegate = del;
        objc_setAssociatedObject(dp, kBKIOSDocDelegateKey, del, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [vc presentViewController:dp animated:YES completion:nil];
        return 1u;
    }
}

uint32_t bk_open_panel_async(uint64_t handle,
                             uint32_t request_id,
                             const uint8_t *title, size_t title_len,
                             uint32_t allow_dirs,
                             uint32_t allow_multi) {
    return bk_open_panel_types_async(handle, request_id, title, title_len, NULL, 0, allow_dirs, allow_multi);
}

@interface BKIOSAsyncSaveFolderDelegate : NSObject <UIDocumentPickerDelegate>
@property (nonatomic, assign) uint64_t bkHandle;
@property (nonatomic, assign) uint32_t requestId;
@property (nonatomic, copy) NSString *defaultName;
@end

@implementation BKIOSAsyncSaveFolderDelegate
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    if (urls.count > 0 && urls[0].path.length > 0) {
        NSURL *dirURL = urls[0];
        bk_ios_track_scoped_url(self.bkHandle, dirURL);
        NSString *name = self.defaultName.lastPathComponent;
        if (!name.length || [name containsString:@"/"] || [name isEqual:@"."] || [name isEqual:@".."])
            name = @"export.dat";
        NSString *fullPath = [dirURL.path stringByAppendingPathComponent:name];
        bk_answer_panel(slot, self.requestId, @[fullPath]);
    } else {
        bk_answer_panel(slot, self.requestId, @[]);
    }
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    (void)controller;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    bk_answer_panel(slot, self.requestId, @[]);
}
@end

uint32_t bk_save_panel_async(uint64_t handle,
                             uint32_t request_id,
                             const uint8_t *title, size_t title_len,
                             const uint8_t *default_name, size_t default_len) {
    (void)title; (void)title_len;
    BkWindowSlot *slot = bk_slot_get(handle);
    UIViewController *vc = bk_top_view_controller(slot);
    if (!vc || !vc.view.window || vc.presentedViewController != nil) return 0u;
    @autoreleasepool {
        UIDocumentPickerViewController *dp = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeFolder] asCopy:NO];
        BKIOSAsyncSaveFolderDelegate *del = [[BKIOSAsyncSaveFolderDelegate alloc] init];
        del.bkHandle = handle;
        del.requestId = request_id;
        if (default_name && default_len > 0) {
            del.defaultName = [[NSString alloc] initWithBytes:default_name length:default_len encoding:NSUTF8StringEncoding];
        }
        dp.delegate = del;
        objc_setAssociatedObject(dp, kBKIOSDocDelegateKey, del, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [vc presentViewController:dp animated:YES completion:nil];
        return 1u;
    }
}
