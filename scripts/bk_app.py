#!/usr/bin/python3
"""What bk knows about the workspace it works on: the app's settings, its BloodKit, and a private copy of its sources.

bk.json, next to workspace.blood, names the app and what its bundle needs:

    {
      "app": "field_notes",                       the folder of the app's package
      "name": "Field Notes",
      "bundle_id": "com.example.fieldnotes",
      "accent": "8B3DFF",
      "icon": "assets/App.icon",                  iOS: a PNG, or a layered .icon
      "display_name": "Notes",                    iOS: the name under the icon
      "platforms": ["macos", "ios"],              what bk check, verify and upgrade look at. Both without it
      "ios": {
        "background_audio": true,
        "frameworks": ["MediaPlayer"],
        "resources": ["assets/words.bin"],
        "entitlements": "ios.entitlements"
      },
      "mac": { "app": "field_notes_mac" }         "ios" and "mac" win over the shared settings
    }

Without a bk.json the settings come from scripts/run-mac.sh and scripts/run-ios.sh, as in apps made before it.

    bk_app.py settings ROOT PLATFORM IN [APP]     the settings as arguments for the build scripts. The app is the one in
                                                  the workspace IN: ROOT, or its copy
    bk_app.py kit ROOT                            the folder of the BloodKit that a Git dependency uses
    bk_app.py copy ROOT PLATFORM BLOODKIT_DIR     makes the private copy: its folder, and BloodKit's folder in it
    bk_app.py platforms ROOT                      the platforms the app is for: macos, ios or both
    bk_app.py identity NAME BUNDLE_ID             whether a bk.json can have them

A NUL ends each argument and folder: a folder's name can have a line break in it, and an argument can be empty.
"""
import ctypes, filecmp, glob, json, os, plistlib, re, shlex, shutil, subprocess, sys, time

SCRIPTS = os.path.dirname(os.path.abspath(__file__))
SKIP_DIRS = {"build", "node_modules"}
SKIP_FILES = re.compile(r"^\.|~$|^#.*#$|\.(swp|swo|tmp|bak|orig|md)$|^bk_entry_gen\.blood$")
# In the dev loop's copy, the real dev code takes the place of the empty files. What bloodkit_dev.m includes (dev/*.inc) goes
# beside it: blood looks for changes in mac/ and not in dev/.
DEV_CODE = {"src/dev_hooks.blood": "dev/dev_hooks.blood.in", "mac/bloodkit_dev.m": "dev/bloodkit_dev.m"}
# Where the copy has a BloodKit that is no package of the workspace itself.
COPIED_KIT = "vendor/bloodkit"


class Stop(Exception):
    """A reason not to start or to go on."""


def read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return ""


def remove(path):
    try:
        os.remove(path)
    except FileNotFoundError:
        pass


def private_folder(root, *parts):
    """Makes a folder in the workspace that bk writes to and deletes from. No link may lead it elsewhere."""
    at = root
    for part in parts:
        at = os.path.join(at, part)
        if os.path.islink(at):
            raise Stop("%s is a link, and bk writes and deletes in there. Remove the link." % at)
        os.makedirs(at, exist_ok=True)
    return at


def leads_out(root, path):
    """Whether a path in the workspace ends up outside of it, through a link."""
    real = os.path.realpath(root)
    return not (os.path.realpath(os.path.join(root, path)) + os.sep).startswith(real + os.sep)


def ignore_in_git(folder):
    """In place of whatever has that name, and never through a link."""
    path = os.path.join(folder, ".gitignore")
    if os.path.islink(path) or read(path) != "*\n":
        remove(path)
        with open(path, "x", encoding="utf-8") as f:
            f.write("*\n")


def inside(path):
    """Whether a path leads into the folder that it starts from, whatever the links in there are."""
    return not os.path.isabs(path) and os.pardir not in path.split(os.sep)


def package_name(folder):
    m = re.search(r'^\s*name:\s*"([^"]+)"', read(os.path.join(folder, "package.blood")), re.M)
    return m.group(1) if m else ""


# --- The app's settings ---

