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
TOOLCHAIN="$("$SCRIPT_DIR/workspace-toolchain.sh")"
source "$SCRIPT_DIR/app-metadata.sh"
bk_check_app_identity "$APP_NAME" "$BUNDLE_ID"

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
   "$BLOODKIT_REPO/scripts/bundle-app.sh" \
   "$BLOODKIT_REPO/scripts/accent-color.sh" \
   "$BLOODKIT_REPO/scripts/compile-metallib.sh" \
   "$BLOODKIT_REPO/scripts/dev.sh" \
   "$BLOODKIT_REPO/scripts/dev_loop.py" \
   "$BLOODKIT_REPO/scripts/doctor.sh" \
   "$OUT_ABS/scripts/"
cp "$BLOODKIT_REPO/bin/bk" "$OUT_ABS/bin/bk"
chmod +x "$OUT_ABS/bin/bk" "$OUT_ABS/scripts/"*.sh

if [[ -f "$BLOODKIT_REPO/AGENTS.md" ]]; then
    cp "$BLOODKIT_REPO/AGENTS.md" "$OUT_ABS/AGENTS.md"
    ln -sf AGENTS.md "$OUT_ABS/CLAUDE.md"
fi
if [[ -f "$BLOODKIT_REPO/docs/API.md" ]]; then
    cp "$BLOODKIT_REPO/docs/API.md" "$OUT_ABS/docs/API.md"
fi
if [[ -f "$BLOODKIT_REPO/docs/LOW_LEVEL_API.md" ]]; then
    cp "$BLOODKIT_REPO/docs/LOW_LEVEL_API.md" "$OUT_ABS/docs/LOW_LEVEL_API.md"
fi

# Only the build folder at the top: one named build among the sources belongs to the app.
cat > "$OUT_ABS/.gitignore" <<'EOF'
/build/
.blood/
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

cat > "$OUT_ABS/$PKG_NAME/src/state.blood" <<'EOF'
/// Shared state, persistence, sorting, undo, and `on` message handler for __APP_NAME__.
namespace __PKG_NAME__

pub const APP_TITLE: str = "__APP_TEXT__"
pub const STORE_FILE: str = "items.json"
pub const PREF_FAV_ONLY: str = "__BUNDLE_ID__.favorites_only"
pub const PREF_DEF_CAT: str = "__BUNDLE_ID__.default_category"

// Refuse fields this version would silently drop on the next save.
@derive(std.Json, Eq)
@std.Json(deny_unknown_fields)
pub struct NoteItem {
    pub id: u64
    pub title: str
    pub subtitle: str
    pub category: u64
    pub priority: f32
    pub favorite: bool
    pub notes: str
}

@derive(std.Json)
@std.Json(deny_unknown_fields)
pub struct SavedStore {
    pub next_id: u64
    pub items: Vec<NoteItem>
}

pub struct EditConflict {
    pub live: NoteItem
    pub fields: str
    pub attempt: u64
}

pub struct EditDraft {
    pub conflict: Option<EditConflict>
    pub store_revision: u64
    pub edit_id: u64
    pub is_new: bool
    pub title: str
    pub subtitle: str
    pub category: u64
    pub priority: f32
    pub favorite: bool
    pub notes: str
    pub orig_title: str
    pub orig_subtitle: str
    pub orig_category: u64
    pub orig_priority: f32
    pub orig_favorite: bool
    pub orig_notes: str
}

pub struct Data {
    pub load_attempt: u64
    pub load_pending: bool
    pub store_protected: bool
    pub load_error: str
    pub save_pending: bool
    pub save_error: str
    pub store_revision: u64
    pub first_live_id: u64
    pub items_revision: u64
    pub undo_id: u64
    pub retired_undos: std.Set<u64>
    pub removed_by: std.Map<u64, u64>
    pub next_id: u64
    pub items: Vec<NoteItem>
    pub favorites_only: bool
    pub default_category: u64
    pub sort_col: str
    pub sort_asc: bool
}

pub struct Win {
    pub seen_revision: u64
    pub seen_store_revision: u64
    pub tab: str
    pub search: str
    pub selected: bloodkit.SelectionSet
    pub shown_selected_ids: Option<std.Set<str>>
    pub path: bloodkit.NavPath
    pub draft: Option<EditDraft>
}

pub enum Change {
    ReplaceItem(NoteItem, NoteItem),
    RemoveItems(Vec<NoteItem>),
    RestoreItems(Vec<NoteItem>),
}

pub enum Msg {
    LoadSaved,
    StoreLoaded(bloodkit.DataLoadResult),
    StoreSaved(bloodkit.DataSaveResult),
    RetryLoad,
    RetrySave,
    AskReplaceStore,
    ReplaceStore(u64),
    FavPrefLoaded(str),
    CatPrefLoaded(str),
    OpenDetail(u64, str),
    OpenAdd(u64),
    OpenEdit(u64, u64),
    SaveDraft(u64),
    KeepEdits(u64, u64),
    CancelDraft(u64),
    ToggleFavorite(u64, u64),
    Replay(u64, u64, Change),
    DeleteIds(u64, Vec<str>),
    SetSort(str),
    SavePrefs,
    PersistNow(u64),
    AskReset(u64, u64),
    ResetSamples(u64, u64),
}

pub fn category_names() -> Vec<str> {
    let v: Vec<str> = Vec.with_capacity(4u64)
    v.push("General")
    v.push("Work")
    v.push("Ideas")
    v.push("Personal")
    v
}

pub fn category_name(cat: u64) -> str {
    if cat == 1u64 { "Work" }
    else if cat == 2u64 { "Ideas" }
    else if cat == 3u64 { "Personal" }
    else { "General" }
}

pub fn category_symbol(cat: u64) -> str {
    if cat == 1u64 { "briefcase.fill" }
    else if cat == 2u64 { "lightbulb.fill" }
    else if cat == 3u64 { "person.fill" }
    else { "doc.text.fill" }
}

pub fn category_tint(cat: u64) -> bloodkit.UiTint {
    if cat == 1u64 { .Blue }
    else if cat == 2u64 { .Orange }
    else if cat == 3u64 { .Purple }
    else { .Teal }
}

pub fn item_row_id(id: u64) -> str { "item_${id}" }

pub fn seed_items() -> Vec<NoteItem> {
    let v: Vec<NoteItem> = Vec.with_capacity(4u64)
    v.push(NoteItem {
        id: 1u64,
        title: "Welcome to __APP_TEXT__",
        subtitle: "Swipe rows on iOS or right-click on Mac",
        category: 0u64,
        priority: 0.8,
        favorite: true,
        notes: "Built declaratively with draw and on over real Apple UIKit and AppKit controls.",
    })
    v.push(NoteItem {
        id: 2u64,
        title: "Architecture Checklist",
        subtitle: "Sectioned list, dirty sheet, undo, multi-select",
        category: 1u64,
        priority: 0.65,
        favorite: false,
        notes: "State and message handling live in state.blood; UI description lives in draw.blood.",
    })
    v.push(NoteItem {
        id: 3u64,
        title: "Offline Persistence",
        subtitle: "Atomic JSON in Documents / Application Support",
        category: 2u64,
        priority: 0.5,
        favorite: true,
        notes: "Items save automatically via fx.save_data. Preferences use NSUserDefaults.",
    })
    v.push(NoteItem {
        id: 4u64,
        title: "Weekend Packing List",
        subtitle: "Camera, charger, notebook, espresso",
        category: 3u64,
        priority: 0.3,
        favorite: false,
        notes: "Tap Edit to update this item, or swipe left to delete it with Undo support.",
    })
    v
}

pub fn init_data() -> Data {
    Data {
        load_attempt: 0u64,
        load_pending: false,
        store_protected: false,
        load_error: "",
        save_pending: false,
        save_error: "",
        store_revision: 0u64,
        first_live_id: 1u64,
        items_revision: 1u64,
        undo_id: 0u64,
        retired_undos: std.Set.new(),
        removed_by: std.Map.new(),
        next_id: 5u64,
        items: seed_items(),
        favorites_only: false,
        default_category: 0u64,
        sort_col: "Title",
        sort_asc: true,
    }
}

pub fn init_win() -> Win {
    Win {
        seen_revision: 0u64,
        seen_store_revision: 0u64,
        tab: "items",
        search: "",
        selected: bloodkit.SelectionSet.single("item_1"),
        shown_selected_ids: .None,
        path: bloodkit.NavPath.new(),
        draft: .None,
    }
}

pub fn draft_is_dirty(d: EditDraft) -> bool {
    d.title != d.orig_title
        || d.subtitle != d.orig_subtitle
        || d.category != d.orig_category
        || d.priority != d.orig_priority
        || d.favorite != d.orig_favorite
        || d.notes != d.orig_notes
}

pub fn find_item_idx(data: Data, id: u64) -> i64 {
    for i in 0..data.items.len() {
        if data.items[i].id == id { return i.to_i64() }
    }
    -1i64
}

pub fn find_item_idx_by_row_id(data: Data, row_id: str) -> i64 {
    for i in 0..data.items.len() {
        if item_row_id(data.items[i].id) == row_id { return i.to_i64() }
    }
    -1i64
}

priv fn ascii_lower(s: str) -> str {
    let b = std.bytes.of_str(s)
    for i in 0..b.len() {
        if b[i] >= 65u8 && b[i] <= 90u8 { b[i] = b[i] + 32u8 }
    }
    try { std.text.from_utf8(b)? } catch { std.Malformed { .. } => s.clone() }
}

priv fn str_contains(hay: str, needle: str) -> bool {
    if needle.len() == 0u64 { return true }
    let hb = std.bytes.of_str(hay)
    let nb = std.bytes.of_str(needle)
    if nb.len() > hb.len() { return false }
    let limit = hb.len() - nb.len()
    for i in 0..=limit {
        let ok = true
        for j in 0..nb.len() {
            if hb[i + j] != nb[j] { ok = false; break }
        }
        if ok { return true }
    }
    false
}

priv fn str_lt(a: str, b: str) -> bool {
    let ab = std.bytes.of_str(a)
    let bb = std.bytes.of_str(b)
    let n = if ab.len() < bb.len() { ab.len() } else { bb.len() }
    for i in 0..n {
        if ab[i] != bb[i] { return ab[i] < bb[i] }
    }
    ab.len() < bb.len()
}

