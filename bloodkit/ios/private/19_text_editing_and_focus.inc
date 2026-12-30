
- (void)bkEmitHostedTextChanged:(BKIOSHostedTextEntry *)entry {
    if (!entry || entry.suppressingEvents) return;
    NSString *txt = entry.currentText;
    entry.lastNativeText = txt;
    entry.nativeRev = bk_next_text_rev();
    entry.dirtyChanged = YES;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        BkEvent ev = {0};
        ev.kind = BK_EV_NATIVE_TEXT_CHANGED;
        ev.a = entry.fieldId;
        ev.b = entry.isMultiline ? 1u : 0u;
        ev.c = entry.nativeRev;
        ev.d = self.bkSurfaceId;
        ev.mods = entry.caretMark;
        if (bk_ring_set_field_text(slot, &ev, txt)) bk_slot_push_event(slot, ev);
    }
    [self requestDisplayLinkWake:YES];
}

- (void)onHostedTextFieldChanged:(BKIOSHostedTextField *)tf {
    BKIOSHostedTextEntry *entry = _hostedTextFields[@(tf.bkFieldId)];
    [self bkEmitHostedTextChanged:entry];
}

- (void)textFieldDidBeginEditing:(UITextField *)textField {
    if (![textField isKindOfClass:[BKIOSHostedTextField class]]) return;
    BKIOSHostedTextField *hf = (BKIOSHostedTextField *)textField;
    BKIOSHostedTextEntry *entry = _hostedTextFields[@(hf.bkFieldId)];
    if (!entry) return;
    entry.isFocused = YES;
    _wantsKeyboard = NO;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        BkEvent ev = {0};
        ev.kind = BK_EV_NATIVE_TEXT_FOCUSED;
        ev.a = entry.fieldId;
        ev.b = 1u;
        bk_slot_push_event(slot, ev);
    }
    [self requestDisplayLinkWake:YES];
}

- (void)textFieldDidEndEditing:(UITextField *)textField {
    if (![textField isKindOfClass:[BKIOSHostedTextField class]]) return;
    BKIOSHostedTextField *hf = (BKIOSHostedTextField *)textField;
    BKIOSHostedTextEntry *entry = _hostedTextFields[@(hf.bkFieldId)];
    if (!entry) return;
    entry.isFocused = NO;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        BkEvent ev = {0};
        ev.kind = BK_EV_NATIVE_TEXT_FOCUSED;
        ev.a = entry.fieldId;
        ev.b = 0u;
        bk_slot_push_event(slot, ev);
    }
    [self requestDisplayLinkWake:YES];
}

/// The page takes it as if nobody was typing: see BK_NTF_ESCAPES.
- (void)bkHostedFieldEscaped {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    BkEvent ev = { .kind = BK_EV_IME_COMMAND, .a = BK_IME_CMD_ESCAPE, .b = 1u, .d = self.bkSurfaceId };
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}

- (void)bkListKey:(uint32_t)key field:(uint32_t)fieldId {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    BkEvent ev = { .kind = BK_EV_IME_COMMAND, .a = key, .b = 2u, .c = fieldId, .d = self.bkSurfaceId };
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    if ([textField isKindOfClass:[BKIOSHostedTextField class]]) {
        if (textField.markedTextRange) return YES;
        BKIOSHostedTextField *hf = (BKIOSHostedTextField *)textField;
        BKIOSHostedTextEntry *entry = _hostedTextFields[@(hf.bkFieldId)];
        if (entry) {
            NSString *txt = entry.currentText;
            entry.lastNativeText = txt;
            if (entry.nativeRev == 0u) entry.nativeRev = bk_next_text_rev();
            BkWindowSlot *slot = bk_slot_get(self.bkHandle);
            if (slot) {
                BkEvent ev = {0};
                ev.kind = BK_EV_NATIVE_TEXT_SUBMITTED;
                ev.mods = entry.caretMark;
                ev.a = entry.fieldId;
                ev.b = 1u; // normal Return submit; alternate uses BK_EVTEXT_FLAG_ALTERNATE
                ev.c = entry.nativeRev;
                ev.d = self.bkSurfaceId;
                if (bk_ring_set_field_text(slot, &ev, txt)) {
                    entry.dirtySubmitted = YES;
                    bk_slot_push_event(slot, ev);
                }
            }
            [self requestDisplayLinkWake:YES];
        }
        return NO;
    }
    if (textField.markedTextRange) return YES;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        BkEvent ev = {0};
        ev.kind = BK_EV_IME_COMMAND;
        ev.a = BK_IME_CMD_NEWLINE;
        bk_slot_push_event(slot, ev);
        [self requestDisplayLinkWake:YES];
    }
    return NO;
}