TEXT, YES, LIST = "a text", "true or false", "a list of texts"
PLIST, DOCS = "an object of Info.plist keys", "a list of document types"
SHARED = {"app": TEXT, "name": TEXT, "bundle_id": TEXT, "accent": TEXT, "icon": TEXT, "display_name": TEXT, "documents": DOCS}
IOS = dict(SHARED, background_audio=YES, frameworks=LIST, resources=LIST, entitlements=TEXT,
           privacy_manifest=TEXT, info_plist=PLIST, files_app=YES)
# A Mac build has no use for the icon and the display name.
MAC = {key: SHARED[key] for key in ("app", "name", "bundle_id", "accent", "documents")}
NEEDED = ("app", "name", "bundle_id")
PLATFORMS = ("macos", "ios")
# In the order of the arguments. The last four are only for iOS.
FLAGS = (("app", "--app"), ("name", "--name"), ("display_name", "--display-name"), ("bundle_id", "--bundle-id"),
         ("accent", "--accent"), ("icon", "--icon"), ("entitlements", "--entitlements"), ("frameworks", "--framework"),
         ("resources", "--resource"), ("privacy_manifest", "--privacy-manifest"))
PATHS = ("app", "icon", "entitlements", "resources", "privacy_manifest")
# The build writes these, or `documents` does.
OWNED_KEYS = ("CFBundleIdentifier", "CFBundleExecutable", "CFBundlePackageType", "CFBundleSupportedPlatforms",
              "MinimumOSVersion", "CFBundleDocumentTypes", "UTExportedTypeDeclarations", "UTImportedTypeDeclarations")
SYSTEM_TYPES = ("public.", "com.apple.", "dyn.")


def check_text(where, text):
    # A line break would turn part of a setting into another argument, and so could a dash at the start.
    if not text.strip() or re.search(r"[\x00-\x1f\x7f\ud800-\udfff]", text):
        raise Stop("bk.json: %s must not be empty or have CR, LF, NUL or another control character" % where)
    if text.startswith("-"):
        raise Stop("bk.json: %s must not start with a dash" % where)


def check_plist(where, value, depth=0):
    if depth > 8:
        raise Stop("bk.json: %s is nested too deeply" % where)
    if isinstance(value, str):
        if re.search(r"[\x00-\x08\x0b-\x1f\x7f\ud800-\udfff]", value):
            raise Stop("bk.json: %s must not have control characters" % where)
    elif isinstance(value, dict):
        for key, inner in value.items():
            check_text(where, key)
            check_plist('%s."%s"' % (where, key), inner, depth + 1)
    elif isinstance(value, list):
        for inner in value:
            check_plist(where, inner, depth + 1)
    elif not isinstance(value, (bool, int, float)):
        raise Stop("bk.json: %s must not be null" % where)


DOCUMENT_KEYS = {"name": str, "uti": str, "extensions": list, "description": str, "conforms_to": list,
                 "mime_types": list, "package": bool, "declare": str, "role": str, "rank": str, "export_to": list}


