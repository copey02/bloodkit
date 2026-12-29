#!/usr/bin/python3 -B
"""Content-addressed shared cache of BloodKit's Objective-C host objects.

The cache key hashes every host source, every included .inc/.h, the embedded
metallib, SDK version, compiler version, arch and compile flags.  Entries live
under ~/Library/Caches/bloodkit/v1/<2hex>/<sha>/host/<sdk>-<arch>/ and are
published atomically under an exclusive per-key flock.

Two modes:
  prepare ...   ensure the entry exists and print shell assignments that put a
                tiny clang/xcrun shim at the front of PATH for one build.
  key ...       print the cache key/path (useful for tests).
"""
from __future__ import annotations

import argparse
import concurrent.futures
import fcntl
import hashlib
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

CACHE_VERSION = "r2p1-v1"
CACHE_ROOT = Path(os.environ.get("BK_HOST_CACHE_ROOT") or (Path.home() / "Library/Caches/bloodkit/v1"))

SHIM_C = r'''
#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static const char *base_name(const char *p) {
    const char *s = strrchr(p, '/');
    return s ? s + 1 : p;
}

static void stem_m(const char *orig, char *out, size_t cap) {
    const char *b = base_name(orig);
    snprintf(out, cap, "%s", b);
    size_t n = strlen(out);
    if (n > 2 && out[n - 2] == '.' && out[n - 1] == 'm') out[n - 2] = 0;
}

static int arg_index(int argc, char **argv, const char *flag) {
    for (int i = 1; i < argc; i++) if (strcmp(argv[i], flag) == 0) return i;
    return -1;
}

static void trace_line(const char *kind, const char *a, const char *b) {
    const char *path = getenv("BK_HOST_CACHE_TRACE");
    if (!path || !*path) return;
    FILE *f = fopen(path, "a");
    if (!f) return;
    fprintf(f, "%s\t%s\t%s\n", kind, a ? a : "", b ? b : "");
    fclose(f);
}

static int copy_file(const char *src, const char *dst) {
    remove(dst);
    /* Copy instead of hardlink so the hydrated object gets a fresh mtime
       (headers touched after the shared entry was built stay older). */
    int in = open(src, O_RDONLY);
    if (in < 0) return -1;
    int out = open(dst, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (out < 0) { close(in); return -1; }
    char buf[65536];
    ssize_t n;
    int ok = 0;
    while ((n = read(in, buf, sizeof buf)) > 0) {
        ssize_t off = 0;
        while (off < n) {
            ssize_t w = write(out, buf + off, (size_t)(n - off));
            if (w <= 0) { ok = -1; break; }
            off += w;
        }
        if (ok) break;
    }
    if (n < 0) ok = -1;
    close(in);
    if (close(out) != 0) ok = -1;
    return ok;
}

static void write_text(const char *path, const char *text) {
    FILE *f = fopen(path, "w");
    if (!f) return;
    fputs(text, f);
    fclose(f);
}

static void make_escape(FILE *f, const char *s) {
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
        if (*p == ' ' || *p == '\\' || *p == '#' || *p == '\t') fputc('\\', f);
        fputc(*p, f);
    }
}

static int write_depfile(const char *obj_dep_path, const char *target, const char *deps_path, const char *kit) {
    FILE *items = fopen(deps_path, "r");
    if (!items) return -1;
    FILE *out = fopen(obj_dep_path, "w");
    if (!out) { fclose(items); return -1; }
    make_escape(out, target);
    fputc(':', out);
    char line[8192];
    size_t klen = kit ? strlen(kit) : 0;
    while (fgets(line, sizeof line, items)) {
        size_t n = strlen(line);
        while (n && (line[n - 1] == '\n' || line[n - 1] == '\r')) line[--n] = 0;
        if (n < 2 || line[1] != '\t') continue;
        const char *tok = line + 2;
        fputc(' ', out);
        if (line[0] == 'K' && klen) {
            /* escape kit prefix */
            make_escape(out, kit);
            fputc('/', out);
        }
        make_escape(out, tok);
    }
    fputc('\n', out);
    fclose(items);
    fclose(out);
    return 0;
}

int main(int argc, char **argv) {
    const char *self = base_name(argv[0]);
    const char *entry = getenv("BK_HOST_ENTRY");
    const char *kit = getenv("BK_KIT");
    if (!entry || !*entry) goto forward;

    int mode_xcrun = strcmp(self, "xcrun") == 0;
    const char *src = NULL;
    int has_c = 0, has_E = 0, clang_word = 0;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "-c") == 0) has_c = 1;
        if (strcmp(argv[i], "-E") == 0) has_E = 1;
        if (strcmp(argv[i], "clang") == 0) clang_word = 1;
        size_t n = strlen(argv[i]);
        if (n > 2 && strcmp(argv[i] + n - 2, ".m") == 0) src = argv[i];
    }
    if (!src) goto forward;
    /* Blood restricts the code of a package from Git, and proves from clang's own depfile and include log what it reads. The
       cached objects have no such restrictions, and only clang can give the proof. */
    if (arg_index(argc, argv, "-fno-gnu-inline-asm") >= 0) goto forward;
    if (mode_xcrun && (!clang_word || !has_c)) goto forward;
    if (!mode_xcrun && !has_c && !has_E) goto forward;

    char stem[512];
    stem_m(src, stem, sizeof stem);
    char obj_path[4096], deps_path[4096];
    snprintf(obj_path, sizeof obj_path, "%s/objs/%s.o", entry, stem);
    snprintf(deps_path, sizeof deps_path, "%s/deps/%s.deps", entry, stem);
    if (access(obj_path, R_OK) != 0) goto forward;

    if (mode_xcrun) {
        int oi = arg_index(argc, argv, "-o");
        int mi = arg_index(argc, argv, "-MF");
        if (oi < 0 || oi + 1 >= argc) goto forward;
        const char *out = argv[oi + 1];
        if (copy_file(obj_path, out) != 0) goto forward;
        if (mi >= 0 && mi + 1 < argc) write_depfile(argv[mi + 1], out, deps_path, kit);
        trace_line("hit", stem, "xcrun-c");
        return 0;
    }

    int oi = arg_index(argc, argv, "-o");
    int mi = arg_index(argc, argv, "-MF");
    if (has_E) {
        if (oi < 0 || oi + 1 >= argc) goto forward;
        const char *out = argv[oi + 1];
        const char *key = getenv("BK_HOST_KEY");
        char buf[1024];
        snprintf(buf, sizeof buf, "/* bk_host_cache %s %s */\n", key ? key : "", stem);
        write_text(out, buf);
        if (mi >= 0 && mi + 1 < argc) {
            FILE *f = fopen(argv[mi + 1], "w");
            if (f) {
                make_escape(f, out);
                fputs(": ", f);
                make_escape(f, src);
                fputc('\n', f);
                fclose(f);
            }
        }
        trace_line("hit", stem, "clang-E");
        return 0;
    }
    if (has_c) {
        if (oi < 0 || oi + 1 >= argc) goto forward;
        const char *out = argv[oi + 1];
        if (copy_file(obj_path, out) != 0) goto forward;
        if (mi >= 0 && mi + 1 < argc) write_depfile(argv[mi + 1], out, deps_path, kit);
        trace_line("hit", stem, "clang-c");
        return 0;
    }

forward:;
    char joined[8192];
    joined[0] = 0;
    for (int i = 1; i < argc && strlen(joined) < sizeof joined - 64; i++) {
        strncat(joined, argv[i], sizeof joined - strlen(joined) - 2);
        strncat(joined, " ", sizeof joined - strlen(joined) - 1);
    }
    trace_line("exec", self, joined);
    if (mode_xcrun) {
        const char *real = getenv("BK_REAL_XCRUN");
        if (!real || !*real) real = "/usr/bin/xcrun";
        char **na = calloc((size_t)argc + 1, sizeof(char *));
        na[0] = (char *)real;
        for (int i = 1; i < argc; i++) na[i] = argv[i];
        execv(real, na);
    } else {
        const char *real = getenv("BK_REAL_CLANG");
        if (!real || !*real) real = "/usr/bin/clang";
        char **na = calloc((size_t)argc + 1, sizeof(char *));
        na[0] = (char *)real;
        for (int i = 1; i < argc; i++) na[i] = argv[i];
        execv(real, na);
    }
    perror("bk-host-shim");
    return 127;
}
'''


