#!/bin/bash
# `bk a11y`, `bk act`, `bk act --record`, `bk look mac --record` and the drafts of `bk dev`, in a real Mac app (lib-dxlab.sh).
#   act     AppKit's own sidebar and toolbar are among the controls; clicks and drags go through the window's own hit test;
#           a label is enough where only one control has it; recordings
#   drafts  what was typed is there again after a save, also in a sheet, in a field that comes late, and with something that
#           moves; a password never is; --reset-state forgets it all
#   look    bk look mac --record with and without --act, and the scenes of recipes/scene-fixtures
# The parts have an app each and run at the same time. No app comes to the front or takes the pointer.
#   ./scripts/test-v080-record-and-act.sh [act|drafts|look]
set -euo pipefail
. "$(dirname "$0")/lib-test-harness.sh"
. "$(dirname "$0")/lib-dxlab.sh"
test_harness_init bk_record_and_act
export BK_BACKGROUND=1
unset BK_DEV_DIR BK_DEV_RECORD BK_RECORD_CAPTURE BK_VISUAL_BROKER BK_LOOK_SCENE
PARTS=(act drafts look)
case "${1:-}" in
    "") ;;
    act|drafts|look) PARTS=("$1") ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
esac

cat > "$TMP_DIR/drive.py" <<'PY'
import json, os, re, signal, struct, subprocess, sys, time

part, lab, root, tmp = sys.argv[1:]
sys.dont_write_bytecode = True
sys.path.insert(0, root + "/scripts")
import bk_dev_ctl

failed, loop = [], None
home, log = lab + ".home", lab + ".log"
os.makedirs(home + "/Library/Application Support")
os.makedirs(home + "/tmp")
# What a recording leaves behind would be in here
env = dict(os.environ, CFFIXED_USER_HOME=home, TMPDIR=home + "/tmp/")
state = lab + "/build/.dev/mac-dx_lab/state"


def check(ok, what):
    print(("ok    " if ok else "FAIL  ") + what, flush=True)
    if not ok:
        failed.append(what)


def bk(*words, cwd=lab, **more):
    return subprocess.run(["./bin/bk" if cwd == lab else root + "/bin/bk", *words], cwd=cwd, env=dict(env, **more), capture_output=True, text=True, timeout=100)


def act(*words):
    done = bk("act", *words)
    if done.returncode:
        check(False, "act %s: %s" % (" ".join(words), done.stderr.strip()))
    return done.stdout


def refused(*words):
    done = bk("act", *words)
    return done.stderr.strip() if done.returncode == 1 and not done.stdout else ""


def screen():
    done = bk("a11y", "--json")
    if done.returncode:
        sys.exit("bk a11y: " + done.stderr + open(log).read()[-3000:])
    return json.loads(done.stdout)


def node(name, among=None):
    found = [n for n in among or screen()["nodes"] if name in (n["id"], n["label"])]
    return found[0] if found else {}


def says(start):
    """What the inspector of the app says about its state."""
    return next((n["label"][len(start):].strip() for n in screen()["nodes"] if n["role"] == "text" and n["label"].startswith(start)), "nothing")


def order():
    return says("moves ").partition(": ")[2]


def wait(what, ready, secs=60.0):
    until = time.monotonic() + secs
    while not ready():
        if time.monotonic() > until or loop and loop.poll() is not None:
            sys.exit("%s: gave up\n%s" % (what, open(log).read()[-3000:]))
        time.sleep(0.02)


def soon(ready, secs=5.0):
    """For what takes the app a moment, such as an animation: whether it comes."""
    until = time.monotonic() + secs
    while not ready():
        if time.monotonic() > until:
            return False
        time.sleep(0.05)
    return True


def readies():
    return open(log).read().count("ready in ")


def start(*words):
    global loop
    had = readies() if os.path.exists(log) else 0
    loop = subprocess.Popen(["./bin/bk", "dev", "mac", *words], cwd=lab, env=env, stdin=subprocess.DEVNULL, stdout=open(log, "a"), stderr=subprocess.STDOUT)
    wait("bk dev mac", lambda: readies() > had, 240.0)


