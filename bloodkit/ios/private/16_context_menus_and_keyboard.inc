
// ----------------------------------------------------------------------------
// Hosted Native UIContextMenuInteraction Regions & Lifted Metal Previews (PR D)
// ----------------------------------------------------------------------------

- (BOOL)needsSceneSnapshotCache {
    // Always cache the last presented Metal scene on every surface (even pages with zero
    // context menu regions) so UIKit zoom transitions (push/sheet/full-screen cover) and
    // context menu lifted previews always have an immediate non-nil snapshot on zoom-out
    // and zoom-back with negligible frame cost.
    return YES;
}

- (uint32_t)liftedMenuRegionId {
    return _liftedMenuRegionId;
}

- (void)cacheSceneForSnapshot:(const BkFrameHeader *)hdr
                           ui:(const BkUIInstance *)ui uiCount:(size_t)uiCount
                        cards:(const BkCardInstance *)cards cardCount:(size_t)cardCount
                       glyphs:(const BkGlyphInstance *)glyphs glyphCount:(size_t)glyphCount
                      cutouts:(const BkCutoutUniforms *)cutouts cutoutCount:(size_t)cutoutCount {
    if (!hdr) return;
    _lastHdr = *hdr;
    if (uiCount > _lastUICap) {
        size_t nc = uiCount < 256 ? 256 : uiCount;
        BkUIInstance *p = (BkUIInstance *)realloc(_lastUI, nc * sizeof(BkUIInstance));
        if (p) { _lastUI = p; _lastUICap = nc; }
    }
    _lastUICount = (_lastUI && uiCount <= _lastUICap) ? uiCount : 0;
    if (_lastUICount > 0 && ui) memcpy(_lastUI, ui, _lastUICount * sizeof(BkUIInstance));

    if (cardCount > _lastCardCap) {
        size_t nc = cardCount < 64 ? 64 : cardCount;
        BkCardInstance *p = (BkCardInstance *)realloc(_lastCards, nc * sizeof(BkCardInstance));
        if (p) { _lastCards = p; _lastCardCap = nc; }
    }
    _lastCardCount = (_lastCards && cardCount <= _lastCardCap) ? cardCount : 0;
    if (_lastCardCount > 0 && cards) memcpy(_lastCards, cards, _lastCardCount * sizeof(BkCardInstance));

    if (glyphCount > _lastGlyphCap) {
        size_t nc = glyphCount < 512 ? 512 : glyphCount;
        BkGlyphInstance *p = (BkGlyphInstance *)realloc(_lastGlyphs, nc * sizeof(BkGlyphInstance));
        if (p) { _lastGlyphs = p; _lastGlyphCap = nc; }
    }
    _lastGlyphCount = (_lastGlyphs && glyphCount <= _lastGlyphCap) ? glyphCount : 0;
    if (_lastGlyphCount > 0 && glyphs) memcpy(_lastGlyphs, glyphs, _lastGlyphCount * sizeof(BkGlyphInstance));

    if (cutoutCount > _lastCutoutCap) {
        size_t nc = cutoutCount < 16 ? 16 : cutoutCount;
        BkCutoutUniforms *p = (BkCutoutUniforms *)realloc(_lastCutouts, nc * sizeof(BkCutoutUniforms));
        if (p) { _lastCutouts = p; _lastCutoutCap = nc; }
    }
    _lastCutoutCount = (_lastCutouts && cutoutCount <= _lastCutoutCap) ? cutoutCount : 0;
    if (_lastCutoutCount > 0 && cutouts) memcpy(_lastCutouts, cutouts, _lastCutoutCount * sizeof(BkCutoutUniforms));
    _hasLastScene = YES;
}

- (void)syncContextMenuRegions:(const BkContextMenuRegion *)regions count:(size_t)regionCount
                         items:(const BkContextMenuItem *)items itemCount:(size_t)itemCount
                       strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    uint64_t h = 14695981039346656037ULL ^ ((uint64_t)regionCount << 32) ^ ((uint64_t)itemCount << 16) ^ (uint64_t)stringsLen;
    if (regionCount > 0 && regions) h = bk_hash_bytes_acc(h, regions, regionCount * sizeof(BkContextMenuRegion));
    if (itemCount > 0 && items) h = bk_hash_bytes_acc(h, items, itemCount * sizeof(BkContextMenuItem));
    if (stringsLen > 0 && strings) h = bk_hash_bytes_acc(h, strings, stringsLen);
    if (h == _lastCtxMenuHash && regionCount == _ctxMenuRegionCount) {
        return;
    }
    _lastCtxMenuHash = h;
    _axDirty = YES;

    if (regionCount > 0 && regions) {
        BkContextMenuRegion *p = (BkContextMenuRegion *)realloc(_ctxMenuRegions, regionCount * sizeof(BkContextMenuRegion));
        if (p) {
            _ctxMenuRegions = p;
            memcpy(_ctxMenuRegions, regions, regionCount * sizeof(BkContextMenuRegion));
            _ctxMenuRegionCount = regionCount;
        }
        // Keep surface & context menu host style synced with region light/dark mode BEFORE any long press begins
        UIUserInterfaceStyle regStyle = ((regions[0].flags & BK_CTXMENU_LIGHT_MODE) != 0u)
            ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
        if (self.overrideUserInterfaceStyle != regStyle) {
            self.overrideUserInterfaceStyle = regStyle;
        }
        if (_contextMenuHost && _contextMenuHost.overrideUserInterfaceStyle != regStyle) {
            _contextMenuHost.overrideUserInterfaceStyle = regStyle;
        }
    } else {
        _ctxMenuRegionCount = 0;
    }
    if (itemCount > 0 && items) {
        BkContextMenuItem *p = (BkContextMenuItem *)realloc(_ctxMenuItems, itemCount * sizeof(BkContextMenuItem));
        if (p) {
            _ctxMenuItems = p;
            memcpy(_ctxMenuItems, items, itemCount * sizeof(BkContextMenuItem));
            _ctxMenuItemCount = itemCount;
        }
    } else {
        _ctxMenuItemCount = 0;
    }
    if (stringsLen > 0 && strings) {
        uint8_t *p = (uint8_t *)realloc(_ctxMenuStrings, stringsLen);
        if (p) {
            _ctxMenuStrings = p;
            memcpy(_ctxMenuStrings, strings, stringsLen);
            _ctxMenuStringsLen = stringsLen;
        }
    } else {
        _ctxMenuStringsLen = 0;
    }
}

