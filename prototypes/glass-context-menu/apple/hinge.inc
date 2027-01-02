    // Listen on the root view only. The fold state lasts across rotations.
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
    if (@available(iOS 27.1, *)) {
        __weak BKIOSCanvasView *weakCanvas = self;
        __block BOOL spanning = NO;
        UIHingeInteraction *observer = [[UIHingeInteraction alloc] initWithUpdateHandler:
            ^(UIHingeInteraction *interaction, UIHingeInteractionUpdate *update) {
                (void)interaction;
                BKIOSCanvasView *canvas = weakCanvas;
                if (!canvas) return;
                UIHingeStatus status = update.hinge.status;
                BOOL opened = status == UIHingeStatusFullyOpen || status == UIHingeStatusPartiallyOpen;
                if (spanning == opened) return;
                BkWindowSlot *slot = bk_slot_get(canvas.bkHandle);
                if (!slot) return;
                spanning = opened;
                BkEvent state = { .kind = 0x464F4C44u, .a = opened ? 1u : 0u };
                bk_slot_push_event(slot, state);
                [canvas requestDisplayLinkWake:YES];
            }];
        [self addInteraction:observer];
    }
#endif