def stop():
    loop.send_signal(signal.SIGINT)
    loop.wait(20)


def save():
    had = readies()
    with open(lab + "/dx_lab/src/draw.blood", "a") as f:
        f.write("// saved\n")
    wait("a save", lambda: readies() > had)


def in_front():
    asn = subprocess.run(["lsappinfo", "front"], capture_output=True, text=True).stdout.strip()
    return subprocess.run(["lsappinfo", "info", "-only", "bundleid", asn], capture_output=True, text=True).stdout


def size(path):
    with open(path, "rb") as f:
        head = f.read(24)
    return struct.unpack(">II", head[16:]) if head[:8] == b"\x89PNG\r\n\x1a\n" else (0, 0)


def recorded(done, sheet, least, what):
    """Checks one recording and gives its JSON. What ScreenCaptureKit does depends on this Mac, but it may not go unsaid."""
    if done.returncode:
        check(False, "%s: %s" % (what, done.stderr.strip()))
        return {}
    out = json.loads(done.stdout)
    w, h = size(sheet)
    how = out["capture_mode"]
    said = how == "sck" or how in ("broker", "window-backing") and "ecorded " in out.get("note", "") and out["note"] in done.stderr
    check(out["sheet_path"] == sheet and w > 600 and h > 200 and os.path.getsize(sheet) > 10000 and said and out["frames_changed"] >= least
          and out["frames_captured"] >= out["frames_changed"] and out["frames_shown"] > least and 0 < out["last_change_ms"] <= out["duration_ms"],
          "%s: %d changed of %d frames in %d ms, a sheet of %d x %d, %s" % (what, out["frames_changed"], out["frames_captured"], out["duration_ms"], w, h, how))
    if "note" in out:
        print("      " + out["note"])
    return out


# ---------------------------------------------------------------- act