- (void)cancelActiveTouchesForNativeTakeover {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    double ts = CACurrentMediaTime();
    if (slot && _touchCount > 0) {
        for (int i = 0; i < _touchCount; i++) {
            uint32_t tid = _touches[i].touch_id;
            BOOL isPrimary = (tid != 0 && tid == _primaryTouchId);
            BkEvent tev = {0};
            tev.kind = BK_EV_TOUCH_CANCELLED;
            tev.a = tid;
            tev.x = (float)_touches[i].last_pt.x;
            tev.y = (float)_touches[i].last_pt.y;
            tev.c = isPrimary ? 1u : 0u;
            tev.d = _bkSurfaceId;
            tev.timestamp_s = ts;
            bk_slot_push_event(slot, tev);
            if (isPrimary) {
                _hasPendingTap = NO;
                BkEvent mev = {0};
                mev.kind = BK_EV_MOUSE_EXITED;
                mev.x = (float)_touches[i].last_pt.x;
                mev.y = (float)_touches[i].last_pt.y;
                mev.d = _bkSurfaceId;
                mev.timestamp_s = ts;
                bk_slot_push_event(slot, mev);
            }
        }
        [self requestDisplayLinkWake:YES];
    }
    _touchCount = 0;
    _primaryTouchId = 0;
    _hasPendingTap = NO;
    // Cancel any in-flight hosted scroll pan or swipe gestures so the list stays locked while lifting
    for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) {
        UIPanGestureRecognizer *pan = e.scrollView.panGestureRecognizer;
        if (pan.enabled && (pan.state == UIGestureRecognizerStateBegan || pan.state == UIGestureRecognizerStateChanged)) {
            pan.enabled = NO;
            pan.enabled = YES;
        }
        [e.swipeHost cancelActiveSwipeGestures];
    }
}

- (void)clearCanvasTouchesForSwipeTakeover {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    double ts = CACurrentMediaTime();
    if (slot && _touchCount > 0) {
        for (int i = 0; i < _touchCount; i++) {
            uint32_t tid = _touches[i].touch_id;
            BOOL isPrimary = (tid != 0 && tid == _primaryTouchId);
            BkEvent tev = {0};
            tev.kind = BK_EV_TOUCH_CANCELLED;
            tev.a = tid;
            tev.x = (float)_touches[i].last_pt.x;
            tev.y = (float)_touches[i].last_pt.y;
            tev.c = isPrimary ? 1u : 0u;
            tev.d = _bkSurfaceId;
            tev.timestamp_s = ts;
            bk_slot_push_event(slot, tev);
            if (isPrimary) {
                _hasPendingTap = NO;
                BkEvent mev = {0};
                mev.kind = BK_EV_MOUSE_EXITED;
                mev.x = (float)_touches[i].last_pt.x;
                mev.y = (float)_touches[i].last_pt.y;
                mev.d = _bkSurfaceId;
                mev.timestamp_s = ts;
                bk_slot_push_event(slot, mev);
            }
        }
        [self requestDisplayLinkWake:YES];
    }
    _touchCount = 0;
    _primaryTouchId = 0;
    _hasPendingTap = NO;
}

- (UINavigationController *)bkOwningNavigationController {
    if (_bkOwnerVC && _bkOwnerVC.navigationController) return _bkOwnerVC.navigationController;
    if (!_isSubSurface && _hostedBars) return [_hostedBars activeNavController];
    return nil;
}

- (CGImageRef)copyTiledSnapshotForCanvasRect:(CGRect)rectPt clearBottomPx:(uint32_t)clearBottomPx CF_RETURNS_RETAINED {
    for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (!e.tilePool || !e.tileContainer || !e.scrollView || e.scrollView.hidden) continue;
        CGRect svFrame = [e.scrollView convertRect:e.scrollView.bounds toView:self];
        if (!CGRectIntersectsRect(svFrame, rectPt)) continue;
        CGRect inTiles = [self convertRect:rectPt toView:e.tileContainer];
        CGImageRef cg = [e.tilePool copySnapshotCGImageForContentRect:inTiles clearBottomPx:clearBottomPx];
        if (cg) return cg;
    }
    return NULL;
}

/// Takes the card out of a picture of one list row, so only the text and symbols stay on clear ground.
/// `outCard` gets its colour.
/// Swiped rows need that: UIKit draws the grey, round-cornered card of a swiped row behind the picture.
/// The row's colour is the commonest one on a line near its top, above any text. Each pixel then keeps just
/// what it adds to that colour, and what lies outside a rounded card corner goes entirely.
static CGImageRef bk_row_image_without_card(CGImageRef row, UIColor **outCard) CF_RETURNS_RETAINED {
    size_t w = CGImageGetWidth(row), h = CGImageGetHeight(row);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cx = (cs && w >= 8 && h >= 8)
        ? CGBitmapContextCreate(NULL, w, h, 8, w * 4u, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast) : NULL;
    if (cs) CGColorSpaceRelease(cs);
    if (!cx) return CGImageRetain(row);
    CGContextSetBlendMode(cx, kCGBlendModeCopy);
    CGContextDrawImage(cx, CGRectMake(0, 0, (CGFloat)w, (CGFloat)h), row);
    uint8_t *px = (uint8_t *)CGBitmapContextGetData(cx);

    uint32_t card = 0u;
    size_t votes = 0;
    const uint8_t *line = px + (h / 20u + 1u) * w * 4u;
    for (size_t x = 0; x < w; x++) {
        uint32_t v;
        memcpy(&v, line + x * 4u, 4);
        if (votes == 0) card = v;
        votes += (v == card) ? 1 : -1;
    }
    uint8_t b[4];
    memcpy(b, &card, 4);
    if (b[3] != 255u) {  // no card behind this row
        CGContextRelease(cx);
        return CGImageRetain(row);
    }
    *outCard = [UIColor colorWithRed:b[0] / 255.0 green:b[1] / 255.0 blue:b[2] / 255.0 alpha:1.0];

    for (int side = 0; side < 2; side++) {
        for (int end = 0; end < 2; end++) {
            for (size_t i = 0; i < h / 2u; i++) {
                size_t y = end ? h - 1u - i : i, x = 0;
                for (; x < w / 4u; x++) {
                    uint8_t *p = px + (y * w + (side ? w - 1u - x : x)) * 4u;
                    if (abs(p[0] - b[0]) <= 1 && abs(p[1] - b[1]) <= 1 && abs(p[2] - b[2]) <= 1) break;
                    memset(p, 0, 4);
                }
                if (x == 0) break;
            }
        }
    }
    for (size_t i = 0; i < w * h; i++) {
        uint8_t *p = px + i * 4u;
        if (p[3] == 0u) continue;
        float a = 0.0f;
        for (int c = 0; c < 3; c++) {
            float d = (float)p[c] - (float)b[c];
            a = fmaxf(a, d > 0.0f ? d / (255.0f - (float)b[c]) : (d < 0.0f ? -d / (float)b[c] : 0.0f));
        }
        for (int c = 0; c < 3; c++) {
            p[c] = (uint8_t)lroundf(fminf(255.0f * a, fmaxf(0.0f, (float)p[c] - (float)b[c] * (1.0f - a))));
        }
        p[3] = (uint8_t)lroundf(255.0f * a);
    }
    CGImageRef out = CGBitmapContextCreateImage(cx);
    CGContextRelease(cx);
    return out ? out : CGImageRetain(row);
}

