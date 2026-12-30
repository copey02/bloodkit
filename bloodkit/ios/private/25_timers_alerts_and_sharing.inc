
// ----------------------------------------------------------------------------
// Native 0 Hz Idle Cancellable Timers & Thread-Safe Background Wake Messages
// ----------------------------------------------------------------------------

static NSMutableDictionary<NSString *, dispatch_source_t> *g_bk_ios_timers = nil;

static void bk_ios_timer_cancel_on_main(uint64_t handle, uint32_t timer_id) {
    if (!g_bk_ios_timers) return;
    NSString *key = bk_ios_timer_key(handle, timer_id);
    dispatch_source_t old = g_bk_ios_timers[key];
    if (old) {
        [g_bk_ios_timers removeObjectForKey:key];
        dispatch_source_cancel(old);
    }
}

static void bk_ios_timers_cancel_for_window(uint64_t handle) {
    void (^work)(void) = ^{
        if (!g_bk_ios_timers || g_bk_ios_timers.count == 0) return;
        NSString *prefix = [NSString stringWithFormat:@"%llu:", (unsigned long long)handle];
        NSArray<NSString *> *keys = [g_bk_ios_timers allKeys];
        for (NSString *k in keys) {
            if ([k hasPrefix:prefix]) {
                dispatch_source_t src = g_bk_ios_timers[k];
                [g_bk_ios_timers removeObjectForKey:k];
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
        if (!g_bk_ios_timers) g_bk_ios_timers = [NSMutableDictionary dictionary];
        bk_ios_timer_cancel_on_main(handle, timer_id);
        NSString *key = bk_ios_timer_key(handle, timer_id);
        dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        if (!src) return;
        g_bk_ios_timers[key] = src;
        uint64_t ns = (uint64_t)delay_ms * NSEC_PER_MSEC;
        dispatch_source_set_timer(src, dispatch_time(DISPATCH_TIME_NOW, (int64_t)ns), DISPATCH_TIME_FOREVER, 1u * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(src, ^{
            if (g_bk_ios_timers[key] != src) return;
            [g_bk_ios_timers removeObjectForKey:key];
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
        bk_ios_timer_cancel_on_main(handle, timer_id);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            bk_ios_timer_cancel_on_main(handle, timer_id);
        });
    }
}

void bk_post_user_message(uint64_t handle, uint32_t tag, uint32_t arg,
                          const uint8_t *payload, size_t payload_len) {
    bk_async_enqueue_wake(handle, tag, arg, payload, payload_len);
}

void bk_window_set_live_tick_handle(uint64_t handle, uint64_t app_handle) {
    (void)handle; (void)app_handle;
}

uint32_t bk_save_panel(uint64_t handle, const uint8_t *title, size_t title_len, const uint8_t *default_name, size_t default_len, uint8_t *out_path, size_t cap) {
    (void)handle; (void)title; (void)title_len; (void)default_name; (void)default_len; (void)out_path; (void)cap;
    return 0;
}

void bk_status_item_set(uint64_t handle, const uint8_t *title, size_t title_len, uint32_t menu_item_id) {
    (void)handle; (void)title; (void)title_len; (void)menu_item_id;
}

// Shows an alert now, or as soon as the window is up and the alert before it is gone.
static void bk_present_alert(uint64_t handle, UIAlertController *ac) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    UIViewController *vc = bk_top_view_controller(slot);
    if (vc.view.window && ![vc isKindOfClass:[UIAlertController class]] && !vc.isBeingPresented && !vc.isBeingDismissed) {
        [vc presentViewController:ac animated:YES completion:nil];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        bk_present_alert(handle, ac);
    });
}

uint32_t bk_alert_show_id(uint64_t handle,
                          uint32_t request_id,
                          const uint8_t *title, size_t title_len,
                          const uint8_t *msg, size_t msg_len,
                          const uint8_t *ok_label, size_t ok_len,
                          const uint8_t *cancel_label, size_t cancel_len,
                          uint32_t style) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return 0u;
    @autoreleasepool {
        NSString *t = (title && title_len) ? [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding] : @"";
        NSString *m = (msg && msg_len) ? [[NSString alloc] initWithBytes:msg length:msg_len encoding:NSUTF8StringEncoding] : @"";
        NSString *ok = (ok_label && ok_len) ? [[NSString alloc] initWithBytes:ok_label length:ok_len encoding:NSUTF8StringEncoding] : @"OK";
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:t message:m preferredStyle:UIAlertControllerStyleAlert];
        UIAlertActionStyle okStyle = (style == 2u) ? UIAlertActionStyleDestructive : UIAlertActionStyleDefault;
        [ac addAction:[UIAlertAction actionWithTitle:ok style:okStyle handler:^(UIAlertAction *act) {
            (void)act;
            BkWindowSlot *sl = bk_slot_get(handle);
            if (!sl) return;
            BkEvent ev = {0};
            ev.kind = BK_EV_ALERT_RESULT;
            ev.a = 1u;
            ev.b = request_id;
            bk_slot_push_event(sl, ev);
            [sl->canvas requestDisplayLinkWake:YES];
        }]];
        if (cancel_label && cancel_len > 0) {
            NSString *cl = [[NSString alloc] initWithBytes:cancel_label length:cancel_len encoding:NSUTF8StringEncoding];
            [ac addAction:[UIAlertAction actionWithTitle:cl style:UIAlertActionStyleCancel handler:^(UIAlertAction *act) {
                (void)act;
                BkWindowSlot *sl = bk_slot_get(handle);
                if (!sl) return;
                BkEvent ev = {0};
                ev.kind = BK_EV_ALERT_RESULT;
                ev.a = 0u;
                ev.b = request_id;
                bk_slot_push_event(sl, ev);
                [sl->canvas requestDisplayLinkWake:YES];
            }]];
        }
        bk_present_alert(handle, ac);
        return 2u; // ALERT_PENDING_ASYNC (real user decision delivered via BK_EV_ALERT_RESULT with b=request_id)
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
    BkWindowSlot *slot = bk_slot_get(handle);
    UIViewController *vc = bk_top_view_controller(slot);
    if (!vc || !vc.view.window || vc.presentedViewController != nil || !items || item_count == 0) return 0u;
    @autoreleasepool {
        NSString *t = (title && title_len > 0) ? [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding] : nil;
        NSString *m = (msg && msg_len > 0) ? [[NSString alloc] initWithBytes:msg length:msg_len encoding:NSUTF8StringEncoding] : nil;
        UIAlertController *sheet = [UIAlertController alertControllerWithTitle:t message:m preferredStyle:UIAlertControllerStyleActionSheet];
        NSUInteger added = 0;
        for (size_t i = 0; i < item_count; i++) {
            const BkContextMenuItem *it = &items[i];
            if ((it->flags & (1u | 32u | 64u)) != 0u) continue;
            NSString *rawTitle = nil;
            NSString *symName = nil;
            bk_split_menu_title_symbol(it, strings, strings_len, &rawTitle, &symName);
            (void)symName;
            BOOL isDestructive = (it->flags & 8u) != 0u;
            uint32_t itemId = it->item_id;
            UIAlertAction *act = [UIAlertAction actionWithTitle:(rawTitle ?: @"")
                                                          style:(isDestructive ? UIAlertActionStyleDestructive : UIAlertActionStyleDefault)
                                                        handler:^(UIAlertAction *a) {
                (void)a;
                BkWindowSlot *sl = bk_slot_get(handle);
                if (!sl) return;
                BkEvent ev = {0};
                ev.kind = BK_EV_ALERT_RESULT;
                ev.a = itemId;
                ev.b = request_id;
                bk_slot_push_event(sl, ev);
                [sl->canvas requestDisplayLinkWake:YES];
            }];
            act.enabled = ((it->flags & 2u) == 0u);
            [sheet addAction:act];
            added++;
        }
        if (added == 0) return 0u;
        NSString *cancelStr = (cancel_label && cancel_len > 0)
            ? [[NSString alloc] initWithBytes:cancel_label length:cancel_len encoding:NSUTF8StringEncoding]
            : @"Cancel";
        [sheet addAction:[UIAlertAction actionWithTitle:(cancelStr ?: @"Cancel")
                                                  style:UIAlertActionStyleCancel
                                                handler:^(UIAlertAction *a) {
            (void)a;
            BkWindowSlot *sl = bk_slot_get(handle);
            if (!sl) return;
            BkEvent ev = {0};
            ev.kind = BK_EV_ALERT_RESULT;
            ev.a = 0u;
            ev.b = request_id;
            bk_slot_push_event(sl, ev);
            [sl->canvas requestDisplayLinkWake:YES];
        }]];
        if (sheet.popoverPresentationController && slot && slot->canvas) {
            UIView *src = [slot->canvas activeSurfaceCanvas] ?: slot->canvas;
            UIPopoverPresentationController *pop = sheet.popoverPresentationController;
            // On iOS 26/27 Liquid Glass, anchoring an action sheet (such as "Discard Changes") directly
            // to its UIBarButtonItem via sourceItem/barButtonItem makes UIKit grow the sheet smoothly
            // out of the glass bar button with no arrow and proper continuous corners (matching SwiftUI!).
            UIBarButtonItem *anchorItem = nil;
            UIViewController *navTop = [vc isKindOfClass:[UINavigationController class]]
                ? ((UINavigationController *)vc).topViewController
                : vc;
            if (navTop && navTop.navigationItem) {
                NSArray<UIBarButtonItem *> *leftItems = navTop.navigationItem.leftBarButtonItems;
                NSArray<UIBarButtonItem *> *rightItems = navTop.navigationItem.rightBarButtonItems;
                CGFloat srcW = CGRectGetWidth(src.bounds);
                BOOL isSheet = (vc.presentingViewController != nil);
                BOOL defaultAnchor = (anchor_x <= 0.5f && anchor_y <= 0.5f);
                if (defaultAnchor && isSheet && leftItems.count > 0) {
                    anchorItem = leftItems.firstObject;
                } else if (anchor_y > 0.5f && anchor_y < 88.0f) {
                    if (anchor_x < 100.0f && leftItems.count > 0) {
                        anchorItem = leftItems.firstObject;
                    } else if (srcW > 120.0 && anchor_x > srcW - 100.0f && rightItems.count > 0) {
                        anchorItem = rightItems.firstObject;
                    }
                }
            }
            if (anchorItem) {
                pop.sourceItem = anchorItem;
            } else {
                pop.sourceView = src;
                CGFloat cx = (anchor_x > 0.5f || anchor_y > 0.5f)
                    ? fmax(1.0, fmin((CGFloat)anchor_x, CGRectGetWidth(src.bounds) - 1.0))
                    : CGRectGetMidX(src.bounds);
                CGFloat cy = (anchor_x > 0.5f || anchor_y > 0.5f)
                    ? fmax(1.0, fmin((CGFloat)anchor_y, CGRectGetHeight(src.bounds) - 1.0))
                    : CGRectGetMidY(src.bounds);
                pop.sourceRect = CGRectMake(cx, cy, 1.0, 1.0);
            }
        }
        [vc presentViewController:sheet animated:YES completion:nil];
        return 2u; // ALERT_PENDING_ASYNC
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
    if (!slot) return 0u;
    @autoreleasepool {
        NSString *t = (title && title_len > 0) ? [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding] : @"";
        NSString *m = (msg && msg_len > 0) ? [[NSString alloc] initWithBytes:msg length:msg_len encoding:NSUTF8StringEncoding] : nil;
        NSString *ph = (placeholder && ph_len > 0) ? [[NSString alloc] initWithBytes:placeholder length:ph_len encoding:NSUTF8StringEncoding] : nil;
        NSString *initTxt = (initial_text && init_len > 0) ? [[NSString alloc] initWithBytes:initial_text length:init_len encoding:NSUTF8StringEncoding] : nil;
        NSString *okStr = (ok_label && ok_len > 0) ? [[NSString alloc] initWithBytes:ok_label length:ok_len encoding:NSUTF8StringEncoding] : @"OK";
        NSString *cancelStr = (cancel_label && cancel_len > 0) ? [[NSString alloc] initWithBytes:cancel_label length:cancel_len encoding:NSUTF8StringEncoding] : @"Cancel";
        BOOL isSecure = (flags & BK_PROMPT_SECURE) != 0u;
        BOOL isDestructive = (flags & BK_PROMPT_DESTRUCTIVE) != 0u;

        UIAlertController *ac = [UIAlertController alertControllerWithTitle:t message:m preferredStyle:UIAlertControllerStyleAlert];
        [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
            tf.placeholder = ph;
            tf.text = initTxt;
            tf.secureTextEntry = isSecure;
            tf.clearButtonMode = UITextFieldViewModeWhileEditing;
            if ((flags & BK_PROMPT_CAP_ALL) != 0u) {
                tf.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
            } else if ((flags & BK_PROMPT_CAP_WORDS) != 0u) {
                tf.autocapitalizationType = UITextAutocapitalizationTypeWords;
            } else if ((flags & BK_PROMPT_CAP_SENTENCES) != 0u) {
                tf.autocapitalizationType = UITextAutocapitalizationTypeSentences;
            } else if ((flags & BK_PROMPT_CAP_NONE) != 0u) {
                tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
            }
        }];
        __weak UIAlertController *weakAC = ac;
        [ac addAction:[UIAlertAction actionWithTitle:(cancelStr ?: @"Cancel") style:UIAlertActionStyleCancel handler:^(UIAlertAction *act) {
            (void)act;
            BkWindowSlot *sl = bk_slot_get(handle);
            if (sl) bk_slot_push_prompt_result(sl, request_id, false, nil);
        }]];
        [ac addAction:[UIAlertAction actionWithTitle:(okStr ?: @"OK")
                                               style:(isDestructive ? UIAlertActionStyleDestructive : UIAlertActionStyleDefault)
                                             handler:^(UIAlertAction *act) {
            (void)act;
            BkWindowSlot *sl = bk_slot_get(handle);
            if (sl) bk_slot_push_prompt_result(sl, request_id, true, weakAC.textFields.firstObject.text);
        }]];
        bk_present_alert(handle, ac);
        return 2u; // ALERT_PENDING_ASYNC
    }
}

