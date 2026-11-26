#!/usr/bin/env python3
"""Create a local Hirsel toolchain prefix inside hirsel-ios/.toolchain with
both aarch64-apple-darwin and aarch64-apple-ios-sim runtimes + link kits."""
import hashlib
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HIRSEL_REPO = Path(os.environ.get("HIRSEL_REPO", "/Users/gm/Downloads/hirsel"))
PREFIX = ROOT / ".toolchain"
KIT_DIR = ROOT / ".build" / "link-kit"
TMP_DIR = ROOT / ".build" / "tmp"
LLVM_PREFIX = HIRSEL_REPO / "target/macos-release/llvm-23.1.5"
COMPILER = HIRSEL_REPO / "target/release/hirsel"
IOS_SIM_RT = HIRSEL_REPO / "target/ios-runtime/aarch64-apple-ios-sim/release/libhirsel_core_rt.a"
MACOS_RT = HIRSEL_REPO / "target/macos-release/runtimes/default/libhirsel_core_rt.a"

sys.path.insert(0, str(HIRSEL_REPO / "tools/buck2/native-toolchain"))
import link_kit as lk  # noqa: E402


def make_tbd(install_name: str, tbd_target: str, symbols: list[str]) -> str:
    quoted = ", ".join(f"'{s}'" for s in symbols)
    return (
        "--- !tapi-tbd\n"
        "tbd-version: 4\n"
        f"targets: [ {tbd_target} ]\n"
        f"install-name: '{install_name}'\n"
        "current-version: 1\n"
        "exports:\n"
        f"  - targets: [ {tbd_target} ]\n"
        f"    symbols: [ {quoted} ]\n"
        "...\n"
    )


def parse_symbols(path: Path) -> list[str]:
    out = []
    for line in path.read_text().splitlines():
        s = line.strip()
        if s and not s.startswith("#"):
            out.append(s)
    return out


def build_link_kit() -> None:
    if KIT_DIR.exists():
        shutil.rmtree(KIT_DIR)
    KIT_DIR.mkdir(parents=True, exist_ok=True)

    darwin_dir = HIRSEL_REPO / "tools/native-toolchain/darwin"
    sys_syms = parse_symbols(darwin_dir / "libSystem.symbols")
    cf_syms = parse_symbols(darwin_dir / "CoreFoundation.symbols")
    sec_syms = parse_symbols(darwin_dir / "Security.symbols")

    # Ensure extra symbols used by the iOS C bridge are present in libSystem allowlist
    for extra in ("_pthread_cond_timedwait", "_pthread_cond_broadcast", "_clock_gettime", "_malloc", "_free", "_memcpy"):
        if extra not in sys_syms:
            sys_syms.append(extra)
    sys_syms = sorted(set(sys_syms))

    manifest_targets = {}

    for triple, tbd_target, floor, libs in [
        (
            "aarch64-apple-darwin",
            "arm64-macos",
            "26.0",
            [
                ("libSystem", "/usr/lib/libSystem.B.dylib", sys_syms),
                ("CoreFoundation", "/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation", cf_syms),
                ("Security", "/System/Library/Frameworks/Security.framework/Versions/A/Security", sec_syms),
            ],
        ),
        (
            "aarch64-apple-ios-sim",
            "arm64-ios-simulator",
            "18.0",
            [
                ("libSystem", "/usr/lib/libSystem.B.dylib", sys_syms),
            ],
        ),
        (
            "aarch64-apple-ios",
            "arm64-ios",
            "18.0",
            [
                ("libSystem", "/usr/lib/libSystem.B.dylib", sys_syms),
            ],
        ),
    ]:
        tdir = KIT_DIR / triple
        tdir.mkdir(parents=True, exist_ok=True)
        files = {}
        lib_names = []
        for name, install_name, syms in libs:
            tbd = make_tbd(install_name, tbd_target, syms)
            fname = f"{name}.tbd"
            (tdir / fname).write_text(tbd)
            lib_names.append(fname)
            files[fname] = {
                "sha256": hashlib.sha256(tbd.encode()).hexdigest(),
                "symbols": len(syms),
            }
        manifest_targets[triple] = {
            "floor": floor,
            "libraries": lib_names,
            "files": files,
        }

    text = json.dumps({"targets": manifest_targets}, indent=2, sort_keys=True) + "\n"
    (KIT_DIR / "manifest.json").write_text(text)
    (KIT_DIR / "digest").write_text(hashlib.sha256(text.encode()).hexdigest() + "\n")


def main() -> None:
    for p in (COMPILER, IOS_SIM_RT, MACOS_RT):
        if not p.is_file():
            raise SystemExit(f"missing required build artifact: {p}")

    build_link_kit()
    if PREFIX.exists():
        shutil.rmtree(PREFIX)
    PREFIX.mkdir(parents=True, exist_ok=True)
    TMP_DIR.mkdir(parents=True, exist_ok=True)

    env = dict(os.environ)
    env["LLVM_SYS_231_PREFIX"] = str(LLVM_PREFIX)
    env["TMPDIR"] = str(TMP_DIR)

    print("1/3 Installing core product...")
    subprocess.run([str(COMPILER), "core-product", "--install", str(PREFIX)], env=env, check=True)

    print("2/3 Installing std + macOS runtime...")
    subprocess.run(
        [
            str(COMPILER),
            "std-product",
            "--install",
            str(PREFIX),
            "--target",
            "aarch64-apple-darwin",
            "--link-kit",
            str(KIT_DIR),
            "--runtime",
            str(MACOS_RT),
        ],
        env=env,
        check=True,
    )

    print("3/3 Installing iOS Simulator runtime...")
    subprocess.run(
        [
            str(COMPILER),
            "std-product",
            "--install",
            str(PREFIX),
            "--target",
            "aarch64-apple-ios-sim",
            "--link-kit",
            str(KIT_DIR),
            "--runtime",
            str(IOS_SIM_RT),
        ],
        env=env,
        check=True,
    )

    print(f"Toolchain ready at {PREFIX}")


if __name__ == "__main__":
    main()
