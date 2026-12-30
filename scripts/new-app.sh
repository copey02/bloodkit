#!/usr/bin/env bash
# Generate a ready-to-build declarative BloodKit starter app (`draw` + `on`)
# for macOS, iPhone, iPhone Duo, and iPadOS.
#
# Usage:
#   ./scripts/new-app.sh NAME BUNDLE_ID DIR [--accent RRGGBB[,DARK_RRGGBB]] [--background-audio]
# Example:
#   ./scripts/new-app.sh FieldNotes com.example.fieldnotes ../field-notes
set -euo pipefail

misuse() { echo "bk new: $1" >&2; echo "Run 'bk new --help' to see how to use it." >&2; exit 2; }
ACCENT="" BACKGROUND_AUDIO=0
ARGS=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --accent)
            [[ "${2:-}" =~ ^[0-9a-fA-F]{6}(,[0-9a-fA-F]{6})?$ ]] || misuse "--accent takes RRGGBB or RRGGBB,DARK_RRGGBB in hexadecimal."
            ACCENT="$2"; shift ;;
        --background-audio) BACKGROUND_AUDIO=1 ;;
        *) ARGS+=("$1") ;;
    esac
    shift
done
[[ ${#ARGS[@]} -eq 3 ]] || misuse "it takes a name, a bundle id and a folder, but got ${#ARGS[@]} argument(s)."
APP_NAME="${ARGS[0]}"
BUNDLE_ID="${ARGS[1]}"
OUT_DIR="${ARGS[2]}"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BLOODKIT_REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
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
/usr/bin/python3 -B "$SCRIPT_DIR/bk_vendor.py" "$OUT_ABS"

# Only the build folder at the top: one named build among the sources belongs to the app.
cat > "$OUT_ABS/.gitignore" <<'EOF'
/build/
.blood/
.build/
bk_entry_gen.blood
.DS_Store
/.bk-upgrade-state.json
EOF

cat > "$OUT_ABS/workspace.blood" <<EOF
Workspace {
    toolchain: "$TOOLCHAIN"
    members: ["__PKG_NAME__", "vendor/bloodkit"]
}
EOF

# The manifest and the sources come straight from recipes/starter, with the app's own name, namespace and title.
python3 - "$STARTER" "$OUT_ABS/$PKG_NAME" "$PKG_NAME" <<'PY'
import pathlib, sys
starter, dest, pkg = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3]
changes = {
    "package.blood": [("/// Add or toggle list items — executable BloodKit recipe.",
                       "/// __APP_NAME__ — Declarative BloodKit app for macOS, iPhone, iPhone Duo & iPadOS."),
                      ('name: "recipe_starter"', 'name: "__PKG_NAME__"')],
    "src/state.blood": [("namespace recipe_starter", "namespace " + pkg),
                        ('pub const APP_TITLE: str = "Starter"', 'pub const APP_TITLE: str = "__APP_TEXT__"')],
    "src/draw.blood": [("namespace recipe_starter", "namespace " + pkg)],
    "src/tests.blood": [("namespace recipe_starter", "namespace " + pkg)],
}
for name, pairs in changes.items():
    text = (starter / name).read_text(encoding="utf-8")
    for old, new in pairs:
        if old not in text:
            sys.exit(f"bk new: recipes/starter/{name} no longer has: {old}")
        text = text.replace(old, new, 1)
    (dest / name).write_text(text, encoding="utf-8")
PY

# Replace each placeholder once, even when the name itself contains another placeholder.
python3 - "$OUT_ABS" "$APP_NAME" "$PKG_NAME" "$BUNDLE_ID" "$(bk_blood_text "$APP_NAME")" "$ACCENT" "$BACKGROUND_AUDIO" <<'PY'
import json, os, re, sys
root, app_name, pkg_name, bundle_id, app_text, accent, audio = sys.argv[1:]
settings = {"app": pkg_name, "name": app_name, "bundle_id": bundle_id}
if accent:
    settings["accent"] = accent
if audio == "1":
    settings["ios"] = {"background_audio": True}
with open(os.path.join(root, "bk.json"), "w", encoding="utf-8") as f:
    json.dump(settings, f, indent=2, ensure_ascii=False)
    f.write("\n")

values = {"__APP_NAME__": app_name, "__APP_TEXT__": app_text, "__PKG_NAME__": pkg_name}
token = re.compile("|".join(values))
targets = [
    os.path.join(root, "workspace.blood"),
    os.path.join(root, pkg_name, "package.blood"),
    os.path.join(root, pkg_name, "src", "state.blood"),
    os.path.join(root, pkg_name, "src", "draw.blood"),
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
echo "  ./bin/bk recipe list # Verified idioms (bk recipe show <id>)"
echo "  ./bin/bk dev mac     # Watch, rebuild on save & relaunch macOS app (keeps state)"
echo "  ./bin/bk dev ios     # Watch, rebuild on save & relaunch iOS Simulator app"
echo "  ./bin/bk run mac     # Release build & launch native macOS .app"
echo "  ./bin/bk run ios     # Release build & launch native iOS Simulator .app"
echo ""
echo "./bin/bk --help lists the other commands."
