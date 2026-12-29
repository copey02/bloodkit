// AppKit Services
void bk_set_cursor(uint64_t handle, uint32_t cursor_kind) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas) return;
    if (slot->canvas.currentCursor != cursor_kind) {
        slot->canvas.currentCursor = cursor_kind;
        [slot->window invalidateCursorRectsForView:slot->canvas];
    }
}

void bk_haptic(uint64_t handle, uint32_t pattern) {
    (void)handle;
    NSHapticFeedbackPattern p = NSHapticFeedbackPatternGeneric;
    if (pattern == BK_HAPTIC_ALIGNMENT) p = NSHapticFeedbackPatternAlignment;
    else if (pattern == BK_HAPTIC_LEVEL || pattern == BK_HAPTIC_SUCCESS || pattern == BK_HAPTIC_WARNING) {
        p = NSHapticFeedbackPatternLevelChange;
    }
    [[NSHapticFeedbackManager defaultPerformer] performFeedbackPattern:p
                                                       performanceTime:NSHapticFeedbackPerformanceTimeNow];
}

void bk_haptic_prepare(uint64_t handle, uint32_t pattern) {
    (void)handle; (void)pattern;
}

void bk_clipboard_set_text(const uint8_t *text, size_t text_len) {
    @autoreleasepool {
        NSString *s = text ? [[NSString alloc] initWithBytes:text length:text_len encoding:NSUTF8StringEncoding] : @"";
        NSPasteboard *pb = [NSPasteboard generalPasteboard];
        [pb clearContents];
        if (s) [pb setString:s forType:NSPasteboardTypeString];
    }
}

static NSString *bk_clipboard_string(void) {
    return [[NSPasteboard generalPasteboard] stringForType:NSPasteboardTypeString];
}

#include "../bloodkit_clipboard.h"

void bk_set_ime_rect(uint64_t handle, float x_pt, float y_pt, float w_pt, float h_pt) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        slot->canvas.imeRectPt = CGRectMake(x_pt, y_pt, w_pt, h_pt);
    }
}

void bk_set_a11y_nodes(uint64_t handle,
                       const BkAxNode *nodes, size_t node_count,
                       const uint8_t *strings, size_t strings_len) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        [[slot->canvas activeSurfaceCanvas] updateA11yNodes:nodes count:node_count strings:strings len:strings_len];
    }
}

// ----------------------------------------------------------------------------
// Services, Shortcuts and Writing Tools: the text of the selected rows goes out, and what comes back goes where the user types.
// Hosted fields are AppKit's own and do this by themselves.
// ----------------------------------------------------------------------------

static BOOL bk_is_plain_text_type(NSPasteboardType type) {
    return [type isEqualToString:NSPasteboardTypeString] || [type isEqualToString:@"NSStringPboardType"];
}

static void bk_register_services(void) {
    [NSApp registerServicesMenuSendTypes:@[NSPasteboardTypeString] returnTypes:@[NSPasteboardTypeString]];
}

@implementation BKCanvasView (Services)
/// The selected rows of the page, a line for each, as VoiceOver reads them.
- (NSString *)selectedRowsText {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (size_t i = 0; i < _axCount; i++) {
        const BkAxNode *n = &_axNodes[i];
        BOOL row = n->role == 15u || (n->flags & BK_AX_FLAG_ROW) != 0u;
        if (!row || !(n->flags & BK_AX_FLAG_SELECTED) || !n->label_len || (size_t)n->label_off + n->label_len > _axStringsLen) continue;
        NSString *label = [[NSString alloc] initWithBytes:_axStrings + n->label_off length:n->label_len encoding:NSUTF8StringEncoding];
        if (label.length > 0) [lines addObject:label];
    }
    return [lines componentsJoinedByString:@"\n"];
}

