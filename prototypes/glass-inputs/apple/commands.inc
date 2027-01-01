// Inside the hosted AppKit delegate. An input method and modified text
// selection commands get first refusal. Each forwarded key joins the same
// ordered event queue as the edit that precedes it.
- (BOOL)quillSelector:(SEL)selector entry:(BKMacHostedTextEntry *)e editor:(NSTextView *)editor {
    if (!e.quillEditor || editor.hasMarkedText) return NO;
    NSEventModifierFlags mods = NSApp.currentEvent.modifierFlags &
        (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagShift);
    uint32_t key = 0;
    if (selector == @selector(insertBacktab:)) key = BK_IME_CMD_BACKTAB;
    else if (selector == @selector(insertTab:)) key = BK_IME_CMD_TAB;
    else if (selector == @selector(cancelOperation:)) key = BK_IME_CMD_ESCAPE;
    else if (mods) return NO;
    else {
        BOOL tag = e.quillReturn == 9 && !editor.string.length;
        BOOL rows = tag || e.quillReturn == 6;
        if (rows && selector == @selector(moveUp:)) key = BK_IME_CMD_UP;
        if (rows && selector == @selector(moveDown:)) key = BK_IME_CMD_DOWN;
        if (tag && selector == @selector(moveLeft:)) key = BK_IME_CMD_LEFT;
        if (tag && selector == @selector(moveRight:)) key = BK_IME_CMD_RIGHT;
        if (tag && selector == @selector(deleteBackward:)) key = BK_IME_CMD_DELETE_BACKWARD;
        if (tag && selector == @selector(deleteForward:)) key = BK_IME_CMD_DELETE_FORWARD;
        if (tag && selector == @selector(scrollToBeginningOfDocument:)) key = BK_IME_CMD_LINE_START;
        if (tag && selector == @selector(scrollToEndOfDocument:)) key = BK_IME_CMD_LINE_END;
    }
    if (!key) return NO;
    [self pushListKey:key entry:e];
    return YES;
}