def test_act():
    front = in_front()
    start()
    was = screen()
    nodes = was["nodes"]
    print(bk("a11y").stdout.split("  - content:")[0].rstrip())
    by = {n["id"]: n for n in nodes}
    check(by["today"]["role"] == "card" and by["today"]["pinned"] and by["groceries"]["role"] == "row" and not by["groceries"].get("pinned"), "cards and rows of the sidebar")
    check(by["work"]["role"] == "folder" and by["work"]["expanded"] and by["standup"]["frame"][0] >= by["work"]["frame"][0], "a folder, open, with what is in it")
    check(by["new"]["role"] == "button" and by["new"]["label"] == "New List" and by["new"]["group"] == "sidebar", "the button at the sidebar's bottom")
    tabs = [n for n in nodes if n["role"] == "tab"]
    check([(t["label"], t["selected"], t["group"]) for t in tabs] == [("Facts", True, "toolbar"), ("Files", False, "toolbar")], "the inspector's tabs in the toolbar")
    check(node("Toggle Sidebar", nodes).get("expanded") and node("Toggle Inspector", nodes).get("expanded") and node("Compose", nodes).get("id") == "compose", "and its buttons")
    used = [n for n in nodes if n.get("ref")]
    check(len({n["ref"] for n in used}) == len(used) > 15 and all(re.fullmatch(r"@e\d+", n["ref"]) and n["id"] and "enabled" in n and "selected" in n for n in used), "each has a ref of its own, an id and its state")
    check(all(n["frame"][2] > 0 and n["frame"][3] > 0 and n["frame"][0] >= 0 and n["frame"][1] >= 0 and n["frame"][0] + n["frame"][2] <= was["width"] + 1
              and n["frame"][1] + n["frame"][3] <= was["height"] + 1 for n in used if n["group"] in ("sidebar", "toolbar")), "and a place in the window")

    print("--- click")
    said = act("click", "Scheduled")
    check(screen()["page"] == "scheduled", "a card by its label: " + said.strip())
    said = act("click", by["groceries"]["ref"])
    check(screen()["page"] == "groceries", "a row by its ref: " + said.strip())
    act("click", "Files")
    check(node("Files")["selected"] and not node("Facts")["selected"], "a tab of the inspector")
    act("click", "Facts")
    act("click", "New List")
    check("list_6" in order() and screen()["page"] == "list_6", "the sidebar's button")
    disclosure = next(n for n in screen()["nodes"] if n["role"] == "disclosure")
    act("click", disclosure["ref"])
    check(not node("Work")["expanded"] and not node("Standup"), "a folder's triangle closes it")
    act("click", disclosure["ref"])
    check(node("Standup") != {}, "and opens it")
    said = act("click", "Today", "--right")
    check("- Rename Today" in said and screen()["page"] == "list_6", "the right button opens the menu, and only that: " + " ".join(said.split()))
    act("click", "Milk")
    act("click", "Eggs", "--double")
    check(says("taps:").startswith("Milk,Eggs,"), "rows on the canvas: " + says("taps:"))
    act("click", "Toggle Inspector")
    check(not node("Toggle Inspector")["expanded"] and soon(lambda: says("taps:") == "nothing"), "the inspector closes, and then nothing in it is among the controls")
    act("click", "Toggle Inspector")
    check(node("Toggle Inspector")["expanded"] and soon(lambda: says("taps:") != "nothing"), "and opens")
    act("click", "Compose")
    check(screen()["sheet"] == "compose", "a button in the toolbar opens a sheet")
    said = refused("click", "Groceries")
    check(said != "" and screen()["page"] == "list_6", "what lies under the sheet can't be clicked: " + said)
    act("click", "Cancel")
    check(screen()["sheet"] == "", "a button in the sheet")

    print("--- drag")

    def drags(words, cards, rows):
        """The app has the pinned ones (*) and the others in one list, so only the order within each says something."""
        said = act("drag", *words).strip()
        now = order().split()
        now = " ".join(p for p in now if p.endswith("*")), " ".join(p for p in now if not p.endswith("*"))
        check(now == (cards, rows), "%s: %s" % (said, " | ".join(now)) + ("" if now == (cards, rows) else ", not %s | %s" % (cards, rows)))

    drags(["Travel", "Scheduled", "--before"], "today* travel* scheduled*", "groceries work+ standup<work list_6")
    drags(["Today", "scheduled", "--after"], "travel* scheduled* today*", "groceries work+ standup<work list_6")
    drags(["travel", "Groceries", "--before"], "scheduled* today*", "travel groceries work+ standup<work list_6")
    drags(["Travel", "Work"], "scheduled* today*", "groceries work+ standup<work list_6 travel<work")
    drags(["travel", "Groceries", "--after"], "scheduled* today*", "groceries travel work+ standup<work list_6")
    drags(["New Place", "Pinned"], "scheduled* today* list_6*", "groceries travel work+ standup<work")
    act("click", "Today")
    act("drag", "Milk", "Bread", "--after")
    check(says("tasks:") == "Eggs Bread Milk Butter", "rows of a list: " + says("tasks:"))
    check(node("today")["ref"] == by["today"]["ref"] and node("travel")["ref"] == by["travel"]["ref"], "every ref is still the same control's")

    print("--- labels")
    act("type", "Search library", "eg")
    check(node("search")["value"] == "eg", "type in the search field by its label")
    act("type", "Search library", "")
    act("click", "Groceries")
    act("type", "title", "by id")
    act("type", "Title", "by label")
    check(node("title")["value"] == "by label", "type in a field")
    said = refused("tap", "Save")
    check('id="save"' in said and 'id="save_copy"' in said and said.count("@e") == 2 and "save" not in says("taps:"), said)
    act("tap", said.split("@e")[2].split()[0].join(["@e", ""]))
    check(says("taps:").endswith("copy,"), "with the ref from there it works")

    print("--- record")
    left = set(os.listdir(state)) | {"refs.json"}
    sheet = tmp + "/inspector.png"
    out = recorded(bk("act", "--record", sheet, "click", "Toggle Inspector"), sheet, 2, "the inspector closes")
    check(out.get("action", {}).get("target", {}).get("label") == "Toggle Inspector", "the JSON says what was done")
    sheet = tmp + "/drag.png"
    out = recorded(bk("act", "--record", sheet, "--mp4", "drag", "Travel", "Today", "--before"), sheet, 2, "a row becomes a card")
    check(out.get("mp4_path") == tmp + "/drag.mp4" and b"avc1" in open(out["mp4_path"], "rb").read(), "with a movie in H.264")
    more = [n for n in os.listdir(state) if n not in left] + [n for n in os.listdir(home + "/tmp") if "record" in n]
    check(not more and sorted(os.listdir(tmp)) == ["drag.mp4", "drag.png", "inspector.png"], "a recording leaves no other file %s" % (more or ""))

    # At rest nothing draws, also after recordings
    control = bk_dev_ctl.Control(state)
    time.sleep(1.0)
    steps = control.ask("timeline")[1]
    time.sleep(2.0)
    check(control.ask("timeline")[1] == steps, "2 seconds at rest draw no frame")
    control.close()
    check(in_front() == front, "another app is in front, as before")
    app = subprocess.run(["pgrep", "-f", lab + "/build/.dev"], capture_output=True, text=True).stdout.split()
    check(len(app) == 1, "there is one process, the app")
    stop()
    check(subprocess.run(["pgrep", "-f", lab], capture_output=True, text=True).stdout.split() in ([], [str(os.getpid())]), "and none after bk dev ends")