def die(msg: str) -> "NoReturn":
    print(f"bk_host_cache: {msg}", file=sys.stderr)
    raise SystemExit(1)


def read_text(path: Path) -> str:
    try:
        return path.read_text(errors="surrogateescape")
    except OSError:
        return ""


def discover_sources(kit: Path, platform: str) -> list[str]:
    text = read_text(kit / "package.blood")
    found: list[str] = []
    for m in re.finditer(r"c_sources\s*:\s*\[(.*?)\]", text, re.S):
        for s in re.findall(r'"([^"]+)"', m.group(1)):
            if s.endswith(".m"):
                found.append(s)
    if not found:
        return []
    if platform == "ios":
        found = [s for s in found if s != "mac/bloodkit_appkit.m"]
        ios_dir = kit / "ios"
        if ios_dir.is_dir():
            for p in sorted(ios_dir.glob("*.m")):
                rel = f"ios/{p.name}"
                if rel not in found:
                    found.append(rel)
    # stable order, unique
    return sorted(dict.fromkeys(found))


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def _platform_dir(sdk: str) -> str:
    return {
        "macosx": "MacOSX",
        "iphonesimulator": "iPhoneSimulator",
        "iphoneos": "iPhoneOS",
    }.get(sdk, sdk)


def _toolchain_stamp(sdk: str) -> tuple[str, tuple | None, str | None]:
    dev = os.environ.get("DEVELOPER_DIR")
    if not dev:
        default = "/Applications/Xcode.app/Contents/Developer"
        if os.path.isdir(default):
            dev = default
        else:
            try:
                dev = subprocess.check_output(["/usr/bin/xcode-select", "-p"], text=True, timeout=5).strip()
            except Exception:
                dev = ""
    pdir = os.path.join(dev, "Platforms", f"{_platform_dir(sdk)}.platform", "Developer", "SDKs") if dev else ""
    settings = None
    sdk_path = None
    if pdir and os.path.isdir(pdir):
        for cand in sorted(os.listdir(pdir)):
            if cand.endswith(".sdk"):
                sp = os.path.join(pdir, cand)
                st = os.path.join(sp, "SDKSettings.json")
                if os.path.isfile(st):
                    sdk_path = sp
                    settings = st
                    break
    clang = os.path.join(dev, "Toolchains/XcodeDefault.xctoolchain/usr/bin/clang") if dev else "/usr/bin/clang"
    st_parts: list[int] = []
    for f in (settings, clang):
        try:
            st = os.stat(f) if f else None
            st_parts.extend([st.st_mtime_ns, st.st_size] if st else [0, 0])
        except OSError:
            st_parts.extend([0, 0])
    return sdk, tuple(st_parts), settings


