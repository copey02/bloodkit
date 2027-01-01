// Keep a pending palette redo out of the shared AppKit field editor.
// The next editing session starts a fresh group of typing actions.
@interface BKOpalField : BKMacHostedTextField
@property (nonatomic, strong) NSUndoManager *opalTyping;
@end

@implementation BKOpalField
- (NSUndoManager *)undoManagerForTextView:(NSTextView *)editor {
    (void)editor;
    return self.opalTyping;
}
- (void)textDidEndEditing:(NSNotification *)notification {
    [super textDidEndEditing:notification];
    [self.opalTyping removeAllActions];
}
@end