- (UIImage *)snapshotRowForegroundImageForRect:(CGRect)rectPt keepBottomSeparator:(BOOL)keepBotSep {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || !slot->metal) return nil;
    CGFloat scale = _hasLastScene && _lastHdr.backing_scale >= 1.0f ? (CGFloat)_lastHdr.backing_scale : self.traitCollection.displayScale;
    if (scale < 1.0) scale = 2.0;

    // One pixel more than the separator is thick: a row can start between two pixels.
    CGImageRef cg = [self copyTiledSnapshotForCanvasRect:rectPt clearBottomPx:(keepBotSep ? 0u : (uint32_t)lround(scale) + 1u)];
    UIColor *card = nil;
    if (cg) {
        CGImageRef clear = bk_row_image_without_card(cg, &card);
        CGImageRelease(cg);
        cg = clear;
    }
    if (!cg && _hasLastScene) {
        cg = bk_metal_snapshot_row_cgimage(
            slot->metal, &_lastHdr,
            _lastUI, _lastUICount,
            _lastCards, _lastCardCount,
            _lastGlyphs, _lastGlyphCount,
            rectPt,
            keepBotSep
        );
    }
    if (!cg) return nil;
    UIImage *baseImg = [UIImage imageWithCGImage:cg scale:scale orientation:UIImageOrientationUp];
    CGImageRelease(cg);
    objc_setAssociatedObject(baseImg, &kBKRowCardKey, card, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // Composite any visible hosted UIKit controls / text fields overlapping rectPt onto the transparent row image
    BOOL hasOverlay = NO;
    for (BKIOSHostedControlEntry *ce in _hostedControls.allValues) {
        if (!ce.occluded && !ce.wrapper.hidden && CGRectIntersectsRect(ce.visibleRectInCanvas, rectPt)) {
            hasOverlay = YES;
            break;
        }
    }
    if (!hasOverlay) {
        for (BKIOSHostedTextEntry *te in _hostedTextFields.allValues) {
            if (!te.occluded && !te.wrapper.hidden && CGRectIntersectsRect(te.visibleRectInCanvas, rectPt)) {
                hasOverlay = YES;
                break;
            }
        }
    }
    if (!hasOverlay) return baseImg;

    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = scale;
    fmt.opaque = NO;
    UIGraphicsImageRenderer *ren = [[UIGraphicsImageRenderer alloc] initWithSize:rectPt.size format:fmt];
    UIImage *whole = [ren imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [baseImg drawInRect:CGRectMake(0, 0, rectPt.size.width, rectPt.size.height)];
        CGContextRef c = ctx.CGContext;
        if (_controlHost && !_controlHost.hidden) {
            CGContextSaveGState(c);
            CGContextTranslateCTM(c, -rectPt.origin.x, -rectPt.origin.y);
            [_controlHost.layer renderInContext:c];
            CGContextRestoreGState(c);
        }
        if (_textFieldHost && !_textFieldHost.hidden) {
            CGContextSaveGState(c);
            CGContextTranslateCTM(c, -rectPt.origin.x, -rectPt.origin.y);
            [_textFieldHost.layer renderInContext:c];
            CGContextRestoreGState(c);
        }
    }];
    objc_setAssociatedObject(whole, &kBKRowCardKey, card, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return whole;
}

/// Whether one of UIKit's own controls or text fields is shown somewhere in `rectPt`.
- (BOOL)hasHostedControlsIn:(CGRect)rectPt {
    for (BKIOSHostedControlEntry *ce in _hostedControls.allValues) {
        if (!ce.occluded && !ce.wrapper.hidden && CGRectIntersectsRect(ce.visibleRectInCanvas, rectPt)) return YES;
    }
    for (BKIOSHostedTextEntry *te in _hostedTextFields.allValues) {
        if (!te.occluded && !te.wrapper.hidden && CGRectIntersectsRect(te.visibleRectInCanvas, rectPt)) return YES;
    }
    return NO;
}

- (UIImage *)snapshotPreviewImageForRect:(CGRect)rectPt {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || !slot->metal) return nil;
    CGFloat scale = _hasLastScene && _lastHdr.backing_scale >= 1.0f ? (CGFloat)_lastHdr.backing_scale : self.traitCollection.displayScale;
    if (scale < 1.0) scale = 2.0;

    CGImageRef cg = [self copyTiledSnapshotForCanvasRect:rectPt clearBottomPx:0u];
    if (cg) {
        size_t wantW = (size_t)fmax(1.0, round(rectPt.size.width * scale));
        size_t wantH = (size_t)fmax(1.0, round(rectPt.size.height * scale));
        if (CGImageGetWidth(cg) + 2 < wantW || CGImageGetHeight(cg) + 2 < wantH) {
            CGImageRelease(cg);
            cg = NULL;
        }
    }
    if (!cg && _hasLastScene) {
        cg = bk_metal_snapshot_rect_cgimage(
            slot->metal, &_lastHdr,
            _lastUI, _lastUICount,
            _lastCards, _lastCardCount,
            _lastGlyphs, _lastGlyphCount,
            _lastCutouts, _lastCutoutCount,
            rectPt
        );
    }
    if (!cg) return nil;
    UIImage *baseImg = [UIImage imageWithCGImage:cg scale:scale orientation:UIImageOrientationUp];
    CGImageRelease(cg);

    // Composite any visible hosted UIKit controls / text fields overlapping rectPt onto the lifted preview!
    if (![self hasHostedControlsIn:rectPt]) return baseImg;

    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = scale;
    fmt.opaque = NO;
    UIGraphicsImageRenderer *ren = [[UIGraphicsImageRenderer alloc] initWithSize:rectPt.size format:fmt];
    return [ren imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [baseImg drawInRect:CGRectMake(0, 0, rectPt.size.width, rectPt.size.height)];
        CGContextRef c = ctx.CGContext;
        if (_controlHost && !_controlHost.hidden) {
            CGContextSaveGState(c);
            CGContextTranslateCTM(c, -rectPt.origin.x, -rectPt.origin.y);
            [_controlHost.layer renderInContext:c];
            CGContextRestoreGState(c);
        }
        if (_textFieldHost && !_textFieldHost.hidden) {
            CGContextSaveGState(c);
            CGContextTranslateCTM(c, -rectPt.origin.x, -rectPt.origin.y);
            [_textFieldHost.layer renderInContext:c];
            CGContextRestoreGState(c);
        }
    }];
}

- (const BkContextMenuRegion *)findContextMenuRegionAt:(CGPoint)pt {
    const BkContextMenuRegion *best = NULL;
    for (size_t i = 0; i < _ctxMenuRegionCount; i++) {
        const BkContextMenuRegion *r = &_ctxMenuRegions[i];
        if ((r->flags & BK_CTXMENU_OCCLUDED) != 0u) continue;
        if (r->w <= 0.5f || r->h <= 0.5f) continue;
        CGRect rr = CGRectMake(r->x, r->y, r->w, r->h);
        if (!CGRectContainsPoint(rr, pt)) continue;
        if (r->clip_w > 0.5f && r->clip_h > 0.5f) {
            CGRect cr = CGRectMake(r->clip_x, r->clip_y, r->clip_w, r->clip_h);
            if (!CGRectContainsPoint(cr, pt)) continue;
        }
        if (!best || r->z_index >= best->z_index) {
            best = r;
        }
    }
    return best;
}