uint32_t bk_open_url(const uint8_t *url, size_t url_len) {
    if (!url || url_len == 0) return 0;
    @autoreleasepool {
        NSString *s = [[NSString alloc] initWithBytes:url length:url_len encoding:NSUTF8StringEncoding];
        NSURL *u = s ? [NSURL URLWithString:s] : nil;
        if (!u) return 0;
        [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
        return 1u;
    }
}

uint32_t bk_reveal_in_finder(const uint8_t *path, size_t path_len) {
    (void)path; (void)path_len;
    return 0;
}

void bk_defaults_set(const uint8_t *key, size_t key_len, const uint8_t *val, size_t val_len) {
    if (!key || key_len == 0) return;
    @autoreleasepool {
        NSString *k = [[NSString alloc] initWithBytes:key length:key_len encoding:NSUTF8StringEncoding];
        NSString *v = (val && val_len) ? [[NSString alloc] initWithBytes:val length:val_len encoding:NSUTF8StringEncoding] : @"";
        if (k) [[NSUserDefaults standardUserDefaults] setObject:v forKey:k];
    }
}

uint64_t bk_defaults_read(const uint8_t *key, size_t key_len, uint8_t *out_buf, size_t cap) {
    if (!key || key_len == 0 || !out_buf || cap == 0) return UINT64_MAX;
    @autoreleasepool {
        NSString *k = [[NSString alloc] initWithBytes:key length:key_len encoding:NSUTF8StringEncoding];
        NSString *v = k ? [[NSUserDefaults standardUserDefaults] stringForKey:k] : nil;
        if (!v) return UINT64_MAX;
        NSData *d = [v dataUsingEncoding:NSUTF8StringEncoding];
        size_t n = MIN(d.length, cap);
        if (n > 0) memcpy(out_buf, d.bytes, n);
        return d.length;
    }
}

uint32_t bk_defaults_get(const uint8_t *key, size_t key_len, uint8_t *out_buf, size_t cap) {
    size_t limit = MIN(cap, (size_t)UINT32_MAX);
    uint64_t n = bk_defaults_read(key, key_len, out_buf, limit);
    return n == UINT64_MAX ? 0 : (uint32_t)MIN(n, limit);
}

static CGFloat bk_srgb_to_linear(CGFloat v) {
    return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4);
}