/// AppKit asks this for each service while a menu opens.
- (id)validRequestorForSendType:(NSPasteboardType)sendType returnType:(NSPasteboardType)returnType {
    BOOL gives = !sendType || (bk_is_plain_text_type(sendType) && [self selectedRowsText].length > 0);
    BOOL takes = !returnType || (bk_is_plain_text_type(returnType) && [self drawnTextFocused]);
    if ((sendType || returnType) && gives && takes) return self;
    return [super validRequestorForSendType:sendType returnType:returnType];
}

- (BOOL)writeSelectionToPasteboard:(NSPasteboard *)pboard types:(NSArray<NSPasteboardType> *)types {
    NSString *text = [self selectedRowsText];
    if (text.length == 0) return NO;
    for (NSPasteboardType type in types) {
        if (!bk_is_plain_text_type(type)) continue;
        [pboard clearContents];
        return [pboard setString:text forType:NSPasteboardTypeString];
    }
    return NO;
}

- (BOOL)readSelectionFromPasteboard:(NSPasteboard *)pboard {
    NSString *text = [pboard stringForType:NSPasteboardTypeString];
    if (text.length == 0 || ![self drawnTextFocused]) return NO;
    [self insertText:text replacementRange:NSMakeRange(NSNotFound, 0)];
    return YES;
}
@end

// Native AppKit Menu Bar & Context Menus
void bk_menu_bar_begin(void) {
    if (!g_menu_target) g_menu_target = [[BKMenuTarget alloc] init];
    g_pending_bar = [[NSMenu alloc] initWithTitle:@"MainMenu"];
    g_pending_menu_count = 0;
    g_pending_windows_menu = nil;
    g_pending_help_menu = nil;
}

static NSString *bk_bundle_app_name(void) {
    NSBundle *b = [NSBundle mainBundle];
    NSString *disp = [b objectForInfoDictionaryKey:@"CFBundleDisplayName"];
    if ([disp isKindOfClass:[NSString class]] && disp.length > 0) return disp;
    NSString *bn = [b objectForInfoDictionaryKey:@"CFBundleName"];
    if ([bn isKindOfClass:[NSString class]] && bn.length > 0) return bn;
    NSString *pn = [[NSProcessInfo processInfo] processName];
    return (pn && pn.length > 0) ? pn : @"App";
}

uint32_t bk_menu_bar_add_standard_app_menu(const uint8_t *app_name, size_t app_name_len,
                                           uint32_t has_settings, uint32_t settings_id, uint32_t quit_id) {
    if (!g_pending_bar || g_pending_menu_count >= BK_MAX_MENUS) return UINT32_MAX;
    NSString *name = (app_name && app_name_len > 0)
        ? [[NSString alloc] initWithBytes:app_name length:app_name_len encoding:NSUTF8StringEncoding]
        : bk_bundle_app_name();
    NSMenuItem *top = [[NSMenuItem alloc] initWithTitle:name action:nil keyEquivalent:@""];
    NSMenu *sub = [[NSMenu alloc] initWithTitle:name];
    top.submenu = sub;
    [g_pending_bar addItem:top];
    uint32_t idx = g_pending_menu_count++;
    g_pending_submenus[idx] = sub;

    NSMenuItem *aboutItem = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"About %@", name]
                                                       action:@selector(orderFrontStandardAboutPanel:)
                                                keyEquivalent:@""];
    aboutItem.target = NSApp;
    [sub addItem:aboutItem];
    [sub addItem:[NSMenuItem separatorItem]];

    if (has_settings != 0u) {
        NSMenuItem *settingsItem = [[NSMenuItem alloc] initWithTitle:@"Settings…"
                                                              action:@selector(onMenuItem:)
                                                       keyEquivalent:@","];
        settingsItem.tag = (NSInteger)settings_id;
        settingsItem.target = g_menu_target;
        settingsItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
        [sub addItem:settingsItem];
        [sub addItem:[NSMenuItem separatorItem]];
    }

    NSMenuItem *servicesItem = [[NSMenuItem alloc] initWithTitle:@"Services" action:nil keyEquivalent:@""];
    NSMenu *servicesMenu = [[NSMenu alloc] initWithTitle:@"Services"];
    servicesItem.submenu = servicesMenu;
    [sub addItem:servicesItem];
    [NSApp setServicesMenu:servicesMenu];
    [sub addItem:[NSMenuItem separatorItem]];

    NSMenuItem *hideItem = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"Hide %@", name]
                                                      action:@selector(hide:)
                                               keyEquivalent:@"h"];
    hideItem.target = NSApp;
    hideItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sub addItem:hideItem];

    NSMenuItem *hideOthers = [[NSMenuItem alloc] initWithTitle:@"Hide Others"
                                                        action:@selector(hideOtherApplications:)
                                                 keyEquivalent:@"h"];
    hideOthers.target = NSApp;
    hideOthers.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
    [sub addItem:hideOthers];

    NSMenuItem *showAll = [[NSMenuItem alloc] initWithTitle:@"Show All"
                                                     action:@selector(unhideAllApplications:)
                                              keyEquivalent:@""];
    showAll.target = NSApp;
    [sub addItem:showAll];
    [sub addItem:[NSMenuItem separatorItem]];

    NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"Quit %@", name]
                                                      action:@selector(onMenuItem:)
                                               keyEquivalent:@"q"];
    quitItem.tag = (NSInteger)quit_id;
    quitItem.target = g_menu_target;
    quitItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sub addItem:quitItem];
    return idx;
}