- (void)cleanupLiftedContextMenuPreview {
    [_liftedPreviewView removeFromSuperview];
    _liftedPreviewView = nil;
    [_liftedMaskView removeFromSuperview];
    _liftedMaskView = nil;
    _liftedMenuRegionId = 0u;
    _liftedPrimaryActionId = 0u;
    _liftedMenuRect = CGRectZero;
    _liftedCornerRadius = 0.0;
    _liftedMargin = UIEdgeInsetsZero;
    [self requestDisplayLinkWake:YES];
}

static CGRect bk_grown(CGRect r, UIEdgeInsets by) {
    return CGRectMake(r.origin.x - by.left, r.origin.y - by.top, r.size.width + by.left + by.right, r.size.height + by.top + by.bottom);
}

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                        configurationForMenuAtLocation:(CGPoint)location {
    (void)interaction;
    if ([self hasAnyHeldSwipeRow]) {
        return nil;
    }
    // When a reorderable UICollectionView row sits under the finger, let UICollectionViewDelegate
    // own BOTH the context menu and drag interaction so UIKit natively decides hold-still vs drag-lift!
    for (BKIOSSwipeRowModel *rm in _reorderRowsById.allValues) {
        if (CGRectContainsPoint(rm.rectInCanvas, location)) {
            return nil;
        }
    }
    return [self contextMenuConfigurationForCanvasPoint:location];
}

- (UIContextMenuConfiguration *)contextMenuConfigurationForCanvasPoint:(CGPoint)location {
    if ([self hasAnyHeldSwipeRow]) {
        return nil;
    }
    const BkContextMenuRegion *reg = [self findContextMenuRegionAt:location];
    if (!reg) {
        // Legacy fallback when no hosted context menu regions are registered
        if (_ctxMenuRegionCount == 0) {
            BkWindowSlot *slot = bk_slot_get(self.bkHandle);
            if (slot) {
                BkEvent ev = {0};
                ev.kind = BK_EV_RIGHT_MOUSE_DOWN;
                ev.x = (float)location.x;
                ev.y = (float)location.y;
                ev.d = _bkSurfaceId;
                bk_slot_push_event(slot, ev);
                [self requestDisplayLinkWake:YES];
            }
        }
        return nil;
    }

    if (reg->item_count == 0 || (size_t)reg->item_off + (size_t)reg->item_count > _ctxMenuItemCount) {
        return nil;
    }

    uint32_t regionId = reg->region_id;
    uint32_t primaryActionId = reg->primary_action_id;
    uint32_t flags = reg->flags;
    uint32_t maskRGBA = reg->mask_rgba;
    CGRect regRect = CGRectMake(reg->x, reg->y, reg->w, reg->h);
    CGFloat cornerR = fmax(0.0, (CGFloat)reg->corner_radius);
    uint32_t sid = _bkSurfaceId;

    __weak typeof(self) weakSelf = self;
    size_t idx = 0;
    UIMenu *menu = bk_build_uimenu_range(
        _ctxMenuItems + reg->item_off, reg->item_count, &idx, @"", nil,
        _ctxMenuStrings, _ctxMenuStringsLen,
        ^(uint32_t itemId) {
            BKIOSCanvasView *s = weakSelf;
            if (!s) return;
            BkWindowSlot *sl = bk_slot_get(s.bkHandle);
            if (sl) {
                BkEvent ev = {0};
                ev.kind = BK_EV_MENU_ACTION;
                ev.a = itemId;
                ev.b = regionId;
                ev.c = 0u;
                ev.d = sid;
                ev.timestamp_s = CACurrentMediaTime();
                bk_slot_push_event(sl, ev);
            }
            [s requestDisplayLinkWake:YES];
        }
    );

    // Ensure UIContextMenuInteraction inherits this page's dark/light appearance (even on a dark page in a light app!)
    UIUserInterfaceStyle menuStyle = ((flags & BK_CTXMENU_LIGHT_MODE) != 0u)
        ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
    _liftedMenuStyle = menuStyle;
    if (self.overrideUserInterfaceStyle != menuStyle) {
        self.overrideUserInterfaceStyle = menuStyle;
    }
    if (_contextMenuHost && _contextMenuHost.overrideUserInterfaceStyle != menuStyle) {
        _contextMenuHost.overrideUserInterfaceStyle = menuStyle;
    }
    if (_bkOwnerVC && _bkOwnerVC.overrideUserInterfaceStyle != menuStyle) {
        _bkOwnerVC.overrideUserInterfaceStyle = menuStyle;
    }
    if (_bkOwnerVC && _bkOwnerVC.navigationController && _bkOwnerVC.navigationController.topViewController == _bkOwnerVC) {
        if (_bkOwnerVC.navigationController.overrideUserInterfaceStyle != menuStyle) {
            _bkOwnerVC.navigationController.overrideUserInterfaceStyle = menuStyle;
        }
    }

    // Clean up any stale preview, cancel active canvas touches/scrolls, and snapshot exact Metal pixels!
    [self cleanupLiftedContextMenuPreview];
    [self cancelActiveTouchesForNativeTakeover];

    UIImage *snapImg = [self snapshotPreviewImageForRect:regRect];
    UIEdgeInsets margin = UIEdgeInsetsZero;
    if (_contextMenuHost) {
        CGFloat ma = (CGFloat)((maskRGBA >> 24) & 0xFFu) / 255.0;
        CGFloat mr = (CGFloat)((maskRGBA >> 16) & 0xFFu) / 255.0;
        CGFloat mg = (CGFloat)((maskRGBA >> 8) & 0xFFu) / 255.0;
        CGFloat mb = (CGFloat)(maskRGBA & 0xFFu) / 255.0;
        UIColor *behind = [UIColor colorWithRed:mr green:mg blue:mb alpha:ma];
        if ((flags & BK_CTXMENU_MASK_UNDERNEATH) != 0u) {
            UIView *maskV = [[UIView alloc] initWithFrame:regRect];
            maskV.backgroundColor = behind;
            maskV.layer.cornerRadius = cornerR;
            maskV.layer.cornerCurve = kCACornerCurveContinuous;
            maskV.clipsToBounds = YES;
            maskV.userInteractionEnabled = NO;
            [_contextMenuHost addSubview:maskV];
            _liftedMaskView = maskV;
        }
        UIImageView *iv = [[UIImageView alloc] initWithFrame:regRect];
        iv.image = snapImg;
        iv.contentMode = UIViewContentModeScaleAspectFit;
        iv.backgroundColor = [UIColor clearColor];
        iv.layer.cornerRadius = cornerR;
        iv.layer.cornerCurve = kCACornerCurveContinuous;
        iv.clipsToBounds = YES;
        iv.userInteractionEnabled = NO;
        if ((flags & BK_CTXMENU_PLATTER) != 0u) {
            // Only the plate grows, the picture shows the region alone: a neighbour in the margin stays where it is. 8 points
            // are less than the space between two tiles
            margin = UIEdgeInsetsMake(8.0, 8.0, 0.0, 8.0);
            cornerR += 8.0;
            UIView *plate = [[UIView alloc] initWithFrame:bk_grown(regRect, margin)];
            plate.backgroundColor = behind;
            plate.clipsToBounds = YES;
            plate.userInteractionEnabled = NO;
            iv.frame = CGRectMake(margin.left, margin.top, regRect.size.width, regRect.size.height);
            [plate addSubview:iv];
            [_contextMenuHost addSubview:plate];
            _liftedPreviewView = plate;
        } else {
            [_contextMenuHost addSubview:iv];
            _liftedPreviewView = iv;
        }
    }

    _liftedMenuRegionId = regionId;
    _liftedPrimaryActionId = primaryActionId;
    _liftedMenuRect = regRect;
    _liftedCornerRadius = cornerR;
    _liftedMargin = margin;
    [self requestDisplayLinkWake:YES];

    return [UIContextMenuConfiguration configurationWithIdentifier:@(regionId)
                                                   previewProvider:nil
                                                    actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
        (void)suggestedActions;
        return menu;
    }];
}

