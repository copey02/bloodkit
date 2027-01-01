        // Snapshot the photograph first, using the existing half-resolution
        // pyramid for the glass cards. Keep sceneTex writable, so no shader
        // reads from its own color attachment. Then blur the rows for the
        // pinned controls. Reuse both results until the scene hash changes.
        for (int pass = 0; pass < (cairnRows ? 2 : 1); ++pass) {
            if (pass == 1) {
                MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
                rp.colorAttachments[0].texture = eng->sceneTex;
                rp.colorAttachments[0].loadAction = MTLLoadActionLoad;
                rp.colorAttachments[0].storeAction = MTLStoreActionStore;
                id<MTLRenderCommandEncoder> enc = [cmdBuf renderCommandEncoderWithDescriptor:rp];
                [enc setViewport:(MTLViewport){0, 0, (double)pxW, (double)pxH, 0, 1}];
                for (int l = 1; l <= 2; ++l) {
                    bk_encode_layer(eng, enc, l, hdr, &frameU, uiBuf, cardBuf, cards, glyphBuf,
                                    glyphsPacked, eng->glassMipTex, eng->glassMipTex, &drawCalls);
                }
                [enc endEncoding];
            }