# ---------------------------------------------------------------- drafts

def values(*ids):
    nodes = screen()["nodes"]
    return [node(i, nodes).get("value", "gone" if not node(i, nodes) else "") for i in ids]


def comes(what, **want):
    """The field `later` isn't there at once, so this waits a little for what should be in the fields."""
    ok = soon(lambda: values(*want) == list(want.values()))
    check(ok, what if ok else "%s: %s" % (what, values(*want)))


def kept(*texts):
    """Which of these are in any file that the loop or the app has written."""
    found = subprocess.run(["grep", "-rlaF", *[w for t in texts for w in ("-e", t)], state, home], capture_output=True, text=True).stdout
    return [os.path.basename(p) for p in found.split()]


def test_drafts():
    start()
    act("click", "Groceries")
    act("type", "Title", "Tuesday's list")
    act("type", "Notes", "line one\nline two")
    act("type", "Password", "hunter2-secret")
    soon(lambda: node("later"))
    act("type", "Later", "came late")
    act("type", "Fact", "a fact")
    act("click", "Compose")
    act("type", "Reply", "Dear Ann,")
    act("type", "Pin", "4711-secret")
    check(values("reply") == ["Dear Ann,"], "typed into a page, the inspector and a sheet")
    save()
    comes("after a save it is all there again, also in the field that comes late", title="Tuesday's list", notes="line one\nline two", fact="a fact", later="came late")
    check(values("pass") in ([""], ["gone"]), "without the password")
    act("click", "Work")
    act("click", "Groceries")
    save()
    comes("and after clicks and one more save", title="Tuesday's list", later="came late")
    act("click", "Compose")
    check(values("reply", "pin") == ["Dear Ann,", ""], "what was typed in the sheet waits until it opens, without its password: %s" % values("reply", "pin"))
    check(not kept("hunter2-secret", "4711-secret"), "neither password is in a file")
    act("click", "Send")
    save()
    act("click", "Compose")
    check(values("reply") == [""], "what the app has sent doesn't come back")
    act("click", "Cancel")

    # Typing goes on while the save comes. Around the moment between the two apps there is none that answers, and `act` says so
    had, word, last = readies(), 0, ""
    while readies() == had and word < 400:
        done = bk("act", "type", "title", "word %d" % word)
        if done.returncode == 0:
            last = "word %d" % word
        elif "no app runs here" not in done.stderr and "the app did not answer" not in done.stderr:
            check(False, "typing while it builds: " + done.stderr.strip())
        if word == 5:
            with open(lab + "/dx_lab/src/draw.blood", "a") as f:
                f.write("// saved\n")
        word += 1
    check(word > 6 and values("title") == [last], "nothing is lost of what is typed while it builds: %s, %s" % (last, values("title")))

    check(kept(last) != [], "what was typed is in the state for the next app")
    stop()
    start("--reset-state")
    act("click", "Groceries")
    comes("--reset-state forgets it all", title="", notes="", fact="", later="")
    check(not kept(last, "Tuesday's list"), "also in the files: %s" % (kept(last, "Tuesday's list") or "none has it"))
    stop()