priv fn matches_item(it: NoteItem, q: str, favorites_only: bool) -> bool {
    if favorites_only && !it.favorite { return false }
    q.len() == 0u64 || str_contains(ascii_lower(it.title), q)
        || str_contains(ascii_lower(it.subtitle), q)
        || str_contains(ascii_lower(category_name(it.category)), q)
}

// Include matching selections outside the viewport.
priv fn visible_selected_ids(data: Data, win: Win) -> std.Set<str> {
    let visible: std.Set<str> = std.Set.new()
    if win.selected.is_empty() || (win.tab != "items" && win.tab != "favorites") { return visible }
    let selected: std.Set<str> = std.Set.new()
    for i in 0..win.selected.items.len() { let _ = selected.insert(win.selected.items[i].clone()) }
    let q = ascii_lower(win.search)
    let only_fav = data.favorites_only || win.tab == "favorites"
    for i in 0..data.items.len() {
        let id = item_row_id(data.items[i].id)
        if selected.contains(id) && matches_item(data.items[i], q, only_fav) {
            let _ = visible.insert(id)
        }
    }
    visible
}

/// Returns filtered and sorted item indices (`want_pinned`: `0` = unpinned, `1` = pinned, `2` = all).
pub fn visible_indices(data: Data, search: str, fav_tab: bool, want_pinned: u32) -> Vec<u64> {
    let q = ascii_lower(search)
    let out: Vec<u64> = Vec.new()
    for i in 0..data.items.len() {
        let it = data.items[i].clone()
        if want_pinned == 1u32 && !it.favorite { continue }
        if want_pinned == 0u32 && it.favorite { continue }
        if matches_item(it, q, data.favorites_only || fav_tab) { out.push(i) }
    }
    // Insertion sort by active sort column
    for i in 1..out.len() {
        let key_idx = out[i]
        let j = i
        while j > 0u64 {
            let a = data.items[out[j - 1u64]].clone()
            let b = data.items[key_idx].clone()
            let swap = if data.sort_col == "Priority" {
                if data.sort_asc { b.priority < a.priority } else { b.priority > a.priority }
            } else if data.sort_col == "Category" {
                let ca = category_name(a.category)
                let cb = category_name(b.category)
                if data.sort_asc { str_lt(cb, ca) } else { str_lt(ca, cb) }
            } else {
                let ta = ascii_lower(a.title)
                let tb = ascii_lower(b.title)
                if data.sort_asc { str_lt(tb, ta) } else { str_lt(ta, tb) }
            }
            if !swap { break }
            out[j] = out[j - 1u64]
            j = j - 1u64
        }
        out[j] = key_idx
    }
    out
}

// Leave a valid next ID after allocating the entire batch.
priv fn has_id_headroom(next_id: u64, count: u64) -> bool {
    count < std.u64.MAX - next_id
}

priv fn decode_store(json: str) -> Option<SavedStore> {
    try {
        let parsed = std.json.decode<SavedStore>(json)?
        // Undo targets rows by ID. A new item must never reuse a saved row's ID.
        if parsed.next_id == 0u64 || parsed.next_id == std.u64.MAX { return .None }
        let seen = std.Set.with_capacity<u64>(parsed.items.len())
        for i in 0..parsed.items.len() {
            let id = parsed.items[i].id
            if id == 0u64 || id >= parsed.next_id || !seen.insert(id) { return .None }
        }
        .Some(parsed)
    } catch { _ => .None }
}

priv fn load_store(mut data: Data, mut fx: bloodkit.Effects<Msg>) {
    data.load_attempt = data.load_attempt + 1u64
    data.load_pending = true
    fx.load_data("store", STORE_FILE)
}

priv fn save_store_fx(mut data: Data, mut fx: bloodkit.Effects<Msg>) {
    if data.load_attempt == 0u64 || data.load_pending || data.store_protected { return }
    let saved = SavedStore { next_id: data.next_id, items: data.items.clone() }
    data.save_pending = true
    fx.save_data("store", STORE_FILE, std.json.encode(saved))
}

priv fn repair_anchor(mut selected: bloodkit.SelectionSet) {
    if !selected.contains(selected.anchor) {
        selected.anchor = if selected.first() is .Some(id) { id } else { "" }
    }
}

priv fn reconcile_selection(data: Data, mut win: Win) {
    // A recovered file can reuse a selection's IDs for unrelated items. Clear it
    // before menu commands and keyboard shortcuts can target the new file.
    if win.seen_store_revision != data.store_revision {
        win.seen_store_revision = data.store_revision
        if data.load_attempt > 1u64 && win.seen_revision != 0u64 {
            win.selected.clear()
            win.path.pop_to_root()
        }
    }
    // Only a deletion or store replacement can make another window's selected IDs stale.
    if win.seen_revision != data.items_revision {
        win.seen_revision = data.items_revision
        let ids = win.selected.ids()
        for i in 0..ids.len() {
            if find_item_idx_by_row_id(data, ids[i]) < 0i64 { win.selected.remove(ids[i]) }
        }
        repair_anchor(mut win.selected)
    }
    // Filtering a row out of the list leaves its open detail on the stack.
    if !win.path.is_empty() && find_item_idx_by_row_id(data, win.path.top_id()) < 0i64 { win.path.pop_to_root() }
}

// Both directions keep the same ID, even after several trips through NSUndoManager.
priv fn register_undo(mut data: Data, label: str, move undo: Change, move redo: Change, mut fx: bloodkit.Effects<Msg>) -> u64 {
    data.undo_id = data.undo_id + 1u64
    fx.undo(label, .Replay(data.store_revision, data.undo_id, undo), .Replay(data.store_revision, data.undo_id, redo))
    data.undo_id
}

priv fn remove_items(mut data: Data, mut win: Win, rids: Vec<str>, replay: Option<u64>, mut fx: bloodkit.Effects<Msg>) -> bool {
    let removed: Vec<NoteItem> = Vec.new()
    let kept: Vec<NoteItem> = Vec.with_capacity(data.items.len())
    for i in 0..data.items.len() {
        let it = data.items[i].clone()
        let rid = item_row_id(it.id)
        let match_del = false
        for j in 0..rids.len() {
            if rids[j] == rid { match_del = true; break }
        }
        if match_del {
            removed.push(it)
        } else {
            kept.push(it)
        }
    }
    if removed.len() == 0u64 { return false }
    let token = if replay is .Some(id) { id } else {
        let label = if removed.len() == 1u64 { "Delete Item" } else { "Delete ${removed.len()} Items" }
        fx.haptic(bloodkit.HAPTIC_RIGID)
        register_undo(mut data, label, .RestoreItems(removed.clone()), .RemoveItems(removed.clone()), mut fx)
    }
    for it in move removed { data.removed_by.insert(it.id, token) }
    data.items = move kept
    data.items_revision = data.items_revision + 1u64
    reconcile_selection(data, mut win)
    true
}

// Check the entire batch before changing any row or consuming a removal token.
priv fn replay_change(mut data: Data, mut win: Win, undo_id: u64, move change: Change, mut fx: bloodkit.Effects<Msg>) -> bool {
    match change {
        .ReplaceItem(expected, updated) => {
            let idx = find_item_idx(data, expected.id)
            if idx < 0i64 || expected.id != updated.id || data.items[idx.to_u64()] != expected { return false }
            data.items[idx.to_u64()] = updated
        }
        .RemoveItems(items) => {
            let rids: Vec<str> = Vec.with_capacity(items.len())
            for i in 0..items.len() {
                let idx = find_item_idx(data, items[i].id)
                if idx < 0i64 || data.items[idx.to_u64()] != items[i] { return false }
                rids.push(item_row_id(items[i].id))
            }
            return remove_items(mut data, mut win, rids, .Some(undo_id), mut fx)
        }
        .RestoreItems(items) => {
            if items.len() == 0u64 { return false }
            let rids: Vec<str> = Vec.with_capacity(items.len())
            for i in 0..items.len() {
                let id = items[i].id
                if id < data.first_live_id || find_item_idx(data, id) >= 0i64 { return false }
                if data.removed_by.lookup(id) != .Some(undo_id) { return false }
                rids.push(item_row_id(id))
            }
            for it in move items {
                let _ = data.removed_by.remove(it.id)
                data.items.push(it)
            }
            win.path.pop_to_root()
            win.selected.clear()
            win.selected.select_all(rids.view_of())
        }
    }
    data.items_revision = data.items_revision + 1u64
    true
}

priv fn merge_field<T: Eq + std.Clone>(name: str, original: T, draft: T, live: T, seen: T, mut conflicts: str) -> T {
    if draft == original { return live.clone() }
    if live != draft && (live != original || live != seen) {
        conflicts = if conflicts == "" { name.clone() } else { "${conflicts}, ${name}" }
    }
    draft.clone()
}

priv fn record_edit(mut data: Data, label: str, before: NoteItem, after: NoteItem, mut fx: bloodkit.Effects<Msg>) {
    if before != after {
        let _ = register_undo(mut data, label, .ReplaceItem(after.clone(), before.clone()),
            .ReplaceItem(before.clone(), after.clone()), mut fx)
    }
}

