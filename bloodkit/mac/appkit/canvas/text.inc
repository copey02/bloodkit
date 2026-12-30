// ----------------------------------------------------------------------------
// Hosted Native macOS NSSearchField / NSTextField (bk_native_text_*)
// ----------------------------------------------------------------------------

- (BKMacHostedTextEntry *)findTextEntryForObject:(id)obj {
    for (BKMacHostedTextEntry *e in _hostedTexts.allValues) {
        if (e.field == obj || e.textView == obj) return e;
    }
    return nil;
}

- (BOOL)pushTextFieldEvent:(uint32_t)kind entry:(BKMacHostedTextEntry *)entry b:(uint32_t)b {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || !entry) return NO;
    double ts = CACurrentMediaTime();
    BkEvent ev = {0};
    ev.kind = kind;
    ev.a = entry.fieldId;
    ev.b = b;
    ev.c = entry.nativeRev;
    ev.d = self.bkSurfaceId;
    if (kind != BK_EV_NATIVE_TEXT_FOCUSED) ev.mods = entry.caretMark;
    ev.timestamp_s = ts;
    if (!bk_ring_set_field_text(slot, &ev, entry.liveText)) return NO;
    bk_slot_push_event(slot, ev);

    BkEvent wk = {0};
    wk.kind = BK_EV_WAKE;
    wk.a = entry.fieldId;
    wk.d = self.bkSurfaceId;
    wk.timestamp_s = ts;
    bk_slot_push_event(slot, wk);
    [self requestDisplayLinkWake:YES];
    return YES;
}

- (void)controlTextDidBeginEditing:(NSNotification *)obj {
    BKMacHostedTextEntry *e = [self findTextEntryForObject:obj.object];
    if (!e) return;
    if (!e.isFocused) {
        e.isFocused = YES;
        [self pushTextFieldEvent:BK_EV_NATIVE_TEXT_FOCUSED entry:e b:1u];
    }
}

- (void)controlTextDidEndEditing:(NSNotification *)obj {
    BKMacHostedTextEntry *e = [self findTextEntryForObject:obj.object];
    if (!e) return;
    if (e.isFocused) {
        e.isFocused = NO;
        [self pushTextFieldEvent:BK_EV_NATIVE_TEXT_FOCUSED entry:e b:0u];
    }
}

- (void)controlTextDidChange:(NSNotification *)obj {
    BKMacHostedTextEntry *e = [self findTextEntryForObject:obj.object];
    if (!e || e.suppressing) return;
    NSString *cur = [e.currentText copy];
    e.liveText = cur;
    e.lastNativeText = cur;
    e.nativeRev = bk_next_text_rev();
    e.dirtyChanged = YES;
    _lastTextBytes = nil;
    [self pushTextFieldEvent:BK_EV_NATIVE_TEXT_CHANGED entry:e b:0u];
}

- (void)textDidBeginEditing:(NSNotification *)obj { [self controlTextDidBeginEditing:obj]; }
- (void)textDidEndEditing:(NSNotification *)obj { [self controlTextDidEndEditing:obj]; }
- (void)textDidChange:(NSNotification *)obj { [self controlTextDidChange:obj]; }

- (void)onHostedSearchFieldAction:(NSSearchField *)sender {
    BKMacHostedTextEntry *e = [self findTextEntryForObject:sender];
    if (!e || e.suppressing) return;
    NSString *cur = sender.stringValue ?: @"";
    if (![cur isEqualToString:(e.liveText ?: @"")]) {
        e.liveText = cur;
        e.lastNativeText = cur;
        e.nativeRev = bk_next_text_rev();
        e.dirtyChanged = YES;
        _lastTextBytes = nil;
        [self pushTextFieldEvent:BK_EV_NATIVE_TEXT_CHANGED entry:e b:0u];
    }
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)commandSelector {
    BKMacHostedTextEntry *e = [self findTextEntryForObject:control];
    if (!e) return NO;
    // While an input method has marked text, Return confirms the candidate instead of submitting.
    if ([textView isKindOfClass:[NSTextView class]] && textView.hasMarkedText) return NO;
    if (commandSelector == @selector(insertNewline:)) {
        e.liveText = e.field.stringValue ?: @"";
        if (e.nativeRev == 0u) e.nativeRev = bk_next_text_rev();
        // Consume Return even on failure so the default button cannot save stale text.
        if (![self pushTextFieldEvent:BK_EV_NATIVE_TEXT_SUBMITTED entry:e b:1u]) return YES;
        e.dirtySubmitted = YES;
        if (_inSheet) {
            BKCanvasView *master = _masterCanvas;
            BKMacHostedSheet *sheet = master ? master->_sheet : nil;
            if (sheet.subCanvas == self && !sheet.confirm.hidden) [sheet.confirm performClick:nil];
        } else [self.window makeFirstResponder:e.field]; // as in AppKit all of the text is selected then, and the typing is done
        return YES;
    }
    if (commandSelector == @selector(cancelOperation:)) {
        // Goes on to the sheet's window or the popover, and leaves the keyboard in the field
        if (_inSheet || _isSubSurface) return NO;
        if (e.escapes) { [self pushImeCmd:BK_IME_CMD_ESCAPE fromField:YES]; return YES; }
        // A field keeps its text and the keyboard, as everywhere on the Mac. It must not take the page away under the user either
        if (!e.isSearch) return YES;
        // SwiftUI macOS search field clears query on Escape AND drops focus!
        if ((e.field.stringValue && e.field.stringValue.length > 0) || (e.liveText && e.liveText.length > 0)) {
            e.suppressing = YES;
            e.field.stringValue = @"";
            if (textView) textView.string = @"";
            bk_forget_typing(textView);
            e.suppressing = NO;
            e.liveText = @"";
            e.lastNativeText = @"";
            e.nativeRev = bk_next_text_rev();
            e.dirtyChanged = YES;
            _lastTextBytes = nil;
            [self pushTextFieldEvent:BK_EV_NATIVE_TEXT_CHANGED entry:e b:0u];
        }
        if (self.window) [self.window makeFirstResponder:self];
        return YES;
    }
    return NO;
}