def check_documents(where, documents):
    """Validate `documents` and fill in the defaults that the plist needs."""
    if not isinstance(documents, list):
        raise Stop("bk.json: %s must be %s" % (where, DOCS))
    utis, extensions = set(), set()
    for n, doc in enumerate(documents):
        at = "documents[%d]" % n

        def stop(key, why):
            raise Stop("bk.json: %s.%s %s" % (at, key, why))

        if not isinstance(doc, dict):
            raise Stop("bk.json: %s must be an object, { ... }" % at)
        for key, value in doc.items():
            kind = DOCUMENT_KEYS.get(key)
            if kind is None:
                stop(key, "is not a document setting")
            if not isinstance(value, kind) or kind is list and not all(isinstance(v, str) for v in value):
                stop(key, "has the wrong type")
            for text in value if kind is list else [value] if kind is str else []:
                check_text('"%s.%s"' % (at, key), text)
        for key in ("name", "uti", "extensions"):
            if not doc.get(key):
                stop(key, "is required")
        declare, package = doc.get("declare", "exported"), doc.get("package", False)
        if declare not in ("exported", "imported", "none"):
            stop("declare", 'must be "exported", "imported" or "none"')
        if doc.get("role", "Editor") not in ("Editor", "Viewer", "Shell", "None"):
            stop("role", "must be Editor, Viewer, Shell or None")
        if doc.get("rank", "Owner") not in ("Owner", "Default", "Alternate", "None"):
            stop("rank", "must be Owner, Default, Alternate or None")
        for uti in [doc["uti"], *doc.get("conforms_to", []), *doc.get("export_to", [])]:
            if not re.fullmatch(r"[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+", uti):
                stop("uti", "is not a type identifier: %s" % uti)
        if declare == "exported" and doc["uti"].startswith(SYSTEM_TYPES):
            stop("uti", "belongs to the system, so the app cannot export it (use \"imported\" or \"none\")")
        if doc["uti"] in utis:
            stop("uti", "is there twice")
        utis.add(doc["uti"])
        for extension in doc["extensions"]:
            if not re.fullmatch(r"[a-z0-9][a-z0-9+_-]*(\.[a-z0-9+_-]+)*", extension):
                stop("extensions", "takes lowercase extensions without a leading dot: %s" % extension)
            if extension in extensions:
                stop("extensions", "names %s twice" % extension)
            extensions.add(extension)
        conforms = doc.get("conforms_to") or (["com.apple.package"] if package else ["public.data"])
        if package:
            if "com.apple.package" not in conforms:
                stop("conforms_to", "of a package must include com.apple.package")
            if "public.directory" in conforms:
                stop("conforms_to", "must not list public.directory for a package")
            if doc.get("mime_types"):
                stop("mime_types", "cannot be used for a package")
        if len(doc.get("export_to", [])) != len(set(doc.get("export_to", []))):
            stop("export_to", "has a type twice")


def document_plist(documents, platform):
    """CFBundleDocumentTypes and the type declarations that go with them."""
    out, declared = {}, {"exported": [], "imported": []}
    types = []
    for doc in documents:
        declare, package = doc.get("declare", "exported"), doc.get("package", False)
        entry = {"CFBundleTypeName": doc["name"], "CFBundleTypeRole": doc.get("role", "Editor"),
                 "LSHandlerRank": doc.get("rank", "Owner" if declare == "exported" else "Alternate"),
                 "LSItemContentTypes": [doc["uti"]]}
        if package:
            entry["LSTypeIsPackage"] = True
        if platform == "mac" and doc.get("export_to"):
            entry["NSExportableTypes"] = doc["export_to"]
        types.append(entry)
        if declare == "none":
            continue
        conforms = list(doc.get("conforms_to") or (["com.apple.package"] if package else ["public.data"]))
        if "public.content" not in conforms:
            conforms.append("public.content")
        tags = {"public.filename-extension": doc["extensions"]}
        if doc.get("mime_types"):
            tags["public.mime-type"] = doc["mime_types"]
        declared[declare].append({"UTTypeIdentifier": doc["uti"],
                                  "UTTypeDescription": doc.get("description", doc["name"]),
                                  "UTTypeConformsTo": conforms, "UTTypeTagSpecification": tags})
    if types:
        out["CFBundleDocumentTypes"] = types
    for kind, key in (("exported", "UTExportedTypeDeclarations"), ("imported", "UTImportedTypeDeclarations")):
        if declared[kind]:
            out[key] = declared[kind]
    return out


def merge_plist(root, platform, app, path):
    """Add what bk.json declares to an Info.plist that a build wrote."""
    if not os.path.lexists(os.path.join(root, "bk.json")):
        return
    settings = read_bk_json(root, platform, paths=False)
    if app and os.path.realpath(app) != os.path.realpath(os.path.join(root, settings["app"])):
        return
    added = document_plist(settings.get("documents", []), platform)
    if platform == "ios":
        if settings.get("files_app"):
            added.update(UIFileSharingEnabled=True, LSSupportsOpeningDocumentsInPlace=True)
        added.update(settings.get("info_plist", {}))
    if not added:
        return
    with open(path, "rb") as f:
        info = plistlib.load(f)
    info.update(added)
    with open(path, "wb") as f:
        plistlib.dump(info, f, sort_keys=False)


