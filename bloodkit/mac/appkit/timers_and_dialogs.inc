// ----------------------------------------------------------------------------
// Native 0 Hz Idle Cancellable Timers & Thread-Safe Background Wake Messages
// ----------------------------------------------------------------------------

static NSMutableDictionary<NSString *, dispatch_source_t> *g_bk_mac_timers = nil;

static NSString *bk_timer_key(uint64_t handle, uint32_t timer_id) {
    return [NSString stringWithFormat:@"%llu:%u", (unsigned long long)handle, timer_id];
}

static void bk_timer_cancel_on_main(uint64_t handle, uint32_t timer_id) {
    if (!g_bk_mac_timers) return;
    NSString *key = bk_timer_key(handle, timer_id);
    dispatch_source_t old = g_bk_mac_timers[key];
    if (old) {
        [g_bk_mac_timers removeObjectForKey:key];
        dispatch_source_cancel(old);
    }
}

static void bk_timers_cancel_for_window(uint64_t handle) {
    void (^work)(void) = ^{
        if (!g_bk_mac_timers || g_bk_mac_timers.count == 0) return;
        NSString *prefix = [NSString stringWithFormat:@"%llu:", (unsigned long long)handle];
        NSArray<NSString *> *keys = [g_bk_mac_timers allKeys];
        for (NSString *k in keys) {
            if ([k hasPrefix:prefix]) {
                dispatch_source_t src = g_bk_mac_timers[k];
                [g_bk_mac_timers removeObjectForKey:k];
                if (src) dispatch_source_cancel(src);
            }
        }
    };
    if (NSThread.isMainThread) work();
    else dispatch_async(dispatch_get_main_queue(), work);
}

void bk_timer_schedule(uint64_t handle, uint32_t timer_id, uint32_t delay_ms) {
    if (handle == 0 || timer_id == 0) return;
    void (^work)(void) = ^{
        if (!bk_slot_get(handle)) return;
        if (!g_bk_mac_timers) g_bk_mac_timers = [NSMutableDictionary dictionary];
        bk_timer_cancel_on_main(handle, timer_id);
        NSString *key = bk_timer_key(handle, timer_id);
        dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        if (!src) return;
        g_bk_mac_timers[key] = src;
        uint64_t ns = (uint64_t)delay_ms * NSEC_PER_MSEC;
        dispatch_source_set_timer(src, dispatch_time(DISPATCH_TIME_NOW, (int64_t)ns), DISPATCH_TIME_FOREVER, 1u * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(src, ^{
            if (g_bk_mac_timers[key] != src) return;
            [g_bk_mac_timers removeObjectForKey:key];
            dispatch_source_cancel(src);
            BkWindowSlot *sl = bk_slot_get(handle);
            if (!sl) return;
            bk_async_enqueue_timer(sl->handle, timer_id);
        });
        dispatch_resume(src);
    };
    if (NSThread.isMainThread) work();
    else dispatch_async(dispatch_get_main_queue(), work);
}

void bk_timer_cancel(uint64_t handle, uint32_t timer_id) {
    if (handle == 0 || timer_id == 0) return;
    bk_async_cancel_timer(handle, timer_id);
    if (NSThread.isMainThread) {
        bk_timer_cancel_on_main(handle, timer_id);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            bk_timer_cancel_on_main(handle, timer_id);
        });
    }
}

static BkWindowSlot *bk_first_active_slot(void) {
    if (NSApp) {
        NSWindow *kw = [NSApp keyWindow];
        if (kw && [kw isKindOfClass:[BKWindow class]]) {
            BkWindowSlot *ks = bk_slot_get(((BKWindow *)kw).bkHandle);
            if (ks) return ks;
        }
    }
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        if (g_slots[i].in_use) return &g_slots[i];
    }
    return NULL;
}

uint32_t bk_window_is_suspended(uint64_t handle) {
    (void)handle;
    return 0u;
}

uint64_t bk_default_window_handle(void) {
    BkWindowSlot *sl = bk_first_active_slot();
    return sl ? sl->handle : 0u;
}

void bk_post_user_message(uint64_t handle, uint32_t tag, uint32_t arg,
                          const uint8_t *payload, size_t payload_len) {
    // Any thread. With handle 0 the key window gets it, or else the first.
    bk_async_enqueue_wake(handle, tag, arg, payload, payload_len);
}

