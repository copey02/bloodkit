// The toolbar of a Settings window with more than one pane: an icon and a name for each, as in Apple's own apps. Nobody can
// change it, and AppKit highlights the pane that is open.

static NSString *const kSettingsPanePrefix = @"bk.st.";

@interface BKSettingsToolbar : NSObject <NSToolbarDelegate>
@property (nonatomic, assign) uint64_t bkHandle;
@property (nonatomic, copy) NSString *signature; // of the panes the toolbar was made of
@property (nonatomic, copy) NSArray<NSToolbarItemIdentifier> *paneIds;
@property (nonatomic, copy) NSArray<NSString *> *titles;
@property (nonatomic, copy) NSArray<NSString *> *symbols;
@end

@implementation BKSettingsToolbar
- (NSArray<NSToolbarItemIdentifier> *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar { (void)toolbar; return self.paneIds; }
- (NSArray<NSToolbarItemIdentifier> *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar { (void)toolbar; return self.paneIds; }
- (NSArray<NSToolbarItemIdentifier> *)toolbarSelectableItemIdentifiers:(NSToolbar *)toolbar { (void)toolbar; return self.paneIds; }
- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSToolbarItemIdentifier)ident willBeInsertedIntoToolbar:(BOOL)flag {
    (void)toolbar; (void)flag;
    NSUInteger i = [self.paneIds indexOfObject:ident];
    if (i == NSNotFound) return nil;
    NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:ident];
    item.label = item.paletteLabel = self.titles[i];
    // A pane without a symbol still needs a picture: AppKit draws nothing above its name otherwise
    item.image = [NSImage imageWithSystemSymbolName:self.symbols[i] accessibilityDescription:nil]
        ?: [NSImage imageWithSystemSymbolName:@"gearshape" accessibilityDescription:nil];
    item.target = self;
    item.action = @selector(onPane:);
    return item;
}
- (void)onPane:(NSToolbarItem *)sender {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    NSUInteger i = [self.paneIds indexOfObject:sender.itemIdentifier];
    if (!slot || i == NSNotFound) return;
    bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_SETTINGS_PANE, .a = (uint32_t)i, .d = (uint32_t)slot->handle});
    [slot->canvas requestDisplayLinkWake:YES];
}
@end

static NSString *bk_settings_string(const uint8_t *strings, size_t strings_len, uint32_t off, uint32_t len) {
    if (!strings || len == 0u || (size_t)off + (size_t)len > strings_len) return @"";
    return [[NSString alloc] initWithBytes:strings + off length:len encoding:NSUTF8StringEncoding] ?: @"";
}

/// Every frame of a Settings window with panes. The title of the window is the open pane's.
void bk_settings_toolbar_sync(uint64_t handle, const BkSettingsPaneItem *items, size_t count, uint32_t selected,
                              const uint8_t *strings, size_t strings_len) {
    BK_CALL_POOL;
    static char kDelegateKey;
    BkWindowSlot *slot = bk_slot_get(handle);
    NSWindow *win = slot ? slot->window : nil;
    if (!win || slot->style_mode != BK_WIN_SETTINGS) return;
    BKSettingsToolbar *del = objc_getAssociatedObject(win, &kDelegateKey);
    if (count == 0u || !items) {
        if (!del) return;
        win.toolbar = nil;
        objc_setAssociatedObject(win, &kDelegateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    NSMutableArray<NSString *> *ids = [NSMutableArray array], *titles = [NSMutableArray array], *symbols = [NSMutableArray array];
    for (size_t i = 0; i < count; i++) {
        BkSettingsPaneItem it = items[i];
        [ids addObject:[kSettingsPanePrefix stringByAppendingString:bk_settings_string(strings, strings_len, it.id_off, it.id_len)]];
        [titles addObject:bk_settings_string(strings, strings_len, it.title_off, it.title_len)];
        [symbols addObject:bk_settings_string(strings, strings_len, it.symbol_off, it.symbol_len)];
    }
    NSString *signature = [@[[ids componentsJoinedByString:@"\x1f"], [titles componentsJoinedByString:@"\x1f"],
                             [symbols componentsJoinedByString:@"\x1f"]] componentsJoinedByString:@"\x1e"];
    if (![del.signature isEqualToString:signature]) {
        del = [[BKSettingsToolbar alloc] init];
        del.bkHandle = handle;
        del.signature = signature;
        del.paneIds = ids;
        del.titles = titles;
        del.symbols = symbols;
        NSToolbar *tb = [[NSToolbar alloc] initWithIdentifier:@"BloodKitSettingsToolbar"];
        tb.delegate = del;
        tb.allowsUserCustomization = NO;
        tb.autosavesConfiguration = NO;
        tb.displayMode = NSToolbarDisplayModeIconAndLabel;
        win.toolbarStyle = NSWindowToolbarStylePreference;
        win.toolbar = tb;
        objc_setAssociatedObject(win, &kDelegateKey, del, OBJC_ASSOCIATION_RETAIN_NONATOMIC); // the toolbar holds it weakly
    }
    // A click highlights its item by itself. The app may have stayed where it was.
    NSUInteger open = MIN((NSUInteger)selected, count - 1u);
    if (![win.toolbar.selectedItemIdentifier isEqualToString:ids[open]]) win.toolbar.selectedItemIdentifier = ids[open];
    if (titles[open].length > 0 && ![win.title isEqualToString:titles[open]]) win.title = titles[open];
}
