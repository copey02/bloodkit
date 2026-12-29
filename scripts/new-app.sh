#!/usr/bin/env bash
# Generate a ready-to-build declarative BloodKit starter app (`draw` + `on`)
# for macOS, iPhone, iPhone Duo, and iPadOS.
#
# Usage:
#   ./scripts/new-app.sh NAME BUNDLE_ID DIR
# Example:
#   ./scripts/new-app.sh FieldNotes com.example.fieldnotes ../field-notes
set -euo pipefail

if [[ $# -ne 3 ]]; then
    echo "Usage: $0 NAME BUNDLE_ID DIR" >&2
    echo "Example: $0 FieldNotes com.example.fieldnotes ../field-notes" >&2
    exit 1
fi

APP_NAME="$1"
BUNDLE_ID="$2"
OUT_DIR="$3"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BLOODKIT_REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
BLOODKIT_PKG="$BLOODKIT_REPO/bloodkit"
STARTER="$BLOODKIT_REPO/recipes/starter"
TOOLCHAIN="$("$SCRIPT_DIR/workspace-toolchain.sh")"
source "$SCRIPT_DIR/app-metadata.sh"
bk_check_app_identity "$APP_NAME" "$BUNDLE_ID"
/usr/bin/python3 -B "$SCRIPT_DIR/bk_app.py" identity "$APP_NAME" "$BUNDLE_ID"  # the app's own bk has to take them too

# Sanitize APP_NAME into a valid lowercase Blood package identifier (e.g. "Field Notes" -> "field_notes")
PKG_NAME="$(python3 - "$APP_NAME" <<'PY'
import re, sys
s = sys.argv[1].strip()
s = re.sub(r'([a-z0-9])([A-Z])', r'\1_\2', s)
s = re.sub(r'[^a-zA-Z0-9]+', '_', s).strip('_').lower()
# Keep the product name, but give its sources a separate folder and a usable Blood namespace.
reserved = set("""
    bin build docs scripts vendor bloodkit std
    break const continue else enum false fn for if let loop match move mut namespace priv
    recur region return self struct test true while
""".split())
if not s or not s[0].isalpha() or s in reserved:
    s = 'app_' + s
print(s)
PY
)"

if [[ -e "$OUT_DIR" && -n "$(ls -A "$OUT_DIR" 2>/dev/null || true)" ]]; then
    echo "error: destination directory '$OUT_DIR' already exists and is not empty" >&2
    exit 1
fi

mkdir -p "$OUT_DIR/$PKG_NAME/src" "$OUT_DIR/bin" "$OUT_DIR/scripts" "$OUT_DIR/vendor" "$OUT_DIR/docs"
OUT_ABS="$(cd "$OUT_DIR" && pwd)"
VENDOR="$OUT_ABS/vendor/bloodkit"
rsync -a --exclude='.blood/' --exclude='.DS_Store' "$BLOODKIT_PKG/" "$VENDOR/"
cp "$BLOODKIT_REPO/LICENSE" "$BLOODKIT_REPO/THIRD-PARTY-NOTICES.md" "$VENDOR/"
# An unpacked release may itself be inside another Git checkout.
if [[ -e "$BLOODKIT_REPO/.git" ]]; then
    git -C "$BLOODKIT_REPO" describe --always --dirty > "$VENDOR/VERSION"
elif [[ -s "$BLOODKIT_REPO/VERSION" ]]; then
    cp "$BLOODKIT_REPO/VERSION" "$VENDOR/"
fi

cp "$BLOODKIT_REPO/scripts/gen-entry.sh" \
   "$BLOODKIT_REPO/scripts/app-metadata.sh" \
   "$BLOODKIT_REPO/scripts/build-mac.sh" \
   "$BLOODKIT_REPO/scripts/build-ios.sh" \
   "$BLOODKIT_REPO/scripts/archive-ios.sh" \
   "$BLOODKIT_REPO/scripts/look-ios.sh" \
   "$BLOODKIT_REPO/scripts/look-mac.sh" \
   "$BLOODKIT_REPO/scripts/audit.sh" \
   "$BLOODKIT_REPO/scripts/contact-sheet.m" \
   "$BLOODKIT_REPO/scripts/bundle-app.sh" \
   "$BLOODKIT_REPO/scripts/accent-color.sh" \
   "$BLOODKIT_REPO/scripts/compile-metallib.sh" \
   "$BLOODKIT_REPO/scripts/dev.sh" \
   "$BLOODKIT_REPO/scripts/dev_loop.py" \
   "$BLOODKIT_REPO/scripts/bk_dev_ctl.py" \
   "$BLOODKIT_REPO/scripts/"{bk_api,bk_lint,diagnostics,bk_diag,bk_recipe,bk_verify,verify_plan}.py \
   "$BLOODKIT_REPO/scripts/bk_app.py" \
   "$BLOODKIT_REPO/scripts/"{bk_mcp,store_audit,bk_plan,trace_dx}.py \
   "$BLOODKIT_REPO/scripts/doctor.sh" \
   "$OUT_ABS/scripts/"
mkdir -p "$OUT_ABS/scripts/look"
cp "$BLOODKIT_REPO/scripts/look/mac_harness.m" "$OUT_ABS/scripts/look/"
cp "$BLOODKIT_REPO/bin/bk" "$OUT_ABS/bin/bk"
chmod +x "$OUT_ABS/bin/bk" "$OUT_ABS/scripts/"*.sh

# 17 executable, compiler-verified recipes, copied read-only for `bk recipe`.
if [[ -d "$BLOODKIT_REPO/recipes" ]]; then
    rsync -a "$BLOODKIT_REPO/recipes/" "$OUT_ABS/recipes/"
fi

if [[ -f "$BLOODKIT_REPO/AGENTS.md" ]]; then
    cp "$BLOODKIT_REPO/AGENTS.md" "$OUT_ABS/AGENTS.md"
    ln -sf AGENTS.md "$OUT_ABS/CLAUDE.md"
fi
if [[ -f "$BLOODKIT_REPO/docs/API.md" ]]; then
    cp "$BLOODKIT_REPO/docs/llms.txt" "$OUT_ABS/docs/"
    cp "$BLOODKIT_REPO/docs/API.md" "$OUT_ABS/docs/API.md"
fi
if [[ -f "$BLOODKIT_REPO/docs/LOW_LEVEL_API.md" ]]; then
    cp "$BLOODKIT_REPO/docs/LOW_LEVEL_API.md" "$OUT_ABS/docs/LOW_LEVEL_API.md"
fi

# Only the build folder at the top: one named build among the sources belongs to the app.
cat > "$OUT_ABS/.gitignore" <<'EOF'
/build/
.blood/
.build/
bk_entry_gen.blood
.DS_Store
EOF

cat > "$OUT_ABS/workspace.blood" <<EOF
Workspace {
    toolchain: "$TOOLCHAIN"
    members: ["__PKG_NAME__", "vendor/bloodkit"]
}
EOF

cat > "$OUT_ABS/$PKG_NAME/package.blood" <<'EOF'
/// __APP_NAME__ — Declarative BloodKit app for macOS, iPhone, iPhone Duo & iPadOS.
Package {
    name: "__PKG_NAME__"
    caps: [.Env, .Fs, .Stdio]
    deps: [
        Dep { name: "bloodkit", allow_ffi: true },
    ]
    ffi: .Some { value: Ffi {
        symbols: ["bk_macos_live_tick", "bk_ios_app_*", "bk_app_work"]
    } }
}
EOF

# The 53-line starter comes straight from recipes/starter, with the app's namespace and title.
python3 - "$STARTER" "$OUT_ABS/$PKG_NAME" "$PKG_NAME" <<'PY'
import pathlib, sys
starter, dest, pkg = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3]
src = dest / "src"
src.mkdir(parents=True, exist_ok=True)
for name in ("state.blood", "draw.blood", "tests.blood"):
    text = (starter / "src" / name).read_text()
    text = text.replace("namespace recipe_starter", "namespace " + pkg, 1)
    text = text.replace('pub const APP_TITLE: str = "Starter"', 'pub const APP_TITLE: str = "__APP_TEXT__"', 1)
    (src / name).write_text(text)