def toolchain_info(sdk: str) -> tuple[str, str]:
    cache_file = CACHE_ROOT / f"_toolchain_{sdk}.json"
    _, stamp, settings = _toolchain_stamp(sdk)
    try:
        data = json.loads(cache_file.read_text())
        if data.get("stamp") == list(stamp or ()):
            return data["sdk_ver"], data["clang_ver"]
    except Exception:
        pass
    try:
        sdk_ver = subprocess.check_output(
            ["/usr/bin/xcrun", "--sdk", sdk, "--show-sdk-version"],
            stderr=subprocess.DEVNULL, text=True, timeout=30,
        ).strip()
    except Exception:
        sdk_ver = "unknown"
    try:
        clang_ver = subprocess.check_output(
            ["/usr/bin/xcrun", "--sdk", sdk, "clang", "--version"],
            stderr=subprocess.STDOUT, text=True, timeout=30,
        ).strip().splitlines()[0]
    except Exception:
        clang_ver = "unknown"
    try:
        CACHE_ROOT.mkdir(parents=True, exist_ok=True)
        tmp = cache_file.with_suffix(f".tmp.{os.getpid()}")
        tmp.write_text(json.dumps({"stamp": list(stamp or ()), "sdk_ver": sdk_ver, "clang_ver": clang_ver}))
        os.replace(tmp, cache_file)
    except OSError:
        pass
    return sdk_ver, clang_ver