/// The key that a list over the text area takes instead, or 0. Shift and Option keep Return for the text.
static uint32_t bk_list_key(SEL selector) {
    if (selector == @selector(moveUp:)) return BK_IME_CMD_UP;
    if (selector == @selector(moveDown:)) return BK_IME_CMD_DOWN;
    if (selector == @selector(insertTab:)) return BK_IME_CMD_TAB;
    if (selector == @selector(cancelOperation:)) return BK_IME_CMD_ESCAPE;
    if (selector != @selector(insertNewline:)) return 0u;
    return (NSApp.currentEvent.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagOption)) ? 0u : BK_IME_CMD_NEWLINE;
}

- (void)pushListKey:(uint32_t)key entry:(BKMacHostedTextEntry *)e {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    BkEvent ev = { .kind = BK_EV_IME_COMMAND, .a = key, .b = 2u, .c = e.fieldId, .d = self.bkSurfaceId };
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}

// Multiline text areas: Return submits when return-sends is on, Shift+Return inserts a newline,
// and Option+Return sends an alternate submit. Marked IME text owns the key first.
- (BOOL)textView:(NSTextView *)textView doCommandBySelector:(SEL)commandSelector {
    if (![textView isKindOfClass:[BKMacHostedTextView class]]) return NO;
    BKMacHostedTextView *tv = (BKMacHostedTextView *)textView;
    if (tv.hasMarkedText) return NO;
    BKMacHostedTextEntry *e = [self findTextEntryForObject:textView];
    if (!e || !e.textView) return NO;
    uint32_t listKey = e.lists ? bk_list_key(commandSelector) : 0u;
    if (listKey) { [self pushListKey:listKey entry:e]; return YES; }
    if (commandSelector == @selector(cancelOperation:) && e.escapes && !e.textView.enclosingScrollView.findBarVisible) {
        if (_inSheet || _isSubSurface) [e.textView.nextResponder tryToPerform:commandSelector with:textView];
        else [self pushImeCmd:BK_IME_CMD_ESCAPE fromField:YES];
        return YES;
    }
    BOOL isReturn = commandSelector == @selector(insertNewline:);
    BOOL isAltReturn = commandSelector == @selector(insertNewlineIgnoringFieldEditor:);
    if (!isReturn && !isAltReturn) return NO;
    if (!tv.bkReturnSends) return NO;
    NSEventModifierFlags mods = NSApp.currentEvent ? NSApp.currentEvent.modifierFlags : 0;
    if ((mods & NSEventModifierFlagShift) != 0 && !isAltReturn) return NO;
    BOOL wantAlt = isAltReturn || (mods & NSEventModifierFlagOption) != 0;
    if (wantAlt && !tv.bkAlternateReturn) return NO;
    e.liveText = tv.string ?: @"";
    if (e.nativeRev == 0u) e.nativeRev = bk_next_text_rev();
    uint32_t b = wantAlt ? BK_EVTEXT_FLAG_ALTERNATE : 1u;
    if (![self pushTextFieldEvent:BK_EV_NATIVE_TEXT_SUBMITTED entry:e b:b]) return YES;
    e.dirtySubmitted = YES;
    return YES;
}