uint32_t bk_menu_bar_add_menu(const uint8_t *title, size_t title_len) {
    if (!g_pending_bar || g_pending_menu_count >= BK_MAX_MENUS) return UINT32_MAX;
    NSString *t = title ? [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding] : @"Menu";
    NSMenuItem *top = [[NSMenuItem alloc] initWithTitle:t action:nil keyEquivalent:@""];
    NSMenu *sub = [[NSMenu alloc] initWithTitle:t];
    top.submenu = sub;
    [g_pending_bar addItem:top];
    uint32_t idx = g_pending_menu_count++;
    g_pending_submenus[idx] = sub;
    return idx;
}

static NSString *bk_normalize_menu_key_equiv(const uint8_t *key_equiv, size_t key_len) {
    if (!key_equiv || key_len == 0) return @"";
    NSString *k = [[NSString alloc] initWithBytes:key_equiv length:key_len encoding:NSUTF8StringEncoding];
    if (!k || k.length == 0) return @"";
    if (k.length == 1) return k;
    NSString *lo = [k lowercaseString];
    if ([lo isEqualToString:@"backspace"]) { unichar c = NSBackspaceCharacter; return [NSString stringWithCharacters:&c length:1]; }
    if ([lo isEqualToString:@"delete"] || [lo isEqualToString:@"del"]) { unichar c = NSDeleteFunctionKey; return [NSString stringWithCharacters:&c length:1]; }
    if ([lo isEqualToString:@"return"] || [lo isEqualToString:@"enter"]) return @"\r";
    if ([lo isEqualToString:@"escape"] || [lo isEqualToString:@"esc"]) return @"\x1b";
    if ([lo isEqualToString:@"tab"]) return @"\t";
    if ([lo isEqualToString:@"space"]) return @" ";
    if ([lo isEqualToString:@"up"]) { unichar c = NSUpArrowFunctionKey; return [NSString stringWithCharacters:&c length:1]; }
    if ([lo isEqualToString:@"down"]) { unichar c = NSDownArrowFunctionKey; return [NSString stringWithCharacters:&c length:1]; }
    if ([lo isEqualToString:@"left"]) { unichar c = NSLeftArrowFunctionKey; return [NSString stringWithCharacters:&c length:1]; }
    if ([lo isEqualToString:@"right"]) { unichar c = NSRightArrowFunctionKey; return [NSString stringWithCharacters:&c length:1]; }
    return k;
}