// Multiline Return, which is also the only one of these keys on the screen's keyboard: a list over the area takes it first,
// and with `return_sends` it submits instead of inserting a newline.
- (BOOL)textView:(UITextView *)textView shouldChangeTextInRange:(NSRange)range replacementText:(NSString *)text {
    if (![textView isKindOfClass:[BKIOSHostedTextView class]]) return YES;
    BKIOSHostedTextView *tv = (BKIOSHostedTextView *)textView;
    if ((!tv.bkReturnSends && !tv.bkLists) || tv.bkTypesReturn) return YES;
    if (tv.markedTextRange != nil) return YES;
    if (![text isEqualToString:@"\n"] && ![text isEqualToString:@"\r"]) return YES;
    if (tv.bkLists) { [self bkListKey:BK_IME_CMD_NEWLINE field:tv.bkFieldId]; return NO; }
    BKIOSHostedTextEntry *entry = _hostedTextFields[@(tv.bkFieldId)];
    if (!entry || !entry.returnSends) return YES;
    [self bkSubmitHostedTextView:tv alternate:NO];
    return NO;
}

- (void)bkSubmitHostedTextView:(BKIOSHostedTextView *)tv alternate:(BOOL)alternate {
    if (!tv) return;
    BKIOSHostedTextEntry *entry = _hostedTextFields[@(tv.bkFieldId)];
    if (!entry) return;
    if (tv.markedTextRange != nil) return;
    NSString *txt = entry.currentText;
    entry.lastNativeText = txt;
    if (entry.nativeRev == 0u) entry.nativeRev = bk_next_text_rev();
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        BkEvent ev = {0};
        ev.kind = BK_EV_NATIVE_TEXT_SUBMITTED;
        ev.mods = entry.caretMark;
        ev.a = entry.fieldId;
        ev.b = alternate ? BK_EVTEXT_FLAG_ALTERNATE : 1u;
        ev.c = entry.nativeRev;
        ev.d = self.bkSurfaceId;
        if (bk_ring_set_field_text(slot, &ev, txt)) {
            entry.dirtySubmitted = YES;
            bk_slot_push_event(slot, ev);
        }
    }
    [self requestDisplayLinkWake:YES];
}

- (BOOL)bkAcceptsFilesForField:(uint32_t)fieldId {
    BKIOSHostedTextEntry *entry = _hostedTextFields[@(fieldId)];
    return entry ? entry.acceptsFiles : NO;
}

- (void)bkQueuePastedPaths:(NSArray<NSString *> *)paths {
    if (!paths || paths.count == 0u) return;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    uint64_t wh = slot ? slot->handle : self.bkHandle;
    bk_ios_queue_dropped_paths(wh, paths);
}

- (void)bkHandlePastedPaths:(NSArray<NSString *> *)paths field:(uint32_t)fieldId {
    (void)fieldId;
    [self bkQueuePastedPaths:paths];
}

- (void)bkHandlePastedImageData:(NSData *)data suggestedName:(NSString *)name field:(uint32_t)fieldId {
    (void)name; (void)fieldId;
    if (data.length == 0u) return;
    UIImage *img = [UIImage imageWithData:data];
    NSData *png = img ? UIImagePNGRepresentation(img) : data;
    if (png.length == 0u) return;
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"bk-ios-paste-%@", NSUUID.UUID.UUIDString]];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]) return;
    NSString *path = [dir stringByAppendingPathComponent:@"Pasted image.png"];
    if (![png writeToFile:path atomically:YES]) {
        [fm removeItemAtPath:dir error:nil];
        return;
    }
    bk_ios_track_paste_temp_dir(dir);
    [self bkQueuePastedPaths:@[path]];
}

- (void)textViewDidBeginEditing:(UITextView *)textView {
    if (![textView isKindOfClass:[BKIOSHostedTextView class]]) return;
    BKIOSHostedTextView *hv = (BKIOSHostedTextView *)textView;
    BKIOSHostedTextEntry *entry = _hostedTextFields[@(hv.bkFieldId)];
    if (!entry) return;
    entry.isFocused = YES;
    _wantsKeyboard = NO;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        BkEvent ev = {0};
        ev.kind = BK_EV_NATIVE_TEXT_FOCUSED;
        ev.a = entry.fieldId;
        ev.b = 1u;
        bk_slot_push_event(slot, ev);
    }
    [self requestDisplayLinkWake:YES];
}

- (void)textViewDidEndEditing:(UITextView *)textView {
    if (![textView isKindOfClass:[BKIOSHostedTextView class]]) return;
    BKIOSHostedTextView *hv = (BKIOSHostedTextView *)textView;
    BKIOSHostedTextEntry *entry = _hostedTextFields[@(hv.bkFieldId)];
    if (!entry) return;
    entry.isFocused = NO;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        BkEvent ev = {0};
        ev.kind = BK_EV_NATIVE_TEXT_FOCUSED;
        ev.a = entry.fieldId;
        ev.b = 0u;
        bk_slot_push_event(slot, ev);
    }
    [self requestDisplayLinkWake:YES];
}

- (void)textViewDidChange:(UITextView *)textView {
    if (![textView isKindOfClass:[BKIOSHostedTextView class]]) return;
    BKIOSHostedTextView *hv = (BKIOSHostedTextView *)textView;
    [hv bkUpdatePlaceholderVisibility];
    [hv bkUpdateScrollEnabled];
    BKIOSHostedTextEntry *entry = _hostedTextFields[@(hv.bkFieldId)];
    [self bkEmitHostedTextChanged:entry];
}

