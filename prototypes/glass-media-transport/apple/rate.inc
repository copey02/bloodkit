void bk_cadence_rate(uint32_t key, float rate) {
    BKCadenceOutput *out = cadence_outputs[@(key)];
    if (!out || !isfinite(rate)) return;
    out->samples->bus.stride = (uint32_t)lroundf(fminf(2.0f, fmaxf(0.5f, rate)) * 4.0f);
}