- (void)syncNativeTextFields:(const BkNativeTextField *)fields count:(size_t)fieldCount
                   occluders:(const BkTextOccluder *)occluders occluderCount:(size_t)occCount
                     strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    if (!self.textHost) return;
    if (!NSEqualRects(self.textHost.frame, self.bounds)) {
        self.textHost.frame = self.bounds;
    }
    size_t fldBytes = fieldCount * sizeof(BkNativeTextField);
    size_t occBytes = occCount * sizeof(BkTextOccluder);
    if (bk_bytes_match_data(_lastTextBytes, fields, fldBytes) &&
        bk_bytes_match_data(_lastTextOccBytes, occluders, occBytes) &&
        bk_bytes_match_data(_lastTextStrBytes, strings, stringsLen)) {
        return;
    }
    _lastTextBytes = bk_copy_bytes_data(fields, fldBytes);
    _lastTextOccBytes = bk_copy_bytes_data(occluders, occBytes);
    _lastTextStrBytes = bk_copy_bytes_data(strings, stringsLen);

    for (BKMacHostedTextEntry *e in _hostedTexts.allValues) {
        e.usedThisFrame = NO;
    }

    [self beginSyncTransaction];
    _hostedMovedAt = CACurrentMediaTime();

    for (size_t i = 0; i < fieldCount; i++) {
        const BkNativeTextField *f = &fields[i];
        NSNumber *key = @(f->field_id);
        BOOL isSearch = ((f->flags & BK_NTF_SEARCH) != 0u) || (f->return_key_type == 1u);
        BOOL isPlain = (f->flags & BK_NTF_PLAIN) != 0u;
        uint32_t kind = (f->flags & (BK_NTF_MULTILINE | BK_NTF_SECURE)) | (isSearch ? BK_NTF_SEARCH : 0u);
        BKMacHostedTextEntry *entry = _hostedTexts[key];
        NSString *txtStr = (f->text_len > 0 && strings && (size_t)f->text_off + (size_t)f->text_len <= stringsLen)
            ? [[NSString alloc] initWithBytes:strings + f->text_off length:f->text_len encoding:NSUTF8StringEncoding]
            : @"";
        NSString *phStr = (f->ph_len > 0 && strings && (size_t)f->ph_off + (size_t)f->ph_len <= stringsLen)
            ? [[NSString alloc] initWithBytes:strings + f->ph_off length:f->ph_len encoding:NSUTF8StringEncoding]
            : @"";

        // "Show password" turns a secure field into a plain one: another AppKit class, the same text, focus and selection.
        BKMacHostedTextEntry *old = nil;
        NSString *startStr = txtStr;
        BOOL refocus = NO;
        NSRange oldSel = NSMakeRange(0, 0);
        if (entry && entry.kind != kind) {
            old = entry;
            entry = nil;
            NSText *editor = bk_editor_of(old.keyView);
            refocus = editor && self.window.firstResponder == editor;
            if (refocus) oldSel = editor.selectedRange;
            startStr = [old.currentText copy];
            [self dropTextEntry:old];
        }

        BOOL isNew = NO;
        if (!entry) {
            isNew = !old;
            entry = [[BKMacHostedTextEntry alloc] init];
            entry.fieldId = f->field_id;
            entry.isSearch = isSearch;
            entry.kind = kind;
            entry.nativeRev = old.nativeRev;
            entry.dirtyChanged = old.dirtyChanged;
            entry.liveText = startStr;
            entry.lastEmittedText = startStr;
            entry.lastNativeText = startStr;
            entry.lastRect = CGRectZero;
            entry.lastClip = CGRectZero;

            BKMacHostedClipContainer *clip = [[BKMacHostedClipContainer alloc] initWithFrame:NSMakeRect(f->x, f->y, fmaxf(20.0f, f->w), fmaxf(20.0f, f->h))];
            clip.wantsLayer = YES;
            clip.bkZIndex = f->z_index;
            entry.clipView = clip;

            __weak typeof(self) weakSelf = self;
            __weak BKMacHostedTextEntry *weakEntry = entry;
            void (^onFocus)(void) = ^{
                BKCanvasView *s = weakSelf;
                BKMacHostedTextEntry *e = weakEntry;
                if (!s || !e) return;
                if (!e.isFocused) {
                    e.isFocused = YES;
                    [s pushTextFieldEvent:BK_EV_NATIVE_TEXT_FOCUSED entry:e b:1u];
                }
                [s revealEntry:e];
            };

            NSRect box = NSMakeRect(0, 0, fmaxf(20.0f, f->w), fmaxf(20.0f, f->h));
            NSTextField *tf = nil;
            if ((f->flags & BK_NTF_MULTILINE) != 0u) {
                BKMacHostedTextView *tv;
                NSScrollView *sv;
                if ((f->flags & BK_NTF_SECURE) != 0u) {
                    BKMacSecretTextView *secret = [BKMacSecretTextView bkSecretViewWithFrame:box];
                    entry.appReveals = secret.bkRevealed = (f->flags & BK_NTF_REVEALED) != 0u;
                    sv = [[BKMacSecretScrollView alloc] initWithFrame:box textView:secret];
                    tv = secret;
                } else {
                    tv = [[BKMacHostedTextView alloc] initWithFrame:box];
                    sv = [[BKMacTextAreaScrollView alloc] initWithFrame:box];
                    sv.documentView = tv;
                }
                sv.hasVerticalScroller = YES;
                sv.autohidesScrollers = YES;
                tv.bkOnFocus = onFocus;
                tv.verticallyResizable = YES;
                tv.autoresizingMask = NSViewWidthSizable;
                tv.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
                tv.richText = NO;
                tv.allowsUndo = YES;
                entry.typing = [[NSUndoManager alloc] init];
                tv.font = [NSFont systemFontOfSize:f->font_size_pt];
                tv.delegate = self;
                tv.string = startStr;
                entry.textView = tv;
                entry.view = sv;
            } else if ((f->flags & BK_NTF_SECURE) != 0u) {
                BKMacHostedSecureField *pf = [[BKMacHostedSecureField alloc] initWithFrame:box];
                pf.bkOnFocus = onFocus;
                tf = pf;
            } else if (isSearch) {
                BKMacHostedSearchField *sf = [[BKMacHostedSearchField alloc] initWithFrame:box];
                sf.sendsWholeSearchString = NO;
                sf.sendsSearchStringImmediately = YES;
                sf.target = self;
                sf.action = @selector(onHostedSearchFieldAction:);
                sf.bkOnFocus = onFocus;
                tf = sf;
            } else {
                BKMacHostedTextField *htf = [[BKMacHostedTextField alloc] initWithFrame:box];
                htf.bezeled = YES;
                htf.bezelStyle = NSTextFieldRoundedBezel;
                htf.drawsBackground = YES;
                htf.bkOnFocus = onFocus;
                tf = htf;
            }
            if (isPlain) {
                tf.bezeled = NO;
                tf.drawsBackground = NO;
                tf.focusRingType = NSFocusRingTypeExterior; // it has no frame of its own that would say where the keyboard is
                tf.usesSingleLineMode = YES;
                tf.cell.scrollable = YES;
            }
            if (tf) entry.view = tf;
            entry.view.wantsLayer = YES;
            tf.delegate = self;
            tf.stringValue = startStr;
            tf.placeholderString = phStr;
            entry.lastPlaceholder = phStr;
            entry.field = tf;
            [clip addSubview:entry.view];
            [self.textHost addSubview:clip];
            _hostedTexts[key] = entry;
        }
        entry.usedThisFrame = YES;

        entry.escapes = (f->flags & BK_NTF_ESCAPES) != 0u;
        entry.lists = (f->flags & BK_NTF_LISTS) != 0u;
        BOOL codeMode = (f->flags & BK_NTF_CODE) != 0u;
        BOOL prose = !codeMode;
        BOOL findBar = (f->flags & BK_NTF_FIND_BAR) != 0u;
        BOOL returnSends = (f->flags & BK_NTF_RETURN_SENDS) != 0u;
        BOOL alternateReturn = (f->flags & BK_NTF_ALTERNATE_RETURN) != 0u;
        BOOL acceptsFiles = (f->flags & BK_NTF_ACCEPTS_FILES) != 0u;
        BOOL flagPlain = (f->flags & BK_NTF_PLAIN) != 0u;
        BOOL flagSpell = (f->flags & BK_NTF_SPELL) != 0u || prose;
        CGFloat ptsz = (f->font_size_pt > 4.0f) ? (CGFloat)f->font_size_pt : 13.0;
        NSColor *txtCol = [NSColor colorWithSRGBRed:f->text_r green:f->text_g blue:f->text_b alpha:f->text_a];
        NSColor *inkCol = [NSColor colorWithSRGBRed:f->tint_r green:f->tint_g blue:f->tint_b alpha:f->tint_a];
        if (entry.textView) {
            BKMacHostedTextView *tv = (BKMacHostedTextView *)entry.textView;
            tv.bkReturnSends = returnSends;
            tv.bkAlternateReturn = alternateReturn;
            tv.bkAcceptsFiles = acceptsFiles;
            tv.usesFindBar = findBar;
            tv.incrementalSearchingEnabled = findBar;
            tv.automaticQuoteSubstitutionEnabled = prose;
            tv.automaticDashSubstitutionEnabled = prose;
            tv.automaticTextReplacementEnabled = prose;
            tv.automaticSpellingCorrectionEnabled = prose;
            tv.smartInsertDeleteEnabled = prose;
            tv.continuousSpellCheckingEnabled = flagSpell && !codeMode;
            if ([tv isKindOfClass:[BKMacSecretTextView class]]) {
                tv.font = [NSFont monospacedSystemFontOfSize:ptsz weight:NSFontWeightRegular];
                BOOL reveals = (f->flags & BK_NTF_REVEALED) != 0u;
                if (reveals != entry.appReveals) entry.appReveals = ((BKMacSecretTextView *)tv).bkRevealed = reveals;
            } else {
                tv.font = [NSFont systemFontOfSize:ptsz];
            }
            if (f->text_a > 0.001f) tv.textColor = txtCol;
            if (f->tint_a > 0.001f) tv.insertionPointColor = inkCol;
            tv.drawsBackground = !flagPlain;
            ((NSScrollView *)entry.view).drawsBackground = !flagPlain;
        } else if (entry.field) {
            entry.field.font = [NSFont systemFontOfSize:ptsz];
            if (f->text_a > 0.001f) entry.field.textColor = txtCol;
        }

        BOOL occluded = (f->flags & BK_NTF_OCCLUDED) != 0u;
        // Only scrolled out of sight, not covered: clip it away instead, because Tab skips hidden views.
        CGRect fieldRect = CGRectMake(f->x, f->y, f->w, f->h);
        CGRect fieldClip = CGRectMake(f->clip_x, f->clip_y, f->clip_w, f->clip_h);
        entry.scrollOwner = (f->flags & BK_NTF_DOCKED) ? nil : [self scrollOwnerForRect:fieldRect clip:fieldClip occluded:occluded];
        BOOL scrolledAway = occluded && entry.scrollOwner && !CGRectIntersectsRect(entry.scrollOwner.scrollView.frame, fieldRect);
        if (entry.clipView.hidden != (occluded && !scrolledAway)) entry.clipView.hidden = occluded && !scrolledAway;

        if (!occluded && f->occ_count > 0 && occluders && (size_t)f->occ_off + (size_t)f->occ_count <= occCount) {
            NSMutableArray<NSValue *> *arr = [NSMutableArray arrayWithCapacity:f->occ_count];
            for (uint32_t oi = 0; oi < f->occ_count; oi++) {
                const BkTextOccluder *o = &occluders[f->occ_off + oi];
                [arr addObject:[NSValue valueWithRect:NSMakeRect(o->x, o->y, o->w, o->radius_pt < 0.0f ? o->h * 0.5f : o->h)]];
            }
            entry.clipView.bkOccluders = arr;
        } else if (entry.clipView.bkOccluders.count > 0) {
            entry.clipView.bkOccluders = nil;
        }

        CGRect rawRect = CGRectMake(f->x, f->y, fmaxf(20.0f, f->w), fmaxf(20.0f, f->h));
        CGRect rawClip = (f->clip_w > 0.5f && f->clip_h > 0.5f)
            ? CGRectMake(f->clip_x, f->clip_y, f->clip_w, f->clip_h)
            : (scrolledAway ? CGRectMake(f->x, f->y, 0.0, 0.0) : rawRect);
        CGRect rect = [self backingAlignedRect:rawRect options:NSAlignAllEdgesNearest];
        CGRect clipR = [self backingAlignedRect:[self clipBelowSettingsTitleBar:rawClip] options:NSAlignAllEdgesNearest];
        if (!CGRectEqualToRect(entry.lastRect, rect) || !CGRectEqualToRect(entry.lastClip, clipR)) {
            entry.clipView.frame = clipR;
            entry.clipView.clipsToBounds = !CGRectContainsRect(clipR, rect); // a whole field keeps its focus ring
            entry.view.frame = NSMakeRect(rect.origin.x - clipR.origin.x, rect.origin.y - clipR.origin.y, rect.size.width, rect.size.height);
            entry.lastRect = rect;
            entry.lastClip = clipR;
        }
        BOOL cuts = !occluded && f->occ_count > 0 && occluders && (size_t)f->occ_off + (size_t)f->occ_count <= occCount;
        [entry.clipView bkCutOut:(cuts ? occluders + f->occ_off : NULL) count:(cuts ? f->occ_count : 0u) origin:clipR.origin];

        if (@available(macOS 26.0, *)) {
            NSControlSize cs = (f->flags & BK_NTF_SMALL) ? NSControlSizeSmall : (rect.size.height >= 32.0) ? NSControlSizeExtraLarge : NSControlSizeRegular;
            if (entry.field && entry.field.controlSize != cs) entry.field.controlSize = cs;
        }

        BOOL isLight = (f->flags & BK_NTF_LIGHT_MODE) != 0u;
        NSAppearance *app = [NSAppearance appearanceNamed:(isLight ? NSAppearanceNameAqua : NSAppearanceNameDarkAqua)];
        if (entry.view.appearance != app) entry.view.appearance = app;

        BOOL disabled = (f->flags & BK_NTF_DISABLED) != 0u;
        if (entry.field && entry.field.enabled == disabled) entry.field.enabled = !disabled;
        if (entry.textView && entry.textView.editable == disabled) entry.textView.editable = !disabled;
        NSTextAlignment align = f->text_align == 2u ? NSTextAlignmentRight : (f->text_align == 1u ? NSTextAlignmentCenter : NSTextAlignmentNatural);
        if (entry.field && entry.field.alignment != align) entry.field.alignment = align;
        if (f->label_len > 0 && strings && (size_t)f->label_off + (size_t)f->label_len <= stringsLen) {
            NSString *lbl = [[NSString alloc] initWithBytes:strings + f->label_off length:f->label_len encoding:NSUTF8StringEncoding];
            if (![entry.keyView.accessibilityLabel isEqualToString:lbl]) entry.keyView.accessibilityLabel = lbl;
        }
        if (![entry.lastPlaceholder isEqualToString:phStr]) {
            entry.field.placeholderString = phStr;
            entry.lastPlaceholder = phStr;
        }

        // Revision-checked sync from Blood -> AppKit: stale app echoes never overwrite newer typing,
        // while genuine app changes built on the latest native edit (uppercase, reject char, clear on submit) win!
        // AppKit says "begin editing" once more for a field that is left while an input method composes in it.
        NSText *fe = bk_editor_of(entry.keyView);
        BOOL hasKeys = fe && self.window.firstResponder == fe;
        if (entry.textView) entry.isFocused = hasKeys;
        else if (entry.isFocused && !hasKeys) [self controlTextDidEndEditing:[NSNotification notificationWithName:NSControlTextDidEndEditingNotification object:entry.field]];
        BOOL hasMarked = ([fe isKindOfClass:[NSTextView class]] && [(NSTextView *)fe hasMarkedText]);
        BOOL forceText = (f->flags & BK_NTF_FORCE_TEXT) != 0u;
        uint32_t appRev = f->edit_rev & BK_NTF_POLL_REV_MASK;
        NSString *curNative = (entry.isFocused && fe && fe.string) ? fe.string : entry.currentText;
        BOOL shouldWrite = bk_should_apply_app_text(isNew, forceText, hasMarked, entry.isFocused,
                                                    appRev, entry.nativeRev, txtStr, curNative);
        // A forced write with revision zero can otherwise replace unread typing.
        if (shouldWrite && (entry.dirtyChanged || entry.dirtySubmitted) &&
            bk_ring_has_unread_field_rev(bk_slot_get(self.bkHandle), entry.fieldId, entry.nativeRev)) {
            shouldWrite = NO;
            _lastTextBytes = nil;
        }
        if (shouldWrite) {
            entry.suppressing = YES;
            bk_set_mac_field_preserving_caret(entry.field, (entry.isFocused || entry.textView) ? fe : nil, txtStr);
            entry.liveText = txtStr;
            entry.lastEmittedText = txtStr;
            entry.lastNativeText = txtStr;
            entry.dirtyChanged = NO;
            entry.suppressing = NO;
            // The steps belong to the old text: Undo would put them into another record's.
            [entry.typing removeAllActions];
            if (entry.isFocused) bk_forget_typing(fe);
        } else {
            entry.lastEmittedText = txtStr;
            if (entry.nativeRev != 0u && appRev != entry.nativeRev && entry.dirtyChanged) {
                [self requestDisplayLinkWake:YES];
            }
        }
        if (entry.textView) {
            if (!entry.marks) entry.marks = [[BKTextMarks alloc] init];
            // A text view for dots has no `textLayoutManager`, and nothing to mark
            if ([entry.marks showWords:bk_mark_words(strings, stringsLen, f->marks_off, f->marks_len) color:inkCol
                                    in:entry.textView.textLayoutManager]) entry.textView.needsDisplay = YES;
        }
        if (refocus) [self giveKeysBackTo:entry.keyView selection:oldSel];
    }

    NSMutableArray<NSNumber *> *toRemove = nil;
    for (NSNumber *k in _hostedTexts) {
        if (!_hostedTexts[k].usedThisFrame) {
            if (!toRemove) toRemove = [NSMutableArray array];
            [toRemove addObject:k];
        }
    }
    for (NSNumber *k in toRemove) [self dropTextEntry:_hostedTexts[k]];
    if (self.textHost.layer) self.textHost.layer.zPosition = 35.0;
}