static NSString *bk_slice_nsstring(const uint8_t *strings, size_t stringsLen, uint32_t off, uint32_t len) {
    if (!strings || len == 0 || (size_t)off + len > stringsLen) return @"";
    NSString *s = [[NSString alloc] initWithBytes:strings + off length:len encoding:NSUTF8StringEncoding];
    return s ?: @"";
}

/// The field with the cursor has left the screen because its page was scrolled. It stays as it is, at its place in the
/// page: with interaction off UIKit takes the cursor and the keyboard away, gives them back when the field returns, and
/// then scrolls to wherever the field is at that moment.
- (BOOL)editedFieldIsScrolledAway:(BKIOSHostedTextEntry *)entry {
    if (!entry.controlIsFirstResponder || !entry.wrapper.userInteractionEnabled) return NO;
    UIView *page = entry.wrapper.superview;
    if (![page isKindOfClass:[BKIOSHostedScrollView class]] || !page.window || CGRectIsEmpty(entry.wrapper.frame)) return NO;
    return !CGRectIntersectsRect(entry.wrapper.frame, page.bounds);
}

- (void)syncNativeTextFields:(const BkNativeTextField *)fields count:(size_t)fieldCount
                   occluders:(const BkTextOccluder *)occluders occluderCount:(size_t)occCount
                     strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    if (!_textFieldHost) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    CGFloat scale = self.traitCollection.displayScale;
    if (scale < 1.0) scale = 2.0;
    BOOL axChanged = NO;
    NSMutableSet<NSNumber *> *seen = [NSMutableSet setWithCapacity:fieldCount];

    for (size_t i = 0; i < fieldCount; i++) {
        const BkNativeTextField *f = &fields[i];
        NSNumber *key = @(f->field_id);
        [seen addObject:key];
        BOOL wantMulti = (f->flags & BK_NTF_MULTILINE) != 0;
        BOOL wantSecure = (f->flags & BK_NTF_SECURE) != 0;
        BOOL wantDisabled = (f->flags & BK_NTF_DISABLED) != 0;
        BOOL isLight = (f->flags & BK_NTF_LIGHT_MODE) != 0;
        BOOL forceText = (f->flags & BK_NTF_FORCE_TEXT) != 0;
        BOOL flagOccluded = (f->flags & BK_NTF_OCCLUDED) != 0;
        BOOL codeMode = (f->flags & BK_NTF_CODE) != 0u;
        BOOL returnSends = (f->flags & BK_NTF_RETURN_SENDS) != 0u;
        BOOL alternateReturn = (f->flags & BK_NTF_ALTERNATE_RETURN) != 0u;
        BOOL acceptsFiles = (f->flags & BK_NTF_ACCEPTS_FILES) != 0u;

        NSString *appText = bk_slice_nsstring(strings, stringsLen, f->text_off, f->text_len);
        NSString *phText = bk_slice_nsstring(strings, stringsLen, f->ph_off, f->ph_len);
        NSString *lblText = bk_slice_nsstring(strings, stringsLen, f->label_off, f->label_len);

        BKIOSHostedTextEntry *entry = _hostedTextFields[key];
        BOOL wantSecret = wantMulti && wantSecure, wantRevealed = (f->flags & BK_NTF_REVEALED) != 0;
        if (entry && (entry.isMultiline != wantMulti || entry.isSecret != wantSecret)) {
            [entry.wrapper removeFromSuperview];
            [_hostedTextFields removeObjectForKey:key];
            entry = nil;
            axChanged = YES;
        }
        BOOL isNew = NO;
        if (!entry) {
            isNew = YES;
            entry = [[BKIOSHostedTextEntry alloc] init];
            entry.fieldId = f->field_id;
            entry.isMultiline = wantMulti;
            entry.isSecret = wantSecret;
            entry.wrapper = [[BKIOSHostedTextWrapper alloc] initWithFrame:CGRectZero];
            if (wantMulti) {
                BKIOSHostedTextView *tv = wantSecret ? [BKIOSSecretTextView bkSecretView] : [[BKIOSHostedTextView alloc] initWithFrame:CGRectZero];
                if (wantSecret) entry.appReveals = ((BKIOSSecretTextView *)tv).bkRevealed = wantRevealed;
                tv.bkFieldId = f->field_id;
                tv.delegate = self;
                entry.pasteDelegate = [[BKIOSHostedTextPasteDelegate alloc] init];
                entry.pasteDelegate.handler = (id<BKIOSHostedPasteHandler>)self;
                entry.pasteDelegate.fieldId = f->field_id;
                tv.pasteDelegate = entry.pasteDelegate;
                tv.bkSubmitDelegate = (id<BKIOSHostedTextSubmitDelegate>)self;
                entry.textView = tv;
                [entry.wrapper addSubview:tv];
            } else {
                BKIOSHostedTextField *tf = [[BKIOSHostedTextField alloc] initWithFrame:CGRectZero];
                tf.bkFieldId = f->field_id;
                tf.borderStyle = UITextBorderStyleNone;
                tf.backgroundColor = [UIColor clearColor];
                tf.delegate = self;
                [tf addTarget:self action:@selector(onHostedTextFieldChanged:) forControlEvents:UIControlEventEditingChanged];
                entry.textField = tf;
                [entry.wrapper addSubview:tf];
            }
            [_textFieldHost addSubview:entry.wrapper];
            _hostedTextFields[key] = entry;
            axChanged = YES;
        }

        // Compute pixel-snapped field rect & visible clip rect
        CGRect fieldRect = CGRectMake(f->x, f->y, fmaxf(0.0f, f->w), fmaxf(0.0f, f->h));
        CGRect clipRect = (f->clip_w > 0.0f && f->clip_h > 0.0f)
            ? CGRectMake(f->clip_x, f->clip_y, f->clip_w, f->clip_h)
            : [self liveBounds];
        CGRect visRect = CGRectIntersection(CGRectIntersection(fieldRect, clipRect), [self liveBounds]);
        BOOL isOccluded = flagOccluded || CGRectIsNull(visRect) || visRect.size.width <= 0.5 || visRect.size.height <= 0.5;

        if (entry.occluded != isOccluded) axChanged = YES;
        entry.occluded = isOccluded;
        entry.zIndex = f->z_index;
        entry.lastReturnKeyType = f->return_key_type;

        if (isOccluded) {
            entry.visibleRectInCanvas = CGRectZero;
            if ([self editedFieldIsScrolledAway:entry]) {
                entry.wrapper.accessibilityElementsHidden = YES;
            } else if (entry.controlIsFirstResponder) {
                // Keep First Responder alive (never set hidden=YES on a First Responder!)
                entry.wrapper.hidden = NO;
                entry.wrapper.frame = CGRectZero;
                entry.wrapper.userInteractionEnabled = NO;
                entry.wrapper.accessibilityElementsHidden = YES;
            } else {
                entry.wrapper.hidden = YES;
                entry.wrapper.userInteractionEnabled = NO;
                entry.wrapper.accessibilityElementsHidden = YES;
            }
            [entry.wrapper applyOccluders:NULL count:0 origin:CGPointZero scale:scale];
        } else {
            CGFloat vx = round(visRect.origin.x * scale) / scale;
            CGFloat vy = round(visRect.origin.y * scale) / scale;
            CGFloat vw = round((visRect.origin.x + visRect.size.width) * scale) / scale - vx;
            CGFloat vh = round((visRect.origin.y + visRect.size.height) * scale) / scale - vy;
            CGRect snappedVis = CGRectMake(vx, vy, fmax(0.0, vw), fmax(0.0, vh));
            CGFloat fx = round(fieldRect.origin.x * scale) / scale;
            CGFloat fy = round(fieldRect.origin.y * scale) / scale;
            CGRect localField = CGRectMake(fx - vx, fy - vy, fieldRect.size.width, fieldRect.size.height);

            entry.visibleRectInCanvas = snappedVis;
            entry.wrapper.hidden = NO;
            entry.wrapper.accessibilityElementsHidden = NO;
            BKIOSHostedScrollView *hostSV = [self containingHostedScrollForRect:snappedVis zIndex:f->z_index];
            UIView *targetParent = hostSV ? (UIView *)hostSV : (UIView *)_textFieldHost;
            bk_mount_wrapper_in_container(entry.wrapper, targetParent, hostSV);
            CGRect targetFrame = hostSV ? [self convertRect:snappedVis toHostedScroll:hostSV] : snappedVis;
            if (!CGRectEqualToRect(entry.wrapper.frame, targetFrame)) {
                entry.wrapper.frame = targetFrame;
            }
            UIView *ctrl = entry.controlView;
            if (!CGRectEqualToRect(ctrl.frame, localField)) {
                ctrl.frame = localField;
            }
            const BkTextOccluder *fOccs = (occluders && f->occ_count > 0 && (size_t)f->occ_off + f->occ_count <= occCount)
                ? (occluders + f->occ_off) : NULL;
            [entry.wrapper applyOccluders:fOccs count:fOccs ? f->occ_count : 0u origin:snappedVis.origin scale:scale];
            entry.wrapper.bkTouchAbove = f->touch_above;
            // Last, when the field is in its place: UIKit gives the cursor back here to a field that lost it, and
            // scrolls to where the field is then.
            entry.wrapper.userInteractionEnabled = !wantDisabled;
        }

        if (wantMulti) {
            entry.textView.bkZ = f->z_index;
            entry.textView.bkVisibleRectInCanvas = entry.visibleRectInCanvas;
            entry.textView.bkOccluded = isOccluded;
        } else {
            entry.textField.bkZ = f->z_index;
            entry.textField.bkVisibleRectInCanvas = entry.visibleRectInCanvas;
            entry.textField.bkOccluded = isOccluded;
        }

        // Compute style hash so idle/scrolling frames do zero font/placeholder/trait reallocations
        uint64_t sh = 14695981039346656037ULL;
        uint32_t svals[16] = {
            f->flags & ~(BK_NTF_FORCE_TEXT | BK_NTF_OCCLUDED),
            (uint32_t)llroundf(f->font_size_pt * 16.0f), f->font_weight, f->text_align,
            f->keyboard_type, f->return_key_type, f->content_type, f->autocorrect,
            f->autocap, f->clear_mode,
            (uint32_t)llroundf(f->text_r * 255.0f) | ((uint32_t)llroundf(f->text_g * 255.0f) << 8) | ((uint32_t)llroundf(f->text_b * 255.0f) << 16) | ((uint32_t)llroundf(f->text_a * 255.0f) << 24),
            (uint32_t)llroundf(f->ph_r * 255.0f) | ((uint32_t)llroundf(f->ph_g * 255.0f) << 8) | ((uint32_t)llroundf(f->ph_b * 255.0f) << 16) | ((uint32_t)llroundf(f->ph_a * 255.0f) << 24),
            (uint32_t)llroundf(f->tint_r * 255.0f) | ((uint32_t)llroundf(f->tint_g * 255.0f) << 8) | ((uint32_t)llroundf(f->tint_b * 255.0f) << 16) | ((uint32_t)llroundf(f->tint_a * 255.0f) << 24),
            (uint32_t)phText.hash, (uint32_t)lblText.hash, wantMulti ? 1u : 0u
        };
        for (int k = 0; k < 16; k++) { sh = (sh ^ svals[k]) * 1099511628211ULL; }

        if (isNew || sh != entry.lastStyleHash) {
            entry.lastStyleHash = sh;
            CGFloat fsz = (f->font_size_pt > 4.0f) ? (CGFloat)f->font_size_pt : 17.0;
            UIFont *font = [UIFont systemFontOfSize:fsz weight:bk_uifont_weight(f->font_weight)];
            UIColor *txtCol = [UIColor colorWithRed:f->text_r green:f->text_g blue:f->text_b alpha:f->text_a];
            UIColor *phCol = [UIColor colorWithRed:f->ph_r green:f->ph_g blue:f->ph_b alpha:f->ph_a];
            UIColor *tintCol = [UIColor colorWithRed:f->tint_r green:f->tint_g blue:f->tint_b alpha:f->tint_a];
            UIUserInterfaceStyle uiStyle = isLight ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
            UIKeyboardAppearance kbApp = isLight ? UIKeyboardAppearanceLight : UIKeyboardAppearanceDark;
            UIKeyboardType kbType = bk_keyboard_type(f->keyboard_type);
            UIReturnKeyType retType = bk_return_key_type(f->return_key_type);
            UITextContentType ct = bk_content_type(f->content_type);
            UITextAutocorrectionType ac = bk_autocorrect_type(f->autocorrect);
            UITextAutocapitalizationType cap = bk_autocap_type(f->autocap);
            NSTextAlignment align = bk_text_align(f->text_align);
            NSString *a11yLbl = lblText.length > 0 ? lblText : (phText.length > 0 ? phText : nil);

            if (wantMulti) {
                BKIOSHostedTextView *tv = entry.textView;
                if (wantSecret) {
                    font = [UIFont monospacedSystemFontOfSize:fsz weight:bk_uifont_weight(f->font_weight)];
                    wantSecure = !((BKIOSSecretTextView *)tv).bkRevealed; // else what it shows couldn't be copied
                }
                BOOL traitsChanged = (tv.keyboardType != kbType || tv.returnKeyType != retType ||
                                      tv.keyboardAppearance != kbApp || tv.autocorrectionType != ac ||
                                      tv.autocapitalizationType != cap || tv.secureTextEntry != wantSecure);
                tv.font = font;
                tv.textColor = txtCol;
                tv.tintColor = tintCol;
                tv.textAlignment = align;
                tv.overrideUserInterfaceStyle = uiStyle;
                tv.keyboardAppearance = kbApp;
                tv.keyboardType = kbType;
                tv.returnKeyType = retType;
                tv.textContentType = ct;
                tv.autocorrectionType = codeMode ? UITextAutocorrectionTypeNo : ac;
                tv.autocapitalizationType = cap;
                tv.smartQuotesType = codeMode ? UITextSmartQuotesTypeNo : UITextSmartQuotesTypeDefault;
                tv.smartDashesType = codeMode ? UITextSmartDashesTypeNo : UITextSmartDashesTypeDefault;
                tv.smartInsertDeleteType = codeMode ? UITextSmartInsertDeleteTypeNo : UITextSmartInsertDeleteTypeDefault;
                tv.spellCheckingType = codeMode ? UITextSpellCheckingTypeNo : UITextSpellCheckingTypeDefault;
                if (tv.secureTextEntry != wantSecure) tv.secureTextEntry = wantSecure;
                tv.editable = !wantDisabled;
                tv.bkPlaceholderLabel.text = phText;
                tv.bkPlaceholderLabel.font = font;
                tv.bkPlaceholderLabel.textColor = phCol;
                tv.bkPlaceholderLabel.textAlignment = align;
                [tv bkUpdatePlaceholderVisibility];
                [tv setNeedsLayout];
                tv.accessibilityLabel = a11yLbl;
                if (traitsChanged && tv.isFirstResponder) [tv reloadInputViews];
            } else {
                BKIOSHostedTextField *tf = entry.textField;
                BOOL traitsChanged = (tf.keyboardType != kbType || tf.returnKeyType != retType ||
                                      tf.keyboardAppearance != kbApp || tf.autocorrectionType != ac ||
                                      tf.autocapitalizationType != cap || tf.secureTextEntry != wantSecure);
                entry.lastFontSizePt = (float)fsz;
                UITextFieldViewMode cm = bk_clear_mode(f->clear_mode);
                tf.font = font;
                tf.textColor = txtCol;
                tf.tintColor = tintCol;
                tf.textAlignment = align;
                tf.overrideUserInterfaceStyle = uiStyle;
                tf.keyboardAppearance = kbApp;
                tf.keyboardType = kbType;
                tf.returnKeyType = retType;
                tf.textContentType = ct;
                tf.autocorrectionType = ac;
                tf.autocapitalizationType = cap;
                tf.clearButtonMode = cm;
                if (tf.secureTextEntry != wantSecure) tf.secureTextEntry = wantSecure;
                tf.enabled = !wantDisabled;
                if (phText.length > 0) {
                    tf.attributedPlaceholder = [[NSAttributedString alloc] initWithString:phText attributes:@{
                        NSForegroundColorAttributeName: phCol,
                        NSFontAttributeName: font,
                    }];
                } else {
                    tf.attributedPlaceholder = nil;
                }
                tf.accessibilityLabel = a11yLbl;
                if (traitsChanged && tf.isFirstResponder) [tf reloadInputViews];
            }
        }

        entry.returnSends = returnSends;
        entry.alternateReturn = alternateReturn;
        entry.acceptsFiles = acceptsFiles;
        entry.codeMode = codeMode;
        entry.textField.bkEscapes = entry.textView.bkEscapes = (f->flags & BK_NTF_ESCAPES) != 0u;
        if (wantSecret && wantRevealed != entry.appReveals) {
            entry.appReveals = ((BKIOSSecretTextView *)entry.textView).bkRevealed = wantRevealed;
        }
        if (wantMulti) {
            BKIOSHostedTextView *tv = entry.textView;
            tv.bkLists = (f->flags & BK_NTF_LISTS) != 0u;
            tv.bkReturnSends = returnSends;
            tv.bkAlternateReturn = alternateReturn;
            tv.bkAcceptsFiles = acceptsFiles;
            tv.bkSubmitDelegate = (id<BKIOSHostedTextSubmitDelegate>)self;
            if (entry.pasteDelegate) {
                entry.pasteDelegate.handler = (id<BKIOSHostedPasteHandler>)self;
                entry.pasteDelegate.fieldId = f->field_id;
                if (tv.pasteDelegate != entry.pasteDelegate) tv.pasteDelegate = entry.pasteDelegate;
            }
        }
        // Revision-checked sync from Blood -> UIKit:
        // - Stale app frames (appRev != entry.nativeRev) are echoes of earlier keystrokes and NEVER overwrite newer typing.
        // - Genuine app changes built on the latest native edit (appRev == entry.nativeRev, e.g. uppercase, reject char, clear on submit) win immediately!
        // - Active IME marked text is never clobbered while focused.
        BOOL hasMarked = wantMulti ? (entry.textView.markedTextRange != nil) : (entry.textField.markedTextRange != nil);
        NSString *curNative = entry.currentText ?: @"";
        uint32_t appRev = f->edit_rev & BK_NTF_POLL_REV_MASK;
        BOOL isFocused = entry.controlIsFirstResponder;
        BOOL shouldWrite = bk_should_apply_app_text(isNew, forceText, hasMarked, isFocused,
                                                    appRev, entry.nativeRev, appText, curNative);
        // A forced write with revision zero can otherwise replace unread typing.
        if (shouldWrite && (entry.dirtyChanged || entry.dirtySubmitted) &&
            bk_ring_has_unread_field_rev(bk_slot_get(self.bkHandle), entry.fieldId, entry.nativeRev)) {
            shouldWrite = NO;
        }
        if (shouldWrite) {
            entry.suppressingEvents = YES;
            if (wantMulti) {
                if (![curNative isEqualToString:appText]) {
                    bk_set_uitextinput_preserving_caret(isFocused ? entry.textView : nil, curNative, appText, ^(NSString *t) {
                        entry.textView.text = t;
                    });
                }
                [entry.textView bkUpdatePlaceholderVisibility];
            } else {
                if (![curNative isEqualToString:appText]) {
                    bk_set_uitextinput_preserving_caret(isFocused ? entry.textField : nil, curNative, appText, ^(NSString *t) {
                        entry.textField.text = t;
                    });
                }
            }
            entry.lastEmittedText = appText;
            entry.lastNativeText = appText;
            entry.dirtyChanged = NO;
            entry.suppressingEvents = NO;
        } else {
            entry.lastEmittedText = appText;
            if (entry.nativeRev != 0u && appRev != entry.nativeRev && entry.dirtyChanged) {
                [self requestDisplayLinkWake:YES];
            }
        }

        if (wantMulti) {
            if (!entry.marks) entry.marks = [[BKTextMarks alloc] init];
            // A text view for dots has no `textLayoutManager`, and nothing to mark
            UIColor *ink = [UIColor colorWithRed:f->tint_r green:f->tint_g blue:f->tint_b alpha:f->tint_a];
            if ([entry.marks showWords:bk_mark_words(strings, stringsLen, f->marks_off, f->marks_len) color:ink
                                    in:entry.isSecret ? nil : entry.textView.textLayoutManager]) [entry.textView setNeedsDisplay];
        }

        // Apply deferred programmatic focus requested before this field mounted (or before its sheet entered a window!)
        uint32_t pendId = _pendingFocusFieldId ?: (_masterCanvas ? _masterCanvas.pendingFocusFieldId : 0u);
        if (pendId != 0u && pendId == f->field_id && !wantDisabled && !entry.occluded) {
            if (self.window != nil) {
                _pendingFocusFieldId = 0u;
                if (_masterCanvas && _masterCanvas.pendingFocusFieldId == pendId) {
                    _masterCanvas.pendingFocusFieldId = 0u;
                }
                if (!entry.controlIsFirstResponder) {
                    UIView *ctrl = entry.controlView;
                    bk_after_frame(^{
                        if (ctrl.window && !ctrl.isFirstResponder) {
                            [ctrl becomeFirstResponder];
                        }
                    });
                }
            }
            // If self.window == nil (e.g. sheet frame 0 before presentViewController: runs),
            // keep pendId alive so didMoveToWindow focuses it the instant the sheet enters the window!
        }
    }

    // Prune unemitted fields (unfocused removed immediately -> zero stale recycled-row text; focused kept alive at CGRectZero)
    if (bk_reconcile_dict(_hostedTextFields, seen, ^BOOL(id key, id value) {
        (void)key;
        BKIOSHostedTextEntry *e = (BKIOSHostedTextEntry *)value;
        if (e.controlIsFirstResponder) {
            e.occluded = YES;
            e.visibleRectInCanvas = CGRectZero;
            e.wrapper.hidden = NO;
            e.wrapper.frame = CGRectZero;
            e.wrapper.userInteractionEnabled = NO;
            e.wrapper.accessibilityElementsHidden = YES;
            if (e.isMultiline) { e.textView.bkOccluded = YES; e.textView.bkVisibleRectInCanvas = CGRectZero; }
            else { e.textField.bkOccluded = YES; e.textField.bkVisibleRectInCanvas = CGRectZero; }
            return NO;
        }
        [e.wrapper removeFromSuperview];
        return YES;
    })) axChanged = YES;

    if (axChanged) {
        _axDirty = YES;
        _axCache = nil;
    }

    [CATransaction commit];
}