# ---------------------------------------------------------------- look

def test_look():
    front = in_front()
    sheet = tmp + "/start.png"
    recorded(bk("look", "mac", "--record", "--out", sheet), sheet, 1, "the start of the app")
    sheet = tmp + "/acts.png"
    out = recorded(bk("look", "mac", "--record", "--act", "click 'Toggle Inspector'", "--act", "click Compose", "--mp4", "--scene", "x", "--out", sheet), sheet, 4, "two actions")
    check([a["verb"] for a in out.get("actions", [])] == ["click", "click"] and out.get("scene") == "x" and os.path.getsize(out.get("mp4_path", sheet)) > 1000, "the JSON has the actions, the scene and the movie")
    done = bk("look", "mac", "--record", "--act", "click Save")
    check(done.returncode == 1 and "Save" in done.stderr and not done.stdout, "an action that can't be done: " + done.stderr.strip().splitlines()[-1])

    copy = tmp + "/scene-fixtures"
    subprocess.run(["cp", "-R", root + "/recipes/scene-fixtures", copy], check=True)
    subprocess.run(["rm", "-rf", copy + "/build"], check=True)
    for scene, want in (("many", "Rain"), ("broken", "Can't Load Stories"), ("nowhere", "Can't Load Stories")):
        # `act` finds it, so the app shows it. A click there changes nothing that matters
        words = "click Rain" if scene == "many" else "click 'Try Again'"
        sheet = tmp + "/scene-%s.png" % scene
        done = bk("look", "mac", "--bloodkit", root, "--record", "--scene", scene, "--act", words, "--out", sheet, cwd=copy, SCENE_FIXTURES=copy + "/fixtures")
        check(done.returncode == 0 and json.loads(done.stdout)["scene"] == scene and size(sheet)[0] > 600, "the recipe's scene %s shows %s%s" % (scene, want, "" if done.returncode == 0 else ": " + done.stderr))
    check(in_front() == front, "another app is in front, as before")
    check(not [n for n in os.listdir(home + "/tmp") if n.startswith(("bk_look.", "bk-record-"))], "no folder is left")
    left = subprocess.run(["pgrep", "-fl", lab + "/|" + copy], capture_output=True, text=True).stdout.splitlines()
    check(not [p for p in left if "drive.py" not in p], "and no process")


try:
    globals()["test_" + part]()
finally:
    if loop and loop.poll() is None:
        stop()
if failed:
    sys.exit("%s: %d failed" % (part, len(failed)))
PY

PIDS=()
trap 'for p in ${PIDS[@]+"${PIDS[@]}"}; do kill "$p" 2>/dev/null || true; done; wait; rm -rf "$TMP_DIR"' EXIT
for part in "${PARTS[@]}"; do
    write_dxlab "$TMP_DIR/$part" "dev.bloodkit.dxlab.$part"
    mkdir "$TMP_DIR/$part.out"
    python3 "$TMP_DIR/drive.py" "$part" "$TMP_DIR/$part" "$ROOT" "$TMP_DIR/$part.out" > "$TMP_DIR/$part.txt" 2>&1 & PIDS+=($!)
done
RC=0
for i in "${!PARTS[@]}"; do
    wait "${PIDS[$i]}" || RC=1
    echo "=== ${PARTS[$i]}"
    cat "$TMP_DIR/${PARTS[$i]}.txt"
done
PIDS=()
[[ "$RC" -eq 0 ]] || { echo "v0.8.0 record and act: FAILED (${SECONDS} s)" >&2; exit 1; }
echo "v0.8.0 record and act: all passed (${SECONDS} s)"
