// All six rates are multiples of a quarter frame. Keep that fraction on
// the render thread so a buffer boundary never rounds the position down.
static void cadence_render(CadenceBus *s, float *left, float *right, uint32_t count) {
    const uint64_t cue = s->cue;
    const bool jump = s->applied != cue;
    uint32_t at = (uint32_t)(jump ? cue : s->head);
    uint32_t phase = jump ? 0 : s->phase;
    const uint32_t stride = s->stride;
    const uint32_t step = stride ? stride : 4;
    const uint32_t end = s->stopped || s->paused ? 0 : s->frames;
    s->applied = cue;

    float a = s->levelNow[0], b = s->levelNow[1];
    const float level = s->level;
    const float first = fmaxf(0.0f, level), second = fmaxf(0.0f, -level);
    if (level != s->target) {
        s->target = level;
        s->ramp = (18 * CADENCE_HZ + 500) / 1000;
    }
    uint32_t n = 0;
    while (n < count && at < end) {
        if (s->ramp) {
            a += (first - a) / s->ramp;
            b += (second - b) / s->ramp;
            s->ramp--;
        }
        const float t = phase * 0.25f;
        const uint32_t next = at + 1 < end ? at + 1 : at;
        for (int channel = 0; channel < 2; channel++) {
            const float *original = s->pcm[0][channel], *air = s->pcm[1][channel];
            const float x = a * original[at] + b * air[at];
            const float y = a * original[next] + b * air[next];
            (channel ? right : left)[n] = x + t * (y - x);
        }
        phase += step;
        at += phase / 4;
        phase %= 4;
        n++;
    }
    s->levelNow[0] = a;
    s->levelNow[1] = b;
    s->phase = phase;
    memset(left + n, 0, sizeof(float) * (count - n));
    memset(right + n, 0, sizeof(float) * (count - n));
    s->head = (cue & 0xffffffff00000000ull) | MIN(at, s->frames);
}