/// White, or near black on a fill too bright for it. The page has already made the fill of an app's own tint dark enough for
/// white where that suits its colour (`ui_filled_pair`), so only yellow, mint, green and pale ones get dark ink.
static UIColor *bk_ink_on(UIColor *fill) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (![fill getRed:&r green:&g blue:&b alpha:&a]) return UIColor.whiteColor;
    CGFloat luma = 0.2126 * bk_srgb_to_linear(r) + 0.7152 * bk_srgb_to_linear(g) + 0.0722 * bk_srgb_to_linear(b);
    // Contrast with white 1.05 / (luma + 0.05), and with #111113, whose luminance is 0.0056
    CGFloat onWhite = 1.05 / (luma + 0.05), onDark = (luma + 0.05) / 0.0556;
    return onWhite >= 4.5 || onWhite >= onDark ? UIColor.whiteColor : [UIColor colorWithRed:0x11 / 255.0 green:0x11 / 255.0 blue:0x13 / 255.0 alpha:1.0];
}

/// `tint` is the fill of a prominent button, else the ink. Without one the ink is the label's.
/// `narrow`: with the spaces of SwiftUI's bordered button anywhere but in a form, for a row that has little room.
static UIButtonConfiguration *bk_row_button_configuration(NSString *title, NSString *symbol, BOOL prominent, BOOL narrow, UIColor *tint) {
    UIButtonConfiguration *cfg = prominent ? [UIButtonConfiguration filledButtonConfiguration] : [UIButtonConfiguration grayButtonConfiguration];
    cfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    cfg.title = title.length > 0 ? title : nil;
    cfg.titleLineBreakMode = NSLineBreakByTruncatingTail;
    cfg.image = symbol.length > 0 ? [UIImage systemImageNamed:symbol] : nil;
    if (cfg.image && (narrow || !cfg.title)) {
        cfg.imagePadding = 8.0;
        cfg.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleBody scale:UIImageSymbolScaleMedium];
    } else if (cfg.image) {
        // As SwiftUI sets a Label in a form: the symbol in the middle of 24 points, and the text 16 points after them,
        // or more with larger text
        UIImageSymbolConfiguration *large = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleBody scale:UIImageSymbolScaleLarge];
        cfg.preferredSymbolConfigurationForImage = large;
        UITraitCollection *size = [UITraitCollection traitCollectionWithPreferredContentSizeCategory:UIApplication.sharedApplication.preferredContentSizeCategory];
        CGFloat column = fmax(24.0, [UIFontMetrics.defaultMetrics scaledValueForValue:24.0 compatibleWithTraitCollection:size]);
        CGFloat side = fmax(0.0, column - [cfg.image imageWithConfiguration:[large configurationWithTraitCollection:size]].size.width) * 0.5;
        cfg.contentInsets = NSDirectionalEdgeInsetsMake(7.0, 12.0 + side, 7.0, 12.0);
        cfg.imagePadding = 16.0 + side;
    }
    BOOL hasTint = tint && CGColorGetAlpha(tint.CGColor) > 0.01;
    if (prominent && hasTint) {
        cfg.baseBackgroundColor = tint;
        cfg.baseForegroundColor = bk_ink_on(tint);
    } else if (!prominent) {
        cfg.baseForegroundColor = hasTint ? tint : UIColor.labelColor;
    }
    return cfg;
}

