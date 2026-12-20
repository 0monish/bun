#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == on || "$1" == off ]]
trim=$1
rev=8d5672c5529049f1a9a3453d07e6cd6a1564abc7
test "$(uname -sm)" = 'Darwin arm64'
root="$(mktemp -d "$RUNNER_TEMP/bun51437-relink.XXXXXXXX")"
cd "$root"
mkdir -p "$RUNNER_TEMP/bun51437-out" bin llvm node
export DEVELOPER_DIR=/Applications/Xcode_26.5.app/Contents/Developer
sdk="$(xcrun --sdk macosx --show-sdk-path)"
test "$(xcrun --sdk macosx --show-sdk-version)" = 26.5
mem="$(sysctl -n hw.memsize)"
free_kib() { df -Pk "$root" | awk 'NR==2{print $4}'; }
printf 'RAM bytes %s; free disk KiB %s; SDK %s\n' "$mem" "$(free_kib)" "$sdk"
test "$mem" -ge 6800000000
test "$(free_kib)" -ge 18000000 || { echo 'Release build preflight: less than 18 GB available'; exit 12; }
fetch() {
  local url=$1 hash=$2 out=$3
  curl -fLsS --retry 2 --connect-timeout 15 --max-time 420 "$url" -o "$out"
  printf '%s  %s\n' "$hash" "$out" | shasum -a 256 -c -
}
fetch https://github.com/oven-sh/bun/releases/download/bun-v1.4.4/bun-darwin-aarch64.zip c240d7f0ccb90c263a849fcdb09b7ee62630d921348ed6aafda86b9d577bc510 bun.zip
unzip -p bun.zip bun-darwin-aarch64/bun >bin/bun
chmod 755 bin/bun
rm bun.zip
fetch https://nodejs.org/dist/v26.12.1/node-v26.12.1-darwin-arm64.tar.gz 1901d539912c02afa10d1cc126943a8855a7eedebe830119463470db5e6c59e8 node.tgz
tar -xzf node.tgz -C node --strip-components 1
rm node.tgz
fetch https://github.com/llvm/llvm-project/releases/download/llvmorg-23.1.1/LLVM-23.1.1-macOS-ARM64.tar.xz 64220f1c99132ef7e580447781b84f96fbba6862a43a8f6522b423052cd67502 llvm.txz
python3 - <<'PY'
from pathlib import PurePosixPath, Path
from tarfile import open as tar_open
tools={"clang","clang++","clang-23","ld64.lld","lld","llvm-ar","llvm-ranlib","llvm-strip",
       "llvm-nm","llvm-readobj","llvm-objdump","llvm-cxxfilt","dsymutil","llvm-install-name-tool",
       "llvm-bitcode-strip","llvm-objcopy","llvm-lipo","llvm-config","llvm-profdata","llvm-otool"}
out=Path("llvm")
with tar_open("llvm.txz","r|xz") as t:
    for m in t:
        desc=PurePosixPath(m.name)
        parts=desc.parts[1:]
        if not parts or ".." in parts or desc.is_absolute(): continue
        take=(len(parts)==2 and parts[0]=="bin" and parts[1] in tools) or \
             (parts[0]=="lib" and (parts[-1].endswith(".dylib") or parts[1:2]==("clang",)))
        if take:
            m.name=str(PurePosixPath(*parts))
            t.extract(m,out,filter="data")
PY
rm llvm.txz
export BUN_TOOLCHAIN_LLVM="$root/llvm"
export PATH="$root/bin:$root/node/bin:$root/llvm/bin:$PATH"
export CARGO_BUILD_JOBS=1 CMAKE_BUILD_PARALLEL_LEVEL=1 HOMEBREW_NO_AUTO_UPDATE=1
export BUN51437_NATIVE_LLD=1 SDKROOT="$sdk" MACOSX_DEPLOYMENT_TARGET=13.0
"$root/llvm/bin/clang" --version | grep '23.1.1'
"$root/llvm/bin/ld64.lld" --version | grep '23.1.1'
for t in llvm-strip dsymutil llvm-cxxfilt; do test -x "$root/llvm/bin/$t"; done
printf 'int main(void) { return 0; }\n' >link-smoke.c
"$root/llvm/bin/clang" -isysroot "$sdk" -mmacosx-version-min=13.0 \
 --ld-path="$root/llvm/bin/ld64.lld" -o link-smoke link-smoke.c
./link-smoke
rustup toolchain install nightly-2026-09-15 --profile minimal --component rust-src --target aarch64-apple-darwin
export RUSTUP_TOOLCHAIN=nightly-2026-09-15
rustc -Vv
git init -q source
git -C source fetch -q --depth=1 --no-tags https://github.com/oven-sh/bun.git "$rev"
git -C source checkout -q --detach FETCH_HEAD
test "$(git -C source rev-parse HEAD)" = "$rev"
cd source
build_dir="$PWD/.bun51437-build"
python3 - <<'PY'
from pathlib import Path
def sub(path,old,new):
    p=Path(path); s=p.read_text()
    if s.count(old)!=1: raise ValueError((path,old))
    p.write_text(s.replace(old,new,1))