void bk_menu_bar_add_item(uint32_t menu_idx, uint32_t item_id,
                          const uint8_t *title, size_t title_len,
                          const uint8_t *key_equiv, size_t key_len,
                          uint32_t mods) {
    if (menu_idx >= g_pending_menu_count || !g_pending_submenus[menu_idx]) return;
    NSString *t = title ? [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding] : @"";
    NSString *k = bk_normalize_menu_key_equiv(key_equiv, key_len);
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:t action:@selector(onMenuItem:) keyEquivalent:k];
    item.tag = (NSInteger)item_id;
    item.target = g_menu_target;
    NSEventModifierFlags mask = 0;
    if (mods & BK_MOD_SHIFT) mask |= NSEventModifierFlagShift;
    if (mods & BK_MOD_CTRL)  mask |= NSEventModifierFlagControl;
    if (mods & BK_MOD_ALT)   mask |= NSEventModifierFlagOption;
    if (mods & BK_MOD_CMD)   mask |= NSEventModifierFlagCommand;
    item.keyEquivalentModifierMask = mask;
    [g_pending_submenus[menu_idx] addItem:item];
}

void bk_menu_bar_add_separator(uint32_t menu_idx) {
    if (menu_idx >= g_pending_menu_count || !g_pending_submenus[menu_idx]) return;
    [g_pending_submenus[menu_idx] addItem:[NSMenuItem separatorItem]];
}

uint32_t bk_menu_bar_add_standard_edit_menu(void) {
    if (!g_pending_bar || g_pending_menu_count >= BK_MAX_MENUS) return UINT32_MAX;
    NSMenuItem *top = [[NSMenuItem alloc] initWithTitle:@"Edit" action:nil keyEquivalent:@""];
    NSMenu *sub = [[NSMenu alloc] initWithTitle:@"Edit"];
    top.submenu = sub;
    [g_pending_bar addItem:top];
    uint32_t editIdx = g_pending_menu_count++;
    g_pending_submenus[editIdx] = sub;

    // Nil-target standard responder actions so Cmd+Z/X/C/V/A dispatch directly to firstResponder (BKCanvasView)!
    NSMenuItem *undoItem = [[NSMenuItem alloc] initWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    undoItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sub addItem:undoItem];

    NSMenuItem *redoItem = [[NSMenuItem alloc] initWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"z"];
    redoItem.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    [sub addItem:redoItem];

    [sub addItem:[NSMenuItem separatorItem]];

    NSMenuItem *cutItem = [[NSMenuItem alloc] initWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    cutItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sub addItem:cutItem];

    NSMenuItem *copyItem = [[NSMenuItem alloc] initWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    copyItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sub addItem:copyItem];

    NSMenuItem *pasteItem = [[NSMenuItem alloc] initWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    pasteItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sub addItem:pasteItem];

    [sub addItem:[NSMenuItem separatorItem]];

    NSMenuItem *selAllItem = [[NSMenuItem alloc] initWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    selAllItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sub addItem:selAllItem];

    [sub addItem:[NSMenuItem separatorItem]];

    // Edit → Find (nil-target `performTextFinderAction:` validated by first responder / NSTextView UsesFindBar).
    NSMenuItem *findTop = [[NSMenuItem alloc] initWithTitle:@"Find" action:nil keyEquivalent:@""];
    NSMenu *findMenu = [[NSMenu alloc] initWithTitle:@"Find"];
    findMenu.autoenablesItems = YES;
    findTop.submenu = findMenu;
    [sub addItem:findTop];
    struct { NSString *title; NSInteger tag; NSString *key; NSEventModifierFlags mods; } findItems[] = {
        { @"Find…", 1, @"f", NSEventModifierFlagCommand },
        { @"Find and Replace…", 12, @"f", NSEventModifierFlagCommand | NSEventModifierFlagOption },
        { @"Find Next", 2, @"g", NSEventModifierFlagCommand },
        { @"Find Previous", 3, @"g", NSEventModifierFlagCommand | NSEventModifierFlagShift },
        { @"Use Selection for Find", 7, @"e", NSEventModifierFlagCommand },
    };
    for (size_t fi = 0; fi < sizeof(findItems) / sizeof(findItems[0]); fi++) {
        NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:findItems[fi].title
                                                    action:@selector(performTextFinderAction:)
                                             keyEquivalent:findItems[fi].key];
        it.tag = findItems[fi].tag;
        it.keyEquivalentModifierMask = findItems[fi].mods;
        [findMenu addItem:it];
    }

    // Edit → Spelling and Grammar (first-responder actions for NSTextView).
    NSMenuItem *spellTop = [[NSMenuItem alloc] initWithTitle:@"Spelling and Grammar" action:nil keyEquivalent:@""];
    NSMenu *spellMenu = [[NSMenu alloc] initWithTitle:@"Spelling and Grammar"];
    spellMenu.autoenablesItems = YES;
    spellTop.submenu = spellMenu;
    [sub addItem:spellTop];
    NSMenuItem *spellWhileTyping = [[NSMenuItem alloc] initWithTitle:@"Check Spelling While Typing"
                                                               action:@selector(toggleContinuousSpellChecking:)
                                                        keyEquivalent:@""];
    [spellMenu addItem:spellWhileTyping];
    NSMenuItem *showSpelling = [[NSMenuItem alloc] initWithTitle:@"Show Spelling and Grammar"
                                                           action:@selector(showGuessPanel:)
                                                    keyEquivalent:@":"];
    showSpelling.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [spellMenu addItem:showSpelling];
    NSMenuItem *checkGrammar = [[NSMenuItem alloc] initWithTitle:@"Check Grammar With Spelling"
                                                           action:@selector(toggleGrammarChecking:)
                                                    keyEquivalent:@""];
    [spellMenu addItem:checkGrammar];
    return editIdx;
}