uint32_t bk_save_panel_async(uint64_t handle,
                             uint32_t request_id,
                             const uint8_t *title, size_t title_len,
                             const uint8_t *default_name, size_t default_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->window || slot->is_headless) return 0u;
    @autoreleasepool {
        NSSavePanel *panel = [NSSavePanel savePanel];
        if (title && title_len > 0) {
            NSString *t = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding];
            panel.title = t;
            panel.message = t;
        }
        if (default_name && default_len > 0) {
            panel.nameFieldStringValue = [[NSString alloc] initWithBytes:default_name length:default_len encoding:NSUTF8StringEncoding];
        }
        [slot->canvas showPanel:^(NSWindow *parent) { [panel beginSheetModalForWindow:parent completionHandler:^(NSModalResponse resp) {
            BkWindowSlot *sl = bk_slot_get(handle);
            if (!sl) return;
            if (resp == NSModalResponseOK && panel.URL && panel.URL.path.length > 0) {
                bk_answer_panel(sl, request_id, @[panel.URL.path]);
            } else {
                bk_answer_panel(sl, request_id, @[]);
            }
        }]; }];
        return 1u;
    }
}

void bk_window_set_live_tick_handle(uint64_t handle, uint64_t app_handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot) slot->live_app_handle = app_handle;
}

void bk_status_item_set(uint64_t handle,
                        const uint8_t *title, size_t title_len,
                        uint32_t menu_item_id) {
    @autoreleasepool {
        if (!g_status_item) {
            g_status_item = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
        }
        NSString *t = title ? [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding] : @"BK";
        g_status_item.button.title = t;
        if (!g_status_target) g_status_target = [[BKMenuTarget alloc] init];
        g_status_target.bkHandle = handle;
        g_status_target.preferKeyWindow = NO;
        g_status_item.button.target = g_status_target;
        g_status_item.button.action = @selector(onMenuItem:);
        g_status_item.button.tag = (NSInteger)menu_item_id;
    }
}

/// The button Escape answers with. AppKit gives it that key only when it is named Cancel, not when it is "Keep Editing".
static void bk_alert_add_cancel(NSAlert *alert, NSString *title) {
    [alert addButtonWithTitle:title ?: @"Cancel"].keyEquivalent = @"\e";
}

uint32_t bk_alert_show_id(uint64_t handle,
                          uint32_t request_id,
                          const uint8_t *title, size_t title_len,
                          const uint8_t *msg, size_t msg_len,
                          const uint8_t *ok_label, size_t ok_len,
                          const uint8_t *cancel_label, size_t cancel_len,
                          uint32_t style) {
    @autoreleasepool {
        NSAlert *alert = [[NSAlert alloc] init];
        if (style == 1) alert.alertStyle = NSAlertStyleWarning;
        else if (style == 2) alert.alertStyle = NSAlertStyleCritical;
        else alert.alertStyle = NSAlertStyleInformational;
        if (title && title_len > 0) {
            alert.messageText = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding];
        }
        if (msg && msg_len > 0) {
            alert.informativeText = [[NSString alloc] initWithBytes:msg length:msg_len encoding:NSUTF8StringEncoding];
        }
        NSString *okStr = (ok_label && ok_len > 0)
            ? [[NSString alloc] initWithBytes:ok_label length:ok_len encoding:NSUTF8StringEncoding]
            : @"OK";
        NSButton *okBtn = [alert addButtonWithTitle:okStr];
        if (style == 2) {
            if (@available(macOS 11.0, *)) {
                okBtn.hasDestructiveAction = YES;
            }
        }
        if (cancel_label && cancel_len > 0) {
            NSString *cStr = [[NSString alloc] initWithBytes:cancel_label length:cancel_len encoding:NSUTF8StringEncoding];
            bk_alert_add_cancel(alert, cStr);
        }
        BkWindowSlot *slot = bk_slot_get(handle);
        if (slot && slot->is_headless) {
            return 0u;
        }
        if (slot && slot->window) {
            // Non-blocking window sheet so live resizing & Blood's event/render loop never freeze!
            [slot->canvas showPanel:^(NSWindow *parent) { [alert beginSheetModalForWindow:parent completionHandler:^(NSModalResponse resp) {
                uint32_t confirmed = (resp == NSAlertFirstButtonReturn) ? 1u : 0u;
                BkWindowSlot *sl = bk_slot_get(handle);
                if (!sl) return;
                BkEvent ev = {0};
                ev.kind = BK_EV_ALERT_RESULT;
                ev.a = confirmed;
                ev.b = request_id;
                ev.d = (uint32_t)sl->handle;
                bk_slot_push_event(sl, ev);
                if (sl->canvas) [sl->canvas requestDisplayLinkWake:YES];
            }]; }];
            return 2u; // ALERT_PENDING_ASYNC
        }
        NSModalResponse resp = [alert runModal];
        uint32_t confirmed = (resp == NSAlertFirstButtonReturn) ? 1u : 0u;
        if (slot && request_id != 0u) {
            BkEvent ev = {0};
            ev.kind = BK_EV_ALERT_RESULT;
            ev.a = confirmed;
            ev.b = request_id;
            ev.d = (uint32_t)slot->handle;
            bk_slot_push_event(slot, ev);
            if (slot->canvas) [slot->canvas requestDisplayLinkWake:YES];
        }
        return confirmed;
    }
}