priv fn save_draft(mut data: Data, mut win: Win, revision: u64, keep_attempt: u64, mut fx: bloodkit.Effects<Msg>) {
    if revision != data.store_revision { return }
    if win.draft is .Some(d) {
        if d.title.len() == 0u64 { return }
        let idx = find_item_idx(data, d.edit_id)
        if d.is_new || d.store_revision != revision || idx < 0i64 {
            // Only the sheet's explicit Save as New can recover an orphaned edit.
            if keep_attempt != 0u64 { return }
            if !has_id_headroom(data.next_id, 1u64) {
                fx.alert("Can’t Add Item", "No more item IDs are available. Your draft is still open.")
                return
            }
            let nid = data.next_id
            data.next_id = data.next_id + 1u64
            let added = NoteItem {
                id: nid,
                title: d.title.clone(),
                subtitle: d.subtitle.clone(),
                category: d.category,
                priority: d.priority,
                favorite: d.favorite,
                notes: d.notes.clone(),
            }
            data.items.push(added.clone())
            win.path.pop_to_root()
            win.selected.set_single(item_row_id(nid))
            let items: Vec<NoteItem> = Vec.with_capacity(1u64)
            items.push(added)
            let _ = register_undo(mut data, "Add Item", .RemoveItems(items.clone()), .RestoreItems(items), mut fx)
        } else {
            let u = idx.to_u64()
            let live = data.items[u].clone()
            // Another edit can even revert a field to its original value after a conflict.
            let seen = if d.conflict is .Some(c) { c.live.clone() } else { live.clone() }
            let fields = ""
            let merged = NoteItem {
                id: live.id,
                title: merge_field("Title", d.orig_title, d.title, live.title, seen.title, mut fields),
                subtitle: merge_field("Subtitle", d.orig_subtitle, d.subtitle, live.subtitle, seen.subtitle, mut fields),
                category: merge_field("Category", d.orig_category, d.category, live.category, seen.category, mut fields),
                priority: merge_field("Priority", d.orig_priority, d.priority, live.priority, seen.priority, mut fields),
                favorite: merge_field("Favorite", d.orig_favorite, d.favorite, live.favorite, seen.favorite, mut fields),
                notes: merge_field("Notes", d.orig_notes, d.notes, live.notes, seen.notes, mut fields),
            }
            // A queued Keep applies only to the conflicts and snapshot the user saw.
            let attempt = 0u64
            let confirmed = false
            if d.conflict is .Some(c) {
                attempt = c.attempt
                confirmed = keep_attempt == attempt && c.live == live && c.fields == fields
            }
            if keep_attempt != 0u64 && keep_attempt != attempt { return }
            if fields != "" && !confirmed {
                let pending = d.clone()
                pending.conflict = .Some(EditConflict { live, fields, attempt: attempt + 1u64 })
                win.draft = .Some(pending)
                return
            }
            record_edit(mut data, "Edit Item", live, merged, mut fx)
            data.items[u] = merged
        }
        data.items_revision = data.items_revision + 1u64
        win.draft = .None
        fx.haptic(bloodkit.HAPTIC_GENERIC)
        save_store_fx(mut data, mut fx)
    }
}

// A queued press or an open confirmation can outlive edits in another window.
priv fn can_reset_samples(data: Data, revision: u64, items_rev: u64, count: u64, mut fx: bloodkit.Effects<Msg>) -> bool {
    if data.store_protected || revision != data.store_revision || items_rev != data.items_revision { return false }
    if !has_id_headroom(data.next_id, count) {
        fx.alert("Can’t Reset Sample Data", "There aren’t enough item IDs for the sample items. Your items are unchanged.")
        return false
    }
    true
}

pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg {
        .LoadSaved => {
            // Startup runs for every window, but the store and preferences are shared.
            if data.load_attempt != 0u64 { return }
            load_store(mut data, mut fx)
            fx.defaults_get("fav_only", PREF_FAV_ONLY)
            fx.defaults_get("def_cat", PREF_DEF_CAT)
        }
        .StoreLoaded(res) => {
            if !data.load_pending { return }
            data.load_pending = false
            data.load_error = match res.state {
                .Missing => if data.store_protected {
                    "items.json is missing. Your edits stay in memory until you replace the file or restore it and retry."
                } else { "" },
                .Empty => "items.json is empty.",
                .Error => if res.error != "" { res.error.clone() } else { "Couldn’t read items.json." },
                .Ok => {
                    if decode_store(res.text) is .Some(parsed) {
                        data.next_id = parsed.next_id
                        data.items = parsed.items
                        ""
                    } else {
                        // A bare empty list needs no IDs. Any other unknown format stays untouched.
                        let empty = try { std.json.decode<Vec<NoteItem>>(res.text)?.len() == 0u64 } catch { _ => false }
                        if empty {
                            data.items = Vec.new()
                            ""
                        } else { "items.json contains invalid JSON, unsupported fields or invalid item IDs." }
                    }
                }
            }
            data.store_protected = data.load_error != ""
            if res.is_ok() && !data.store_protected {
                // Repaired files can reuse IDs from edits made while saving was paused.
                data.store_revision = data.store_revision + 1u64
                data.removed_by = std.Map.new()
                data.first_live_id = 1u64
                data.items_revision = data.items_revision + 1u64
                reconcile_selection(data, mut win)
            }
        }
        .RetryLoad => {
            if data.store_protected && !data.load_pending { load_store(mut data, mut fx) }
        }
        .StoreSaved(res) => {
            data.save_pending = false
            data.save_error = if res.ok { "" } else if res.error != "" { res.error.clone() } else { "Couldn’t save items.json." }
        }
        .RetrySave => {
            if data.save_error != "" && !data.save_pending { save_store_fx(mut data, mut fx) }
        }
        .AskReplaceStore => {
            if data.store_protected && !data.load_pending {
                fx.confirm_destructive("Replace items.json?",
                    "This writes the current items to items.json and resumes autosaving. Any existing file will be permanently replaced.",
                    "Replace File", .ReplaceStore(data.load_attempt))
            }
        }
        .ReplaceStore(attempt) => {
            // A retry in another window invalidates an open confirmation.
            if !data.store_protected || data.load_pending || attempt != data.load_attempt { return }
            data.store_protected = false
            data.load_error = ""
            save_store_fx(mut data, mut fx)
        }
        .FavPrefLoaded(v) => {
            if v == "1" { data.favorites_only = true }
        }
        .CatPrefLoaded(v) => {
            if v == "1" { data.default_category = 1u64 }
            else if v == "2" { data.default_category = 2u64 }
            else if v == "3" { data.default_category = 3u64 }
        }
        .OpenDetail(revision, rid) => {
            if revision != data.store_revision { return }
            let idx = find_item_idx_by_row_id(data, rid)
            if idx >= 0i64 {
                win.selected.set_single(rid.clone())
                win.path.pop_to_root()
                win.path.push(rid, data.items[idx.to_u64()].title.clone())
            }
        }
        .OpenAdd(revision) => {
            if revision != data.store_revision { return }
            win.draft = .Some(EditDraft {
                conflict: .None,
                store_revision: data.store_revision,
                edit_id: 0u64,
                is_new: true,
                title: "",
                subtitle: "",
                category: data.default_category,
                priority: 0.5,
                favorite: false,
                notes: "",
                orig_title: "",
                orig_subtitle: "",
                orig_category: data.default_category,
                orig_priority: 0.5,
                orig_favorite: false,
                orig_notes: "",
            })
        }
        .OpenEdit(revision, id) => {
            if revision != data.store_revision { return }
            let idx = find_item_idx(data, id)
            if idx >= 0i64 {
                let it = data.items[idx.to_u64()].clone()
                win.draft = .Some(EditDraft {
                    conflict: .None,
                    store_revision: data.store_revision,
                    edit_id: it.id,
                    is_new: false,
                    title: it.title.clone(),
                    subtitle: it.subtitle.clone(),
                    category: it.category,
                    priority: it.priority,
                    favorite: it.favorite,
                    notes: it.notes.clone(),
                    orig_title: it.title,
                    orig_subtitle: it.subtitle,
                    orig_category: it.category,
                    orig_priority: it.priority,
                    orig_favorite: it.favorite,
                    orig_notes: it.notes,
                })
            }
        }
        .SaveDraft(revision) => save_draft(mut data, mut win, revision, 0u64, mut fx),
        .KeepEdits(revision, attempt) => save_draft(mut data, mut win, revision, attempt, mut fx),
        .CancelDraft(revision) => {
            if revision != data.store_revision { return }
            win.draft = .None
        }
        .ToggleFavorite(revision, id) => {
            if revision != data.store_revision { return }
            let idx = find_item_idx(data, id)
            if idx >= 0i64 {
                let u = idx.to_u64()
                let before = data.items[u].clone()
                let after = before.clone()
                after.favorite = !before.favorite
                record_edit(mut data, "Toggle Favorite", before, after, mut fx)
                data.items[u] = after
                data.items_revision = data.items_revision + 1u64
                fx.haptic(bloodkit.HAPTIC_LEVEL)
                save_store_fx(mut data, mut fx)
            }
        }
        .Replay(revision, undo_id, change) => {
            // NSUndoManager has already queued the inverse, even if this replay fails.
            if data.retired_undos.contains(undo_id) { return }
            if revision != data.store_revision || !replay_change(mut data, mut win, undo_id, move change, mut fx) {
                let _ = data.retired_undos.insert(undo_id)
                return
            }
            save_store_fx(mut data, mut fx)
        }
        .DeleteIds(revision, rids) => {
            if revision != data.store_revision { return }
            if remove_items(mut data, mut win, rids, .None, mut fx) { save_store_fx(mut data, mut fx) }
        }
        .SetSort(col) => {
            if data.sort_col == col {
                data.sort_asc = !data.sort_asc
            } else {
                data.sort_col = col.clone()
                data.sort_asc = col != "Priority"
            }
        }
        .SavePrefs => {
            fx.defaults_set(PREF_FAV_ONLY, if data.favorites_only { "1" } else { "0" })
            fx.defaults_set(PREF_DEF_CAT, "${data.default_category}")
        }
        .PersistNow(revision) => {
            if revision != data.store_revision { return }
            save_store_fx(mut data, mut fx)
        }
        .AskReset(revision, items_rev) => {
            if !can_reset_samples(data, revision, items_rev, seed_items().len(), mut fx) { return }
            fx.confirm_destructive("Replace All Items with Samples?",
                "This permanently replaces all current items with the default sample items and cannot be undone.",
                "Replace All", .ResetSamples(revision, items_rev))
        }
        .ResetSamples(revision, items_rev) => {
            let fresh = seed_items()
            if !can_reset_samples(data, revision, items_rev, fresh.len(), mut fx) { return }
            // Other windows can still have undo actions for old items. Never reuse their IDs.
            data.removed_by = std.Map.new()
            data.first_live_id = data.next_id
            data.items = move fresh
            data.items_revision = data.items_revision + 1u64
            for i in 0..data.items.len() {
                data.items[i].id = data.next_id
                data.next_id = data.next_id + 1u64
            }
            win.path.pop_to_root()
            win.selected.set_single(item_row_id(data.first_live_id))
            save_store_fx(mut data, mut fx)
        }
    }
}