uint32_t bk_menu_bar_add_standard_window_menu(void) {
    if (!g_pending_bar || g_pending_menu_count >= BK_MAX_MENUS) return UINT32_MAX;
    NSMenuItem *top = [[NSMenuItem alloc] initWithTitle:@"Window" action:nil keyEquivalent:@""];
    NSMenu *sub = [[NSMenu alloc] initWithTitle:@"Window"];
    top.submenu = sub;
    [g_pending_bar addItem:top];
    uint32_t winIdx = g_pending_menu_count++;
    g_pending_submenus[winIdx] = sub;
    g_pending_windows_menu = sub;

    NSMenuItem *minItem = [[NSMenuItem alloc] initWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    minItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sub addItem:minItem];

    NSMenuItem *zoomItem = [[NSMenuItem alloc] initWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""];
    [sub addItem:zoomItem];

    [sub addItem:[NSMenuItem separatorItem]];

    NSMenuItem *frontItem = [[NSMenuItem alloc] initWithTitle:@"Bring All to Front" action:@selector(arrangeInFront:) keyEquivalent:@""];
    [sub addItem:frontItem];
    return winIdx;
}

uint32_t bk_menu_bar_add_standard_help_menu(const uint8_t *app_name, size_t app_name_len) {
    if (!g_pending_bar || g_pending_menu_count >= BK_MAX_MENUS) return UINT32_MAX;
    NSMenuItem *top = [[NSMenuItem alloc] initWithTitle:@"Help" action:nil keyEquivalent:@""];
    NSMenu *sub = [[NSMenu alloc] initWithTitle:@"Help"];
    top.submenu = sub;
    [g_pending_bar addItem:top];
    uint32_t helpIdx = g_pending_menu_count++;
    g_pending_submenus[helpIdx] = sub;
    g_pending_help_menu = sub;

    NSString *nameStr = (app_name && app_name_len > 0)
        ? [[NSString alloc] initWithBytes:app_name length:app_name_len encoding:NSUTF8StringEncoding]
        : bk_bundle_app_name();
    NSString *helpTitle = (nameStr && nameStr.length > 0)
        ? [NSString stringWithFormat:@"%@ Help", nameStr]
        : @"App Help";
    NSMenuItem *helpItem = [[NSMenuItem alloc] initWithTitle:helpTitle action:@selector(showHelp:) keyEquivalent:@"?"];
    helpItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sub addItem:helpItem];
    return helpIdx;
}

