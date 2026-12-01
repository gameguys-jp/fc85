#!/usr/bin/env python3
"""組込みの窓口（DR-104）を組む。

  py emulator/embed/build.py            WebAssembly（emulator/embed/build/fc85emu.wasm）と、Web の試しの頁で
                                        読む Boot ROM・文字 ROM（firmware の組立ての結果があれば）と、組んで
                                        あるサンプルのカートリッジ（build/carts/ と一覧 build/carts.json。DR-115）
  py emulator/embed/build.py --native   C の ABI の共有ライブラリ（emulator/target/release/ の fc85emu.dll・
                                        libfc85emu.so・libfc85emu.dylib と静的なライブラリ）
  py emulator/embed/build.py --libretro libretro のコア（emulator/target/release/ の fc85_libretro.dll など）
  py emulator/embed/build.py --roms     Boot ROM・文字 ROM・サンプルのカートリッジを写すだけ（サンプルを組み
                                        直したとき）
  py emulator/embed/build.py --composite [名前]
                                        コンポジットの鎖のバンドル（DR-141。既定は PC 向けの fc85-K0-C、携帯機は
                                        fc85-K0-L）を CompositeSim のリリースから取り、sha256 を表の値と突き合わせて
                                        から build/composite/<名前>/ に開く。
                                        --composite-zip で手元の zip を渡せば取らない。--libretro と一緒なら、
                                        コアを機能 composite で組む。エミュレータは実行中にバンドルを取りに
                                        行かないので、取るのはこの指定のときだけ

WebAssembly は Rust の wasm32-unknown-unknown の target が要る（rustup target add wasm32-unknown-unknown）。
binaryen の wasm-opt があれば、組んだ WebAssembly を -O3 で最適化する（DR-108。約 1 割速くなり、振る舞いは
同じ）。--wasm-opt で道を渡すか、環境変数 WASM_OPT か PATH から探す。なければ最適化を省いて知らせる。
--no-wasm-opt で省く。Python 3 の標準ライブラリだけで書く。
"""

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import urllib.request
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
EMULATOR = os.path.normpath(os.path.join(HERE, ".."))
REPO = os.path.normpath(os.path.join(EMULATOR, ".."))
BUILD = os.path.join(HERE, "build")
WASM_TARGET = "wasm32-unknown-unknown"
FIRMWARE = {
    "boot.bin": os.path.join(REPO, "firmware", "boot", "build", "boot.bin"),
    "char.bin": os.path.join(REPO, "firmware", "charrom", "build", "char.bin"),
}
SAMPLES = os.path.join(REPO, "sdk", "samples")
CART_MAGIC = b"CART"            # カートリッジの見出し（bios-abi.md §04）。題は 16〜31 byte

# コンポジットの鎖のバンドル（DR-141、OI-106）。CompositeSim のリリースの添付で、タグは
# emulator/crates/composite/Cargo.toml の rev のコミット（試験で突き合わせる）。rev を上げたら、
# 同じコミットのリリースのタグと sha256 に直す。名前は fc85-K<ドットと fsc の相>-<モード>。モード C は
# 減らしても忠実な版（PC の GPU 向け）、L は軽い版（携帯機の GPU 向け。受像機の段 2 を 4fsc で回す）。
COMPOSITE_TAG = "fc85-d60c8ca"
COMPOSITE_URL = f"https://github.com/gameguys-jp/CompositeSim/releases/download/{COMPOSITE_TAG}/"
COMPOSITE_BUNDLES = {
    "fc85-K0-C": "0a8d1a220afffb472bbd28d401b9f8af0d7e74edf3ec6c97d66643c26f2c8902",
    "fc85-K0-L": "33b66586176f0e0fcbdd4d58add40c481c62c9dce16ee6101c6b4ad14a684ef6",
}
COMPOSITE_DEFAULT = "fc85-K0-C"
COMPOSITE_FILES = ("manifest.json", "data.bin")
COMPOSITE_DIR = os.path.join(BUILD, "composite")
COMPOSITE_MAX_BYTES = 64 << 20  # 取る zip の大きさの上限（バンドルは約 2 MB）


class BuildError(Exception):
    pass


def cargo(args):
    if shutil.which("cargo") is None:
        raise BuildError("cargo がない（Rust を入れる）")
    r = subprocess.run(["cargo"] + args, cwd=EMULATOR, capture_output=True)
    if r.returncode != 0:
        raise BuildError(r.stderr.decode("utf-8", "replace")[-4000:])


