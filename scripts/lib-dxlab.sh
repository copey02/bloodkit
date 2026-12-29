# Sourced by the tests of the dev control plane on the Mac.

# DxLab: a sidebar with cards, a folder and a button, an inspector with tabs, a list that can be reordered, a form with a
# password and a field that comes late, as if from the network, and a sheet with a form. The inspector says what the app has,
# so that a test can read there what an action did.
# write_dxlab DIR BUNDLE_ID: makes the app in DIR.
write_dxlab() {
    "$ROOT/scripts/new-app.sh" DxLab "$2" "$1" >/dev/null
    rm -f "$1/dx_lab/src/tests.blood"
cat > "$1/dx_lab/src/state.blood" <<'BLOOD'
namespace dx_lab

pub struct Place { pub id: str, pub name: str, pub symbol: str, pub pinned: bool, pub folder: str, pub holds: bool, pub open: bool }
pub struct Data { pub places: Vec<Place>, pub tasks: Vec<str>, pub moves: u64, pub taps: str, pub loaded: bool }
pub struct Win { pub tab: str, pub pane: u64, pub find: str, pub title: str, pub pass: str, pub notes: str, pub fact: str, pub later: str, pub writes: bool, pub reply: str, pub pin: str }
pub enum Msg { Move(str, bloodkit.SidebarDropTarget), Order(u64, u64), NewList, Tap(str), Start, Loaded, Compose, Close, Send }

priv fn place(id: str, name: str, symbol: str, pinned: bool, folder: str) -> Place {
    Place { id: id.clone(), name: name.clone(), symbol: symbol.clone(), pinned, folder: folder.clone(), holds: id == "work", open: id == "work" }
}

pub fn init_data() -> Data {
    Data {
        places: [
            place("today", "Today", "calendar", true, ""), place("scheduled", "Scheduled", "calendar.badge.clock", true, ""),
            place("groceries", "Groceries", "cart.fill", false, ""), place("work", "Work", "folder.fill", false, ""),
            place("standup", "Standup", "person.2.fill", false, "work"), place("travel", "Travel", "airplane", false, ""),
        ],
        tasks: ["Milk", "Eggs", "Bread", "Butter"], moves: 0u64, taps: "", loaded: false,
    }
}
pub fn init_win() -> Win { Win { tab: "today", pane: 0u64, find: "", title: "", pass: "", notes: "", fact: "", later: "", writes: false, reply: "", pin: "" } }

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
    p.pinned = false
    p.folder = ""
    match target {
        .Before(other) => { to = at(places, other); p.folder = places[to].folder.clone() }
        .After(other) => { to = at(places, other) + 1u64; p.folder = places[to - 1u64].folder.clone() }
        .Into(other) => { let i = at(places, other); places[i].holds = true; places[i].open = true; p.folder = other.clone() }
        .Pin(n) => { p.pinned = true; to = nth(places, true, n) }
        .Unpin(n) => { to = nth(places, false, n) }
    }
    try { places.insert(to, move p)? } catch { std.NotFound { .. } => () }
}

pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg {
        .Move(id, target) => { data.moves = data.moves + 1u64; move_place(mut data.places, id, target) }
        .Order(from, to) => bloodkit.ui_vec_move(mut data.tasks, from, to),
        .NewList => {
            let id = "list_${data.places.len()}"
            data.places.push(place(id, "New Place", "list.bullet", false, ""))
            win.tab = id
        }
        .Start => fx.after("load", 600u32, .Loaded),
        .Loaded => { data.loaded = true }
        .Compose => { win.writes = true }
        .Close => { win.writes = false }
        .Send => { win.writes = false; data.taps = "${data.taps}sent ${win.reply},"; win.reply = ""; win.pin = "" }
        .Tap(what) => { data.taps = "${data.taps}${what}," }
    }
}
BLOOD
cat > "$1/dx_lab/src/draw.blood" <<'BLOOD'
namespace dx_lab

/// "today* groceries standup<work": the state, for the test to read
priv fn order(data: Data) -> str {
    let out = ""
    for p in data.places {
        if out.len() > 0u64 { out.push(" ") }
        out.push(p.id)
        if p.pinned { out.push("*") }
        if p.folder.len() > 0u64 { out.push("<${p.folder}") }
        if p.holds { out.push(if p.open { "+" } else { "-" }) }
    }
    out
}

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("Dx Lab")
    app.active_destination(mut win.tab)
    app.on_startup(.Start)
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
            d.parent(data.places[i].folder)
            d.context_action("Rename ${name}", "pencil", .Tap("rename-${id}"))
            if data.places[i].holds { d.folder(mut data.places[i].open) }
            if id == "groceries" {
                d.form { f =>
                    f.section("Item") { s =>
                        s.text_field("title", "Title", mut win.title, "Name it")
                        s.text_field_secure("pass", "Password", mut win.pass, "Password")
                        s.text_area("notes", "Notes", mut win.notes, 80.0)
                        s.button("save", "Save", .Tap("save"))
                    }
                    f.section("Copy") { s =>
                        s.button("save_copy", "Save", .Tap("copy"))
                        s.button("archive", "Archive", .Tap("archive"))
                    }
                    if data.loaded { f.section("Later") { s => s.text_field("later", "Later", mut win.later, "Comes late") } }
                }
            } else {
                d.search(mut win.find, "Search library")
                d.collection("rows", data.tasks.len()) { c =>
                    c.on_reorder { from, to => .Order(from, to) }
                    c.rows { r =>
                        r.id(data.tasks[r.index])
                        r.title(data.tasks[r.index])
                        r.on_tap(.Tap(data.tasks[r.index].clone()))
                    }
                }
            }
            d.toolbar_button("compose", "Compose", "square.and.pencil", .Plain, .Compose)
            d.detail("info", "Info") { p =>
                p.tabs("pane", ["info.circle", "folder"], ["Facts", "Files"], mut win.pane)
                p.form { f => f.section("") { s =>
                    if win.pane == 0u64 { s.text_field("fact", "Fact", mut win.fact, "A fact") } else { s.paragraph("No files yet") }
                    s.paragraph("moves ${data.moves}: ${order(data)}")
                    s.paragraph("taps: ${data.taps}")
                    s.paragraph("tasks: ${data.tasks[0]} ${data.tasks[1]} ${data.tasks[2]} ${data.tasks[3]}")
                } }
            }
        }
    }
    if win.writes {
        app.sheet("compose", "New Message") { sh =>
            sh.cancel(.Close)
            sh.confirm("paperplane", win.reply.len() > 0u64, .Send)
            sh.confirm_title("Send")
            sh.form { f => f.section("") { s =>
                s.text_area("reply", "Reply", mut win.reply, 80.0)
                s.text_field_secure("pin", "Pin", mut win.pin, "Pin")
            } }
        }
    }
}
BLOOD
}