- (UIContextMenuConfiguration *)rowContextMenuConfigurationAtCanvasPoint:(CGPoint)location
                                                             outRegionId:(uint32_t *)outRegionId
                                                      outPrimaryActionId:(uint32_t *)outPrimaryActionId {
    if ([self hasAnyHeldSwipeRow]) return nil;
    const BkContextMenuRegion *reg = [self findContextMenuRegionAt:location];
    if (!reg || reg->item_count == 0 || (size_t)reg->item_off + (size_t)reg->item_count > _ctxMenuItemCount) {
        return nil;
    }
    uint32_t regionId = reg->region_id;
    uint32_t primaryActionId = reg->primary_action_id;
    uint32_t sid = _bkSurfaceId;
    if (outRegionId) *outRegionId = regionId;
    if (outPrimaryActionId) *outPrimaryActionId = primaryActionId;

    __weak typeof(self) weakSelf = self;
    size_t idx = 0;
    UIMenu *menu = bk_build_uimenu_range(
        _ctxMenuItems + reg->item_off, reg->item_count, &idx, @"", nil,
        _ctxMenuStrings, _ctxMenuStringsLen,
        ^(uint32_t itemId) {
            BKIOSCanvasView *s = weakSelf;
            if (!s) return;
            BkWindowSlot *sl = bk_slot_get(s.bkHandle);
            if (sl) {
                BkEvent ev = {0};
                ev.kind = BK_EV_MENU_ACTION;
                ev.a = itemId;
                ev.b = regionId;
                ev.c = 0u;
                ev.d = sid;
                ev.timestamp_s = CACurrentMediaTime();
                bk_slot_push_event(sl, ev);
            }
            [s requestDisplayLinkWake:YES];
        }
    );
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
                                                   previewProvider:nil
                                                    actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
        (void)suggestedActions;
        return menu;
    }];
}

- (UITargetedPreview *)makeLiftedTargetedPreview:(BOOL)refreshRect {
    if (!_liftedPreviewView || !_liftedPreviewView.window) return nil;
    if (refreshRect && _liftedMenuRegionId != 0u) {
        for (size_t i = 0; i < _ctxMenuRegionCount; i++) {
            if (_ctxMenuRegions[i].region_id == _liftedMenuRegionId) {
                CGRect cur = CGRectMake(_ctxMenuRegions[i].x, _ctxMenuRegions[i].y, _ctxMenuRegions[i].w, _ctxMenuRegions[i].h);
                if (!CGRectIsEmpty(cur)) {
                    _liftedMenuRect = cur;
                    _liftedPreviewView.frame = bk_grown(cur, _liftedMargin);
                    if (_liftedMaskView) _liftedMaskView.frame = cur;
                }
                break;
            }
        }
    }
    UIPreviewParameters *params = [[UIPreviewParameters alloc] init];
    params.backgroundColor = [UIColor clearColor];
    // Omit circular UIBezierPath so UIKit derives the lifted preview & shadow contour directly from
    // _liftedPreviewView.layer (cornerCurve = kCACornerCurveContinuous), eliminating corner slivers!
    _liftedPreviewView.layer.cornerRadius = _liftedCornerRadius;
    _liftedPreviewView.layer.cornerCurve = kCACornerCurveContinuous;
    return [[UITargetedPreview alloc] initWithView:_liftedPreviewView parameters:params];
}