test "starter_state_undo_sort_and_dirty_sheet" {
    let data = init_data()
    let win = init_win()
    let fx = bloodkit.Effects.new<Msg>()

    // Add via draft sheet + dirty check
    on(mut data, mut win, .OpenAdd(data.store_revision), mut fx)
    if win.draft is .Some(d0) {
        let d = d0.clone()
        assert(!draft_is_dirty(d))
        d.title = "Fresh Roast"
        assert(draft_is_dirty(d))
        win.draft = .Some(d)
    }
    on(mut data, mut win, .SaveDraft(data.store_revision), mut fx)
    assert(data.items.len() == 5u64 && win.draft is .None)
    assert(win.selected.len() == 1u64 && win.selected.contains("item_5"))
    let replay = bloodkit.Effects.new<Msg>()
    on(mut data, mut win, fx.msgs[0].clone(), mut replay)
    assert(data.items.len() == 4u64 && data.removed_by.lookup(5u64) == .Some(data.undo_id))
    on(mut data, mut win, fx.msgs[1].clone(), mut replay)
    assert(data.items.len() == 5u64 && win.selected.contains("item_5") && data.removed_by.len() == 0u64)

    // Multi-select delete + Undo restore
    let del: Vec<str> = Vec.with_capacity(2u64)
    del.push("item_1"); del.push("item_2")
    let deletion = bloodkit.Effects.new<Msg>()
    on(mut data, mut win, .DeleteIds(data.store_revision, del), mut deletion)
    assert(data.items.len() == 3u64)

    on(mut data, mut win, deletion.msgs[0].clone(), mut replay)
    assert(data.items.len() == 5u64 && win.selected.len() == 2u64)
    on(mut data, mut win, deletion.msgs[1].clone(), mut replay)
    assert(data.items.len() == 3u64 && replay.msgs.len() == 0u64)
    assert(data.removed_by.len() == 2u64 && data.undo_id == 2u64 && data.retired_undos.len() == 0u64)

    // Pure declarative draw check (zero BkHost required!)
    let app = bloodkit.App.for_test<Msg>()
    draw(mut data, mut win, mut app)
    assert(app.plan.destinations.len() == 3u64)
    assert(app.plan.settings.enabled)
}

priv fn dispatch_store(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) -> bloodkit.Effects<Msg> {
    draw(mut data, mut win, mut app)
    let fx = bloodkit.Effects.new<Msg>()
    for msg in move std.mem.take(mut app.emitted) { on(mut data, mut win, move msg, mut fx) }
    fx
}

priv fn read_store_result(mut data: Data, mut win: Win, state: bloodkit.DataLoadState, text: str, error: str) {
    let app = bloodkit.App.for_test<Msg>()
    app.inputs.storage.reads.push(bloodkit.DataLoadResult { key: "store", state, text: text.clone(), error: error.clone() })
    let fx = dispatch_store(mut data, mut win, mut app)
    assert(fx.cmds.len() == 0u64 && !data.load_pending)
}

priv fn tap_notice(mut data: Data, mut win: Win, id: str) -> bloodkit.Effects<Msg> {
    let app = bloodkit.App.for_test<Msg>()
    app.inputs.platform = bloodkit.PLATFORM_MACOS
    app.inputs.shown_dest_id = "items"
    app.inputs.clicked_id = id.clone()
    dispatch_store(mut data, mut win, mut app)
}

priv fn assert_no_save(fx: bloodkit.Effects<Msg>) {
    for i in 0..fx.cmds.len() { assert(fx.cmds[i].kind != bloodkit.UI_FX_SAVE_DATA) }
}

priv fn assert_store_save(data: Data, fx: bloodkit.Effects<Msg>) {
    let write = fx.cmds[fx.cmds.len() - 1u64]
    assert(data.save_pending && write.kind == bloodkit.UI_FX_SAVE_DATA)
    assert(write.a == "store" && write.b == STORE_FILE)
    assert(write.c == std.json.encode(SavedStore { next_id: data.next_id, items: data.items.clone() }))
}

priv fn delete_input(menu_id: u32, shortcut: bool) -> bloodkit.App<Msg> {
    let app = bloodkit.App.for_test<Msg>()
    app.inputs.platform = bloodkit.PLATFORM_MACOS
    app.inputs.shown_dest_id = "items"
    if shortcut {
        app.inputs.shortcut_key = "backspace"
        app.inputs.shortcut_mods = bloodkit.MOD_CMD
    } else { app.inputs.menu_action_id = menu_id }
    app
}

test "queued Delete Selected and Command-Backspace do not replace a vanished selection" {
    for shortcut in [false, true] {
        let data = init_data()
        let a = init_win()
        let b = init_win()
        let fx = bloodkit.Effects.new<Msg>()
        on(mut data, mut a, .LoadSaved, mut fx)
        read_store_result(mut data, mut a, .Missing, "", "")
        let shown = bloodkit.App.for_test<Msg>()
        draw(mut data, mut a, mut shown)
        let delete = shown.plan.menus[1].items[3]
        assert(delete.title == "Delete Selected" && delete.enabled)
        let queued = delete_input(delete.menu_id, shortcut)
        on(mut data, mut b, .DeleteIds(data.store_revision, b.selected.ids()), mut fx)
        let ignored = dispatch_store(mut data, mut a, mut queued)
        assert(a.selected.is_empty() && a.selected.anchor == "")
        assert(!queued.plan.menus[1].items[3].enabled && ignored.cmds.len() == 0u64)
        assert(data.items.len() == 3u64)
        for i in 0..3u64 { assert(data.items[i].id == i + 2u64) }
        assert_store_save(data, fx)
    }
}

test "Delete Selected saves only visible removals and Undo selects the restored items" {
    for filtered in [false, true] {
        let data = init_data()
        let win = init_win()
        let fx = bloodkit.Effects.new<Msg>()
        on(mut data, mut win, .LoadSaved, mut fx)
        read_store_result(mut data, mut win, .Missing, "", "")
        win.selected.add("item_2")
        if filtered { win.search = "Welcome" }
        let shown = bloodkit.App.for_test<Msg>()
        draw(mut data, mut win, mut shown)
        let click = delete_input(shown.plan.menus[1].items[3].menu_id, false)
        let deletion = dispatch_store(mut data, mut win, mut click)
        let count = if filtered { 1u64 } else { 2u64 }
        assert(data.items.len() == 4u64 - count)
        for i in 0..data.items.len() { assert(data.items[i].id == i + count + 1u64) }
        assert_store_save(data, deletion)
        let undo = bloodkit.Effects.new<Msg>()
        on(mut data, mut win, deletion.msgs[0].clone(), mut undo)
        assert(data.items.len() == 4u64 && win.selected.len() == count)
        assert(win.selected.contains("item_1") && win.selected.contains("item_2") == !filtered)
        for i in 0..count { assert(data.items[4u64 - count + i].id == i + 1u64) }
        assert_store_save(data, undo)
    }
}

priv fn reset_tap(ios: bool, revision: u64, items_rev: u64) -> bloodkit.App<Msg> {
    let app = bloodkit.App.for_test<Msg>()
    app.inputs.platform = if ios { bloodkit.PLATFORM_IOS } else { bloodkit.PLATFORM_MACOS }
    app.inputs.shown_dest_id = if ios { "settings" } else { "items" }
    app.inputs.pane = "window"
    let pane = if ios { "p/settings" } else { "s" }
    app.inputs.clicked_id = "18${pane}\u{1f}set_reset_${revision}_${items_rev}"
    app
}

test "Settings leaves personal items untouched unless replacement is confirmed" {
    for ios in [true, false] {
        let data = init_data()
        let win = init_win()
        let startup = bloodkit.Effects.new<Msg>()
        on(mut data, mut win, .LoadSaved, mut startup)
        let saved = SavedStore { next_id: 7u64, items: Vec.new() }
        saved.items.push(data.items[0].clone())
        saved.items[0].title = "Personal"
        read_store_result(mut data, mut win, .Ok, std.json.encode(saved), "")
        let before = data.items_revision
        let tap = reset_tap(ios, data.store_revision, before)
        draw(mut data, mut win, mut tap)
        assert(tap.emitted.len() == 1u64 && tap.emitted[0] is .AskReset(_, _))
        let ask = bloodkit.Effects.new<Msg>()
        on(mut data, mut win, tap.emitted[0].clone(), mut ask)
        assert(ask.cmds.len() == 1u64 && ask.cmds[0].kind == bloodkit.UI_FX_CONFIRM_DESTRUCT)
        assert(ask.cmds[0].c == "Replace All" && ask.msgs.len() == 1u64 && ask.msgs[0] is .ResetSamples(_, _))
        assert(!data.save_pending && data.items_revision == before && data.next_id == saved.next_id)
        assert(data.items.len() == 1u64 && data.items[0] == saved.items[0])
        // Cancel delivers no message. A second press can still be confirmed.
        let again = reset_tap(ios, data.store_revision, before)
        let request = dispatch_store(mut data, mut win, mut again)
        assert_no_save(request)
        let confirmed = bloodkit.Effects.new<Msg>()
        on(mut data, mut win, request.msgs[0].clone(), mut confirmed)
        assert(data.items_revision == before + 1u64 && data.items.len() == 4u64)
        assert(data.first_live_id == 7u64 && data.next_id == 11u64)
        for i in 0..data.items.len() { assert(data.items[i].id == 7u64 + i) }
        assert(win.selected.contains("item_7") && win.path.is_empty())
        on(mut data, mut win, request.msgs[0].clone(), mut confirmed)
        assert(confirmed.cmds.len() == 1u64)
        assert_store_save(data, confirmed)
    }
}

// Hosted control events carry the FNV-1a hash of the control ID.
@overflow(wrap)
priv fn control_hash(id: str) -> u32 {
    let hash = 2166136261u32
    for i in 0..id.len() { hash = (hash ^ id.byte(i).to_u32()) * 16777619u32 }
    hash
}

priv fn priority_event(value: f32, ios: bool) -> bloodkit.App<Msg> {
    let app = bloodkit.App.for_test<Msg>()
    app.inputs.platform = if ios { bloodkit.PLATFORM_IOS } else { bloodkit.PLATFORM_MACOS }
    app.inputs.shown_dest_id = "items"
    app.inputs.is_compact = ios
    app.inputs.ctrl_evs.push(bloodkit.UiCtrlInputEv {
        id_hash: control_hash("det_pri_0_1"), kind: 2u32, int_val: 0i64, f32_val: value, f64_val: value.to_f64(), color_val: bloodkit.Color.clear(),
    })
    app
}

