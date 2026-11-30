#!/usr/bin/env bash
# build.sh - rebuild DeadHEN from this tree.
#
#   ./build.sh            compile loader + kpayload, assemble deadhen.bin
#   ./build.sh clean      remove build output
#   ./build.sh test       rebuild and run native host regression tests
#
# Both binaries are compiled from source.  The kpayload links image-at-0 and
# takes its data window (userland ELF, module blobs, menu assets, strings) from
# assets/kpayload/kpayload.elf, which stays the reference for the packaged
# layout; the loader contract (0x6800 loader budget, zlib at 0x6800 padded to
# 0x4086C, trailer at 0x4706C) is unchanged.
#
# Toolchain: LLVM (clang / ld.lld / llvm-objcopy).  Override with
#   CC= LD= OBJCOPY= NM= PYTHON= ./build.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
find_tool() {
    local name="$1"
    if [ -n "${LLVM:-}" ]; then
        if [ -x "$LLVM/$name" ]; then printf '%s\n' "$LLVM/$name"; return; fi
        if [ -x "$LLVM/$name.exe" ]; then printf '%s\n' "$LLVM/$name.exe"; return; fi
    fi
    command -v "$name" || command -v "$name.exe"
}

OUT="$ROOT/build"
OBJ="$OUT/obj"

case "${1:-}" in
    ""|clean|test) ;;
    *) echo "Usage: $0 [clean|test]" >&2; exit 2 ;;
esac

if [ "${1:-}" = "clean" ]; then
    rm -rf "$OBJ" "$OUT/loader.elf" "$OUT/loader.bin" \
           "$OUT/kpayload.elf" "$OUT/deadhen.bin" "$OUT/build-info.json" \
           "$OUT/deadhen-minimal.bin" "$OUT/deadhen-debug.bin" \
           "$OUT/goldhen.bin" "$OUT/goldhen-minimal.bin" "$OUT/goldhen-debug.bin"
    echo "cleaned $OUT"
    exit 0
fi

CC="${CC:-$(find_tool clang)}"
LD="${LD:-$(find_tool ld.lld)}"
OBJCOPY="${OBJCOPY:-$(find_tool llvm-objcopy)}"
NM="${NM:-$(find_tool llvm-nm)}"
PY="${PYTHON:-$(command -v python3 || command -v python)}"
for tool in "$CC" "$LD" "$OBJCOPY" "$NM" "$PY"; do
    command -v "$tool" >/dev/null || { echo "Missing build tool: $tool" >&2; exit 1; }
done

CFLAGS=(
    --target=x86_64-none-elf -std=gnu89 -Oz
    -ffreestanding -fno-builtin -nostdlib
    -ffunction-sections -fdata-sections
    -falign-functions=1 -falign-loops=1
    -mcmodel=small -fPIC
    -mno-red-zone -mgeneral-regs-only
    -fno-stack-protector -fno-unwind-tables -fno-asynchronous-unwind-tables
    -Wno-int-conversion
    -Wno-incompatible-pointer-types
    -Wno-incompatible-function-pointer-types
    -Wno-deprecated-non-prototype
    -I "$ROOT/include"
    -DSHN_GROUP="${SHN_GROUP:-31}"
    -DSHN_SKIP_RWX_PATCH="${SHN_SKIP_RWX_PATCH:-0}"
)

mkdir -p "$OBJ"

echo "== proto.h"
"$PY" "$ROOT/tools/gen_proto.py"

