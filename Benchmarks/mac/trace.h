// Only included in the temporary copies made by run.py.
#pragma once
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <time.h>

extern NSUInteger bench_requested_drawables;
void bench_mark(const char *kind, double when, double a, double b);
void bench_acquired(double start, double end, uint64_t cpuStart);
void bench_retire(double start);
void bench_submit(id<MTLCommandBuffer> cmd, id<CAMetalDrawable> drawable);
void bench_committed(void);