test "small priority changes dirty the sheet and save once per detail edit" {
    for ios in [false, true] {
        let data = init_data()
        let win = init_win()
        let fx = bloodkit.Effects.new<Msg>()
        on(mut data, mut win, .LoadSaved, mut fx)
        read_store_result(mut data, mut win, .Missing, "", "")
        on(mut data, mut win, .OpenEdit(0u64, 1u64), mut fx)
        if win.draft is .Some(original) {
            let d = original.clone()
            assert(!draft_is_dirty(d) && d.priority == 0.8)
            d.priority = 0.796
            assert(draft_is_dirty(d))
        } else { assert(false) }
        on(mut data, mut win, .CancelDraft(0u64), mut fx)
        if ios { on(mut data, mut win, .OpenDetail(0u64, "item_1"), mut fx) }
        for i in 0..20u64 {
            let before = data.items_revision
            let app = priority_event(data.items[0].priority - 0.004, ios)
            draw(mut data, mut win, mut app)
            assert(app.emitted.len() == 1u64 && app.emitted[0] is .PersistNow(_))
            assert(data.items_revision == before + 1u64)
            let write = bloodkit.Effects.new<Msg>()
            on(mut data, mut win, app.emitted[0].clone(), mut write)
            assert(write.cmds.len() == 1u64)
            assert_store_save(data, write)
            let idle = bloodkit.App.for_test<Msg>()
            draw(mut data, mut win, mut idle)
            assert(idle.emitted.len() == 0u64 && data.items_revision == before + 1u64)
        }
        assert((data.items[0].priority - 0.72).abs() < 0.00001)
    }
}

test "a missing file keeps the samples and the first edit autosaves" {
    let data = init_data()
    let win = init_win()
    let startup = bloodkit.App.for_test<Msg>()
    startup.inputs.is_startup = true
    let fx = dispatch_store(mut data, mut win, mut startup)
    assert(fx.cmds[0].kind == bloodkit.UI_FX_LOAD_DATA && fx.cmds[0].a == "store" && fx.cmds[0].b == STORE_FILE)
    on(mut data, mut win, .PersistNow(data.store_revision), mut fx)
    assert_no_save(fx)
    read_store_result(mut data, mut win, .Missing, "", "")
    assert(!data.store_protected && data.items.len() == 4u64)
    on(mut data, mut win, .ToggleFavorite(data.store_revision, 1u64), mut fx)
    assert_store_save(data, fx)
}

test "empty, unreadable and corrupt files stay untouched across windows" {
    for state in [bloodkit.DataLoadState.Empty, .Error, .Ok] {
        let data = init_data()
        let a = init_win()
        let b = init_win()
        let fx = bloodkit.Effects.new<Msg>()
        on(mut data, mut a, .LoadSaved, mut fx)
        read_store_result(mut data, mut a, state, if state == .Ok { "{broken" } else { "" }, "Invalid UTF-8.")
        assert(data.store_protected && data.load_error != "")
        if state == .Error { assert(data.load_error == "Invalid UTF-8.") }
        let peer = bloodkit.Effects.new<Msg>()
        on(mut data, mut b, .LoadSaved, mut peer)
        assert(peer.cmds.len() == 0u64)
        on(mut data, mut a, .ToggleFavorite(data.store_revision, 1u64), mut fx)
        on(mut data, mut b, .ToggleFavorite(data.store_revision, 2u64), mut peer)
        assert(!data.items[0].favorite && data.items[1].favorite && !data.save_pending)
        assert_no_save(fx)
        assert_no_save(peer)
    }
}

test "retrying a repaired file resumes autosave and invalidates old undo actions" {
    let data = init_data()
    let a = init_win()
    let b = init_win()
    let fx = bloodkit.Effects.new<Msg>()
    on(mut data, mut a, .LoadSaved, mut fx)
    read_store_result(mut data, mut a, .Empty, "", "")
    on(mut data, mut a, .DeleteIds(data.store_revision, a.selected.ids()), mut fx)
    let retry = tap_notice(mut data, mut b, "retry_load")
    assert(retry.cmds.len() == 1u64 && retry.cmds[0].kind == bloodkit.UI_FX_LOAD_DATA)
    assert(data.store_protected && data.load_pending)
    read_store_result(mut data, mut b, .Ok, std.json.encode(SavedStore { next_id: 12u64, items: seed_items() }), "")
    assert(!data.store_protected && data.next_id == 12u64)
    on(mut data, mut a, fx.msgs[1].clone(), mut retry)
    assert(data.items.len() == 4u64)
    assert_no_save(retry)
    on(mut data, mut a, .ToggleFavorite(data.store_revision, 1u64), mut retry)
    assert_store_save(data, retry)
}

test "a missing file during recovery keeps edits protected across windows until replacement" {
    let data = init_data()
    let a = init_win()
    let b = init_win()
    let fx = bloodkit.Effects.new<Msg>()
    on(mut data, mut a, .LoadSaved, mut fx)
    read_store_result(mut data, mut a, .Ok, "{broken", "")
    on(mut data, mut a, .ToggleFavorite(data.store_revision, 1u64), mut fx)
    let retry = tap_notice(mut data, mut b, "retry_load")
    assert(retry.cmds.len() == 1u64 && retry.cmds[0].kind == bloodkit.UI_FX_LOAD_DATA)
    read_store_result(mut data, mut b, .Missing, "", "")
    assert(data.store_protected && std.text.contains(data.load_error, "missing"))
    on(mut data, mut a, .PersistNow(data.store_revision), mut fx)
    assert(!data.items[0].favorite && !data.save_pending)
    assert_no_save(fx)
    let ask = tap_notice(mut data, mut b, "replace_store")
    assert(ask.cmds.len() == 1u64 && ask.cmds[0].kind == bloodkit.UI_FX_CONFIRM_DESTRUCT)
    on(mut data, mut b, ask.msgs[0].clone(), mut fx)
    assert(!data.store_protected && !data.items[0].favorite)
    assert_store_save(data, fx)
}

// The next queued press and the read result can arrive together, before a redraw.
priv fn repair_with_press(mut data: Data, mut win: Win, click: str) {
    let startup = bloodkit.Effects.new<Msg>()
    on(mut data, mut win, .LoadSaved, mut startup)
    read_store_result(mut data, mut win, .Empty, "", "")
    let retry = tap_notice(mut data, mut win, "retry_load")
    assert(retry.cmds.len() == 1u64 && data.load_pending)
    let saved = SavedStore { next_id: 2u64, items: Vec.new() }
    saved.items.push(data.items[0].clone())
    saved.items[0].title = "Recovered"
    let app = bloodkit.App.for_test<Msg>()
    app.inputs.platform = bloodkit.PLATFORM_MACOS
    app.inputs.shown_dest_id = "items"
    app.inputs.clicked_id = click.clone()
    app.inputs.fresh_loads = true
    app.inputs.storage.reads.push(bloodkit.DataLoadResult { key: "store", state: .Ok, text: std.json.encode(saved), error: "" })
    draw(mut data, mut win, mut app)
    assert(app.emitted.len() == 2u64 && app.emitted[0] is .StoreLoaded(_))
    let fx = bloodkit.Effects.new<Msg>()
    for msg in move app.emitted { on(mut data, mut win, move msg, mut fx) }
    assert(data.items.len() == 1u64 && data.items[0].title == "Recovered")
    assert(data.store_revision == 1u64 && !data.store_protected && fx.cmds.len() == 0u64)
}

test "Retry Load then Delete in one refresh cannot delete the repaired item" {
    let data = init_data()
    let win = init_win()
    repair_with_press(mut data, mut win, "det_del_0_1")
    let fx = bloodkit.Effects.new<Msg>()
    on(mut data, mut win, .ToggleFavorite(0u64, 1u64), mut fx)
    on(mut data, mut win, .OpenEdit(0u64, 1u64), mut fx)
    assert(data.items[0].favorite && win.draft is .None && fx.cmds.len() == 0u64)
    on(mut data, mut win, .ToggleFavorite(data.store_revision, 1u64), mut fx)
    assert(!data.items[0].favorite)
    assert_store_save(data, fx)
}

test "Retry Load twice then Delete cannot reuse an old control ID after redraw" {
    let data = init_data()
    let win = init_win()
    repair_with_press(mut data, mut win, "retry_load")
    assert(win.selected.is_empty())
    // Even if the same row ID is selected again, its old button must be inert.
    win.selected.set_single("item_1")
    let stale = tap_notice(mut data, mut win, "det_del_0_1")
    assert(stale.cmds.len() == 0u64 && data.items.len() == 1u64 && data.items[0].title == "Recovered")
    let fresh = tap_notice(mut data, mut win, "det_del_1_1")
    assert(data.items.len() == 0u64)
    assert_store_save(data, fresh)
}

test "only a current Replace File confirmation can resume autosave" {
    let data = init_data()
    let a = init_win()
    let b = init_win()
    let fx = bloodkit.Effects.new<Msg>()
    on(mut data, mut a, .LoadSaved, mut fx)
    read_store_result(mut data, mut a, .Empty, "", "")
    let stale = tap_notice(mut data, mut a, "replace_store")
    on(mut data, mut b, .RetryLoad, mut fx)
    read_store_result(mut data, mut b, .Error, "", "Permission denied.")
    on(mut data, mut a, stale.msgs[0].clone(), mut fx)
    let ask = tap_notice(mut data, mut b, "replace_store")
    assert(data.store_protected && ask.cmds[0].kind == bloodkit.UI_FX_CONFIRM_DESTRUCT)
    assert_no_save(fx)
    on(mut data, mut b, ask.msgs[0].clone(), mut fx)
    assert(!data.store_protected && data.load_error == "")
    assert_store_save(data, fx)
}

test "Retry Save writes the latest items and only success clears the error" {
    let data = init_data()
    let win = init_win()
    let fx = bloodkit.Effects.new<Msg>()
    on(mut data, mut win, .LoadSaved, mut fx)
    read_store_result(mut data, mut win, .Missing, "", "")
    on(mut data, mut win, .ToggleFavorite(data.store_revision, 1u64), mut fx)
    let failed = bloodkit.App.for_test<Msg>()
    failed.inputs.storage.saves.push(bloodkit.DataSaveResult { key: "store", ok: false, error: "Disk full." })
    let _ = dispatch_store(mut data, mut win, mut failed)
    assert(!data.save_pending && data.save_error == "Disk full.")
    data.items[0].title = "Latest edit"
    let retry = tap_notice(mut data, mut win, "retry_save")
    assert_store_save(data, retry)
    assert(data.save_error == "Disk full.")
    let saved = bloodkit.App.for_test<Msg>()
    saved.inputs.storage.saves.push(bloodkit.DataSaveResult { key: "store", ok: true, error: "" })
    let _ = dispatch_store(mut data, mut win, mut saved)
    assert(!data.save_pending && data.save_error == "")
}