- (uint32_t)pollNativeTextField:(uint32_t)fieldId outFlags:(uint32_t *)outFlags outBuf:(uint8_t *)outBuf cap:(size_t)cap {
    BKIOSHostedTextEntry *entry = _hostedTextFields[@(fieldId)];
    if (!entry) {
        if (outFlags) *outFlags = 0u;
        return 0u;
    }
    if ((entry.dirtyChanged || entry.dirtySubmitted) &&
        bk_ring_has_unread_field_rev(bk_slot_get(self.bkHandle), fieldId, entry.nativeRev)) {
        if (outFlags) *outFlags = entry.controlIsFirstResponder ? 4u : 0u;
        return 0u;
    }
    uint32_t fl = 0u;
    if (entry.dirtyChanged) fl |= 1u;
    if (entry.dirtySubmitted) fl |= 2u;
    if (entry.controlIsFirstResponder) fl |= 4u;
    fl |= ((entry.nativeRev & BK_NTF_POLL_REV_MASK) << BK_NTF_POLL_REV_SHIFT);
    if (outFlags) *outFlags = fl;

    // Fast path: nothing changed since last poll -> consume submit flag and return 0 with zero UTF-8 allocation!
    if (!entry.dirtyChanged) {
        if (entry.dirtySubmitted) [self requestDisplayLinkWake:YES];
        entry.dirtySubmitted = NO;
        return 0u;
    }

    NSString *txt = entry.currentText;
    NSData *utf8 = [txt dataUsingEncoding:NSUTF8StringEncoding];
    uint32_t fullLen = (uint32_t)utf8.length;
    // Empty text change -> consume immediately even when cap == 0
    if (fullLen == 0u) {
        entry.dirtyChanged = NO;
        entry.dirtySubmitted = NO;
        [self requestDisplayLinkWake:YES]; // as in pollNativeControl:
        return 0u;
    }
    // Caller probed with cap == 0 or undersized buffer: return exact fullLen without losing dirtyChanged!
    if (!outBuf || cap < (size_t)fullLen) {
        return fullLen;
    }
    memcpy(outBuf, utf8.bytes, fullLen);
    entry.dirtyChanged = NO;
    entry.dirtySubmitted = NO;
    [self requestDisplayLinkWake:YES];
    return fullLen;
}