- (UITargetedPreview *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
    previewForHighlightingMenuWithConfiguration:(UIContextMenuConfiguration *)configuration {
    (void)interaction; (void)configuration;
    return [self makeLiftedTargetedPreview:NO];
}

- (UITargetedPreview *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
    previewForDismissingMenuWithConfiguration:(UIContextMenuConfiguration *)configuration {
    (void)interaction; (void)configuration;
    return [self makeLiftedTargetedPreview:YES];
}

- (void)performContextMenuPrimaryAction:(uint32_t)actId regionId:(uint32_t)regId animator:(id<UIContextMenuInteractionCommitAnimating>)animator {
    uint32_t sid = _bkSurfaceId;
    if (actId == 0u) return;
    animator.preferredCommitStyle = UIContextMenuInteractionCommitStylePop;
    __weak typeof(self) weakSelf = self;
    [animator addCompletion:^{
        BKIOSCanvasView *s = weakSelf;
        if (!s) return;
        BkWindowSlot *sl = bk_slot_get(s.bkHandle);
        if (sl) {
            BkEvent ev = {0};
            ev.kind = BK_EV_MENU_ACTION;
            ev.a = actId;
            ev.b = regId;
            ev.c = 1u; // primary preview tap
            ev.d = sid;
            ev.timestamp_s = CACurrentMediaTime();
            bk_slot_push_event(sl, ev);
        }
        [s requestDisplayLinkWake:YES];
    }];
}

- (void)performLiftedContextMenuPrimaryActionWithAnimator:(id<UIContextMenuInteractionCommitAnimating>)animator {
    [self performContextMenuPrimaryAction:_liftedPrimaryActionId regionId:_liftedMenuRegionId animator:animator];
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction
    willPerformPreviewActionForMenuWithConfiguration:(UIContextMenuConfiguration *)configuration
                      animator:(id<UIContextMenuInteractionCommitAnimating>)animator {
    (void)interaction; (void)configuration;
    [self performLiftedContextMenuPrimaryActionWithAnimator:animator];
}

- (void)applyLiftedContextMenuStyle {
    UIUserInterfaceStyle st = _liftedMenuStyle;
    if (st == UIUserInterfaceStyleUnspecified) return;
    UIWindow *win = self.window;
    if (!win) return;
    UIView *rootV = win.rootViewController.view;
    for (UIView *sv in win.subviews) {
        if (sv == rootV) continue;
        if (sv.overrideUserInterfaceStyle != st) {
            sv.overrideUserInterfaceStyle = st;
        }
    }
    UIWindowScene *scene = win.windowScene;
    if (scene) {
        for (UIWindow *w in scene.windows) {
            if (w == win) continue;
            NSString *cls = NSStringFromClass(w.class);
            if ([cls containsString:@"ContextMenu"] || [cls containsString:@"Platter"] || [cls containsString:@"Effects"]) {
                if (w.overrideUserInterfaceStyle != st) {
                    w.overrideUserInterfaceStyle = st;
                }
            }
        }
    }
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction
willDisplayMenuForConfiguration:(UIContextMenuConfiguration *)configuration
                      animator:(id<UIContextMenuInteractionAnimating>)animator {
    (void)interaction; (void)configuration; (void)animator;
    [self applyLiftedContextMenuStyle];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf applyLiftedContextMenuStyle];
    });
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction
       willEndForConfiguration:(UIContextMenuConfiguration *)configuration
                      animator:(id<UIContextMenuInteractionAnimating>)animator {
    (void)interaction; (void)configuration;
    _liftedMenuStyle = UIUserInterfaceStyleUnspecified;
    __weak typeof(self) weakSelf = self;
    if (animator) {
        [animator addCompletion:^{
            [weakSelf cleanupLiftedContextMenuPreview];
        }];
    } else {
        [self cleanupLiftedContextMenuPreview];
    }
}

// ----------------------------------------------------------------------------
// Deferred Software Keyboard, CJK Marked-Text Preedit & Hardware Shortcuts
// ----------------------------------------------------------------------------

- (void)setKeyboardVisible:(BOOL)visible keyboardType:(uint32_t)kbType returnKeyType:(uint32_t)retType {
    _wantsKeyboard = visible;
    if (visible) {
        UIKeyboardType kt = UIKeyboardTypeDefault;
        if (kbType == 1) kt = UIKeyboardTypeEmailAddress;
        else if (kbType == 2) kt = UIKeyboardTypeNumberPad;
        else if (kbType == 3) kt = UIKeyboardTypeURL;
        else if (kbType == 4) kt = UIKeyboardTypeWebSearch;
        _hiddenInput.keyboardType = kt;
        // Enable native autocorrect/predictive bar for prose fields (disable for email/url/numbers)
        _hiddenInput.autocorrectionType = (kbType == 0 || kbType == 4) ? UITextAutocorrectionTypeDefault : UITextAutocorrectionTypeNo;

        UIReturnKeyType rt = UIReturnKeyDone;
        if (retType == 1) rt = UIReturnKeySearch;
        else if (retType == 2) rt = UIReturnKeySend;
        else if (retType == 3) rt = UIReturnKeyGo;
        _hiddenInput.returnKeyType = rt;
    }
    [self syncDeferredKeyboard];
}

- (void)onHiddenTextChanged:(UITextField *)field {
    if (_suppressInputCallback) return;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    NSString *txt = field.text ?: @"";
    // Handle CJK / Japanese / Chinese marked-text composition without clearing sentinel prematurely
    if (field.markedTextRange) {
        _hadMarkedText = YES;
        NSString *marked = [field textInRange:field.markedTextRange] ?: @"";
        NSData *utf8 = [marked dataUsingEncoding:NSUTF8StringEncoding];
        BkEvent ev = {0};
        ev.kind = BK_EV_IME_MARKED;
        ev.text_off = bk_slot_push_text(slot, (const uint8_t *)utf8.bytes, (uint32_t)utf8.length, &ev.text_len);
        bk_slot_push_event(slot, ev);
        [self requestDisplayLinkWake:YES];
        return;
    }
    BOOL wasMarked = _hadMarkedText;
    _hadMarkedText = NO;
    if (txt.length == 0) {
        if (wasMarked) {
            BkEvent mev = {0};
            mev.kind = BK_EV_IME_MARKED;
            bk_slot_push_event(slot, mev);
        } else {
            BkEvent ev = {0};
            ev.kind = BK_EV_IME_COMMAND;
            ev.a = BK_IME_CMD_DELETE_BACKWARD;
            bk_slot_push_event(slot, ev);
        }
    } else {
        NSString *delta = [txt hasPrefix:@" "] ? [txt substringFromIndex:1] : txt;
        if (delta.length > 0) {
            NSData *utf8 = [delta dataUsingEncoding:NSUTF8StringEncoding];
            BkEvent ev = {0};
            ev.kind = BK_EV_IME_INSERT;
            ev.text_off = bk_slot_push_text(slot, (const uint8_t *)utf8.bytes, (uint32_t)utf8.length, &ev.text_len);
            bk_slot_push_event(slot, ev);
        } else if (wasMarked) {
            BkEvent mev = {0};
            mev.kind = BK_EV_IME_MARKED;
            bk_slot_push_event(slot, mev);
        }
    }
    _suppressInputCallback = YES;
    field.text = @" ";
    _suppressInputCallback = NO;
    [self requestDisplayLinkWake:YES];
}

// Search may live in a navigation bar outside the canvas hierarchy.
static BOOL bk_has_editing_responder(UIView *view) {
    if (view.isFirstResponder && [view conformsToProtocol:@protocol(UITextInput)]) return YES;
    for (UIView *child in view.subviews) if (bk_has_editing_responder(child)) return YES;
    return NO;
}

- (BOOL)hasEditingResponder {
    return _hiddenInput.isFirstResponder || [self hasFocusedHostedTextInput] ||
           bk_has_editing_responder(self.window ?: self.bkRootViewController.viewIfLoaded.window);
}

- (BOOL)hasFocusedHostedTextInput {
    for (BKIOSHostedTextEntry *e in _hostedTextFields.allValues) {
        if (e.controlIsFirstResponder) return YES;
    }
    if (!_isSubSurface && _subSurfaces.count > 0) {
        for (BKIOSCanvasView *sub in _subSurfaces.allValues) {
            if ([sub hasFocusedHostedTextInput]) return YES;
        }
    }
    return NO;
}

// ----------------------------------------------------------------------------
// iPadOS Main Menu / Cmd-Hold HUD Commands
// ----------------------------------------------------------------------------

static UIKeyCommand *bk_ios_menu_key(NSString *title, NSString *input, UIKeyModifierFlags mods, SEL action) {
    UIKeyCommand *cmd = [UIKeyCommand keyCommandWithInput:input modifierFlags:mods action:action];
    cmd.discoverabilityTitle = title;
    cmd.wantsPriorityOverSystemBehavior = NO; // never steal Tab/arrows/Space/Return from UIFocusSystem
    return cmd;
}

/// Standard responder-chain commands offered to the iPadOS 26+ main menu / Cmd-hold HUD.
static NSArray<UIMenu *> *bk_ios_r2_host_menus(void) {
    NSArray<UIKeyCommand *> *items = @[
        bk_ios_menu_key(@"Undo", @"z", UIKeyModifierCommand, @selector(bkUndoAction:)),
        bk_ios_menu_key(@"Redo", @"z", UIKeyModifierCommand | UIKeyModifierShift, @selector(bkRedoAction:)),
        bk_ios_menu_key(@"Cut", @"x", UIKeyModifierCommand, @selector(cut:)),
        bk_ios_menu_key(@"Copy", @"c", UIKeyModifierCommand, @selector(copy:)),
        bk_ios_menu_key(@"Paste", @"v", UIKeyModifierCommand, @selector(paste:)),
        bk_ios_menu_key(@"Select All", @"a", UIKeyModifierCommand, @selector(selectAll:)),
        bk_ios_menu_key(@"Find…", @"f", UIKeyModifierCommand, @selector(bkPerformMenuFind:)),
    ];
    UIMenu *actions = [UIMenu menuWithTitle:@"Actions" image:nil identifier:@"bk.actions" options:0 children:items];
    return @[actions];
}

NSArray<UIMenu *> *bk_r2_ios_host_menus(void) { return bk_ios_r2_host_menus(); }

static void bk_ios_r2_install_menu(id<UIMenuBuilder> builder) {
    if (!builder) return;
    BkWindowSlot *slot = bk_slot_get(g_primary_handle);
    NSArray<UIMenu *> *menus = (slot ? slot->canvas.bkCommandMenus : nil) ?: bk_ios_r2_host_menus();
    for (UIMenu *m in menus) {
        @try {
            if ([builder menuForIdentifier:m.identifier] != nil) {
                [builder replaceMenuForIdentifier:m.identifier withMenu:m];
                continue;
            }
            [builder insertSiblingMenu:m afterMenuForIdentifier:UIMenuView];
        } @catch (NSException *ex) {
            (void)ex;
        }
    }
}

- (void)buildMenuWithBuilder:(id<UIMenuBuilder>)builder {
    [super buildMenuWithBuilder:builder];
    bk_ios_r2_install_menu(builder);
}

static UIKeyModifierFlags bk_key_mods(uint32_t mods) {
    return ((mods & BK_MOD_CMD) ? UIKeyModifierCommand : 0) | ((mods & BK_MOD_SHIFT) ? UIKeyModifierShift : 0) |
        ((mods & BK_MOD_ALT) ? UIKeyModifierAlternate : 0) | ((mods & BK_MOD_CTRL) ? UIKeyModifierControl : 0);
}

void bk_ios_commands_sync(uint64_t handle, const BkIOSCommand *commands, size_t count,
                          const uint8_t *strings, size_t len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    BKIOSCanvasView *cv = slot ? slot->canvas : nil;
    if (!cv || (!commands && count) || (!strings && len)) return;
    uint64_t hash = bk_hash_bytes_acc(14695981039346656037ULL ^ count, commands, count * sizeof(*commands));
    hash = bk_hash_bytes_acc(hash, strings, len);
    if (cv.bkCommandMenus && hash == cv.bkCommandHash) return;
    cv.bkCommandHash = hash;
    NSMutableDictionary<NSString *, NSMutableArray *> *groups = [NSMutableDictionary dictionary];
    NSMutableArray *order = [NSMutableArray array];
    NSMutableSet *claims = [NSMutableSet set], *ids = [NSMutableSet set];
    for (size_t i = 0; i < count; i++) {
        BkIOSCommand c = commands[i];
        NSString *title = bk_hosted_str(strings, len, c.title_off, c.title_len);
        NSString *key = bk_hosted_str(strings, len, c.key_off, c.key_len);
        NSString *group = bk_hosted_str(strings, len, c.group_off, c.group_len);
        if ([@[@"escape", @"esc"] containsObject:key.lowercaseString]) key = UIKeyInputEscape;
        UIKeyModifierFlags mods = bk_key_mods(c.mods);
        NSArray *claim = @[key.lowercaseString, @(mods)];
        if (!title.length || (key.length && [claims containsObject:claim])) continue;
        if (key.length) [claims addObject:claim];
        NSArray *payload = @[@(c.action_id), @(c.flags), @(c.owner), @(hash)];
        [ids addObject:payload];
        UICommand *command;
        if (key.length) {
            UIKeyCommand *k = [UIKeyCommand commandWithTitle:title image:nil action:@selector(bkInvokeCommand:) input:key modifierFlags:mods propertyList:payload];
            k.discoverabilityTitle = title;
            k.wantsPriorityOverSystemBehavior = NO;
            command = k;
        } else {
            command = [UICommand commandWithTitle:title image:nil action:@selector(bkInvokeCommand:) propertyList:payload];
        }
        if (c.flags & BK_CMD_DISABLED) command.attributes = UIMenuElementAttributesDisabled;
        if (c.flags & BK_CMD_CHECKED) command.state = UIMenuElementStateOn;
        if (!groups[group]) { groups[group] = [NSMutableArray array]; [order addObject:group]; }
        [groups[group] addObject:command];
    }
    NSMutableArray *menus = [NSMutableArray array], *standard = [NSMutableArray array];
    for (UIKeyCommand *k in bk_ios_r2_host_menus().firstObject.children)
        if (![claims containsObject:@[k.input.lowercaseString, @(k.modifierFlags)]]) [standard addObject:k];
    if (standard.count) [menus addObject:[UIMenu menuWithTitle:@"Editing" image:nil identifier:@"bk.actions" options:0 children:standard]];
    for (NSString *name in order) {
        NSString *identifier = [NSString stringWithFormat:@"bk.commands.%lu", (unsigned long)menus.count];
        [menus addObject:[UIMenu menuWithTitle:name image:nil identifier:identifier options:0 children:groups[name]]];
    }
    cv.bkCommandIDs = ids;
    cv.bkCommandMenus = menus;
    [UIMenuSystem.mainSystem setNeedsRebuild];
}

- (UISearchController *)bkSearch {
    BKIOSHostedBarsManager *bars = (_masterCanvas ?: self).hostedBars;
    BKIOSSplitHolder *split = bars.activeSplitHolder;
    return bars.activeNavController.topViewController.navigationItem.searchController ?:
        split.primaryNav.topViewController.navigationItem.searchController ?:
        split.secondaryNav.topViewController.navigationItem.searchController;
}

static BOOL bk_edit_selector(SEL a) {
    return a == @selector(cut:) || a == @selector(copy:) || a == @selector(paste:) ||
        a == @selector(selectAll:) || a == @selector(delete:) || a == @selector(bkPerformMenuFind:) ||
        a == @selector(bkUndoAction:) || a == @selector(bkRedoAction:) || a == @selector(bkInvokeCommand:);
}

- (BOOL)canPerformAction:(SEL)a withSender:(id)sender {
    if (a == @selector(bkInvokeCommand:)) {
        NSArray *p = [sender isKindOfClass:UICommand.class] ? [sender propertyList] : nil;
        if (!p || ![(_masterCanvas ?: self).bkCommandIDs containsObject:p]) return NO;
        uint32_t flags = [p[1] unsignedIntValue];
        return !(flags & BK_CMD_DISABLED) && (!(flags & BK_CMD_NOT_TYPING) || ![self hasEditingResponder]);
    }
    if (a == @selector(bkPerformMenuFind:)) return self.bkSearch != nil;
    if (!bk_edit_selector(a)) return [super canPerformAction:a withSender:sender];
    if ([self hasEditingResponder]) return NO;
    if (a == @selector(bkUndoAction:)) return self.undoManager.canUndo;
    if (a == @selector(bkRedoAction:)) return self.undoManager.canRedo;
    uint32_t f = _bkEditRegion.region_id ? _bkEditRegion.flags : 0;
    if (a == @selector(selectAll:)) return (f & BK_EDITMENU_CAN_SELECT_ALL) != 0;
    if (a == @selector(copy:)) return (f & BK_EDITMENU_CAN_COPY) != 0;
    if (!(f & BK_EDITMENU_EDITABLE)) return NO;
    if (a == @selector(cut:)) return (f & BK_EDITMENU_CAN_COPY) != 0;
    if (a == @selector(paste:)) return bk_clipboard_is_own() ? bk_own_clipboard_string().length > 0u : UIPasteboard.generalPasteboard.hasStrings;
    return a == @selector(delete:);
}
- (void)validateCommand:(UICommand *)command {
    if (!bk_edit_selector(command.action)) { [super validateCommand:command]; return; }
    if ([self canPerformAction:command.action withSender:command]) command.attributes &= ~UIMenuElementAttributesDisabled;
    else command.attributes |= UIMenuElementAttributesDisabled;
}

- (void)bkInvokeCommand:(UICommand *)command {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || ![self canPerformAction:_cmd withSender:command]) return;
    NSArray *p = command.propertyList;
    uint32_t flags = [p[1] unsignedIntValue];
    BkEvent ev = { .a = [p[0] unsignedIntValue], .mods = [p[2] unsignedIntValue], .timestamp_s = CACurrentMediaTime() };
    if (flags & BK_CMD_TAB) ev.kind = BK_EV_HOSTED_TAB_SELECTED;
    else if (flags & BK_CMD_BACK) { ev.kind = BK_EV_HOSTED_NAV_ACTION; ev.b = 2; } // HNAV_ACTION_BACK_POP
    else ev.kind = BK_EV_MENU_ACTION;
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}
- (void)bkEdit:(SEL)selector command:(uint32_t)command {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || ![self canPerformAction:selector withSender:nil]) return;
    BkEvent ev = { .kind = BK_EV_IME_COMMAND, .a = command, .b = _bkEditRegion.region_id, .d = self.bkSurfaceId };
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}
- (void)cut:(id)sender { (void)sender; [self bkEdit:_cmd command:BK_IME_CMD_CUT]; }
- (void)copy:(id)sender { (void)sender; [self bkEdit:_cmd command:BK_IME_CMD_COPY]; }
- (void)paste:(id)sender { (void)sender; [self bkEdit:_cmd command:BK_IME_CMD_PASTE]; }
- (void)delete:(id)sender { (void)sender; [self bkEdit:_cmd command:BK_IME_CMD_DELETE_FORWARD]; }
- (void)selectAll:(id)sender { (void)sender; [self bkEdit:_cmd command:BK_IME_CMD_SELECT_ALL]; }
- (void)bkUndoAction:(id)sender { if ([self canPerformAction:_cmd withSender:sender]) bk_undo_perform(self.bkHandle); }
- (void)bkRedoAction:(id)sender { if ([self canPerformAction:_cmd withSender:sender]) bk_redo_perform(self.bkHandle); }
- (void)bkPerformMenuFind:(id)sender {
    (void)sender;
    UISearchController *search = self.bkSearch;
    if (!search) return;
    search.active = YES;
    dispatch_async(dispatch_get_main_queue(), ^{ [search.searchBar.searchTextField becomeFirstResponder]; });
}