uint32_t bk_alert_show(uint64_t handle,
                       const uint8_t *title, size_t title_len,
                       const uint8_t *msg, size_t msg_len,
                       const uint8_t *ok_label, size_t ok_len,
                       const uint8_t *cancel_label, size_t cancel_len,
                       uint32_t style) {
    return bk_alert_show_id(handle, 0u, title, title_len, msg, msg_len, ok_label, ok_len, cancel_label, cancel_len, style);
}

uint32_t bk_action_sheet_show(uint64_t handle,
                              uint32_t request_id,
                              float anchor_x, float anchor_y,
                              const uint8_t *title, size_t title_len,
                              const uint8_t *msg, size_t msg_len,
                              const uint8_t *cancel_label, size_t cancel_len,
                              const BkContextMenuItem *items, size_t item_count,
                              const uint8_t *strings, size_t strings_len) {
    (void)anchor_x; (void)anchor_y;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || slot->is_headless || !items || item_count == 0) return 0u;
    @autoreleasepool {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleInformational;
        if (title && title_len > 0) {
            alert.messageText = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding] ?: @"";
        }
        if (msg && msg_len > 0) {
            alert.informativeText = [[NSString alloc] initWithBytes:msg length:msg_len encoding:NSUTF8StringEncoding] ?: @"";
        }
        NSMutableArray<NSNumber *> *btnIds = [NSMutableArray array];
        for (size_t i = 0; i < item_count; i++) {
            const BkContextMenuItem *it = &items[i];
            if ((it->flags & (1u | 32u | 64u)) != 0u) continue; // skip separators / submenu markers
            NSString *raw = (it->title_len > 0 && (size_t)it->title_off + it->title_len <= strings_len)
                ? [[NSString alloc] initWithBytes:strings + it->title_off length:it->title_len encoding:NSUTF8StringEncoding]
                : @"";
            if ((it->flags & 16u) != 0u && raw) {
                NSRange tab = [raw rangeOfString:@"\t"];
                if (tab.location != NSNotFound) raw = [raw substringToIndex:tab.location];
            }
            NSButton *btn = [alert addButtonWithTitle:(raw ?: @"")];
            if ((it->flags & 2u) != 0u) btn.enabled = NO;
            if ((it->flags & 8u) != 0u) {
                alert.alertStyle = NSAlertStyleCritical;
                if (@available(macOS 11.0, *)) {
                    btn.hasDestructiveAction = YES;
                }
            }
            [btnIds addObject:@(it->item_id)];
        }
        if (btnIds.count == 0) return 0u;
        NSString *cancelStr = (cancel_label && cancel_len > 0)
            ? [[NSString alloc] initWithBytes:cancel_label length:cancel_len encoding:NSUTF8StringEncoding]
            : @"Cancel";
        bk_alert_add_cancel(alert, cancelStr);
        [btnIds addObject:@(0u)];

        NSArray<NSNumber *> *capturedIds = [btnIds copy];
        void (^deliver)(NSModalResponse) = ^(NSModalResponse resp) {
            NSInteger idx = resp - NSAlertFirstButtonReturn;
            uint32_t chosen = (idx >= 0 && (NSUInteger)idx < capturedIds.count)
                ? capturedIds[(NSUInteger)idx].unsignedIntValue
                : 0u;
            BkWindowSlot *sl = bk_slot_get(handle);
            if (!sl) return;
            BkEvent ev = {0};
            ev.kind = BK_EV_ALERT_RESULT;
            ev.a = chosen;
            ev.b = request_id;
            ev.d = (uint32_t)sl->handle;
            bk_slot_push_event(sl, ev);
            if (sl->canvas) [sl->canvas requestDisplayLinkWake:YES];
        };
        if (slot->window) {
            [slot->canvas showPanel:^(NSWindow *parent) { [alert beginSheetModalForWindow:parent completionHandler:deliver]; }];
            return 2u; // ALERT_PENDING_ASYNC
        }
        deliver([alert runModal]);
        return 1u;
    }
}

