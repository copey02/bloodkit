// BloodKit Metal 3.1 Liquid Glass Compositor + CoreText/SF Symbols Shared Atlas
// Implements the O(1) 8-pass calibrated macOS 27.2 Liquid Glass frame graph,
// 6-mip 13-tap Gaussian .RGBA16Float blur pyramid, 11 pipelines (including hardware-
// blended GlyphVibrancy), triple-buffered shared rings, and zero-blit shared glyph atlases.

#import "bloodkit_internal.h"
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreVideo/CoreVideo.h>
#import <IOSurface/IOSurfaceRef.h>
#if !TARGET_OS_IPHONE
#import <IOSurface/IOSurfaceObjC.h>
#endif
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <math.h>
#import <fcntl.h>
#import <os/lock.h>
#import <pthread.h>
#import <sys/resource.h>
#import <sys/stat.h>
#import <stdatomic.h>
#import <string.h>
#import <stdlib.h>

// Custom hosts can omit -framework IOSurface. Blood's Git dependency builds
// disable inline assembly and link IOSurface through package.blood.
#if __has_extension(gnu_asm)
__asm__(".linker_option \"-framework\", \"IOSurface\"");
#endif

static const uint8_t kBkShadersMetallib[] = {
#if TARGET_OS_SIMULATOR
    #embed "../ios/shaders_iossim.metallib"
#elif TARGET_OS_IPHONE
    #embed "../ios/shaders_ios.metallib"
#else
    #embed "shaders.metallib"
#endif
};

#include "metal/01_engine_and_atlas.inc"
#include "metal/02_pipelines.inc"
#include "metal/03_lifecycle.inc"
#include "metal/04_layer_encoder.inc"
#include "metal/05_frame_graph.inc"
#include "metal/06_tiles_and_metrics.inc"
#include "metal/07_text_and_symbols.inc"
#include "metal/08_text_wrapping.inc"
#include "metal/09_textures.inc"
#include "metal/10_image_watches_and_http.inc"
#include "metal/11_video.inc"
#include "metal/12_sorting_and_motion.inc"
#include "metal/13_storage_and_formatting.inc"
#include "metal/14_queues_and_worker.inc"