static UIMenu *bk_build_ios_uimenu(uint64_t, const BkContextMenuItem *, size_t, const uint8_t *, size_t);

- (void)bkSyncEdit:(BkEditMenuRegion)r extra:(UIMenu *)extra {
    BOOL same = _bkEditRegion.region_id == r.region_id;
    _bkEditRegion = r;
    _bkEditExtra = extra;
    if (!r.region_id) {
        [_bkEditMenu dismissMenu];
        self.bkPresentedEditId = 0;
        return;
    }
    if (same) {
        if (self.bkPresentedEditId) [_bkEditMenu updateVisibleMenuPositionAnimated:NO];
        return;
    }
    if (!_bkEditMenu) {
        _bkEditMenu = [[UIEditMenuInteraction alloc] initWithDelegate:self];
        [self addInteraction:_bkEditMenu];
    }
    if ([self hasEditingResponder]) return;
    [self becomeFirstResponder];
    UIEditMenuConfiguration *cfg = [UIEditMenuConfiguration configurationWithIdentifier:@(r.region_id) sourcePoint:CGPointMake(r.source_x, r.source_y)];
    cfg.preferredArrowDirection = (UIEditMenuArrowDirection)r.arrow;
    self.bkPresentedEditId = r.region_id;
    [_bkEditMenu presentEditMenuWithConfiguration:cfg];
}
- (CGRect)editMenuInteraction:(UIEditMenuInteraction *)interaction targetRectForConfiguration:(UIEditMenuConfiguration *)configuration {
    (void)interaction; (void)configuration;
    return CGRectMake(_bkEditRegion.x, _bkEditRegion.y, _bkEditRegion.w, _bkEditRegion.h);
}
- (UIMenu *)editMenuInteraction:(UIEditMenuInteraction *)interaction menuForConfiguration:(UIEditMenuConfiguration *)configuration
              suggestedActions:(NSArray<UIMenuElement *> *)actions {
    (void)interaction; (void)configuration;
    NSMutableArray *items = [NSMutableArray array];
    if (_bkEditRegion.flags & BK_EDITMENU_SHOW_SYSTEM) [items addObjectsFromArray:actions];
    if (_bkEditExtra) [items addObjectsFromArray:_bkEditExtra.children];
    return [UIMenu menuWithChildren:items];
}
- (void)editMenuInteraction:(UIEditMenuInteraction *)interaction willDismissMenuForConfiguration:(UIEditMenuConfiguration *)configuration
                   animator:(id<UIEditMenuInteractionAnimating>)animator {
    (void)interaction; (void)animator;
    if ([(NSNumber *)configuration.identifier unsignedIntValue] == self.bkPresentedEditId) self.bkPresentedEditId = 0;
}

void bk_edit_menu_regions_sync(uint64_t handle, const BkEditMenuRegion *regions, size_t count,
    const BkContextMenuItem *items, size_t item_count, const uint8_t *strings, size_t len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    BKIOSCanvasView *canvas = slot->canvas.activeSurfaceCanvas;
    BkEditMenuRegion r = {0};
    for (size_t i = 0; regions && i < count; i++) {
        if (regions[i].flags & BK_EDITMENU_OCCLUDED) continue;
        if (!r.region_id || regions[i].z_index >= r.z_index) r = regions[i];
    }
    UIMenu *extra = nil;
    if (items && r.item_count && r.item_off <= item_count && r.item_count <= item_count - r.item_off)
        extra = bk_build_ios_uimenu(handle, items + r.item_off, r.item_count, strings, len);
    [canvas bkSyncEdit:r extra:extra];
}
uint32_t bk_edit_menu_presented_id(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    return slot ? slot->canvas.activeSurfaceCanvas.bkPresentedEditId : 0;
}
