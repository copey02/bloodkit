"""Build a private workspace whose headless windows run the Metal commands they would present."""
import argparse
from pathlib import Path
import shutil
import subprocess


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def toolchain():
    return subprocess.check_output([ROOT / "scripts/workspace-toolchain.sh"], text=True).strip()


def replace(file, anchor, replacement):
    text = file.read_text()
    if text.count(anchor) != 1:
        raise ValueError(f"Expected one occurrence of {anchor!r} in {file}")
    file.write_text(text.replace(anchor, replacement))


def stage(ws):
    if ws.exists():
        raise ValueError(f"Choose an unused workspace path: {ws}")
    pin = toolchain()
    ws.mkdir()
    shutil.copytree(ROOT / "bloodkit", ws / "bloodkit")
    (ws / "layoutbench/src").mkdir(parents=True)
    shutil.copyfile(HERE / "package.blood", ws / "layoutbench/package.blood")
    shutil.copyfile(HERE / "main.blood", ws / "layoutbench/src/main.blood")
    (ws / "workspace.blood").write_text(
        f'Workspace {{\n    toolchain: "{pin}"\n    members: ["bloodkit", "layoutbench"]\n}}\n'
    )
    kit = ws / "bloodkit"
    shutil.copyfile(HERE / "bench.blood", kit / "src/layout_bench.blood")
    shutil.copyfile(HERE / "driver.m", kit / "mac/layout_bench.m")
    replace(kit / "package.blood", "c_sources: [", 'c_sources: ["mac/layout_bench.m", ')

    # A headless window has no drawable, so its present would return before encoding anything.
    rendering = kit / "mac/appkit/rendering.inc"
    line = "if (slot && slot->test_surfaces && hdr) bk_test_note_present(slot->test_surfaces, hdr, ui, ui_count);"
    replace(rendering, line, """extern uint32_t bk_layout_present(BkMetalEngine *, const BkFrameHeader *, const BkUIInstance *, size_t,
                                      const BkCardInstance *, size_t, const BkGlyphInstance *, size_t,
                                      const BkCutoutUniforms *, size_t);
    if (slot && slot->is_headless && slot->metal && hdr)
        return bk_layout_present(slot->metal, hdr, ui, ui_count, cards, card_count, glyphs, glyph_count, cutouts, cutout_count);""")
    # Only the staged benchmark submitter may supply timing for this present. The engine is opaque to driver.m.
    metal = kit / "mac/metal/06_tiles_and_metrics.inc"
    line = "        if (!eng->benchDstTex ||"
    replace(metal, line, "        eng->lastGpuValid = NO;\n" + line)
    line = "        eng->lastCpuMs = (tSubmit - t0) * 1000.0;"
    replace(metal, line, "        if (cmdBuf.status != MTLCommandBufferStatusCompleted) return 0;\n" + line)
    # A phone has three pixels to a point, in its window as on its pages, and its own fonts and layout.
    replace(rendering, ".backing_scale = 1.0f", ".backing_scale = 3.0f")
    replace(kit / "mac/appkit/windows.inc", "    slot->backing_scale = 2.0f;",
            "    extern uint32_t bk_layout_platform(void);\n"
            "    slot->backing_scale = bk_layout_platform() == BK_PLATFORM_MACOS ? 2.0f : 3.0f;")
    services = kit / "mac/appkit/system_services.inc"
    replace(services, "    return BK_PLATFORM_MACOS;",
            "    extern uint32_t bk_layout_platform(void);\n    return bk_layout_platform();")
    # Folded is compact, as on an iPhone. The Mac host only knows regular.
    line = "uint32_t bk_horizontal_size_class(uint64_t handle) {\n    (void)handle;\n"
    replace(services, line, line + "    BkWindowSlot *slot = bk_slot_get(handle);\n"
            "    if (slot && slot->width_pt < 660.0f) return 1u;\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("workspace", type=Path)
    stage(parser.parse_args().workspace)