- (void)setNativeTextFocus:(uint32_t)fieldId focused:(BOOL)focused {
    BKIOSCanvasView *master = _masterCanvas ?: self;
    if (focused) {
        if (fieldId == 0) return;
        BKIOSHostedTextEntry *entry = _hostedTextFields[@(fieldId)];
        if (entry && !entry.occluded && self.window != nil) {
            _pendingFocusFieldId = 0;
            master.pendingFocusFieldId = 0;
            if (!entry.controlIsFirstResponder) {
                UIView *ctrl = entry.controlView;
                bk_after_frame(^{
                    if (ctrl.window && !ctrl.isFirstResponder) {
                        [ctrl becomeFirstResponder];
                    }
                });
            }
        } else {
            // Wait for field creation and/or sheet/page window attachment (works across surfaces!)
            _pendingFocusFieldId = fieldId;
            master.pendingFocusFieldId = fieldId;
        }
    } else {
        if (fieldId == 0 || _pendingFocusFieldId == fieldId) {
            _pendingFocusFieldId = 0;
        }
        if (fieldId == 0 || master.pendingFocusFieldId == fieldId) {
            master.pendingFocusFieldId = 0;
        }
        if (fieldId == 0) {
            // The field may be on any page, in the navigation bar, or in a sheet, which on the Mac has a window of its own
            [master.window endEditing:YES];
            for (BKIOSCanvasView *sub in master->_subSurfaces.allValues) [sub.window endEditing:YES];
        } else {
            BKIOSHostedTextEntry *entry = _hostedTextFields[@(fieldId)];
            if (entry && entry.controlIsFirstResponder) {
                [entry.controlView resignFirstResponder];
            }
        }
    }
    [self requestDisplayLinkWake:YES];
}