- (void)dropControlEntry:(BKMacHostedControlEntry *)e {
    // As for a field
    if (e.keyView && e.keyView == [self viewWithKeys]) [self.window makeFirstResponder:_inSheet ? nil : self];
    // An active color well listens to the color panel until it is told not to, also outside of any window
    if ([e.control isKindOfClass:[NSColorWell class]]) [(NSColorWell *)e.control deactivate];
    [e.clipView removeFromSuperview];
    [_hostedControls removeObjectForKey:@(e.controlId)];
}

- (void)dropTextEntry:(BKMacHostedTextEntry *)e {
    // The keyboard goes from a field that is gone to the page
    if (e.keyView == [self viewWithKeys]) [self.window makeFirstResponder:_inSheet ? nil : self];
    e.field.delegate = nil;
    e.textView.delegate = nil;
    [e.clipView removeFromSuperview];
    [_hostedTexts removeObjectForKey:@(e.fieldId)];
}

/// The window's own undo manager holds the app's steps, and does not take typing.
/// It never gets that one, not even for a view that is on its way out: a text view that registers its first step with a
/// manager that groups nothing by event throws.
- (NSUndoManager *)undoManagerForTextView:(NSTextView *)view {
    BKMacHostedTextEntry *e = [self findTextEntryForObject:view];
    if (e.typing) return e.typing;
    NSUndoManager *typing = objc_getAssociatedObject(view, _cmd);
    if (!typing) {
        typing = [[NSUndoManager alloc] init];
        objc_setAssociatedObject(view, _cmd, typing, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (e) e.typing = typing;
    return typing;
}

/// Undo has nothing left to take back in any field of the window, its toolbar and its sheet.
- (void)clearHostedTypingUndo {
    for (BKMacHostedTextEntry *e in _hostedTexts.allValues) {
        [e.typing removeAllActions];
        if (e.isFocused) bk_forget_typing(bk_editor_of(e.keyView));
    }
    if (_toolbarMgr.searchField.currentEditor) bk_forget_typing(_toolbarMgr.searchField.currentEditor);
    for (BKMacPopoverEntry *p in _popovers.allValues) [p.subCanvas clearHostedTypingUndo];
    [_sheet.subCanvas clearHostedTypingUndo];
}

/// AppKit tells nobody that Undo or Redo changed a text, so the app would keep the old one and write it back.
- (void)noteUndoneTyping {
    for (BKMacHostedTextEntry *e in _hostedTexts.allValues) {
        if (!e.isFocused || [e.currentText isEqualToString:e.liveText ?: @""]) continue;
        [self controlTextDidChange:[NSNotification notificationWithName:NSTextDidChangeNotification object:e.keyView]];
    }
}

/// What Cmd+Z works on: the typing in the field that has the focus, or else the app's own steps, which a sheet covers.
/// As in AppKit, a field with no typing left to undo does not stand in the way of the app's steps.
- (NSUndoManager *)focusedUndoManagerForUndo:(BOOL)undo {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    BOOL textFocused = (_imeRectPt.size.width > 0.5 && _imeRectPt.size.height > 0.5);
    NSUndoManager *steps = slot && !textFocused && !_inSheet ? slot->undo_mgr : nil;
    // A field in a scroll region lies in that region's view, not in `textHost`, so ask the fields
    NSResponder *r = self.window.firstResponder;
    BOOL ours = NO;
    for (BKMacHostedTextEntry *e in _hostedTexts.allValues) ours = ours || (r && bk_editor_of(e.keyView) == r);
    if (!ours) return steps;
    NSUndoManager *typing = r.undoManager;
    return !steps || (undo ? typing.canUndo : typing.canRedo) ? typing : steps;
}

/// The hosted fields and controls from top to bottom, one scroll region (a page, the inspector) after the other.
- (NSArray<BKMacHostedEntry *> *)hostedInOrder {
    NSMutableArray<NSArray *> *found = [NSMutableArray array];
    for (NSDictionary *d in @[_hostedTexts, _hostedControls]) {
        for (BKMacHostedEntry *e in d.allValues) {
            if (!e.view) continue;
            CGFloat column = e.scrollOwner.scrollView.frame.origin.x;
            [found addObject:@[@(column * 1e9 + e.lastRect.origin.y * 1e4 + e.lastRect.origin.x), e]];
        }
    }
    [found sortUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) { return [a[0] compare:b[0]]; }];
    NSMutableArray<BKMacHostedEntry *> *entries = [NSMutableArray array];
    for (NSArray *f in found) [entries addObject:f[1]];
    return entries;
}

/// Text was selected in what the page draws. There is one selection at a time, so a text area's ends. Copy goes to whoever has
/// the keyboard, and that can still be the sidebar or a field: the page takes it, except from a text area, which copies this
/// selection itself (`bkDrawnSelection`), and in a sheet, whose page never has it.
- (void)takeKeysForSelection {
    for (BKMacHostedTextEntry *e in _hostedTexts.allValues) {
        NSRange sel = e.textView.selectedRange;
        if (e.textView && sel.length > 0u && !e.textView.hasMarkedText) e.textView.selectedRange = NSMakeRange(NSMaxRange(sel), 0u);
    }
    if (!_inSheet && ![self.window.firstResponder isKindOfClass:BKMacHostedTextView.class]) [self giveKeysTo:self];
}

/// Tab goes through the fields and controls in that order, in a window from the sidebar and the page's list to the search
/// field, and in a sheet then to its buttons.
- (NSArray<NSView *> *)keyViewsInOrder {
    NSView *sidebar = _sidebarMgr.active ? _sidebarMgr.outlineView : nil, *search = _toolbarMgr.searchField;
    NSMutableArray<NSView *> *views = [NSMutableArray array];
    if (sidebar) [views addObject:sidebar];
    if (_pageAsksForKeys) [views addObject:self];
    for (BKMacHostedEntry *e in [self hostedInOrder]) [views addObject:e.keyView];
    if (search) [views addObject:search];
    BKMacHostedSheet *sheet = _inSheet ? _masterCanvas->_sheet : nil;
    if (sheet) [views addObjectsFromArray:@[sheet.cancel, sheet.confirm]];
    return views;
}

/// Linked anew for each Tab, because AppKit links in the parts of its own views.
- (void)linkKeyViews {
    NSArray<NSView *> *views = [self keyViewsInOrder];
    for (NSUInteger i = 0; i < views.count; i++) {
        NSView *next = views[(i + 1) % views.count];
        if (views[i].nextKeyView != next) views[i].nextKeyView = next;
    }
}

/// Where Shift+Tab goes. AppKit follows these links forwards, but on the way back it passes some fields by.
- (NSView *)keyViewBefore:(NSView *)view {
    NSArray<NSView *> *views = [self keyViewsInOrder];
    NSUInteger at = [views indexOfObjectIdenticalTo:view], n = views.count;
    if (at == NSNotFound) return nil;
    for (NSUInteger k = 1; k < n; k++) {
        NSView *v = views[(at + n - k) % n];
        if (v.canBecomeKeyView) return v;
    }
    return nil;
}

/// After Tab: the control that has the keyboard now, if it is one. Fields say so themselves.
- (void)revealControlWithKeys {
    NSView *has = [self viewWithKeys];
    if (!has) return;
    for (BKMacHostedControlEntry *e in _hostedControls.allValues) if (e.keyView == has) [self revealEntry:e];
}

/// Scrolls the form so that a field or control that got the focus can be seen.
- (void)revealEntry:(BKMacHostedEntry *)entry {
    CGRect r = entry.lastRect;
    BKMacHostedScrollEntry *s = entry.scrollOwner;
    if (!s || s.scrollView.hidden) return;
    CGRect f = s.scrollView.frame;
    CGFloat below = CGRectGetMaxY(r) + 14.0 - CGRectGetMaxY(f), above = r.origin.y - 14.0 - f.origin.y;
    CGFloat by = above < 0.0 ? above : (below > 0.0 ? fmin(below, above) : 0.0);
    if (by == 0.0) return;
    NSEdgeInsets ins = s.scrollView.contentInsets;
    double visible = fmax(0.0, s.scrollView.contentView.bounds.size.height - ins.top - ins.bottom);
    double end = fmax(0.0, s.lastDocH - visible);
    double target = fmin(end, fmax(0.0, s.offsetY + by));
    if (target != s.offsetY) [self setNativeScrollOffset:s.scrollId offsetX:s.offsetX offsetY:target animated:NO];
}

- (uint32_t)pollNativeTextField:(uint32_t)fieldId outFlags:(uint32_t *)outFlags outBuf:(uint8_t *)outBuf cap:(size_t)cap {
    BKMacHostedTextEntry *e = _hostedTexts[@(fieldId)];
    if (!e) {
        if (outFlags) *outFlags = 0u;
        return 0u;
    }
    if ((e.dirtyChanged || e.dirtySubmitted) &&
        bk_ring_has_unread_field_rev(bk_slot_get(self.bkHandle), fieldId, e.nativeRev)) {
        if (outFlags) *outFlags = e.isFocused ? 4u : 0u;
        return 0u;
    }
    NSString *value = e.liveText ?: @"";
    size_t len = [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    uint32_t fl = 0u;
    if (e.dirtyChanged) fl |= 1u;   // NTF_POLL_CHANGED
    if (e.dirtySubmitted) fl |= 2u; // NTF_POLL_SUBMITTED
    if (e.isFocused) fl |= 4u;      // NTF_POLL_FOCUSED
    fl |= ((e.nativeRev & BK_NTF_POLL_REV_MASK) << BK_NTF_POLL_REV_SHIFT);
    if (outFlags) *outFlags = fl;

    // Only consume dirty flags when caller reads the buffer (or text is empty) so 2-step probe->copy works!
    if (outBuf && cap && len) {
        NSData *utf8 = [value dataUsingEncoding:NSUTF8StringEncoding];
        memcpy(outBuf, utf8.bytes, MIN(cap, len));
    }
    if ((outBuf && cap >= len) || len == 0) {
        e.dirtyChanged = NO;
        e.dirtySubmitted = NO;
    }
    return (uint32_t)len;
}

/// Gives a field the keyboard, or takes it back: from any text field for id 0. A sheet covers the fields of its window. An id
/// without a field that can be seen, and the field that has the keyboard already, change nothing.
- (void)setNativeTextFocus:(uint32_t)fieldId focused:(BOOL)focused {
    if (_sheet) { [_sheet.subCanvas setNativeTextFocus:fieldId focused:focused]; return; }
    BKMacHostedTextEntry *e = _hostedTexts[@(fieldId)];
    NSView *has = [self viewWithKeys];
    if (!focused) {
        BOOL text = [has isKindOfClass:[NSTextField class]] || [has isKindOfClass:[NSTextView class]];
        if (text && (fieldId == 0u || has == e.keyView)) [self.window makeFirstResponder:_inSheet ? nil : self];
        return;
    }
    if (!e || e.clipView.hidden || has == e.keyView || !e.keyView.acceptsFirstResponder) return;
    // A sheet that has yet to slide in takes its first responder then
    if (_inSheet) self.window.initialFirstResponder = e.keyView;
    [self.window makeFirstResponder:e.keyView];
}

- (uint32_t)nativeTextCaret:(uint32_t)fieldId { return _hostedTexts[@(fieldId)].caretMark; }

/// See bk_native_text_replace. AppKit edits a one-line field only while it has the keyboard, so it gets it.
- (BOOL)replaceNativeText:(uint32_t)fieldId from:(uint64_t)from to:(uint64_t)to with:(NSString *)text {
    if (_sheet) return [_sheet.subCanvas replaceNativeText:fieldId from:from to:to with:text];
    BKMacHostedTextEntry *e = _hostedTexts[@(fieldId)];
    if (!e) return NO;
    if (e.field && !e.field.currentEditor) [self.window makeFirstResponder:e.field];
    NSTextView *tv = e.textView ?: (NSTextView *)e.field.currentEditor;
    NSRange r;
    if (![tv isKindOfClass:[NSTextView class]] || !tv.editable || tv.hasMarkedText || !bk_typed_range(tv.string, from, to, &r)) return NO;
    [tv breakUndoCoalescing];
    if (![tv shouldChangeTextInRange:r replacementString:text]) return NO;
    [tv.textStorage replaceCharactersInRange:r withAttributedString:[[NSAttributedString alloc] initWithString:text attributes:tv.typingAttributes]];
    tv.selectedRange = NSMakeRange(r.location + text.length, 0u); // before the app hears of the edit and asks for the caret
    [tv didChangeText];
    [tv breakUndoCoalescing];
    [tv scrollRangeToVisible:tv.selectedRange];
    return YES;
}

- (BOOL)isNativeTextFocused:(uint32_t)fieldId {
    BKMacHostedTextEntry *e = _hostedTexts[@(fieldId)];
    return e ? e.isFocused : NO;
}