uint32_t bk_alert_prompt(uint64_t handle,
                         uint32_t request_id,
                         const uint8_t *title, size_t title_len,
                         const uint8_t *msg, size_t msg_len,
                         const uint8_t *placeholder, size_t ph_len,
                         const uint8_t *initial_text, size_t init_len,
                         const uint8_t *ok_label, size_t ok_len,
                         const uint8_t *cancel_label, size_t cancel_len,
                         uint32_t flags) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || slot->is_headless) return 0u;
    @autoreleasepool {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = ((flags & BK_PROMPT_DESTRUCTIVE) != 0u) ? NSAlertStyleCritical : NSAlertStyleInformational;
        if (title && title_len > 0) {
            alert.messageText = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding] ?: @"";
        }
        if (msg && msg_len > 0) {
            alert.informativeText = [[NSString alloc] initWithBytes:msg length:msg_len encoding:NSUTF8StringEncoding] ?: @"";
        }
        NSString *okStr = (ok_label && ok_len > 0)
            ? [[NSString alloc] initWithBytes:ok_label length:ok_len encoding:NSUTF8StringEncoding]
            : @"OK";
        NSButton *okBtn = [alert addButtonWithTitle:(okStr ?: @"OK")];
        if ((flags & BK_PROMPT_DESTRUCTIVE) != 0u) {
            if (@available(macOS 11.0, *)) {
                okBtn.hasDestructiveAction = YES;
            }
        }
        NSString *cancelStr = (cancel_label && cancel_len > 0)
            ? [[NSString alloc] initWithBytes:cancel_label length:cancel_len encoding:NSUTF8StringEncoding]
            : @"Cancel";
        bk_alert_add_cancel(alert, cancelStr);

        NSTextField *field = ((flags & BK_PROMPT_SECURE) != 0u)
            ? [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)]
            : [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
        if (placeholder && ph_len > 0) {
            field.placeholderString = [[NSString alloc] initWithBytes:placeholder length:ph_len encoding:NSUTF8StringEncoding] ?: @"";
        }
        if (initial_text && init_len > 0) {
            field.stringValue = [[NSString alloc] initWithBytes:initial_text length:init_len encoding:NSUTF8StringEncoding] ?: @"";
        }
        alert.accessoryView = field;
        [alert layout];
        alert.window.initialFirstResponder = field;

        void (^deliver)(NSModalResponse) = ^(NSModalResponse resp) {
            BkWindowSlot *sl = bk_slot_get(handle);
            if (!sl) return;
            bool confirmed = resp == NSAlertFirstButtonReturn;
            bk_slot_push_prompt_result(sl, request_id, confirmed, confirmed ? field.stringValue : nil);
        };
        if (slot->window) {
            [slot->canvas showPanel:^(NSWindow *parent) { [alert beginSheetModalForWindow:parent completionHandler:deliver]; }];
            return 2u; // ALERT_PENDING_ASYNC
        }
        deliver([alert runModal]);
        return 1u;
    }
}

uint32_t bk_open_url(const uint8_t *url, size_t url_len) {
    if (!url || url_len == 0) return 0;
    @autoreleasepool {
        NSString *s = [[NSString alloc] initWithBytes:url length:url_len encoding:NSUTF8StringEncoding];
        if (!s) return 0;
        NSURL *u = [NSURL URLWithString:s];
        if (!u) return 0;
        return [[NSWorkspace sharedWorkspace] openURL:u] ? 1u : 0u;
    }
}

uint32_t bk_reveal_in_finder(const uint8_t *path, size_t path_len) {
    if (!path || path_len == 0) return 0;
    @autoreleasepool {
        NSString *s = [[NSString alloc] initWithBytes:path length:path_len encoding:NSUTF8StringEncoding];
        if (!s) return 0;
        NSURL *u = [NSURL fileURLWithPath:s];
        if (!u) return 0;
        [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[u]];
        return 1u;
    }
}

void bk_defaults_set(const uint8_t *key, size_t key_len, const uint8_t *val, size_t val_len) {
    if (!key || key_len == 0) return;
    @autoreleasepool {
        NSString *k = [[NSString alloc] initWithBytes:key length:key_len encoding:NSUTF8StringEncoding];
        if (!k) return;
        NSString *v = (val && val_len > 0)
            ? [[NSString alloc] initWithBytes:val length:val_len encoding:NSUTF8StringEncoding]
            : @"";
        [[NSUserDefaults standardUserDefaults] setObject:v forKey:k];
    }
}

uint32_t bk_defaults_get(const uint8_t *key, size_t key_len, uint8_t *out_buf, size_t cap) {
    if (!key || key_len == 0 || !out_buf || cap == 0) return 0;
    @autoreleasepool {
        NSString *k = [[NSString alloc] initWithBytes:key length:key_len encoding:NSUTF8StringEncoding];
        NSString *v = k ? [[NSUserDefaults standardUserDefaults] stringForKey:k] : nil;
        if (!v) return 0;
        NSData *d = [v dataUsingEncoding:NSUTF8StringEncoding];
        size_t maxCap = cap < (size_t)UINT32_MAX ? cap : (size_t)UINT32_MAX;
        size_t n = d.length < maxCap ? d.length : maxCap;
        if (n > 0) memcpy(out_buf, d.bytes, n);
        return (uint32_t)n;
    }
}