/// The field's entry on this page, or from the window on any of its pages, its sheet and its cover.
- (BKIOSHostedTextEntry *)hostedText:(uint32_t)fieldId on:(BKIOSCanvasView **)owner {
    BKIOSHostedTextEntry *entry = _hostedTextFields[@(fieldId)];
    if (entry) { *owner = self; return entry; }
    if (_isSubSurface) return nil;
    for (BKIOSCanvasView *page in _subSurfaces.allValues)
        if ((entry = [page hostedText:fieldId on:owner])) return entry;
    return nil;
}

- (uint32_t)nativeTextCaret:(uint32_t)fieldId {
    BKIOSCanvasView *owner = nil;
    return [self hostedText:fieldId on:&owner].caretMark;
}

/// See bk_native_text_replace.
- (BOOL)replaceNativeText:(uint32_t)fieldId from:(uint64_t)from to:(uint64_t)to with:(NSString *)text {
    BKIOSCanvasView *owner = nil;
    BKIOSHostedTextEntry *entry = [self hostedText:fieldId on:&owner];
    UIView<UITextInput> *input = (UIView<UITextInput> *)entry.controlView;
    NSRange r;
    if (!input || (entry.isMultiline ? !entry.textView.editable : !entry.textField.enabled) || input.markedTextRange ||
        !bk_typed_range(entry.currentText, from, to, &r)) return NO;
    UITextPosition *start = [input positionFromPosition:input.beginningOfDocument offset:(NSInteger)r.location];
    UITextPosition *end = start ? [input positionFromPosition:start offset:(NSInteger)r.length] : nil;
    UITextRange *at = end ? [input textRangeFromPosition:start toPosition:end] : nil;
    if (!at) return NO;
    // One event, once the caret is in its place. UIKit doesn't tell of every edit that comes from the app.
    entry.suppressingEvents = YES;
    [input replaceRange:at withText:text];
    UITextPosition *caret = [input positionFromPosition:input.beginningOfDocument offset:(NSInteger)(r.location + text.length)];
    if (caret) input.selectedTextRange = [input textRangeFromPosition:caret toPosition:caret];
    entry.suppressingEvents = NO;
    if (entry.isMultiline) [owner textViewDidChange:entry.textView];
    else [owner bkEmitHostedTextChanged:entry];
    return YES;
}

- (BOOL)isNativeTextFocused:(uint32_t)fieldId {
    if (fieldId == 0) return [self hasFocusedHostedTextInput];
    BKIOSHostedTextEntry *entry = _hostedTextFields[@(fieldId)];
    if (entry.controlIsFirstResponder) return YES;
    if (!_isSubSurface) {
        for (BKIOSCanvasView *page in _subSurfaces.allValues)
            if ([page isNativeTextFocused:fieldId]) return YES;
    }
    return NO;
}