PY

cat > "$OUT_ABS/bk.json" <<'EOF'
{
  "app": "__PKG_NAME__",
  "name": __APP_JSON__,
  "bundle_id": "__BUNDLE_ID__"
}
EOF

# Replace each placeholder once, even when the name itself contains another placeholder.
python3 - "$OUT_ABS" "$APP_NAME" "$PKG_NAME" "$BUNDLE_ID" "$(bk_blood_text "$APP_NAME")" <<'PY'
import json, os, re, sys
root, app_name, pkg_name, bundle_id, app_text = sys.argv[1:]
values = {"__APP_NAME__": app_name, "__APP_TEXT__": app_text, "__APP_JSON__": json.dumps(app_name, ensure_ascii=False),
          "__PKG_NAME__": pkg_name, "__BUNDLE_ID__": bundle_id}
token = re.compile("|".join(values))
targets = [
    os.path.join(root, "workspace.blood"),
    os.path.join(root, pkg_name, "package.blood"),
    os.path.join(root, pkg_name, "src", "state.blood"),
    os.path.join(root, pkg_name, "src", "draw.blood"),
    os.path.join(root, "bk.json"),
]
for path in targets:
    with open(path, "r", encoding="utf-8") as f:
        s = f.read()
    s = token.sub(lambda m: values[m[0]], s)
    with open(path, "w", encoding="utf-8") as f:
        f.write(s)
PY

echo "Created BloodKit starter app '$APP_NAME' (package '$PKG_NAME', bundle '$BUNDLE_ID') in $OUT_ABS"
echo ""
echo "Next steps:"
printf '  cd %q\n' "$OUT_DIR"
echo "  ./bin/bk doctor      # Verify Blood, Xcode, SDKs & Simulator setup"
echo "  ./bin/bk test        # Type check & run unit tests"
echo "  ./bin/bk recipe list # 17 verified idioms (bk recipe show <id>)"
echo "  ./bin/bk dev mac     # Watch, rebuild on save & relaunch macOS app (keeps state)"
echo "  ./bin/bk dev ios     # Watch, rebuild on save & relaunch iOS Simulator app"
echo "  ./bin/bk run mac     # Release build & launch native macOS .app"
echo "  ./bin/bk run ios     # Release build & launch native iOS Simulator .app"
echo ""
echo "./bin/bk --help lists the other commands."