void bk_row_button_size(const uint8_t *label, size_t label_len, const uint8_t *symbol, size_t symbol_len, uint32_t prominent,
                        float *out_w, float *out_h) {
    static UIButton *btn = nil;
    static UIContentSizeCategory btnSize = nil;
    static NSMutableDictionary<NSString *, NSValue *> *known = nil;
    @autoreleasepool {
        NSString *title = [[NSString alloc] initWithBytes:label length:label_len encoding:NSUTF8StringEncoding] ?: @"";
        NSString *sym = [[NSString alloc] initWithBytes:symbol length:symbol_len encoding:NSUTF8StringEncoding] ?: @"";
        // A button that has lived through a change of the text size measures its title too narrow, so each size has its own
        UIContentSizeCategory size = UIApplication.sharedApplication.preferredContentSizeCategory;
        if (![size isEqualToString:btnSize]) {
            btn = nil;
            btnSize = [size copy];
        }
        NSString *key = [NSString stringWithFormat:@"%@\t%@\t%u", title, sym, prominent];
        NSValue *v = btn ? known[key] : nil;
        if (!v) {
            if (!btn) {
                btn = [UIButton buttonWithType:UIButtonTypeSystem];
                known = [NSMutableDictionary dictionary];
            }
            btn.configuration = bk_row_button_configuration(title, sym, (prominent & 1u) != 0u, (prominent & 2u) != 0u, UIColor.systemBlueColor);
            btn.traitOverrides.preferredContentSizeCategory = size;
            [btn updateTraitsIfNeeded]; // it is in no window
            CGSize fit = [btn systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
            // UIKit makes a symbol alone round; in a row it is a capsule with the space on its sides that a text has
            if (title.length == 0) fit.width = [btn.configuration.image imageWithConfiguration:[btn.configuration.preferredSymbolConfigurationForImage configurationWithTraitCollection:btn.traitCollection]].size.width + 24.0;
            v = [NSValue valueWithCGSize:fit];
            if (known.count > 500) [known removeAllObjects];
            known[key] = v;
        }
        *out_w = (float)ceil(v.CGSizeValue.width);
        *out_h = (float)ceil(v.CGSizeValue.height);
    }
}

uint32_t bk_window_is_suspended(uint64_t handle) {
    BkWindowSlot *sl = bk_slot_get(handle);
    return sl && sl->in_use && [sl->canvas isSuspended] ? 1u : 0u;
}

uint64_t bk_default_window_handle(void) {
    uint64_t first = 0;
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        if (!g_slots[i].in_use || !g_slots[i].canvas) continue;
        if (g_slots[i].canvas.window.isKeyWindow) return g_slots[i].handle;
        if (first == 0) first = g_slots[i].handle;
    }
    return first;
}

