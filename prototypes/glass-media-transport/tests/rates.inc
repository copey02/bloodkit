// Run in Cadence's real offline AVAudioEngine graph. Use an odd number
// of half frames per buffer at 0.75 and 1.25 to catch phase truncation.
static void rates(uint32_t key, BKCadenceOutput *out, AVAudioPCMBuffer *buffer) {
    CadenceBus *bus = &out->samples->bus;
    const float speeds[] = {0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 2.0f};
    bk_cadence_set(key, 12.0, 1, 0, 1);
    const uint64_t cue = bus->cue;
    double position = 12.0 * CADENCE_HZ;
    for (int i = 0; i < 6; i++) {
        bk_cadence_rate(key, speeds[i]);
        for (int r = 0; r < 3; r++) {
            render(out, buffer);
            for (int j = 0; j < 882; j++) {
                const int at = (int)position;
                const double t = position - at;
                for (int c = 0; c < 2; c++) {
                    const float *pcm = bus->pcm[0][c];
                    const double value = pcm[at] * (1-t) + pcm[at+1] * t;
                    assert(fabs(buffer.floatChannelData[c][j] - value) < 0.0001);
                }
                position += speeds[i];
            }
            assert(bus->cue == cue && (uint32_t)bus->head == (uint32_t)position);
            assert(bus->phase == (uint32_t)(position * 4) % 4);
        }
    }
    bk_cadence_set(key, 96.0 - 3.0 / CADENCE_HZ, 1, 0, 1);
    render(out, buffer);
    assert(bk_cadence_time(key) == 96);
    for (int j = 2; j < 882; j++) assert(buffer.floatChannelData[0][j] == 0);
    bk_cadence_rate(key, 0.75f);
    bk_cadence_set(key, 12, 1, 0, 1);
    render(out, buffer);
    assert(bus->phase == 2);
    bk_cadence_set(key, -1, 1, 0, 0);
    render(out, buffer);
    assert(bus->phase == 2);
    bk_cadence_set(key, 32, 1, 0, 1);
    bk_cadence_rate(key, 1);
    render(out, buffer);
    assert(bus->phase == 0 && (uint32_t)bus->head == 32 * CADENCE_HZ + 882);
    puts("All six rates match source samples across render blocks, seeks and the last partial block");
}
