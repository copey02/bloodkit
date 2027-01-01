// Ask the Mac whether it can initialize an output before linking the
// simulator to it. A stalled driver can abort the guest in AURemoteIO
// before AVAudioEngine can return an NSError. No sound is played here.
#import <AVFAudio/AVFAudio.h>
#import <Foundation/Foundation.h>
#include <unistd.h>

int main(void) {
    @autoreleasepool {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC),
                       dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ _exit(2); });
        AVAudioEngine *engine = [AVAudioEngine new];
        AVAudioFormat *format = [engine.outputNode outputFormatForBus:0];
        return format.sampleRate > 0 && format.channelCount > 0 ? 0 : 1;
    }
}
