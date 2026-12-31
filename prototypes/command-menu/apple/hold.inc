// The artwork has a custom command sheet. Let UIKit arbitrate scrolling, drag and long
// presses. The recognizer never begins on a control, a message or another sheet.
- (BOOL)cmdCanOpenAt:(CGPoint)point {
    uint32_t artwork = 2166136261u;
    for (const char *p = "cmd-art"; *p; ++p) artwork = (artwork ^ (uint8_t)*p) * 16777619u;
    for (size_t i = 0; i < _axNodeCount; ++i) {
        const BkAxNode *n = &_axNodes[i];
        if (n->id == artwork && (n->flags & BK_AX_FLAG_HAS_MENU)) {
            return CGRectContainsPoint(CGRectMake(n->x, n->y, n->w, n->h), point);
        }
    }
    return NO;
}

- (void)cmdHeld:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    CGPoint pt = [gesture locationInView:self];
    BkEvent ev = { .kind = BK_EV_RIGHT_MOUSE_DOWN, .x = (float)pt.x, .y = (float)pt.y, .d = _bkSurfaceId };
    bk_haptic(self.bkHandle, BK_HAPTIC_LEVEL);
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}
