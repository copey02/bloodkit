# Sourced by the tests of the sidebar with pins, folders and drags on the Mac and the iPad.

# PinLab: ten places whose order, pins and folders are the app's state.
# write_pinlab DIR BUNDLE_ID: makes the app in DIR.
write_pinlab() {
    "$ROOT/scripts/new-app.sh" PinLab "$2" "$1" >/dev/null
    rm -f "$1/pin_lab/src/tests.blood"
cat > "$1/pin_lab/src/state.blood" <<'BLOOD'
namespace pin_lab

pub struct Place {
    pub id: str
    pub name: str
    pub symbol: str
    pub tint: bloodkit.UiTint
    pub count: u32
    pub pinned: bool
    pub folder: str
    pub holds: bool
    pub open: bool
}
pub struct Data { pub places: Vec<Place>, pub moves: u64 }
pub struct Win { pub tab: str }
pub enum Msg { Move(str, bloodkit.SidebarDropTarget), NewList }

priv fn place(id: str, name: str, symbol: str, tint: bloodkit.UiTint, count: u32, pinned: bool, folder: str) -> Place {
    Place { id: id.clone(), name: name.clone(), symbol: symbol.clone(), tint: tint, count: count, pinned: pinned, folder: folder.clone(), holds: id == "work", open: id == "work" }
}

pub fn init_data() -> Data {
    let places: Vec<Place> = Vec.new()
    places.push(place("today", "Today", "calendar", .Blue, 4u32, true, ""))
    places.push(place("scheduled", "Scheduled", "calendar.badge.clock", .Red, 12u32, true, ""))
    places.push(place("all", "All", "tray.fill", .Gray, 38u32, true, ""))
    places.push(place("flagged", "Flagged", "flag.fill", .Orange, 2u32, true, ""))
    places.push(place("groceries", "Groceries", "cart.fill", .Green, 7u32, false, ""))
    places.push(place("work", "Work", "folder.fill", .Purple, 0u32, false, ""))
    places.push(place("standup", "Standup", "person.2.fill", .Purple, 3u32, false, "work"))
    places.push(place("reviews", "Reviews", "text.magnifyingglass", .Purple, 0u32, false, "work"))
    places.push(place("travel", "Travel", "airplane", .Teal, 5u32, false, ""))
    places.push(place("reading", "Reading", "book.fill", .Orange, 0u32, false, ""))
    Data { places: move places, moves: 0u64 }
}
pub fn init_win() -> Win { Win { tab: "today" } }

priv fn at(places: Vec<Place>, id: str) -> u64 {
    for i in 0..places.len() { if places[i].id == id { return i } }
    places.len()
}

/// The index of the nth place that is pinned, or that is not
priv fn nth(places: Vec<Place>, pinned: bool, n: u32) -> u64 {
    let seen = 0u32
    for i in 0..places.len() {
        if places[i].pinned != pinned { continue }
        if seen == n { return i }
        seen = seen + 1u32
    }
    places.len()
}

priv fn move_place(mut places: Vec<Place>, id: str, target: bloodkit.SidebarDropTarget) {
    let from = at(places, id)
    if from >= places.len() { return }
    let p = try { places.remove(from)? } catch { std.NotFound { .. } => return }
    let to = places.len()
    match target {
        .Before(other) => {
            to = at(places, other)
            p.pinned = false
            p.folder = places[to].folder.clone()
        }
        .After(other) => {
            let i = at(places, other)
            p.pinned = false
            p.folder = places[i].folder.clone()
            to = i + 1u64
        }
        .Into(other) => {
            let i = at(places, other)
            places[i].holds = true
            places[i].open = true
            p.pinned = false
            p.folder = other.clone()
        }
        .Pin(n) => {
            p.pinned = true
            p.folder = ""
            to = nth(places, true, n)
        }
        .Unpin(n) => {
            to = nth(places, false, n)
            p.pinned = false
            p.folder = ""
        }
    }
    try { places.insert(to, move p)? } catch { std.NotFound { .. } => () }
}

pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg {
        .Move(id, target) => {
            data.moves = data.moves + 1u64
            move_place(mut data.places, id, target)
        }
        .NewList => {
            let id = "list_${data.places.len()}"
            data.places.push(place(id, "New List", "list.bullet", .Default, 0u32, false, ""))
            win.tab = id
        }
    }
}
BLOOD
cat > "$1/pin_lab/src/draw.blood" <<'BLOOD'
namespace pin_lab

/// "today* groceries work(standup reviews)": the state, for the test to read
priv fn order(data: Data) -> str {
    let out = ""
    for p in data.places {
        if out.len() > 0u64 { out.push(" ") }
        out.push(p.id)
        if p.pinned { out.push("*") }
        if p.folder.len() > 0u64 { out.push("<${p.folder}") }
    }
    out
}

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("Pin Lab")
    app.subtitle("${win.tab} moves=${data.moves} ${order(data)}")
    app.active_destination(mut win.tab)
    app.sidebar_pinned(.Cards)
    app.sidebar_nesting(true)
    app.on_sidebar_move { id, target => .Move(id.clone(), target.clone()) }
    app.sidebar_footer("new", "New List", "plus.circle", .NewList)
    for i in 0..data.places.len() {
        let id = data.places[i].id.clone()
        let name = data.places[i].name.clone()
        app.destination(id, name, data.places[i].symbol) { d =>
            d.sidebar_section("My Lists")
            d.pinned(data.places[i].pinned)
            d.icon_tint(data.places[i].tint)
            d.count(data.places[i].count)
            d.parent(data.places[i].folder)
            if data.places[i].holds { d.folder(mut data.places[i].open) }
            d.collection("rows", 8u64) { c => c.rows { r =>
                r.id("${id}_${r.index}")
                r.title("${name} ${r.index + 1u64}")
            } }
        }
    }
}
BLOOD
}