sub("scripts/build/tools.ts",
    'if (os !== "darwin" && os !== "windows") {\n    ld64Lld =',
    'if (os !== "windows" && (os !== "darwin" || process.env.BUN51437_NATIVE_LLD === "1")) {\n    ld64Lld =')
sub("scripts/build/config.ts",
    '  if (darwinCross) {\n    if (webkit === "local")',
    '  if (darwinCross || (darwin && host.os === "darwin" && process.env.BUN51437_NATIVE_LLD === "1")) {\n    if (webkit === "local")')
sub("scripts/build/config.ts", "    osxSysroot = resolveMacosSdkPath(",
    "    osxSysroot ??= resolveMacosSdkPath(")
PY
git diff --check
git diff >"$root/native-lld.patch"
fetch 'https://buildkite.com/organizations/bun/pipelines/bun/builds/134067/jobs/01a17fc6-770d-437a-af10-e21220a7300e/artifacts/01a17fce-0222-44a9-a58f-243e0dfc161e' 736b5eafee6b24f512dfc032a3b7d983bc8f73da358b23442084adccd8450a79 "$root/profile.zip"
python3 - "$root" "$build_dir" <<'PY'
from pathlib import Path
from zipfile import ZipFile
import hashlib,sys
root=Path(sys.argv[1]); dest=Path(sys.argv[2]); dest.mkdir()
with ZipFile(root/"profile.zip") as z:
    [entry]=[n for n in z.namelist() if n.rsplit("/",1)[-1]=="linker.order"]
    data=z.read(entry)
assert hashlib.sha256(data).hexdigest()=="d2d89a215637c5a5261b7e4009d94cb03f4dd0b9fe5d04d6248a7665c87d934e"
(dest/"linker.order").write_bytes(data)
PY
rm "$root/profile.zip"
test "$(free_kib)" -ge 11000000 || { echo 'Less than 11 GB free after toolchain'; exit 12; }
build=(node scripts/build.ts --profile=ci-build --buildkite=off --os=darwin --arch=aarch64
  --osx-deployment-target=13.0 --aot=on "--trimmable=$trim" "--build-dir=$build_dir" -j1)
unset GITHUB_SHA BUILDKITE_COMMIT GIT_SHA
"${build[@]}" --configure-only
# Match Ninja generator invocation from its working directory before any compilation.
(cd "$build_dir" && node --experimental-strip-types --disable-warning=MODULE_TYPELESS_PACKAGE_JSON ../scripts/build.ts --config-file=configure.json)
echo "VERIFIED_RECONFIGURE_$trim"
grep -F 'ld64.lld' "$build_dir/build.ninja" | cut -c1-250 | sed -n '1p'
node --input-type=module - "$build_dir/build.ninja" "$trim" <<'NINJA_RULE'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { basename } from "node:path";
import { readManifest } from "./scripts/build/ninja.ts";

const [file, mode] = process.argv.slice(2);
const want = mode === "on" ? "link_trimmable" : "link";
const profileRules = (text) => readManifest(text).edges
  .filter(edge => edge.outputs.some(path => basename(path) === "bun-profile"))
  .map(edge => edge.rule);
assert.deepEqual(
  profileRules("build bun-profile | bun-profile.trim/report $" + "\n" + "    bun-profile.trim/receipt: link_trimmable input\n"),
  ["link_trimmable"],
  "continuation-line preflight fixture",
);
const manifest = readFileSync(file, "utf8");
try {
  assert.deepEqual(profileRules(manifest), [want]);
  const strip = readManifest(manifest).edges.find(edge => edge.outputs.includes("bun") && edge.rule === "strip");
  assert.ok(strip?.inputs.includes("bun-profile"), "stripped artifact must come from verified link");
} catch (error) {
  console.error("Generated link/strip rules:", readManifest(manifest).edges
    .filter(edge => ["link", "link_trimmable", "strip"].includes(edge.rule))
    .map(({ rule, outputs, inputs }) => ({ rule, outputs, firstInput: inputs[0] })));
  throw error;
}
console.log("Verified bun-profile rule and stripped output:", want);
NINJA_RULE
echo "CONFIGURED_AOT_ON_TRIMMABLE_$trim"
"${build[@]}"
printf '%s  %s\n' d2d89a215637c5a5261b7e4009d94cb03f4dd0b9fe5d04d6248a7665c87d934e "$build_dir/linker.order" | shasum -a 256 -c -
b="$build_dir/bun"
test "$("$b" -e 'console.log(Bun.revision)')" = "$rev"
printf 'const n: number = 40 + 2; console.log(n);\n' >"$root/aot-smoke.ts"
"$b" build --compile --aot "$root/aot-smoke.ts" --outfile "$root/aot-smoke"
test "$("$root/aot-smoke")" = 42
out="$RUNNER_TEMP/bun51437-out"
cp "$b" "$out/bun"
cp "$root/native-lld.patch" "$out/native-lld.patch"
(cd "$out" && shasum -a 256 bun >SHA256SUMS)
printf 'revision=%s\ntrim=%s\naot=on\nsdk=26.5\nllvm=23.1.1\n' "$rev" "$trim" >"$out/receipt.txt"
echo "DIAGNOSTIC_ARTIFACT_READY_$trim"