def compute_key(kit: Path, platform: str, sdk: str, arch: str, target: str, flags: list[str]) -> tuple[str, list[str]]:
    sources = discover_sources(kit, platform)
    if not sources:
        die("no c_sources .m files found in package.blood")
    for rel in sources:
        if not (kit / rel).is_file():
            die(f"missing host source {rel}")
    sdk_ver, clang_ver = toolchain_info(sdk)
    h = hashlib.sha256()
    h.update(f"{CACHE_VERSION}\0{platform}\0{sdk}\0{sdk_ver}\0{arch}\0{target}\0{clang_ver}\0".encode())
    kit_str = str(kit)
    norm_flags = " ".join(f.replace(kit_str, "<KIT>") for f in flags)
    h.update((norm_flags + "\0").encode())
    pkg = kit / "package.blood"
    if pkg.is_file():
        h.update(b"package.blood\0")
        h.update(hashlib.sha256(pkg.read_bytes()).digest())
    for rel in sorted(sources):
        h.update(f"source\0{rel}\0".encode())
        h.update(hashlib.sha256((kit / rel).read_bytes()).digest())
    headers: list[Path] = []
    for sub in ("mac", "ios"):
        d = kit / sub
        if d.is_dir():
            for p in sorted(d.rglob("*")):
                if p.is_file() and p.suffix in (".inc", ".h"):
                    headers.append(p)
    for p in headers:
        rel = p.relative_to(kit).as_posix()
        h.update(f"header\0{rel}\0".encode())
        h.update(hashlib.sha256(p.read_bytes()).digest())
    for rel in sorted(set(sources)):
        pass
    for meta in ("mac/shaders.metallib", "ios/shaders_iossim.metallib", "ios/shaders_ios.metallib"):
        mp = kit / meta
        h.update(f"metallib\0{meta}\0".encode())
        h.update(sha256_file(mp).encode() if mp.is_file() else b"missing")
    return h.hexdigest(), sources


def cache_paths(key: str, sdk: str, arch: str) -> tuple[Path, Path]:
    root = CACHE_ROOT / key[:2] / key / "host" / f"{sdk}-{arch}"
    lock = root.parent / f"{sdk}-{arch}.lock"
    return root, lock