void bk_app_wake_window(uint64_t handle) {
    dispatch_async(dispatch_get_main_queue(), ^{
        BkWindowSlot *sl = bk_slot_get(handle != 0 ? handle : bk_default_window_handle());
        if (!sl) bk_async_purge_window(handle); // the window closed: nobody is left to read what was meant for it
        if (sl && sl->in_use && sl->canvas) {
            BkEvent ev = {0};
            ev.kind = BK_EV_WAKE;
            bk_slot_push_event(sl, ev);
            [sl->canvas requestDisplayLinkWake:YES];
            [sl->canvas runBackgroundTickForNews];
            return;
        }
        for (int i = 0; i < BK_MAX_WINDOWS; i++) {
            if (g_slots[i].in_use && g_slots[i].canvas) {
                BkEvent ev = {0};
                ev.kind = BK_EV_WAKE;
                bk_slot_push_event(&g_slots[i], ev);
                [g_slots[i].canvas requestDisplayLinkWake:YES];
            }
        }
    });
}

void bk_app_wake(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        for (int i = 0; i < BK_MAX_WINDOWS; i++) {
            if (g_slots[i].in_use && g_slots[i].canvas) {
                BkEvent ev = {0};
                ev.kind = BK_EV_WAKE;
                bk_slot_push_event(&g_slots[i], ev);
                [g_slots[i].canvas requestDisplayLinkWake:YES];
                [g_slots[i].canvas runBackgroundTick];
            }
        }
    });
}