test "an empty store stays empty and a removed sample is no longer selected" {
    let data = init_data()
    let win = init_win()
    let fx = bloodkit.Effects.new<Msg>()
    let saved = SavedStore { next_id: 12u64, items: Vec.new() }
    saved.items.push(data.items[2].clone())
    on(mut data, mut win, .LoadSaved, mut fx)
    read_store_result(mut data, mut win, .Ok, std.json.encode(saved), "")
    assert(data.items.len() == 1u64 && win.selected.is_empty())
    win.selected.set_single("item_3")
    on(mut data, mut win, .DeleteIds(data.store_revision, win.selected.ids()), mut fx)
    let write = fx.cmds[fx.cmds.len() - 1u64]
    assert(write.kind == bloodkit.UI_FX_SAVE_DATA)
    let fresh = init_data()
    let window = init_win()
    let startup = bloodkit.Effects.new<Msg>()
    on(mut fresh, mut window, .LoadSaved, mut startup)
    read_store_result(mut fresh, mut window, .Ok, write.c, "")
    assert(fresh.items.len() == 0u64 && fresh.next_id == 12u64 && window.selected.is_empty())
}

test "undo and redo replay the change without registering another undo" {
    let data = init_data()
    let win = init_win()
    let change = bloodkit.Effects.new<Msg>()
    on(mut data, mut win, .ToggleFavorite(data.store_revision, 1u64), mut change)
    assert(!data.items[0].favorite && change.msgs.len() == 2u64)
    let replay = bloodkit.Effects.new<Msg>()
    on(mut data, mut win, change.msgs[0].clone(), mut replay)
    assert(data.items[0].favorite && replay.msgs.len() == 0u64)
    on(mut data, mut win, change.msgs[1].clone(), mut replay)
    assert(!data.items[0].favorite && replay.msgs.len() == 0u64)
}

priv fn draft_title(mut win: Win, title: str) {
    if win.draft is .Some(original) {
        let d = original.clone()
        d.title = title.clone()
        win.draft = .Some(d)
    } else { assert(false) }
}

priv fn rename_item(mut data: Data, mut win: Win, id: u64, title: str) -> bloodkit.Effects<Msg> {
    let fx = bloodkit.Effects.new<Msg>()
    on(mut data, mut win, .OpenEdit(data.store_revision, id), mut fx)
    draft_title(mut win, title)
    on(mut data, mut win, .SaveDraft(data.store_revision), mut fx)
    fx
}

test "editing notes keeps another window’s favorite change after reopening" {
    let data = init_data()
    let a = init_win()
    let b = init_win()
    let fx = bloodkit.Effects.new<Msg>()
    on(mut data, mut a, .LoadSaved, mut fx)
    read_store_result(mut data, mut a, .Missing, "", "")
    on(mut data, mut a, .OpenEdit(data.store_revision, 1u64), mut fx)
    if a.draft is .Some(original) {
        let d = original.clone()
        d.notes = "Window A"
        a.draft = .Some(d)
    }
    let peer = bloodkit.Effects.new<Msg>()
    on(mut data, mut b, .ToggleFavorite(data.store_revision, 1u64), mut peer)
    assert_store_save(data, peer)
    let before = data.items[0].clone()
    let revision = data.items_revision
    on(mut data, mut a, .SaveDraft(data.store_revision), mut fx)
    assert(a.draft is .None && data.items_revision == revision + 1u64)
    assert_store_save(data, fx)
    let fresh = init_data()
    let win = init_win()
    let replay = bloodkit.Effects.new<Msg>()
    on(mut fresh, mut win, .LoadSaved, mut replay)
    read_store_result(mut fresh, mut win, .Ok, fx.cmds[fx.cmds.len() - 1u64].c, "")
    assert(!fresh.store_protected && fresh.items[0].notes == "Window A" && !fresh.items[0].favorite)
    on(mut data, mut a, fx.msgs[0].clone(), mut replay)
    assert(data.items[0] == before)
    on(mut data, mut a, fx.msgs[1].clone(), mut replay)
    assert(data.items[0] == fresh.items[0] && replay.msgs.len() == 0u64)
}

test "equal edits save cleanly and conflicting titles require an explicit choice" {
    for title in ["Same", "Mine", "Reload"] {
        let data = init_data()
        let a = init_win()
        let b = init_win()
        let fx = bloodkit.Effects.new<Msg>()
        on(mut data, mut a, .LoadSaved, mut fx)
        read_store_result(mut data, mut a, .Missing, "", "")
        on(mut data, mut a, .OpenEdit(data.store_revision, 1u64), mut fx)
        draft_title(mut a, title)
        let peer = rename_item(mut data, mut b, 1u64, "Same")
        assert_store_save(data, peer)
        let revision = data.items_revision
        on(mut data, mut a, .SaveDraft(data.store_revision), mut fx)
        assert(data.items[0].title == "Same")
        if title == "Same" {
            assert(a.draft is .None && data.items_revision == revision + 1u64)
            assert_store_save(data, fx)
        } else {
            assert_no_save(fx)
            assert(a.draft is .Some(_) && data.items_revision == revision && fx.msgs.len() == 0u64)
            let _ = rename_item(mut data, mut b, 1u64, "Latest")
            let stale = tap_notice(mut data, mut a, "keep_0_1_1")
            assert_no_save(stale)
            assert(a.draft is .Some(_) && data.items[0].title == "Latest")
            if title == "Reload" {
                let reload = tap_notice(mut data, mut a, "current_0_1")
                assert_no_save(reload)
                if a.draft is .Some(d) {
                    assert(d.title == "Latest" && !draft_is_dirty(d) && d.conflict is .None)
                } else { assert(false) }
                continue
            }
            let keep = tap_notice(mut data, mut a, "keep_0_1_2")
            assert(a.draft is .None && data.items[0].title == "Mine")
            assert_store_save(data, keep)
            on(mut data, mut a, keep.msgs[0].clone(), mut fx)
            assert(data.items[0].title == "Latest")
        }
    }
}

test "undoing an add or edit cannot erase a later rename in another window" {
    let data = init_data()
    let a = init_win()
    let b = init_win()
    let add = bloodkit.Effects.new<Msg>()
    on(mut data, mut a, .LoadSaved, mut add)
    read_store_result(mut data, mut a, .Missing, "", "")
    on(mut data, mut a, .OpenAdd(data.store_revision), mut add)
    draft_title(mut a, "First")
    on(mut data, mut a, .SaveDraft(data.store_revision), mut add)
    let edit = rename_item(mut data, mut b, 5u64, "Second")
    let replay = bloodkit.Effects.new<Msg>()
    on(mut data, mut a, add.msgs[0].clone(), mut replay)
    assert(data.items.len() == 5u64 && data.items[4].title == "Second")
    on(mut data, mut a, add.msgs[1].clone(), mut replay)
    let _ = rename_item(mut data, mut a, 5u64, "Third")
    on(mut data, mut b, edit.msgs[0].clone(), mut replay)
    assert(data.items.len() == 5u64 && data.items[4].title == "Third")
    assert_no_save(replay)
}

// NSUndoManager offers the inverse even when the first replay failed.
priv fn check_stale_restore(undo_add: bool) -> str {
    let data = init_data()
    let a = init_win()
    let b = init_win()
    let fx = bloodkit.Effects.new<Msg>()
    on(mut data, mut a, .LoadSaved, mut fx)
    read_store_result(mut data, mut a, .Missing, "", "")
    let action = bloodkit.Effects.new<Msg>()
    let id = if undo_add { 5u64 } else { 1u64 }
    if undo_add {
        on(mut data, mut a, .OpenAdd(data.store_revision), mut action)
        draft_title(mut a, "Old")
        on(mut data, mut a, .SaveDraft(data.store_revision), mut action)
    } else {
        on(mut data, mut a, .DeleteIds(data.store_revision, a.selected.ids()), mut action)
        on(mut data, mut a, action.msgs[0].clone(), mut fx)
    }
    let _ = rename_item(mut data, mut b, id, "Latest")
    b.selected.set_single(item_row_id(id))
    let deletion = bloodkit.Effects.new<Msg>()
    on(mut data, mut b, .DeleteIds(data.store_revision, b.selected.ids()), mut deletion)
    assert_store_save(data, deletion)
    let stale = bloodkit.Effects.new<Msg>()
    let remove = if undo_add { 0u64 } else { 1u64 }
    on(mut data, mut a, action.msgs[remove].clone(), mut stale)
    assert(data.retired_undos.len() == 1u64)
    on(mut data, mut a, action.msgs[1u64 - remove].clone(), mut stale)
    assert_no_save(stale)
    assert(find_item_idx(data, id) < 0i64)
    let restore = bloodkit.Effects.new<Msg>()
    on(mut data, mut b, deletion.msgs[0].clone(), mut restore)
    assert_store_save(data, restore)
    assert(data.items[find_item_idx(data, id).to_u64()].title == "Latest")
    restore.cmds[restore.cmds.len() - 1u64].c.clone()
}

test "a rejected undo add cannot redo over another window’s deletion" {
    let _ = check_stale_restore(true)
}

test "a rejected redo delete cannot undo over another window’s deletion" {
    let _ = check_stale_restore(false)
}

test "save as new preserves a draft after deletion or recovery with a reused ID" {
    for recovery in [false, true] {
        let data = init_data()
        let a = init_win()
        let b = init_win()
        let fx = bloodkit.Effects.new<Msg>()
        on(mut data, mut a, .OpenEdit(data.store_revision, 1u64), mut fx)
        draft_title(mut a, "Keep this")
        if recovery {
            repair_with_press(mut data, mut b, "retry_load")
        } else {
            on(mut data, mut b, .LoadSaved, mut fx)
            read_store_result(mut data, mut b, .Missing, "", "")
            on(mut data, mut b, .DeleteIds(data.store_revision, b.selected.ids()), mut fx)
        }
        let id = data.next_id
        let save = bloodkit.Effects.new<Msg>()
        on(mut data, mut a, .SaveDraft(data.store_revision), mut save)
        let added = data.items[data.items.len() - 1u64]
        assert(a.draft is .None && added.id == id && added.title == "Keep this")
        if recovery { assert(data.items[0].title == "Recovered") }
        assert_store_save(data, save)
    }
}