uint32_t bk_menu_bar_add_submenu(uint32_t parent_menu_idx, const uint8_t *title, size_t title_len) {
    if (parent_menu_idx >= g_pending_menu_count || !g_pending_submenus[parent_menu_idx] || g_pending_menu_count >= BK_MAX_MENUS) {
        return UINT32_MAX;
    }
    NSString *t = (title && title_len)
        ? [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding]
        : @"More";
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:t action:nil keyEquivalent:@""];
    NSMenu *sub = [[NSMenu alloc] initWithTitle:t];
    sub.autoenablesItems = NO;
    item.submenu = sub;
    [g_pending_submenus[parent_menu_idx] addItem:item];
    uint32_t idx = g_pending_menu_count++;
    g_pending_submenus[idx] = sub;
    return idx;
}

void bk_menu_bar_add_item_ex(uint32_t menu_idx, uint32_t item_id,
                             const uint8_t *title, size_t title_len,
                             const uint8_t *key_equiv, size_t key_len,
                             uint32_t mods,
                             const uint8_t *symbol, size_t sym_len,
                             uint32_t flags) {
    if (menu_idx >= g_pending_menu_count || !g_pending_submenus[menu_idx]) return;
    NSString *t = title ? [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding] : @"";
    NSString *k = bk_normalize_menu_key_equiv(key_equiv, key_len);
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:t action:@selector(onMenuItem:) keyEquivalent:k];
    item.tag = (NSInteger)item_id;
    item.target = g_menu_target;
    item.enabled = ((flags & 1u) == 0u);
    item.representedObject = @(item.enabled); // for validateMenuItem:
    item.state = ((flags & 2u) != 0u) ? NSControlStateValueOn : NSControlStateValueOff;
    if (symbol && sym_len > 0) {
        NSString *sn = [[NSString alloc] initWithBytes:symbol length:sym_len encoding:NSUTF8StringEncoding];
        if (sn) item.image = [NSImage imageWithSystemSymbolName:sn accessibilityDescription:nil];
    }
    NSEventModifierFlags mask = 0;
    if (mods & BK_MOD_SHIFT) mask |= NSEventModifierFlagShift;
    if (mods & BK_MOD_CTRL)  mask |= NSEventModifierFlagControl;
    if (mods & BK_MOD_ALT)   mask |= NSEventModifierFlagOption;
    if (mods & BK_MOD_CMD)   mask |= NSEventModifierFlagCommand;
    item.keyEquivalentModifierMask = mask;
    [g_pending_submenus[menu_idx] addItem:item];
}

void bk_menu_bar_finish(uint64_t handle) {
    if (!g_pending_bar) return;
    if (!g_menu_target) g_menu_target = [[BKMenuTarget alloc] init];
    g_menu_target.bkHandle = handle;
    g_menu_target.preferKeyWindow = YES;
    [NSApp setMainMenu:g_pending_bar];
    if (g_pending_windows_menu) [NSApp setWindowsMenu:g_pending_windows_menu];
    if (g_pending_help_menu) [NSApp setHelpMenu:g_pending_help_menu];
    g_pending_bar = nil;
    g_pending_windows_menu = nil;
    g_pending_help_menu = nil;
    g_pending_menu_count = 0;
}

void bk_context_menu_show(uint64_t handle, float x_pt, float y_pt,
                          const BkContextMenuItem *items, size_t item_count,
                          const uint8_t *strings, size_t strings_len) {
    bk_context_menu_show_from(handle, x_pt, y_pt, 0.0f, 0.0f, items, item_count, strings, strings_len);
}