def check_section(section, allowed, prefix=""):
    for key, value in section.items():
        where = '"%s%s"' % (prefix, key)
        kind = allowed.get(key)
        if kind is None:
            if prefix == "mac." and key in IOS:
                raise Stop("bk.json: %s has no use: only iOS builds have that setting" % where)
            if key in IOS and not prefix:
                raise Stop('bk.json: %s belongs in "ios"' % where)
            raise Stop("bk.json: there is no setting %s" % where)
        right = {TEXT: isinstance(value, str), YES: isinstance(value, bool),
                 LIST: isinstance(value, list) and all(isinstance(v, str) for v in value),
                 PLIST: isinstance(value, dict), DOCS: isinstance(value, list)}[kind]
        if kind is DOCS:
            check_documents(where, value)
        elif right and kind is PLIST:
            for owned in OWNED_KEYS:
                if owned in value:
                    raise Stop("bk.json: %s must not set %s: the build or \"documents\" writes it" % (where, owned))
            check_plist(where, value)
        if not right:
            raise Stop("bk.json: %s must be %s" % (where, kind))
        for text in value if kind is LIST else [value] if kind is TEXT else []:
            check_text(where, text)
            if key in PATHS and os.path.isabs(text):
                raise Stop("bk.json: %s must be relative to bk.json: %s" % (where, text))
            if key == "app" and not inside(text):
                raise Stop("bk.json: %s must be a folder in the workspace: %s" % (where, text))


def no_double(pairs):
    found = {}
    for key, value in pairs:
        if key in found:
            raise Stop('bk.json: "%s" is there twice' % key)
        found[key] = value
    return found


def load_bk_json(root):
    """The object in bk.json, and the platforms it is for. Those are no setting of a build, so they are not in the object."""
    try:
        with open(os.path.join(root, "bk.json"), encoding="utf-8") as f:
            whole = json.load(f, object_pairs_hook=no_double)
    except (OSError, ValueError, RecursionError) as error:
        raise Stop("bk.json can't be read: %s" % error)
    if not isinstance(whole, dict):
        raise Stop("bk.json: it must be an object, { ... }")
    named = whole.pop("platforms", list(PLATFORMS))
    if (not isinstance(named, list) or not named or not all(isinstance(p, str) and p in PLATFORMS for p in named)
            or len(set(named)) != len(named)):
        raise Stop('bk.json: "platforms" must be a list with "macos", "ios" or both, each once, not %s' % json.dumps(named))
    return whole, tuple(p for p in PLATFORMS if p in named)


def platforms(root):
    """What the app is for. bk check, verify and upgrade leave out what only another platform needs."""
    return load_bk_json(root)[1] if os.path.lexists(os.path.join(root, "bk.json")) else PLATFORMS


def read_bk_json(root, platform, paths=True):
    whole, _ = load_bk_json(root)
    sections = {}
    for name, allowed in (("ios", IOS), ("mac", MAC)):
        sections[name] = whole.pop(name, {})
        if not isinstance(sections[name], dict):
            raise Stop('bk.json: "%s" must be an object, { ... }' % name)
        check_section(sections[name], allowed, name + ".")
    check_section(whole, SHARED)
    settings = dict(whole, **sections[platform])
    for key in NEEDED:
        if key not in settings:
            raise Stop('bk.json: "%s" is missing, for all platforms or in "%s"' % (key, platform))
    if platform == "mac":
        settings = {key: value for key, value in settings.items() if key in MAC}
    for key in PATHS if paths else ():
        for path in settings[key] if key == "resources" and key in settings else [settings[key]] if key in settings else []:
            there = os.path.join(root, path, "package.blood" if key == "app" else "")
            if not os.path.exists(there.rstrip("/")):
                raise Stop('bk.json: "%s" names %s, but there is no %s' % (key, path, "package.blood in it" if key == "app" else "such file"))
    for folder in (settings["app"], os.path.join(settings["app"], "src")) if paths else ():  # a build writes its entry point in there
        if leads_out(root, folder):
            raise Stop('bk.json: "app" must be a folder in the workspace, but a link leads from %s to %s'
                       % (folder, os.path.realpath(os.path.join(root, folder))))
    return settings


