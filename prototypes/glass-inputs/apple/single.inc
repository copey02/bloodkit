- (NSArray<UIKeyCommand *> *)keyCommands { return [self quillCommands:[super keyCommands]]; }

// A software keyboard sends deleteBackward even when the tag editor is empty.
- (void)deleteBackward {
    if (self.quillEditor && self.returnKeyType == UIReturnKeyDone && !self.markedTextRange && !self.hasText) {
        [(id<BKIOSHostedEscapeDelegate>)self.delegate bkListKey:BK_IME_CMD_DELETE_BACKWARD field:self.bkFieldId];
        return;
    }
    [super deleteBackward];
}

// Preserve separators before UITextField normalizes pasted lines.
- (void)insertText:(NSString *)text {
    if (self.quillEditor && self.returnKeyType == UIReturnKeyDone && !self.markedTextRange && text.length > 1) {
        NSCharacterSet *breaks = [NSCharacterSet characterSetWithCharactersInString:@"\r\n\t"];
        text = [[text componentsSeparatedByCharactersInSet:breaks] componentsJoinedByString:@","];
    }
    [super insertText:text];
}