def has_wasm_target():
    """wasm32-unknown-unknown の標準ライブラリが入っているか（rustup があるときだけ分かる）。"""
    if shutil.which("rustup") is None:
        return shutil.which("cargo") is not None
    r = subprocess.run(["rustup", "target", "list", "--installed"], capture_output=True)
    return WASM_TARGET in r.stdout.decode("utf-8", "replace").split()


def lib_name(stem):
    if sys.platform == "win32":
        return stem + ".dll"
    if sys.platform == "darwin":
        return "lib" + stem + ".dylib"
    return "lib" + stem + ".so"


def build_native():
    """C の ABI の共有ライブラリを組み、その道を返す。"""
    cargo(["build", "--release", "-p", "fc85-capi"])
    return os.path.join(EMULATOR, "target", "release", lib_name("fc85emu"))


def build_libretro(composite=False):
    """libretro のコアを組み、その道を返す。composite なら機能 composite（DR-141）で組む。"""
    cargo(["build", "--release", "-p", "fc85-libretro"] + (["--features", "composite"] if composite else []))
    return os.path.join(EMULATOR, "target", "release", lib_name("fc85_libretro"))


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def download(url, dst, limit=COMPOSITE_MAX_BYTES):
    """url を dst に取る。limit byte を超えたら止める。途中で失敗したら dst を作らない。"""
    tmp = dst + ".part"
    try:
        with urllib.request.urlopen(url, timeout=60) as r, open(tmp, "wb") as f:
            n = 0
            while chunk := r.read(1 << 16):
                n += len(chunk)
                if n > limit:
                    raise BuildError(f"{url} が大きすぎる（{limit} byte を超えた）")
                f.write(chunk)
        os.replace(tmp, dst)
    except OSError as e:
        raise BuildError(f"{url} を取れない：{e}") from e
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)


def fetch_composite(name=COMPOSITE_DEFAULT, zip_path=None, dst_dir=COMPOSITE_DIR, bundles=COMPOSITE_BUNDLES,
                    url=COMPOSITE_URL):
    """コンポジットの鎖のバンドル name を dst_dir/name/（manifest.json と data.bin）に開き、その道を返す
    （DR-141）。zip は zip_path（手元の zip）か、なければ url から dst_dir/name.zip に取る（前に取った zip の
    sha256 が合えば取り直さない）。sha256 を bundles の値と突き合わせ、合わなければ開かない。"""
    if name not in bundles:
        raise BuildError(f"バンドル {name} を知らない（{', '.join(sorted(bundles))}）")
    want = bundles[name]
    os.makedirs(dst_dir, exist_ok=True)
    cached = os.path.join(dst_dir, name + ".zip")
    if zip_path is not None:
        src = zip_path
    else:
        src = cached
        if not (os.path.isfile(cached) and sha256_file(cached) == want):
            download(url + name + ".zip", cached)
    got = sha256_file(src)
    if got != want:
        if src == cached:
            os.remove(cached)
        raise BuildError(f"{name}.zip の sha256 が合わない（{got}。表は {want}）")
    out = os.path.join(dst_dir, name)
    tmp = out + ".part"
    with zipfile.ZipFile(src) as z:
        names = sorted(i.filename for i in z.infolist() if not i.is_dir())
        if names != sorted(f"{name}/{f}" for f in COMPOSITE_FILES):
            raise BuildError(f"{name}.zip の中身が違う：{names}")
        shutil.rmtree(tmp, ignore_errors=True)
        os.makedirs(tmp)
        for f in COMPOSITE_FILES:
            with z.open(f"{name}/{f}") as r, open(os.path.join(tmp, f), "wb") as w:
                shutil.copyfileobj(r, w)
    shutil.rmtree(out, ignore_errors=True)
    os.replace(tmp, out)
    return out


def find_wasm_opt(path=None):
    """binaryen の wasm-opt を探す（引数、環境変数 WASM_OPT、PATH の順）。なければ None。"""
    for p in (path, os.environ.get("WASM_OPT")):
        if p:
            if not os.path.isfile(p):
                raise BuildError(f"wasm-opt がない：{p}")
            return p
    return shutil.which("wasm-opt")


