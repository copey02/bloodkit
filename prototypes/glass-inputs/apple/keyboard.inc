// Include in each UIKit editor. Outside Quill the responder is unchanged.
// The shared Blood handler resolves physical left/right for RTL.
- (NSArray<UIKeyCommand *> *)quillCommands:(NSArray<UIKeyCommand *> *)own {
    if (!self.quillEditor || self.markedTextRange) return own;
    NSMutableArray<UIKeyCommand *> *all = [NSMutableArray array];
    void (^add)(NSString *, UIKeyModifierFlags) = ^(NSString *input, UIKeyModifierFlags mods) {
        UIKeyCommand *c = [UIKeyCommand keyCommandWithInput:input modifierFlags:mods action:@selector(quillCommand:)];
        c.wantsPriorityOverSystemBehavior = YES;
        [all addObject:c];
    };
    add(@"\t", 0);
    add(@"\t", UIKeyModifierShift);
    add(UIKeyInputEscape, 0);
    BOOL tag = self.returnKeyType == UIReturnKeyDone && !self.hasText;
    if (tag || self.returnKeyType == UIReturnKeySearch) {
        add(UIKeyInputUpArrow, 0);
        add(UIKeyInputDownArrow, 0);
    }
    if (tag) {
        add(UIKeyInputLeftArrow, 0);
        add(UIKeyInputRightArrow, 0);
        add(UIKeyInputHome, 0);
        add(UIKeyInputEnd, 0);
    }
    if (own) [all addObjectsFromArray:own];
    return all;
}

- (void)quillCommand:(UIKeyCommand *)command {
    if (self.markedTextRange || !self.quillEditor) return;
    NSString *input = command.input;
    uint32_t key = [input isEqualToString:@"\t"] ? ((command.modifierFlags & UIKeyModifierShift) ? BK_IME_CMD_BACKTAB : BK_IME_CMD_TAB)
        : [input isEqualToString:UIKeyInputUpArrow]    ? BK_IME_CMD_UP
        : [input isEqualToString:UIKeyInputDownArrow]  ? BK_IME_CMD_DOWN
        : [input isEqualToString:UIKeyInputLeftArrow]  ? BK_IME_CMD_LEFT
        : [input isEqualToString:UIKeyInputRightArrow] ? BK_IME_CMD_RIGHT
        : [input isEqualToString:UIKeyInputHome]       ? BK_IME_CMD_LINE_START
        : [input isEqualToString:UIKeyInputEnd]        ? BK_IME_CMD_LINE_END : BK_IME_CMD_ESCAPE;
    [(id<BKIOSHostedEscapeDelegate>)self.delegate bkListKey:key field:self.bkFieldId];
}
