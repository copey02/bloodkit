// The two high bits used here belong only to the generated prototype.
// The normal canvas continues to own the AppKit and UIKit responders.
- (uint32_t)vesperModalKind {
    for (size_t i = 0; i < AX_NODE_COUNT; i++) {
        uint32_t kind = (_axNodes[i].flags >> 28) & 3u;
        if (kind) return kind;
    }
    return 0;
}

- (BOOL)AX_DISMISS {
    if (![self vesperModalKind]) return NO;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return NO;
    BkEvent key = {0};
    key.kind = BK_EV_KEY_DOWN;
    key.a = 53;
    bk_slot_push_event(slot, key);
    [self requestDisplayLinkWake:YES];
    return YES;
}