def run_script_settings(root, platform):
    """The app, name, bundle id, accent and so on that scripts/run-mac.sh or run-ios.sh gives to the build."""
    text = read(os.path.join(root, "scripts", "run-%s.sh" % platform)).replace("\\\n", " ")
    try:
        words = shlex.split(text, comments=True)
    except ValueError:
        return {}
    keys = {flag: key for key, flag in FLAGS if key in SHARED}
    settings = {}
    args = iter(words)
    for flag in args:
        if flag in keys:
            value = next(args, None)
            if value is None:
                break
            if "\r" in value or "\n" in value:
                raise Stop("settings inherited from scripts/run-%s.sh must not contain CR or LF" % platform)
            if keys[flag] in PATHS:
                value = re.sub(r"^\$(?:ROOT|\{ROOT\})/", "", value)
            settings[keys[flag]] = value
    return settings


def app_settings(root, platform):
    """All settings that the app has, with paths relative to root. The two sources never mix."""
    if os.path.lexists(os.path.join(root, "bk.json")):
        return read_bk_json(root, platform)
    return run_script_settings(root, platform)


def settings_arguments(root, copy, settings):
    args = []
    for key, flag in FLAGS:
        for value in settings.get(key, []) if key in ("frameworks", "resources") else [settings[key]] if key in settings else []:
            args += [flag, os.path.join(copy if key == "app" else root, value) if key in PATHS else value]
    if settings.get("background_audio"):
        args.append("--background-audio")
    return args


# --- BloodKit ---

def kit_folder(given):
    """The package in the folder of a BloodKit clone, or that package itself."""
    for folder in (given, os.path.join(given, "bloodkit")):
        if package_name(folder) == "bloodkit":
            return os.path.realpath(folder)
    raise Stop("there is no BloodKit in " + given)


def locked_kit(root):
    """Whether the workspace takes BloodKit from Git. Then a folder that looks like BloodKit isn't what blood builds with."""
    return bool(re.search(r'^\s*name:\s*"bloodkit"', read(os.path.join(root, "package.lock")), re.M))


def git_kit(root):
    """Where blood keeps the BloodKit that this workspace takes from Git."""
    env = dict(os.environ, PATH=os.path.expanduser("~/.blood/bin") + ":/opt/homebrew/bin:" + os.environ.get("PATH", ""))
    for fetched in (False, True):
        out = subprocess.run(["blood", "pkg", "info", "bloodkit", "--json"], cwd=root, env=env, capture_output=True, text=True)
        try:
            info = json.loads(out.stdout)
        except ValueError:
            info = {}
        folder = info.get("cache_path", "")
        if info.get("cached") and package_name(folder) == "bloodkit":
            return folder
        if not fetched:
            subprocess.run(["blood", "pkg", "fetch"], cwd=root, env=env, capture_output=True)
    raise Stop("this workspace has no BloodKit: none among its packages, and none that 'blood pkg info bloodkit' finds")


# --- The workspace and its copy ---

libc = ctypes.CDLL(None)
PACKAGE = re.compile(r"[A-Za-z_][A-Za-z0-9_-]*(\.[A-Za-z_][A-Za-z0-9_-]*)*")
GIT_SOURCE = re.compile(r"source\s*:\s*\.(?:Git|Path)\s*\{[^{}]*\}\s*,?\s*")


def dependency_blocks(text):
    """Where each `Dep { ... }` of a package.blood lies. Its source has braces of its own."""
    for start in re.finditer(r"\bDep\s*\{", text):
        depth, at = 1, start.end()
        while depth and at < len(text):
            depth += {"{": 1, "}": -1}.get(text[at], 0)
            at += 1
        yield start.start(), at


def use_copied_kit(rel, text):
    """The text of a file in the copy, where BloodKit is a package of the workspace and doesn't come from Git."""
    if os.path.basename(rel) == "package.blood":
        for start, end in reversed(list(dependency_blocks(text))):
            block = text[start:end]
            if re.search(r'\bname\s*:\s*"bloodkit"', block):
                text = text[:start] + GIT_SOURCE.sub("", block) + text[end:]
    elif rel == "workspace.blood":
        text = re.sub(r"(\bmembers\s*:\s*\[)", r'\1"%s", ' % COPIED_KIT, text, count=1)
    elif rel == "package.lock":
        text = re.sub(r'^[ \t]*LockedDep \{\n\s*name: "bloodkit"\n.*?^[ \t]*\}\n', "", text, flags=re.S | re.M)
    return text