echo "== loader objects"
for src in "$ROOT"/src/loader/*.c; do
    name="$(basename "$src" .c)"
    "$CC" "${CFLAGS[@]}" -c "$src" -o "$OBJ/loader_$name.o"
done

echo "== loader link"
"$LD" -T "$ROOT/linker/loader.ld" --gc-sections -o "$OUT/loader.elf" "$OBJ"/loader_*.o
"$OBJCOPY" -O binary "$OUT/loader.elf" "$OUT/loader.bin"

loader_size=$(wc -c < "$OUT/loader.bin")
loader_cap=$((0x6800))
if [ "$loader_size" -gt "$loader_cap" ]; then
    echo "loader.bin is $loader_size bytes, over the ${loader_cap}-byte image budget" >&2
    exit 1
fi
echo "loader.bin $loader_size bytes (budget $loader_cap)"

# objcopy -O binary drops .bss, so the file size alone does not prove the image
# fits: g_image and ring0_thunk live past the file end, and if they cross
# 0x6800 the loader writes into the embedded kpayload at run time.
echo "== image extent"
"$PY" - "$OUT/loader.elf" "$NM" <<'PY'
import subprocess
import sys

elf, nm = sys.argv[1], sys.argv[2]
res = subprocess.run([nm, "--numeric-sort", "--print-size", elf],
                     capture_output=True, text=True, check=True)
end = 0
for line in res.stdout.splitlines():
    f = line.split()
    if len(f) != 4:
        continue
    addr, size = int(f[0], 16), int(f[1], 16)
    if size and addr >= 0x926200000:
        end = max(end, addr + size)
print("loader image extent ends at %#x (kpayload starts at %#x)"
      % (end, 0x926206800))
if end > 0x926206800:
    sys.exit("loader symbols run past the kpayload at image offset 0x6800")
PY

echo "== kpayload objects"
"$PY" "$ROOT/tools/rebrand.py"
"$PY" "$ROOT/tools/icon_asset.py" --include "$OBJ/deadhen_icon.inc"
"$PY" "$ROOT/tools/image_assets.py"
"$PY" "$ROOT/tools/custom_features.py" --header "$OBJ/deadhen_tool_actions.h" \
    --callbacks "$OBJ/deadhen_tool_callbacks.inc"
"$PY" "$ROOT/tools/service_assets.py" --header "$OBJ/deadhen_service_imports.h" \
    --reference "$ROOT/assets/kpayload/kpayload.elf"
for src in "$ROOT"/src/kpayload/*.c; do
    name="$(basename "$src" .c)"
    "$CC" "${CFLAGS[@]}" -I "$OBJ" -c "$src" -o "$OBJ/kp_$name.o"
done
for src in "$ROOT"/src/kpayload/*.S; do
    name="$(basename "$src" .S)"
    "$CC" --target=x86_64-none-elf -I "$ROOT/include" -c "$src" -o "$OBJ/kp_$name.o"
done

# The bounded ELF validator is also used before mapping the ShellUI module.
"$CC" "${CFLAGS[@]}" -c "$ROOT/src/loader/elf.c" -o "$OBJ/kp_elfcheck.o"

echo "== menu pthread bootstrap"
# The flat BIN carries no relocations, so a jump table of string pointers
# would land near address zero in ShellUI; keep switches as branches.
"$CC" "${CFLAGS[@]}" -fno-jump-tables -fvisibility=hidden -c "$ROOT/src/menu_boot/bootstrap.c" -o "$OBJ/menu_boot_code.o"
"$CC" "${CFLAGS[@]}" -fno-jump-tables -fvisibility=hidden -I "$OBJ" -c "$ROOT/src/menu_boot/features.c" -o "$OBJ/menu_features_code.o"
"$CC" "${CFLAGS[@]}" -fno-jump-tables -fvisibility=hidden -I "$OBJ" -c "$ROOT/src/menu_boot/services.c" -o "$OBJ/menu_services_code.o"
"$CC" --target=x86_64-none-elf -I "$ROOT/include" -c "$ROOT/src/menu_boot/start.S" -o "$OBJ/menu_boot_entry.o"
"$PY" "$ROOT/tools/menu_boot_check.py" "$OBJ"
"$LD" -T "$ROOT/linker/menu_boot.ld" -o "$OUT/menu_boot.elf" \
    "$OBJ/menu_boot_entry.o" "$OBJ/menu_boot_code.o" "$OBJ/menu_features_code.o" "$OBJ/menu_services_code.o"
"$OBJCOPY" -O binary "$OUT/menu_boot.elf" "$OUT/menu_boot.bin"
(
    cd "$OUT"
    "$OBJCOPY" -I binary -O elf64-x86-64 -B i386:x86-64 \
        --rename-section .data=.menu_boot,alloc,load,readonly,data \
        --redefine-sym _binary_menu_boot_bin_start=shn_menu_boot_start \
        --redefine-sym _binary_menu_boot_bin_end=shn_menu_boot_end \
        menu_boot.bin "$OBJ/menu_boot_window.o"
)

echo "== kpayload data window"
"$PY" "$ROOT/tools/menu_assets.py" "$ROOT/assets/kpayload/kpayload.elf" \
    --window "$OBJ/kpayload_window.bin" --xml "$OUT/deadhen-settings.xml"
"$OBJCOPY" -I binary -O elf64-x86-64 -B i386:x86-64 \
    --rename-section .data=.imagewin,alloc,load,readonly,data \
    "$OBJ/kpayload_window.bin" "$OBJ/kpayload_window.o"

echo "== kpayload link"
"$LD" -pie --no-dynamic-linker -T "$ROOT/linker/kpayload.ld" --gc-sections -o "$OUT/kpayload.elf" \
    "$OBJ"/kp_*.o "$OBJ/kpayload_window.o" "$OBJ/menu_boot_window.o"

# Link as a real ET_DYN image. Changing an ET_EXEC header afterward leaves
# linker-relaxed absolute asset pointers in the code. The PIE link retains
# relative GOT relocations, which the bounded ELF loader applies at runtime.
"$PY" - "$OUT/kpayload.elf" <<'PY'
import struct
import sys
from pathlib import Path

path = Path(sys.argv[1])
data = path.read_bytes()

def ehdr(d):
    return struct.unpack_from('<16sHHIQQQIHHHHHH', d, 0)

e = ehdr(data)
assert e[1] == 3, "payload must be linked as ET_DYN, not relabeled afterward"
phoff, phentsize, phnum = e[5], e[9], e[10]
lo, hi = None, 0
for i in range(phnum):
    p = struct.unpack_from('<IIQQQQQQ', data, phoff + i * phentsize)
    if p[0] != 1:
        continue
    if p[2] == 0 and lo is None:
        lo = p[3]
    hi = max(hi, p[3] + p[6])

print(f"kpayload.elf {len(data)} bytes, e_type {e[1]}, entry {e[4]:#x}, "
      f"image range {lo:#x}..{hi:#x}")
assert e[4], "payload entry is null"
assert lo == 0, "payload layout is not image-at-0"
# The loader measures every segment and allocates that extent, with a
# verified 1 MiB cap (SHN_ELF_CAP). The custom tools stay within that bound.
assert hi <= 0x100000, f"payload image grew past the loader cap to {hi:#x}"
PY

echo "== compress + assemble deadhen.bin"
"$PY" - "$ROOT" "$OUT" <<'PY'
import sys
import zlib
from pathlib import Path

root = Path(sys.argv[1])
out = Path(sys.argv[2])

LOADER_CAP = 0x6800
ZLIB_CAP = 0x40800           # leave the stage words at 0x47000 outside the stream
TRAILER_AT = 0x4706C

loader = (out / "loader.bin").read_bytes()
assert len(loader) <= LOADER_CAP, "loader image over budget"
payload = (out / "kpayload.elf").read_bytes()
stream = zlib.compress(payload, 9)
assert len(stream) <= ZLIB_CAP, f"payload stream {len(stream)} over {ZLIB_CAP:#x}"
print(f"payload {len(payload)} bytes -> stream {len(stream)} bytes "
      f"({len(stream) / ZLIB_CAP:.1%} of the slot)")

trailer = bytearray((root / "assets" / "trailer" / "trailer.bin").read_bytes())
trailer[0:4] = len(stream).to_bytes(4, "little")
trailer[0x6e4:0x6f4] = bytes(4) + (1402).to_bytes(2, "little") + bytes(10)

import struct
config = struct.pack('<IHHIHHIIII', 0x314e4853, 1, 32, 0x39, 15, 500,
                     len(payload), 0, 0, 0)

image = (loader.ljust(LOADER_CAP, b"\0") +
         stream.ljust(TRAILER_AT - LOADER_CAP, b"\0") + bytes(trailer))
image = image.ljust(0x47A00, b'\0') + config
assert len(image) <= 0x48F18
image = image.ljust(0x48F18, b'\0')
(out / "deadhen.bin").write_bytes(image)
print(f"deadhen.bin {len(image)} bytes ({len(image):#x}) "
      f"(loader {LOADER_CAP:#x} + zlib {len(stream)} + pad "
      f"{ZLIB_CAP - len(stream)} + trailer {len(trailer):#x})")
PY

echo "== payload preflight"
"$PY" "$ROOT/tools/payload.py" inspect "$OUT/deadhen.bin" --manifest "$OUT/build-info.json"

echo "== startup profiles"
"$PY" "$ROOT/tools/payload.py" configure "$OUT/deadhen.bin" \
    --profile minimal -o "$OUT/deadhen-minimal.bin" > /dev/null
"$PY" "$ROOT/tools/payload.py" configure "$OUT/deadhen.bin" \
    --profile debug -o "$OUT/deadhen-debug.bin" > /dev/null

# Existing bookmarks and payload tools may still request these filenames.
"$PY" - "$OUT" <<'PY'
from pathlib import Path
import shutil
import sys
out = Path(sys.argv[1])
for suffix in ('', '-minimal', '-debug'):
    shutil.copyfile(out / ('deadhen' + suffix + '.bin'), out / ('goldhen' + suffix + '.bin'))
PY

echo "== hashes"
sha256sum "$OUT/loader.bin" "$OUT/kpayload.elf" "$OUT/deadhen.bin" 2>/dev/null || \
    for f in "$OUT/loader.bin" "$OUT/kpayload.elf" "$OUT/deadhen.bin"; do
        printf '%s  %s\n' "$(certutil -hashfile "$f" SHA256 | sed -n 2p | tr -d ' \r')" "$f"
    done

if [ "${1:-}" = "test" ]; then
    echo "== host regression tests"
    "$PY" -m unittest discover -s "$ROOT/tests" -v
fi

if [ "${DEADHEN_PUBLISH:-1}" != "0" ] && [ -d "$ROOT/ps4-akatsuki-jailbreak-main" ]; then
    echo "== update Akatsuki payload"
    "$PY" - "$ROOT" "$OUT" <<'PY'
from pathlib import Path
import os
import shutil
import sys
import tempfile

root, out = map(Path, sys.argv[1:])
host = root / 'ps4-akatsuki-jailbreak-main'
backup = out / 'akatsuki-original-goldhen.bin'
if (host / 'goldhen.bin').exists() and not backup.exists():
    shutil.copyfile(host / 'goldhen.bin', backup)
for name in ('deadhen.bin', 'deadhen-minimal.bin', 'deadhen-debug.bin',
             'goldhen.bin', 'goldhen-minimal.bin', 'goldhen-debug.bin', 'build-info.json'):
    # Readers always get a complete file, including during an active server.
    with tempfile.NamedTemporaryFile(dir=host, prefix='.deadhen-build-', delete=False) as temporary:
        staged = Path(temporary.name)
    try:
        shutil.copyfile(out / name, staged)
        os.replace(staged, host / name)
    finally:
        staged.unlink(missing_ok=True)
print('Akatsuki DeadHEN payload updated; compatibility aliases refreshed')
PY
fi

