"""Build a private instrumented workspace and deterministic local covers."""
import argparse
from pathlib import Path
import shutil
import struct
import subprocess
import zlib


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def toolchain():
    return subprocess.check_output([ROOT / "scripts/workspace-toolchain.sh"], text=True).strip()


def replace(file, anchor, replacement):
    text = file.read_text()
    if text.count(anchor) != 1:
        raise ValueError(f"Expected one occurrence of {anchor!r} in {file}")
    file.write_text(text.replace(anchor, replacement))


def stage(ws, retain_all):
    if ws.exists():
        raise ValueError(f"Choose an unused workspace path: {ws}")
    pin = toolchain()
    ws.mkdir()
    shutil.copytree(ROOT / "bloodkit", ws / "bloodkit")
    shutil.copytree(ROOT / "scripts", ws / "scripts")
    (ws / "albums/src").mkdir(parents=True)
    shutil.copyfile(HERE / "package.blood", ws / "albums/package.blood")
    shutil.copyfile(HERE / "app.blood", ws / "albums/src/app.blood")
    (ws / "workspace.blood").write_text(
        f'Workspace {{\n    toolchain: "{pin}"\n    members: ["bloodkit", "albums"]\n}}\n'
    )
    kit = ws / "bloodkit"
    src = kit / "src"
    shutil.copyfile(HERE / "driver.m", kit / "mac/albums.m")
    replace(kit / "package.blood", 'c_sources: [', 'c_sources: ["mac/albums.m", ')

    # The control is a separate build of the same grid, able to hold all 320 covers.
    if retain_all:
        runtime = src / "ui_runtime.blood"
        replace(runtime, "UI_PHOTO_CACHE_MAX: u64 = 256u64", "UI_PHOTO_CACHE_MAX: u64 = 320u64")
        replace(runtime, "UI_PHOTO_PIXELS_MAX: f32 = 16.0e6", "UI_PHOTO_PIXELS_MAX: f32 = 20971520.0")
        replace(kit / "mac/albums.m", "RetainAll = 0", "RetainAll = 1")

    # Instrument the existing calls. Both hosts run the same declarative grid.
    replace(src / "ffi.blood", 'pub extern service BkHost {', '''pub extern service BkHost {
    fn albums_begin(handle: u64) = "bk_albums_begin"
    fn albums_lookup(index: u64, texture: u32, entries: u64, seconds: f64) = "bk_albums_lookup"
    fn albums_request(req: u32, path: [u8]) = "bk_albums_request"
    fn albums_received(req: u32, texture: u32, w: f32, h: f32, seconds: f64) = "bk_albums_received"
    fn albums_forget(req: u32, texture: u32) = "bk_albums_forget"''')
    for host in ("mac", "ios"):
        render = src / f"ui_runtime_{host}_render.blood"
        line = "let max_px = ui_photo_cover_px(gm.tile_w, gm.art_h, ctx.scale)"
        replace(render, line, line + "\n    BkHost.albums_begin(ctx.handle)")
        line = "let pic = ui_load_photo_info(mut rt, ctx.handle, item.image_path, max_px)"
        replace(render, line, "let began = host_time_seconds()\n            " + line +
                "\n            BkHost.albums_lookup(item.index, pic.0, rt.photo_cache.len(), host_time_seconds() - began)")
    photos = src / "ui_runtime_photos.blood"
    line = "let _ = texture_load_file_async(win_handle, req_id, path, max_px)"
    replace(photos, line, "BkHost.albums_request(req_id, pb.view_of())\n    " + line)
    line = "let path = rt.photo_cache[i].path.clone()"
    replace(photos, line, "BkHost.albums_forget(rt.photo_cache[i].req_id, rt.photo_cache[i].tex_id)\n    " + line)
    line = "priv fn ui_picture_loaded(mut rt: UiWindowRuntime, win_handle: u64, ev: Event) needs { BkHost } {"
    replace(photos, line, line + """
    let began = host_time_seconds()
    albums_accept(mut rt, win_handle, ev)
    BkHost.albums_received(ev.b, ev.a, ev.x, ev.y, host_time_seconds() - began)
}

""" + line.replace("ui_picture_loaded", "albums_accept"))
    # Check the encoder's actual binding as well as the card's requested texture ID.
    encoder = kit / "mac/metal/04_layer_encoder.inc"
    line = "[enc setFragmentTexture:tex0 atIndex:0];"
    replace(encoder, line, line + """
                    extern void bk_albums_bound(uint32_t, bool);
                    if (mode == 1u) bk_albums_bound(bindId, tex0 && tex0 != eng->dummyTex1x1);""")

    # Observe submitted artwork, including Catalyst's hosted page layer.
    metal = kit / "mac/metal/05_frame_graph.inc"
    line = "eng->lastDrawCalls = draws;"
    replace(metal, line, line + """
        extern void bk_albums_submit(const BkFrameHeader *, const BkCardInstance *, size_t);
        bk_albums_submit(hdr, cards, card_count);""")


def png(side, i):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    # A unique opaque color with a contrasting stripe. No artwork downloads.
    color = bytes([32 + 24 * (i % 8), 32 + 24 * (i // 8 % 8), 32 + 44 * (i // 64)])
    row = b"\x00" + bytes(255 - x for x in color) * (side // 8) + color * (side - side // 8)
    header = struct.pack(">IIBBBBB", side, side, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(row * side)) + chunk(b"IEND", b"")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("workspace", type=Path)
    parser.add_argument("--retain-all", action="store_true")
    args = parser.parse_args()
    workspace = args.workspace
    stage(workspace, args.retain_all)
    for size in (128, 256):
        folder = workspace / str(size)
        folder.mkdir()
        for number in range(320):
            (folder / f"{number}.png").write_bytes(png(size, number))