class Workspace:
    """The packages of an app, and what its private copy has in their place.

    kit is the folder of another BloodKit to build with. A copy with BloodKit's own dev code in it needs dev."""
    def __init__(self, root, kit="", dev=False):
        self.root, self.given_kit, self.dev = root, kit, dev
        self.refresh()

    def refresh(self):
        """Reads again what the workspace consists of. True if that changed."""
        before = vars(self).copy()
        self.members = self.read_members()
        self.kit = next((f for f, n in self.members.items() if n == "bloodkit"), "")
        self.outside = not self.kit
        if self.outside:
            self.kit = COPIED_KIT
            # A folder there that is no package of the workspace is no part of the build, and doesn't get into the copy.
            for folder in self.members:
                if (folder + "/").startswith(self.kit + "/"):
                    raise Stop("the package in %s is in the way: BloodKit's copy goes there" % folder)
            self.kit_source = self.given_kit or git_kit(self.root)
        else:
            if locked_kit(self.root):
                raise Stop("this workspace has two BloodKits: the package in %s, and one from Git in its package.lock. "
                           "Remove one, and run 'blood pkg lock'." % self.kit)
            self.kit_source = self.given_kit or os.path.join(self.root, self.kit)
        # The scripts belong to BloodKit: those beside the given one, those of the app, or those that run now.
        self.scripts = next((s for s in (os.path.join(os.path.dirname(self.given_kit), "scripts") if self.given_kit else "",
                                         "" if self.outside else os.path.join(self.root, "scripts"))
                             if s and os.path.isfile(os.path.join(s, "build-ios.sh"))), SCRIPTS)
        return before != vars(self)

    def read_members(self):
        """The packages of the workspace: folder as written in workspace.blood -> name."""
        text = re.sub(r"//.*", "", read(os.path.join(self.root, "workspace.blood")))
        m = re.search(r"members\s*:\s*\[(.*?)\]", text, re.S)
        if not m:
            raise Stop("no workspace.blood with members in " + self.root)
        found = {}
        for item in re.findall(r'"([^"]+)"', m.group(1)):
            if not inside(item):
                raise Stop("workspace.blood: the package %s must be in the workspace" % item)
            for folder in sorted(glob.glob(os.path.join(self.root, item))):
                name = package_name(folder)
                if name:
                    if not PACKAGE.fullmatch(name):
                        raise Stop("%s/package.blood: %r is no name for a package" % (os.path.relpath(folder, self.root), name))
                    found[os.path.relpath(folder, self.root)] = name
        return found

    def look(self, also=()):
        """Every file the build uses: path in the copy -> (path of the source, what changes when it is saved).
        What is in `also` stays where it is, and is only watched. Those have their full path in place of one in the copy."""
        seen = {}

        def add(rel, src):
            try:
                st = os.stat(src)
            except OSError:
                return  # deleted just now
            seen[rel] = (src, (st.st_mtime_ns, st.st_size, st.st_ino))

        folders = {folder: os.path.join(self.root, folder) for folder in self.members}
        folders[self.kit] = self.kit_source
        folders["scripts"] = self.scripts
        for folder, top in folders.items():
            for at, dirs, files in os.walk(top):
                # A package can lie inside another one's folder, and is listed itself.
                # `build` next to package.blood is output, but src/build is a folder like any other.
                dirs[:] = [d for d in dirs if d[0] != "." and not (at == top and d in SKIP_DIRS)
                           and os.path.relpath(os.path.join(at, d), self.root) not in folders]
                for f in files:
                    # The apps that BloodKit's own tests keep beside the scripts would be part of a package at the root
                    if not SKIP_FILES.search(f) and not (folder == "scripts" and f.endswith(".blood")):
                        src = os.path.join(at, f)
                        add(os.path.normpath(os.path.join(folder, os.path.relpath(src, top))), src)
            if folder == self.kit and self.dev:
                for empty, real in DEV_CODE.items():
                    add(os.path.join(folder, empty), os.path.join(top, real))
                for real in glob.glob(os.path.join(glob.escape(top), "dev", "*.inc")):
                    add(os.path.join(folder, "mac", os.path.basename(real)), real)
        for f in os.listdir(self.root):
            if f == "workspace.blood" or f.endswith(".lock"):
                add(f, os.path.join(self.root, f))
        for path in also:
            add(path, path)
            for at, _, files in os.walk(path):
                for f in files:
                    add(os.path.join(at, f), os.path.join(at, f))
        return seen

    def update_copy(self, seen, copy, done):
        """Makes the copy the same as `seen`. `done` remembers what was copied. What isn't in it, at the start or after an
        interrupted copy, is compared with the file that is there. It has no links: one could lead out of the copy."""
        private_folder(self.root, *os.path.relpath(copy, self.root).split(os.sep))  # it may have become a link since the last time
        now = time.time_ns()
        real = os.path.realpath(copy)
        for at, dirs, files in os.walk(copy):
            for link in [f for f in dirs + files if os.path.islink(os.path.join(at, f))]:
                os.remove(os.path.join(at, link))
                done.clear()
            files = [f for f in files if os.path.lexists(os.path.join(at, f))]
            dirs[:] = [d for d in dirs if d[0] != "." and not (at == copy and d == "build")]
            for f in files:
                rel = os.path.relpath(os.path.join(at, f), copy)
                if f[0] != "." and rel not in seen:
                    done.pop(rel, None)
                    os.remove(os.path.join(at, f))
        for rel, (src, stamp) in seen.items():
            dst = os.path.join(copy, rel)
            if os.path.isabs(rel) or (done.get(rel) == stamp and os.path.lexists(dst)):
                continue
            if not inside(rel) or not (os.path.realpath(os.path.dirname(dst)) + os.sep).startswith(real + os.sep):
                raise Stop("%s would be written outside of the copy" % rel)
            there = os.path.isfile(dst)
            text = None
            if self.outside and os.path.basename(rel) in ("package.blood", "workspace.blood", "package.lock"):
                with open(src, encoding="utf-8") as f:
                    text = use_copied_kit(rel, f.read())
            if not (there and (filecmp.cmp(src, dst, shallow=False) if text is None else read(dst) == text)):
                done.pop(rel, None)
                if os.path.isdir(dst):
                    shutil.rmtree(dst)
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                remove(dst)
                if text is not None:
                    with open(dst, "w", encoding="utf-8") as f:
                        f.write(text)
                # A clone shares its blocks with the source, so the copy takes no space.
                elif libc.clonefile(os.fsencode(src), os.fsencode(dst), 0) != 0:
                    shutil.copy2(src, dst)
                os.chmod(dst, os.stat(dst).st_mode | 0o200)  # blood's cache is read-only
                if there:
                    os.utime(dst, ns=(now, now))  # newer than what was compiled from it, whatever its date in the source
            done[rel] = stamp