void bk_context_menu_show_from(uint64_t handle, float x_pt, float y_pt, float w_pt, float h_pt,
                               const BkContextMenuItem *items, size_t item_count,
                               const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || !items || item_count == 0) return;
    @autoreleasepool {
        if (!g_ctxmenu_target) g_ctxmenu_target = [[BKMenuTarget alloc] init];
        g_ctxmenu_target.bkHandle = handle;
        g_ctxmenu_target.preferKeyWindow = NO;
        NSMenu *rootMenu = [[NSMenu alloc] initWithTitle:@"Context"];
        rootMenu.autoenablesItems = NO;
        rootMenu.allowsContextMenuPlugIns = YES; // Services, for what is selected
        NSMutableArray<NSMenu *> *stack = [NSMutableArray arrayWithObject:rootMenu];
        for (size_t i = 0; i < item_count; i++) {
            const BkContextMenuItem *it = &items[i];
            NSMenu *menu = stack.lastObject;
            if (it->flags & 64u) {
                if (stack.count > 1) [stack removeLastObject];
                continue;
            }
            if (it->flags & 1u) {
                [menu addItem:[NSMenuItem separatorItem]];
                continue;
            }
            NSString *t = @"";
            NSString *symName = nil;
            if (it->title_len > 0 && (size_t)it->title_off + it->title_len <= strings_len) {
                NSString *raw = [[NSString alloc] initWithBytes:strings + it->title_off length:it->title_len encoding:NSUTF8StringEncoding];
                if (raw) {
                    if (it->flags & 16u) {
                        NSRange tab = [raw rangeOfString:@"\t"];
                        if (tab.location != NSNotFound) {
                            t = [raw substringToIndex:tab.location];
                            symName = [raw substringFromIndex:tab.location + 1];
                        } else {
                            t = raw;
                        }
                    } else {
                        t = raw;
                    }
                }
            }
            if (it->flags & 32u) {
                NSMenuItem *subItem = [[NSMenuItem alloc] initWithTitle:(t ? t : @"") action:nil keyEquivalent:@""];
                if (symName.length > 0) {
                    NSImage *img = [NSImage imageWithSystemSymbolName:symName accessibilityDescription:nil];
                    if (img) subItem.image = img;
                }
                NSMenu *subMenu = [[NSMenu alloc] initWithTitle:(t ? t : @"")];
                subMenu.autoenablesItems = NO;
                subItem.submenu = subMenu;
                [menu addItem:subItem];
                [stack addObject:subMenu];
                continue;
            }
            NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:(t ? t : @"") action:@selector(onMenuItem:) keyEquivalent:@""];
            mi.tag = (NSInteger)it->item_id;
            mi.target = g_ctxmenu_target;
            mi.enabled = (it->flags & 2u) == 0;
            mi.state = (it->flags & 4u) ? NSControlStateValueOn : NSControlStateValueOff;
            if (symName.length > 0) {
                NSImage *img = [NSImage imageWithSystemSymbolName:symName accessibilityDescription:nil];
                if (img) mi.image = img;
            }
            if (it->flags & 8u) {
                NSDictionary *attrs = @{ NSForegroundColorAttributeName: [NSColor systemRedColor] };
                mi.attributedTitle = [[NSAttributedString alloc] initWithString:(t ? t : @"") attributes:attrs];
            }
            [menu addItem:mi];
        }
        // Mouse requests return synchronously to AppKit. Keyboard, AX and ordinary
        // asynchronous app ticks still open the menu on the next run-loop turn.
        if (!h_pt && [slot->canvas captureContextMenu:rootMenu]) return;
        NSMenu *menu = rootMenu;
        NSPoint at = NSMakePoint(x_pt, y_pt);
        if (h_pt > 0.0f) {
            // Under what was clicked, or over it when that is in the window's lower half.
            CGFloat gap = 6.0;
            BOOL low = y_pt + h_pt * 0.5 > slot->canvas.bounds.size.height * 0.5;
            at.y = low ? y_pt - gap - menu.size.height : y_pt + h_pt + gap;
            CGFloat over = x_pt + menu.size.width - slot->canvas.bounds.size.width;
            if (over > 0.0 && x_pt + w_pt > menu.size.width) at.x = x_pt + w_pt - menu.size.width;
        }
        // The app asks for the menu while it handles a click. Opened right here, the app would wait for the menu and could
        // draw nothing until it closes. A block of the main queue would hold up that queue, and with it the app's data.
        // A block of the run loop holds up those queued behind it. macOS sends its own wake-ups for input that way, and with
        // one of them stuck the menu sleeps through the mouse until something else wakes it. A timer holds up nothing.
        NSTimer *open = [NSTimer timerWithTimeInterval:0.0 repeats:NO block:^(NSTimer *timer) {
            (void)timer;
            BkWindowSlot *s = bk_slot_get(handle);
            if (!s || !s->canvas) return;
            g_ctxmenu = menu;
            g_ctxmenu_window = handle;
            [menu popUpMenuPositioningItem:nil atLocation:at inView:s->canvas];
            g_ctxmenu = nil;
        }];
        [[NSRunLoop mainRunLoop] addTimer:open forMode:NSDefaultRunLoopMode];
    }
}