def copy_samples(dst_dir=BUILD, samples=SAMPLES):
    """組んであるサンプルのカートリッジ（samples/<名前>/build/<名前>.bin で、見出しのあるもの）を
    dst_dir/carts/ に写し、頁が読む一覧 dst_dir/carts.json（名前・ファイル・見出しの題。題の順）を書く。
    写した数を返す。組んでいないサンプルは載せない。"""
    carts = []
    out = os.path.join(dst_dir, "carts")
    names = sorted(os.listdir(samples)) if os.path.isdir(samples) else []
    for name in names:
        src = os.path.join(samples, name, "build", name + ".bin")
        if not os.path.isfile(src):
            continue
        with open(src, "rb") as f:
            head = f.read(32)
        if len(head) < 32 or head[:4] != CART_MAGIC:
            continue
        os.makedirs(out, exist_ok=True)
        shutil.copyfile(src, os.path.join(out, name + ".bin"))
        title = head[16:32].decode("ascii", "replace").strip()
        carts.append({"name": name, "file": f"carts/{name}.bin", "title": title})
    carts.sort(key=lambda c: (c["title"], c["name"]))
    os.makedirs(dst_dir, exist_ok=True)
    with open(os.path.join(dst_dir, "carts.json"), "w", encoding="utf-8", newline="\n") as f:
        json.dump(carts, f, ensure_ascii=False, indent=1)
        f.write("\n")
    return len(carts)


def build_wasm(copy_firmware=True, optimize=True, wasm_opt=None):
    """WebAssembly を組んで build/ に置き、その道を返す。optimize なら、wasm-opt があれば -O3 で最適化する
    （なければ最適化を省き、標準エラーに知らせる）。"""
    if not has_wasm_target():
        raise BuildError(f"Rust の {WASM_TARGET} がない（rustup target add {WASM_TARGET}）")
    cargo(["build", "--release", "--target", WASM_TARGET, "-p", "fc85-capi"])
    os.makedirs(BUILD, exist_ok=True)
    src = os.path.join(EMULATOR, "target", WASM_TARGET, "release", "fc85emu.wasm")
    dst = os.path.join(BUILD, "fc85emu.wasm")
    exe = find_wasm_opt(wasm_opt) if optimize else None
    if exe:
        r = subprocess.run([exe, "-O3", src, "-o", dst], capture_output=True)
        if r.returncode != 0:
            raise BuildError("wasm-opt が失敗した：" + r.stderr.decode("utf-8", "replace")[-4000:])
    else:
        if optimize:
            print("wasm-opt（binaryen）がないので最適化を省いた（入れると約 1 割速い）", file=sys.stderr)
        shutil.copyfile(src, dst)
    if copy_firmware:
        copy_roms()
    return dst


def copy_roms():
    """Boot ROM・文字 ROM（組んであれば）とサンプルのカートリッジを build/ に写す。"""
    os.makedirs(BUILD, exist_ok=True)
    for name, path in FIRMWARE.items():
        if os.path.exists(path):
            shutil.copyfile(path, os.path.join(BUILD, name))
    return copy_samples()


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--native", action="store_true", help="C の ABI の共有ライブラリ")
    ap.add_argument("--libretro", action="store_true", help="libretro のコア")
    ap.add_argument("--wasm-opt", metavar="PATH", help="binaryen の wasm-opt の道（既定は WASM_OPT か PATH）")
    ap.add_argument("--no-wasm-opt", action="store_true", help="WebAssembly を最適化しない")
    ap.add_argument("--roms", action="store_true",
                    help="Boot ROM・文字 ROM・サンプルのカートリッジを写すだけ（WebAssembly は組まない）")
    ap.add_argument("--composite", nargs="?", const=COMPOSITE_DEFAULT, choices=sorted(COMPOSITE_BUNDLES),
                    metavar="名前",
                    help="コンポジットの鎖のバンドル（DR-141。既定は fc85-K0-C、携帯機は fc85-K0-L）を CompositeSim の"
                         "リリースから取って build/composite/ に開く。--libretro と一緒なら、コアを機能 composite で組む")
    ap.add_argument("--composite-zip", metavar="ZIP",
                    help="--composite で、リリースから取らずに手元の zip を使う（sha256 は同じく確かめる）")
    a = ap.parse_args(argv)
    if a.composite_zip and not a.composite:
        ap.error("--composite-zip は --composite と一緒に使う")
    try:
        if a.composite:
            print(fetch_composite(a.composite, zip_path=a.composite_zip))
        if a.native:
            print(build_native())
        if a.libretro:
            print(build_libretro(composite=bool(a.composite)))
        if a.roms:
            print(f"サンプルのカートリッジ {copy_roms()} 本を {os.path.join(BUILD, 'carts')} に写した")
        if not (a.native or a.libretro or a.roms or a.composite):
            print(build_wasm(optimize=not a.no_wasm_opt, wasm_opt=a.wasm_opt))
    except BuildError as e:
        print(e, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