def answer(texts):
    sys.stdout.buffer.write(b"".join(os.fsencode(text) + b"\0" for text in texts))


def main():
    command, args = (sys.argv[1] if len(sys.argv) > 1 else ""), sys.argv[2:]
    if command == "settings" and len(args) in (3, 4):
        root, platform, copy = args[:3]
        settings = app_settings(root, platform)
        # Another app than the one with the settings starts without any.
        if len(args) == 4 and os.path.realpath(args[3]) != os.path.realpath(os.path.join(root, settings.get("app", ""))):
            settings = {}
        answer(settings_arguments(root, copy, settings))
    elif command == "plist" and len(args) == 4:
        merge_plist(*args)
    elif command == "kit" and len(args) == 1:
        workspace = Workspace(args[0])
        answer([workspace.kit_source])
    elif command == "platforms" and len(args) == 1:
        answer(platforms(args[0]))
    elif command == "identity" and len(args) == 2:
        check_text('"name"', args[0])
        check_text('"bundle_id"', args[1])
    elif command == "copy" and len(args) == 3:
        root, platform, kit = args
        workspace = Workspace(root, kit_folder(kit))
        copy = private_folder(root, "build", ".local", platform)
        ignore_in_git(os.path.dirname(copy))
        workspace.update_copy(workspace.look(), copy, {})
        answer([copy, os.path.join(copy, workspace.kit)])
    else:
        sys.exit("bk_app.py is for bk and the dev loop. See the top of the file.")


if __name__ == "__main__":
    try:
        main()
    except Stop as stop:
        sys.exit("bk: %s" % stop)
    except (OSError, UnicodeError) as problem:
        sys.exit("bk: %s" % problem)