test "a Command-click extends selection and a compact tap opens the detail" {
    for compact in [false, true] {
        let data = init_data()
        let win = init_win()
        let fx = bloodkit.Effects.new<Msg>()
        let app = bloodkit.App.for_test<Msg>()
        app.inputs.platform = if compact { bloodkit.PLATFORM_IOS } else { bloodkit.PLATFORM_MACOS }
        app.inputs.is_compact = compact
        app.inputs.shown_dest_id = "items"
        app.inputs.clicked_id = "items_0::all::item_2"
        if !compact { app.inputs.click_mods = bloodkit.MOD_CMD }
        draw(mut data, mut win, mut app)
        for msg in move app.emitted { on(mut data, mut win, move msg, mut fx) }
        assert(win.selected.contains("item_2"))
        if compact { assert(win.path.top_id() == "item_2") }
        else { assert(win.selected.contains("item_1") && win.selected.len() == 2u64) }
    }
}

test "ASCII folding preserves complete UTF-8 characters" {
    assert(ascii_lower("CAFé 東京") == "café 東京")
}
EOF

cat > "$OUT_ABS/$PKG_NAME/src/draw.blood" <<'EOF'
/// Pure declarative UI description for __APP_NAME__ (macOS, iPhone, iPhone Duo & iPadOS).
namespace __PKG_NAME__

priv fn draw_item_detail(mut data: Data, item_idx: u64, mut p: bloodkit.Page<Msg>) -> bool {
    let revision = data.store_revision
    let it = data.items[item_idx].clone()
    let prev_fav = it.favorite
    let prev_cat = it.category
    let prev_pri = it.priority
    let cats = category_names()
    p.toolbar_button("det_edit_${revision}_${it.id}", "Edit", "pencil", .Plain, .OpenEdit(revision, it.id))
    p.form { f =>
        draw_store_notice(data, mut f, "detail_")
        f.section("Details") { s =>
            s.value("Title", it.title)
            if it.subtitle.len() > 0u64 {
                s.value("Subtitle", it.subtitle)
            }
            s.switch("det_fav_${revision}_${it.id}", "Favorite", mut data.items[item_idx].favorite)
            s.picker("det_cat_${revision}_${it.id}", "Category", mut data.items[item_idx].category, cats.view_of())
            s.slider("det_pri_${revision}_${it.id}", "Priority", mut data.items[item_idx].priority, 0.0, 1.0)
        }
        f.section("Notes") { s =>
            s.paragraph(if it.notes.len() > 0u64 { it.notes } else { "No notes yet." })
        }
        f.section("") { s =>
            let rids: Vec<str> = Vec.with_capacity(1u64)
            rids.push(item_row_id(it.id))
            s.destructive_button("det_del_${revision}_${it.id}", "Delete Item", .DeleteIds(revision, rids))
        }
    }
    data.items[item_idx].favorite != prev_fav
        || data.items[item_idx].category != prev_cat
        || data.items[item_idx].priority != prev_pri
}

priv fn draw_store_notice(data: Data, mut f: bloodkit.Form<Msg>, prefix: str) {
    if data.store_protected {
        f.section("Autosave Paused") { s =>
            s.paragraph(data.load_error)
            s.paragraph("Changes are only in memory. Loading a repaired file discards those changes. Replace the file to keep them.")
            s.button("${prefix}retry_load", "Retry Load", .RetryLoad)
            s.destructive_button("${prefix}replace_store", "Replace File…", .AskReplaceStore)
        }
    } else if data.save_error != "" {
        f.section("Save Failed") { s =>
            s.paragraph(data.save_error)
            s.paragraph("Your latest changes are only in memory. Retry before quitting.")
            s.button("${prefix}retry_save", "Retry Save", .RetrySave)
        }
    }
}

priv fn draw_settings_form(mut data: Data, mut p: bloodkit.Page<Msg>) -> bool {
    let cats = category_names()
    let revision = data.store_revision
    let items_rev = data.items_revision
    let sort_opts: Vec<str> = Vec.with_capacity(3u64)
    sort_opts.push("Title"); sort_opts.push("Category"); sort_opts.push("Priority")
    let sort_idx: u64 = if data.sort_col == "Category" { 1u64 } else if data.sort_col == "Priority" { 2u64 } else { 0u64 }
    let prev_fav = data.favorites_only
    let prev_cat = data.default_category
    let prev_sort = sort_idx

    p.form { f =>
        f.section("Display") { s =>
            s.switch("set_fav_only", "Favorites Only", mut data.favorites_only)
            s.picker("set_def_cat", "Default Category", mut data.default_category, cats.view_of())
            s.segmented("set_sort", "Sort By", mut sort_idx, sort_opts.view_of())
        }
        draw_store_notice(data, mut f, "set_")
        if !data.store_protected {
            f.section("Data") { s =>
                s.value("Items", "${data.items.len()}")
                s.destructive_button("set_reset_${revision}_${items_rev}", "Reset Sample Data", .AskReset(revision, items_rev))
            }
        }
    }
    if sort_idx != prev_sort {
        data.sort_col = if sort_idx == 1u64 { "Category" } else if sort_idx == 2u64 { "Priority" } else { "Title" }
    }
    data.favorites_only != prev_fav || data.default_category != prev_cat
}

priv fn draw_items_collection(
    mut data: Data,
    mut win: Win,
    is_ios: bool,
    fav_tab: bool,
    mut d: bloodkit.Destination<Msg>
) {
    let revision = data.store_revision
    d.search(mut win.search, "Search")
    let pinned = visible_indices(data, win.search, fav_tab, 1u32)
    let others = visible_indices(data, win.search, fav_tab, 0u32)
    let total = pinned.len() + others.len()

    d.toolbar_button("add_${revision}", "New Item", "plus", .Plain, .OpenAdd(revision))
    d.toolbar_menu("sort", "Sort", "arrow.up.arrow.down") { m =>
        m.option("Title", data.sort_col == "Title", .SetSort("Title"))
        m.option("Category", data.sort_col == "Category", .SetSort("Category"))
        m.option("Priority", data.sort_col == "Priority", .SetSort("Priority"))
    }

    if data.store_protected || data.save_error != "" {
        d.form { f => draw_store_notice(data, mut f, if fav_tab { "fav_" } else { "" }) }
    }
    if total == 0u64 {
        if win.search.len() > 0u64 {
            d.empty_state_plain("magnifyingglass", "No Matches", "Try a different search term.")
        } else {
            d.empty_state("tray", "No Items Yet", "Add an item to get started.", "New Item", .OpenAdd(revision))
        }
        return
    }

    // Queued row menus and swipes identify the list, section and row. Keep
    // selection IDs stable but retire the old list's actions on a reload.
    d.collection("items_${revision}", total) { c =>
        c.column("Title", 240.0, 140.0)
        c.column("Category", 110.0, 90.0)
        c.column("Priority", 90.0, 80.0)
        c.sort(mut data.sort_col, mut data.sort_asc)
        // The binding handles Mac clicks, including Command and Shift. Keep the iOS path current across folds.
        c.with_selection(mut win.selected) { c =>
            if pinned.len() > 0u64 {
                c.section_id_at(pinned.len()) { i => item_row_id(data.items[pinned[i]].id) }
                c.section("pinned", "Pinned", "", pinned.len()) { r =>
                    let it = data.items[pinned[r.index]].clone()
                    let rid = item_row_id(it.id)
                    let del_one: Vec<str> = Vec.with_capacity(1u64)
                    del_one.push(rid.clone())
                    r.id(rid.clone())
                    r.icon(category_symbol(it.category), category_tint(it.category))
                    r.title(it.title.clone())
                    r.subtitle(it.subtitle.clone())
                    r.value(category_name(it.category))
                    r.badge("star.fill", .Orange)
                    r.chevron(true)
                    r.cell("Title", it.title)
                    r.cell("Category", category_name(it.category))
                    r.cell("Priority", "${(it.priority * 100.0).to_i32()}%")
                    r.swipe_trailing("Delete", "trash.fill", .Destructive, .Red, .DeleteIds(revision, del_one.clone()))
                    r.swipe_leading("Unpin", "star.slash", .Orange, .ToggleFavorite(revision, it.id))
                    r.context_action("Edit", "pencil", .Plain, .OpenEdit(revision, it.id))
                    r.context_action("Unpin", "star.slash", .Plain, .ToggleFavorite(revision, it.id))
                    r.context_action("Delete", "trash", .Destructive, .DeleteIds(revision, del_one))
                    if is_ios { r.on_tap(.OpenDetail(revision, rid)) }
                }
            }
            if others.len() > 0u64 {
                let hdr = if pinned.len() > 0u64 { "All Items" } else { "" }
                c.section_id_at(others.len()) { i => item_row_id(data.items[others[i]].id) }
                c.section("all", hdr, "${total} items", others.len()) { r =>
                    let it = data.items[others[r.index]].clone()
                    let rid = item_row_id(it.id)
                    let del_one: Vec<str> = Vec.with_capacity(1u64)
                    del_one.push(rid.clone())
                    r.id(rid.clone())
                    r.icon(category_symbol(it.category), category_tint(it.category))
                    r.title(it.title.clone())
                    r.subtitle(it.subtitle.clone())
                    r.value(category_name(it.category))
                    r.chevron(true)
                    r.cell("Title", it.title)
                    r.cell("Category", category_name(it.category))
                    r.cell("Priority", "${(it.priority * 100.0).to_i32()}%")
                    r.swipe_trailing("Delete", "trash.fill", .Destructive, .Red, .DeleteIds(revision, del_one.clone()))
                    r.swipe_leading("Pin", "star.fill", .Orange, .ToggleFavorite(revision, it.id))
                    r.context_action("Edit", "pencil", .Plain, .OpenEdit(revision, it.id))
                    r.context_action("Pin", "star", .Plain, .ToggleFavorite(revision, it.id))
                    r.context_action("Delete", "trash", .Destructive, .DeleteIds(revision, del_one))
                    if is_ios { r.on_tap(.OpenDetail(revision, rid)) }
                }
            }
        }
    }
}

priv fn detail_index(data: Data, win: Win, fav_tab: bool) -> i64 {
    let q = ascii_lower(win.search)
    for i in 0..win.selected.items.len() {
        let idx = find_item_idx_by_row_id(data, win.selected.items[i])
        if idx >= 0i64 && matches_item(data.items[idx.to_u64()], q, data.favorites_only || fav_tab) { return idx }
    }
    -1i64
}