uint32_t bk_open_panel(uint64_t handle,
                       const uint8_t *title, size_t title_len,
                       uint32_t allow_dirs,
                       uint8_t *out_path, size_t cap) {
    (void)handle;
    if (!out_path || cap == 0) return 0;
    @autoreleasepool {
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        if (title && title_len > 0) {
            panel.title = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding];
        }
        panel.canChooseFiles = (allow_dirs == 0);
        panel.canChooseDirectories = (allow_dirs != 0);
        panel.allowsMultipleSelection = NO;
        if ([panel runModal] == NSModalResponseOK && panel.URL) {
            const char *p = panel.URL.path.UTF8String;
            if (!p) return 0;
            size_t len = strlen(p);
            if (len > cap) len = cap;
            memcpy(out_path, p, len);
            return (uint32_t)len;
        }
    }
    return 0;
}

uint32_t bk_save_panel(uint64_t handle,
                       const uint8_t *title, size_t title_len,
                       const uint8_t *default_name, size_t default_len,
                       uint8_t *out_path, size_t cap) {
    (void)handle;
    if (!out_path || cap == 0) return 0;
    @autoreleasepool {
        NSSavePanel *panel = [NSSavePanel savePanel];
        if (title && title_len > 0) {
            panel.title = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding];
        }
        if (default_name && default_len > 0) {
            panel.nameFieldStringValue = [[NSString alloc] initWithBytes:default_name length:default_len encoding:NSUTF8StringEncoding];
        }
        if ([panel runModal] == NSModalResponseOK && panel.URL) {
            const char *p = panel.URL.path.UTF8String;
            if (!p) return 0;
            size_t len = strlen(p);
            if (len > cap) len = cap;
            memcpy(out_path, p, len);
            return (uint32_t)len;
        }
    }
    return 0;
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

static NSArray<UTType *> *bk_parse_uttypes_csv(const uint8_t *exts_csv, size_t exts_len) {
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
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->window || slot->is_headless) return 0u;
    @autoreleasepool {
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        if (title && title_len > 0) {
            NSString *t = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding];
            panel.title = t;
            panel.message = t;
        }
        NSArray<UTType *> *types = bk_parse_uttypes_csv(exts_csv, exts_len);
        if (types.count > 0) {
            panel.allowedContentTypes = types;
        }
        panel.canChooseFiles = (allow_dirs == 0u || allow_multi != 0u);
        panel.canChooseDirectories = (allow_dirs != 0u);
        panel.allowsMultipleSelection = (allow_multi != 0u);
        [slot->canvas showPanel:^(NSWindow *parent) { [panel beginSheetModalForWindow:parent completionHandler:^(NSModalResponse resp) {
            BkWindowSlot *sl = bk_slot_get(handle);
            if (!sl) return;
            if (resp == NSModalResponseOK && panel.URLs.count > 0) {
                NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithCapacity:panel.URLs.count];
                for (NSURL *u in panel.URLs) {
                    if (u.path.length > 0) [paths addObject:u.path];
                }
                bk_answer_panel(sl, request_id, paths);
            } else {
                bk_answer_panel(sl, request_id, @[]);
            }
        }]; }];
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