def ensure_shim() -> Path:
    with (CACHE_ROOT / "shim.lock").open("a+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return _ensure_shim()


def _ensure_shim() -> Path:
    bin_dir = CACHE_ROOT / "_shims" / "bin"
    version_file = CACHE_ROOT / "_shims" / "source.sha256"
    src_hash = hashlib.sha256(SHIM_C.encode()).hexdigest()
    binary = bin_dir / "bk-host-shim"
    if binary.is_file() and version_file.is_file() and read_text(version_file).strip() == src_hash:
        # ensure links exist
        for name in ("clang", "xcrun"):
            link = bin_dir / name
            if not link.exists():
                try:
                    link.symlink_to("bk-host-shim")
                except OSError:
                    pass
        return bin_dir
    bin_dir.mkdir(parents=True, exist_ok=True)
    CACHE_ROOT.joinpath("_shims").mkdir(parents=True, exist_ok=True)
    cpath = CACHE_ROOT / "_shims" / "bk-host-shim.c"
    cpath.write_text(SHIM_C)
    tmp = binary.with_name(f".bk-host-shim.tmp.{os.getpid()}")
    cc = shutil.which("cc") or "/usr/bin/clang"
    subprocess.run([cc, "-O2", "-o", str(tmp), str(cpath)], check=True)
    os.replace(tmp, binary)
    version_file.write_text(src_hash + "\n")
    for name in ("clang", "xcrun"):
        link = bin_dir / name
        try:
            if link.exists() or link.is_symlink():
                link.unlink()
            link.symlink_to("bk-host-shim")
        except OSError:
            pass
    return bin_dir


def unescape_make(word: str) -> str:
    out = []
    i = 0
    while i < len(word):
        if word[i] == "\\" and i + 1 < len(word):
            out.append(word[i + 1])
            i += 2
        else:
            out.append(word[i])
            i += 1
    return "".join(out)


def parse_depfile(text: str) -> list[str]:
    text = text.replace("\\\n", " ")
    colon = text.find(": ")
    if colon < 0:
        colon = text.find(":")
    if colon < 0:
        return []
    body = text[colon + 1:]
    tokens: list[str] = []
    cur: list[str] = []
    i = 0
    while i < len(body):
        c = body[i]
        if c == "\\" and i + 1 < len(body):
            cur.append(c)
            cur.append(body[i + 1])
            i += 2
            continue
        if c.isspace():
            if cur:
                tokens.append(unescape_make("".join(cur)))
                cur = []
            i += 1
            continue
        cur.append(c)
        i += 1
    if cur:
        tokens.append(unescape_make("".join(cur)))
    return tokens


def normalize_deps(dep_path: Path, kit: Path) -> list[str]:
    deps = parse_depfile(read_text(dep_path))
    kit_real = os.path.realpath(kit)
    out: list[str] = []
    seen: set[str] = set()
    for d in deps:
        if not d:
            continue
        try:
            rd = os.path.realpath(d)
        except OSError:
            rd = d
        if rd.startswith(kit_real + os.sep):
            rel = rd[len(kit_real) + 1:]
            tag = "K"
            val = rel
        else:
            tag = "A"
            val = rd
        if val in seen:
            continue
        seen.add(val)
        out.append(f"{tag}\t{val}")
    return out


def compile_one(real_xcrun: str, sdk: str, flags: list[str], kit: Path, rel: str, obj_path: Path, dep_path: Path, trace: str | None, env_extra: dict[str, str]) -> None:
    src = kit / rel
    cmd = [real_xcrun, "--sdk", sdk, "clang"] + flags + ["-MMD", "-MF", str(dep_path), "-c", str(src), "-o", str(obj_path)]
    if trace:
        with open(trace, "a") as f:
            f.write(f"real-compile\t{Path(rel).name}\t{rel}\n")
    env = dict(os.environ)
    env.update(env_extra)
    r = subprocess.run(cmd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if r.returncode != 0:
        raise RuntimeError(f"compile {rel} failed:\n{r.stdout}")


def quick_stamp(kit: Path, platform: str, sdk: str, arch: str, target: str, flags: list[str]) -> tuple[str, list[str]]:
    sources = discover_sources(kit, platform)
    if not sources:
        return "", []
    files: list[Path] = [kit / "package.blood"]
    for rel in sources:
        files.append(kit / rel)
    for sub in ("mac", "ios"):
        d = kit / sub
        if d.is_dir():
            for p in sorted(d.rglob("*")):
                if p.is_file() and p.suffix in (".inc", ".h"):
                    files.append(p)
    for meta in ("mac/shaders.metallib", "ios/shaders_iossim.metallib", "ios/shaders_ios.metallib"):
        mp = kit / meta
        if mp.is_file():
            files.append(mp)
    parts: list[str] = [CACHE_VERSION, platform, sdk, arch, target, " ".join(f.replace(str(kit), "<KIT>") for f in flags)]
    for p in files:
        try:
            st = p.stat()
            parts.append(f"{p.relative_to(kit).as_posix()}:{st.st_size}:{st.st_mtime_ns}:{st.st_ctime_ns}")
        except OSError:
            return "", []
    # Toolchain binary/SDK settings modification closes the Xcode-update gap.
    _, tstamp, _ = _toolchain_stamp(sdk)
    parts.append("tc:" + ",".join(str(x) for x in (tstamp or ())))
    return hashlib.sha256("\0".join(parts).encode()).hexdigest(), sources


TARGETS = {"macosx": "arm64-apple-macosx15.0", "iphonesimulator": "arm64-apple-ios17.4-simulator"}


def host_flags(platform, kit, target, debug=False):
    return ("-arch", "arm64", "-target", target, "-std=c23", "-fobjc-arc", "-O2",
            *(("-g",) if debug else ()), "-Wall", "-Wextra",
            *(("-Werror",) if platform == "ios" else ()), "-I" + str(Path(kit) / "mac"))


def cmd_prepare(args: argparse.Namespace) -> int:
    kit = Path(os.path.abspath(args.kit))
    arch = args.arch
    sdk = args.sdk
    target = args.target
    flags = shlex.split(args.flags)
    platform = args.platform
    if CACHE_ROOT.exists() and not os.access(CACHE_ROOT, os.W_OK | os.X_OK):
        raise PermissionError(f"host cache {CACHE_ROOT} is not writable. Set BK_HOST_CACHE_ROOT to a writable folder")
    qstamp, qsources = quick_stamp(kit, platform, sdk, arch, target, flags)
    if qstamp:
        state_key = hashlib.sha256(f"{kit}\0{platform}\0{sdk}\0{arch}\0{target}\0{' '.join(flags)}".encode()).hexdigest()[:24]
        state_file = CACHE_ROOT / "_prep" / f"{state_key}.json"
        try:
            cached = json.loads(state_file.read_text())
            if cached.get("stamp") == qstamp and (Path(cached["entry"]) / "libbloodkit_host.a").is_file() \
                    and (CACHE_ROOT / "_shims/bin/clang").is_file() and all(
                        (Path(cached["entry"]) / "objs" / (Path(src).stem + ".o")).is_file() for src in qsources):
                ensure_shim()  # the one that is there can be from another BloodKit
                print("BK_HOST_RESULT=hit")
                sys.stdout.write(cached["out"])
                return 0
        except Exception:
            pass
    key, sources = compute_key(kit, platform, sdk, arch, target, flags)
    dest, lock_path = cache_paths(key, sdk, arch)
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    bin_dir = ensure_shim()
    archive = dest / "libbloodkit_host.a"
    built = False
    objs_ok = dest.is_dir() and all((dest / "objs" / (Path(s).stem + ".o")).is_file() for s in sources)
    deps_ok = dest.is_dir() and all((dest / "deps" / (Path(s).stem + ".deps")).is_file() for s in sources)
    with lock_path.open("a+") as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
        if not (archive.is_file() and objs_ok and deps_ok):
            built = True
            real_xcrun = os.environ.get("BK_REAL_XCRUN") or shutil.which("xcrun") or "/usr/bin/xcrun"
            tmp = Path(tempfile.mkdtemp(prefix=".build.", dir=str(dest.parent)))
            (tmp / "objs").mkdir(parents=True)
            (tmp / "deps").mkdir(parents=True)
            trace = os.environ.get("BK_HOST_CACHE_TRACE")
            env_extra = {"MACOSX_DEPLOYMENT_TARGET": "15.0"} if platform == "mac" else {}
            errors: list[str] = []

            def work(rel: str) -> None:
                stem = Path(rel).stem
                op = tmp / "objs" / f"{stem}.o"
                dp = tmp / "deps" / f"{stem}.raw.d"
                try:
                    compile_one(real_xcrun, sdk, flags, kit, rel, op, dp, trace, env_extra)
                    norm = normalize_deps(dp, kit)
                    (tmp / "deps" / f"{stem}.deps").write_text("\n".join(norm) + "\n")
                    dp.unlink(missing_ok=True)
                except Exception as e:  # noqa: BLE001
                    errors.append(str(e))

            with concurrent.futures.ThreadPoolExecutor(max_workers=min(8, max(1, os.cpu_count() or 4))) as pool:
                list(pool.map(work, sources))
            if errors:
                shutil.rmtree(tmp, ignore_errors=True)
                die("\n".join(errors))
            ar = shutil.which("ar") or "/usr/bin/ar"
            obj_list = [str(tmp / "objs" / f"{Path(s).stem}.o") for s in sources]
            subprocess.run([ar, "rcs", str(tmp / "libbloodkit_host.a")] + obj_list, check=True)
            dest.mkdir(parents=True, exist_ok=True)
            (dest / "objs").mkdir(exist_ok=True)
            (dest / "deps").mkdir(exist_ok=True)
            for s in sources:
                stem = Path(s).stem
                for sub, ext in (("objs", ".o"), ("deps", ".deps")):
                    srcf = tmp / sub / f"{stem}{ext}"
                    dstf = dest / sub / f"{stem}{ext}"
                    os.replace(srcf, dstf)
            os.replace(tmp / "libbloodkit_host.a", archive)
            shutil.rmtree(tmp, ignore_errors=True)
    real_clang = os.environ.get("BK_REAL_CLANG") or shutil.which("clang") or "/usr/bin/clang"
    real_xcrun = os.environ.get("BK_REAL_XCRUN") or shutil.which("xcrun") or "/usr/bin/xcrun"
    def q(v: str) -> str:
        return shlex.quote(v)
    print("BK_HOST_RESULT=" + ("built" if built else "hit"))
    print("BK_HOST_CACHE_AVAILABLE=1")
    print(f"BK_HOST_KEY={q(key)}")
    print(f"BK_HOST_ENTRY={q(str(dest))}")
    print(f"BK_HOST_ARCHIVE={q(str(archive))}")
    print(f"BK_KIT={q(str(kit))}")
    print(f"BK_HOST_SHIM={q(str(bin_dir))}")
    print(f"BK_REAL_CLANG={q(real_clang)}")
    print(f"BK_REAL_XCRUN={q(real_xcrun)}")
    print(f"BK_HOST_SOURCES={q(' '.join(sources))}")
    print(f"export BK_HOST_KEY BK_HOST_ENTRY BK_KIT BK_REAL_CLANG BK_REAL_XCRUN")
    print(f"export PATH=\"{bin_dir}:$PATH\"")
    if qstamp:
        try:
            state_file.parent.mkdir(parents=True, exist_ok=True)
            # Recompute the exact output text by capturing it would need a buffer; write via capture.
            state_file.write_text(json.dumps({"stamp": qstamp, "entry": str(dest), "out": "\n".join([
                "BK_HOST_CACHE_AVAILABLE=1",
                f"BK_HOST_KEY={q(key)}",
                f"BK_HOST_ENTRY={q(str(dest))}",
                f"BK_HOST_ARCHIVE={q(str(archive))}",
                f"BK_KIT={q(str(kit))}",
                f"BK_HOST_SHIM={q(str(bin_dir))}",
                f"BK_REAL_CLANG={q(real_clang)}",
                f"BK_REAL_XCRUN={q(real_xcrun)}",
                f"BK_HOST_SOURCES={q(' '.join(sources))}",
                "export BK_HOST_KEY BK_HOST_ENTRY BK_KIT BK_REAL_CLANG BK_REAL_XCRUN",
                f'export PATH="{bin_dir}:$PATH"',
            ]) + "\n"}))
        except OSError:
            pass
    return 0


def cmd_key(args: argparse.Namespace) -> int:
    kit = Path(os.path.abspath(args.kit))
    flags = shlex.split(args.flags)
    key, sources = compute_key(kit, args.platform, args.sdk, args.arch, args.target, flags)
    dest, _ = cache_paths(key, args.sdk, args.arch)
    print(key)
    print(dest)
    for s in sources:
        print(s)
    return 0


def cmd_archive(args: argparse.Namespace) -> int:
    kit = Path(os.path.abspath(args.kit))
    flags = shlex.split(args.flags)
    key, _ = compute_key(kit, args.platform, args.sdk, args.arch, args.target, flags)
    dest, _ = cache_paths(key, args.sdk, args.arch)
    print(dest / "libbloodkit_host.a")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("prepare", "key", "archive"):
        p = sub.add_parser(name)
        p.add_argument("--platform", choices=["mac", "ios"], required=True)
        p.add_argument("--kit", required=True)
        p.add_argument("--sdk", required=True)
        p.add_argument("--arch", default="arm64")
        p.add_argument("--target", required=True)
        p.add_argument("--flags")
        p.add_argument("--debug", action="store_true")
        p.set_defaults(func={"prepare": cmd_prepare, "key": cmd_key, "archive": cmd_archive}[name])
    args = ap.parse_args()
    if args.flags is None:
        args.flags = shlex.join(host_flags(args.platform, args.kit, args.target, args.debug))
    try:
        return args.func(args)
    except OSError as exc:
        print(f"bk: host cache {CACHE_ROOT}: {exc}. Check BK_HOST_CACHE_ROOT.", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
