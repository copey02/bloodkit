// AppKit normally starts a window drag over an empty unified toolbar.
// Forward the Metal buttons only. Keep the gaps, the standard window
// controls and the hosted search editor on their AppKit paths.
- (BOOL)marinerRoute:(NSEvent *)event canvas:(BKCanvasView *)canvas {
    if (!canvas || self.attachedSheet) {
        self.marinerCapture = NO;
        return NO;
    }
    switch (event.type) {
        case NSEventTypeLeftMouseDown:
            self.marinerCapture = [canvas marinerControlAt:event.locationInWindow];
            if (!self.marinerCapture) return NO;
            [canvas mouseDown:event];
            return YES;
        case NSEventTypeLeftMouseDragged:
            if (!self.marinerCapture) return NO;
            [canvas mouseDragged:event];
            return YES;
        case NSEventTypeLeftMouseUp:
            if (!self.marinerCapture) return NO;
            self.marinerCapture = NO;
            [canvas mouseUp:event];
            return YES;
        default: return NO;
    }
}