void bk_dock_set_badge(const uint8_t *label, size_t label_len) {
    @autoreleasepool {
        NSInteger count = 0;
        if (label && label_len > 0) {
            NSString *s = [[NSString alloc] initWithBytes:label length:label_len encoding:NSUTF8StringEncoding];
            count = s.integerValue;
        }
        [[UNUserNotificationCenter currentNotificationCenter] setBadgeCount:count withCompletionHandler:nil];
    }
}

void bk_color_panel_show(uint64_t handle, float r, float g, float b, float a) {
    BkWindowSlot *slot = bk_slot_get(handle);
    UIViewController *vc = bk_top_view_controller(slot);
    if (!vc) return;
    @autoreleasepool {
        UIColorPickerViewController *picker = [[UIColorPickerViewController alloc] init];
        picker.selectedColor = [UIColor colorWithRed:r green:g blue:b alpha:a];
        UIViewController *root = (slot && slot->canvas) ? slot->canvas.bkRootViewController : nil;
        if ([root isKindOfClass:[BKIOSViewController class]]) {
            picker.delegate = (BKIOSViewController *)root;
        } else if ([vc isKindOfClass:[BKIOSViewController class]]) {
            picker.delegate = (BKIOSViewController *)vc;
        }
        [vc presentViewController:picker animated:YES completion:nil];
    }
}

void bk_share_show(uint64_t handle, float x_pt, float y_pt,
                   const uint8_t *text_or_path, size_t len, uint32_t is_file_path) {
    if (!text_or_path || len == 0) return;
    BkWindowSlot *slot = bk_slot_get(handle);
    UIViewController *vc = bk_top_view_controller(slot);
    if (!vc) return;
    @autoreleasepool {
        NSString *s = [[NSString alloc] initWithBytes:text_or_path length:len encoding:NSUTF8StringEncoding];
        if (!s) return;
        id item = is_file_path ? (id)[NSURL fileURLWithPath:s] : (id)s;
        UIActivityViewController *avc = [[UIActivityViewController alloc] initWithActivityItems:@[item] applicationActivities:nil];
        if (avc.popoverPresentationController && slot && slot->canvas) {
            avc.popoverPresentationController.sourceView = slot->canvas;
            avc.popoverPresentationController.sourceRect = CGRectMake(x_pt, y_pt, 1, 1);
        }
        [vc presentViewController:avc animated:YES completion:nil];
    }
}