// A native edit can take its own pass before the next queued command even
// when the control reports its current value and no binding changes.
priv fn has_user_input(inp: bloodkit.UiFrameInputs) -> bool {
    inp.ctrl_evs.len() > 0u64 || inp.text_evs.len() > 0u64
        || inp.clicked_id != "" || inp.double_clicked_id != ""
        || inp.menu_action_id != 0u32 || inp.toolbar_action_id != 0u32 || inp.shortcut_key != ""
        || inp.select_all_pressed || inp.key_move != 0i64 || inp.key_find != "" || inp.sort_clicked_col != ""
        || inp.swipe_row_hash != 0u32 || inp.swipe_action_hash != 0u32 || inp.refreshed_id != ""
        || inp.sidebar_selected_id != "" || inp.tab_selected_id != "" || inp.nav_popped || inp.search_changed
        || inp.sheet_dismiss_attempt || inp.sheet_dismissed || inp.cover_dismissed
        || inp.accessory_action >= 0i32 || inp.accessory_seeks.len() > 0u64
        || inp.grid_open >= 0i64 || inp.grid_target >= 0i64
        || inp.reorder_lift_row != "" || inp.reorder_collection_id != "" || inp.reorder_col_hash != 0u32
}

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title(APP_TITLE)
    app.on_startup(.LoadSaved)
    if app.data_read("store") is .Some(res) { app.emit(.StoreLoaded(res)) }
    if app.data_saved("store") is .Some(res) { app.emit(.StoreSaved(res)) }
    if app.defaults_loaded("fav_only") is .Some(v) { app.emit(.FavPrefLoaded(v)) }
    if app.defaults_loaded("def_cat") is .Some(v) { app.emit(.CatPrefLoaded(v)) }

    reconcile_selection(data, mut win)
    let command = !app.inputs.consumed && (app.inputs.menu_action_id != 0u32 || app.inputs.shortcut_key != "")
    let before = if command { visible_selected_ids(data, win) } else { std.Set.new<str>() }
    app.active_destination(mut win.tab)
    app.nav_path(mut win.path)

    let revision = data.store_revision
    let is_compact = app.is_compact()
    let is_ios = app.is_ios()
    let detail_changed = false
    let prefs_changed = false
    let fav_count: u32 = 0u32
    for i in 0..data.items.len() {
        if data.items[i].favorite { fav_count = fav_count + 1u32 }
    }

    app.destination("items", "Items", "tray.fill") { d =>
        d.title(APP_TITLE)
        d.count(data.items.len().to_u32())
        draw_items_collection(mut data, mut win, is_ios, false, mut d)
        // An open page survives filtering and folds until Back or deletion.
        let sel_idx = if win.path.is_empty() { detail_index(data, win, false) }
            else { find_item_idx_by_row_id(data, win.path.top_id()) }
        if sel_idx >= 0i64 {
            let su = sel_idx.to_u64()
            let sel_id = item_row_id(data.items[su].id)
            let stitle = data.items[su].title.clone()
            // One page per item, so a fold carries its scroll position and a new selection starts at the top.
            d.detail(sel_id.clone(), stitle.clone()) { p =>
                if draw_item_detail(mut data, su, mut p) { detail_changed = true }
            }
            if is_compact && !win.path.is_empty() {
                d.pushed_page(sel_id.clone(), stitle) { p =>
                    if draw_item_detail(mut data, su, mut p) { detail_changed = true }
                }
            }
        }
    }

    app.destination("favorites", "Favorites", "star.fill") { d =>
        d.sidebar_only()
        d.title("Favorites")
        d.count(fav_count)
        draw_items_collection(mut data, mut win, is_ios, true, mut d)
        let sel_idx = detail_index(data, win, true)
        if sel_idx >= 0i64 {
            let su = sel_idx.to_u64()
            let sel_id = item_row_id(data.items[su].id)
            d.detail(sel_id.clone(), data.items[su].title.clone()) { p =>
                if draw_item_detail(mut data, su, mut p) { detail_changed = true }
            }
        }
    }

    if detail_changed {
        data.items_revision = data.items_revision + 1u64
        app.emit(.PersistNow(revision))
    }

    app.destination("settings", "Settings", "gearshape.fill") { d =>
        d.ios_only()
        if draw_settings_form(mut data, mut d.root) { prefs_changed = true }
    }

    app.settings_window("Settings", 500.0, 340.0) { p =>
        if draw_settings_form(mut data, mut p) { prefs_changed = true }
    }

    if prefs_changed { app.emit(.SavePrefs) }

    // Drop hidden rows before a later poll or peer edit can make them
    // eligible for a command the user already queued.
    let current = visible_selected_ids(data, win)
    if current.len() < win.selected.len() {
        let ids = std.mem.take(mut win.selected.items)
        for id in move ids {
            if current.contains(id) { win.selected.items.push(id) }
        }
        repair_anchor(mut win.selected)
    }

    // Preserve selection order, limiting queued commands to what was visible.
    let visible_sel: Vec<str> = Vec.new()
    for i in 0..win.selected.items.len() {
        let id = win.selected.items[i]
        if command {
            if !before.contains(id) { continue }
            if win.shown_selected_ids is .Some(shown) {
                if !shown.contains(id) { continue }
            }
        }
        visible_sel.push(id.clone())
    }
    let has_sel = visible_sel.len() > 0u64
    let idx = if has_sel { find_item_idx_by_row_id(data, visible_sel[0]).to_u64() } else { 0u64 }
    let sel_item_id = if has_sel { data.items[idx].id } else { 0u64 }
    let sel_fav = has_sel && data.items[idx].favorite

    // Native macOS menu bar: Cmd+N creates a New Item (New Window automatically moves to Opt+Cmd+N)
    app.menu("File") { m =>
        m.item("New Item…", "n", bloodkit.MOD_CMD, true, .OpenAdd(revision))
    }
    app.menu("Item") { m =>
        m.item("Edit Item…", "e", bloodkit.MOD_CMD, has_sel, .OpenEdit(revision, sel_item_id))
        m.checked_item("Favorite", "f", bloodkit.MOD_CMD | bloodkit.MOD_SHIFT, has_sel, sel_fav, .ToggleFavorite(revision, sel_item_id))
        m.separator()
        m.item("Delete Selected", "backspace", bloodkit.MOD_CMD, has_sel, .DeleteIds(revision, visible_sel.clone()))
    }

    if win.draft is .Some(dr0) {
        let dr = dr0.clone()
        let cats = category_names()
        let missing = !dr.is_new && (dr.store_revision != data.store_revision || find_item_idx(data, dr.edit_id) < 0i64)
        let title_str = if missing { "Item Deleted" } else if dr.is_new { "New Item" } else { "Edit Item" }
        app.sheet("edit_${revision}", title_str) { sh =>
            sh.dirty(draft_is_dirty(dr), .AskDiscard)
            sh.confirm("checkmark", dr.title.len() > 0u64, .SaveDraft(revision))
            sh.confirm_title(if missing { "Save as New" } else if dr.is_new { "Add" } else { "Save" })
            sh.cancel(.CancelDraft(revision))
            sh.form { f =>
                if !missing {
                    if dr.conflict is .Some(c) {
                        f.section("Changed in Another Window") { s =>
                            s.paragraph("Conflicting fields: ${c.fields}.")
                            if c.attempt > 1u64 { s.paragraph("Review the latest changes before saving again.") }
                            if std.text.contains(c.fields, "Title") { s.value("Current title", c.live.title) }
                            s.paragraph("Keep your edits or replace the entire draft with the current item.")
                            s.button("keep_${revision}_${dr.edit_id}_${c.attempt}", "Keep My Edits", .KeepEdits(revision, c.attempt))
                            s.button("current_${revision}_${dr.edit_id}", "Use Current Values", .OpenEdit(revision, dr.edit_id))
                        }
                    }
                }
                f.section("Item") { s =>
                    s.text_field("sh_title", "Title", mut dr.title, "Title")
                    s.text_field("sh_sub", "Subtitle", mut dr.subtitle, "Subtitle")
                    s.picker("sh_cat", "Category", mut dr.category, cats.view_of())
                    s.switch("sh_fav", "Favorite", mut dr.favorite)
                    s.slider("sh_pri", "Priority", mut dr.priority, 0.0, 1.0)
                }
                f.section("Notes") { s =>
                    s.text_area("sh_notes", "Notes", mut dr.notes, 110.0)
                }
            }
        }
        win.draft = .Some(dr)
    }

    // Several presses can run before the next presentation. Only a settled
    // draw or an idle frame replaces the targets the user saw.
    if app.inputs.consumed || (app.emitted.len() == 0u64 && !app.binding_changed && !has_user_input(app.inputs)) {
        win.shown_selected_ids = .Some(current)
    }
}
EOF

cat > "$OUT_ABS/scripts/run-mac.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
cd "$ROOT"
"$ROOT/scripts/build-mac.sh" --app "$ROOT/__PKG_NAME__" --name __APP_SHELL__ --bundle-id "__BUNDLE_ID__" --run
EOF

cat > "$OUT_ABS/scripts/run-ios.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
cd "$ROOT"
"$ROOT/scripts/build-ios.sh" --app "$ROOT/__PKG_NAME__" --name __APP_SHELL__ --display-name __APP_SHELL__ \
    --bundle-id "__BUNDLE_ID__" --sim --run "$@"
EOF

chmod +x "$OUT_ABS/scripts/run-mac.sh" "$OUT_ABS/scripts/run-ios.sh"

# Replace each placeholder once, even when the name itself contains another placeholder.
python3 - "$OUT_ABS" "$APP_NAME" "$PKG_NAME" "$BUNDLE_ID" "$(bk_blood_text "$APP_NAME")" <<'PY'
import os, re, shlex, sys
root, app_name, pkg_name, bundle_id, app_text = sys.argv[1:]
values = {"__APP_NAME__": app_name, "__APP_TEXT__": app_text, "__APP_SHELL__": shlex.quote(app_name),
          "__PKG_NAME__": pkg_name, "__BUNDLE_ID__": bundle_id}
token = re.compile("|".join(values))
targets = [
    os.path.join(root, "workspace.blood"),
    os.path.join(root, pkg_name, "package.blood"),
    os.path.join(root, pkg_name, "src", "state.blood"),
    os.path.join(root, pkg_name, "src", "draw.blood"),
    os.path.join(root, "scripts", "run-mac.sh"),
    os.path.join(root, "scripts", "run-ios.sh"),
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
echo "  ./bin/bk dev mac     # Watch, rebuild on save & relaunch macOS app (keeps state)"
echo "  ./bin/bk dev ios     # Watch, rebuild on save & relaunch iOS Simulator app"
echo "  ./bin/bk run mac     # Release build & launch native macOS .app"
echo "  ./bin/bk run ios     # Release build & launch native iOS Simulator .app"
echo ""
echo "./bin/bk --help lists the other commands."
