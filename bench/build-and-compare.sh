#!/usr/bin/env bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
base=070c4d55cf5110d9bf9536a9821659d19af6e1a0
candidate=a52b7c3915efb639c32cbd0ae3fe9f86e23684d2
expected_tree=b658dc1fd5ced7b4075883caa19a95eca9ac266e
bench=$(cd "$(dirname "$0")" && pwd -P)
test "$(uname -m)" = aarch64
mem_kib=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
test "$mem_kib" -ge 14000000 || { echo 'ARM64 runner has insufficient RAM'; exit 12; }
root=$(mktemp -d "$RUNNER_TEMP/bun50918-native.XXXXXXXX")
cd "$root"
available() { df -Pk "$root" | awk 'NR==2{print $4}'; }
printf 'Preflight: RAM %s KiB, disk %s KiB\n' "$mem_kib" "$(available)"
test "$(available)" -ge 12000000 || { echo 'Insufficient disk for the native build'; exit 12; }

mkdir -p bin
curl -fLsS --retry 2 --connect-timeout 20 --max-time 180 \
  'https://buildkite.com/organizations/bun/pipelines/bun/builds/150147/jobs/01a28704-a0ab-4db9-8580-193d9c18d2c5/artifacts/01a2870d-732b-4316-b164-412e139f2862' \
  -o baseline.zip
test "$(wc -c < baseline.zip | tr -d ' ')" = 76314065
printf '%s  baseline.zip\n' 'aac0af27562dd3910d074738e4fee10658b500de5c54e419c51274ade8678cb0' | sha256sum -c -
python3 - <<'PY'
from zipfile import ZipFile
from shutil import copyfileobj
with ZipFile("baseline.zip") as archive:
    entries = [entry.filename for entry in archive.infolist()
               if not entry.is_dir() and entry.filename.split("/")[-1] == "bun"]
    assert entries == ["bun-linux-aarch64/bun"]
    with archive.open("bun-linux-aarch64/bun") as src, open("bin/bun", "wb") as dst:
        copyfileobj(src, dst)
PY
chmod 755 bin/bun
printf '%s  bin/bun\n' 'a48c0e0d565b0969bcb897507ce422cc1556f4d94e6b0ac1a87f78465431eb83' | sha256sum -c -
test "$(bin/bun -e 'console.log(Bun.revision)')" = "$base"
rm -- baseline.zip

git init -q source
git -C source fetch --depth=2 --no-tags https://github.com/0monish/bun.git "$candidate"
git -C source checkout --quiet --detach FETCH_HEAD
test "$(git -C source rev-parse HEAD)" = "$candidate"
test "$(git -C source rev-parse HEAD^{tree})" = "$expected_tree"
test "$(git -C source rev-parse HEAD^1)" = 4f0fdc6722f8b19cea19dc592702980afa6275d5
test "$(git -C source rev-parse HEAD^2)" = "$base"

curl -fLsS --retry 2 --connect-timeout 15 --max-time 120 \
  https://apt.llvm.org/llvm-snapshot.gpg.key -o llvm.gpg.asc
gpg --batch --show-keys --with-colons llvm.gpg.asc |
    awk -F: '$1=="fpr"{print $10;exit}' | grep -Fx '6084F3CF814B57C1CF12EFD515CF4D18AF4F7421'
gpg --batch --dearmor -o llvm.gpg llvm.gpg.asc
sudo install -m 644 llvm.gpg /usr/share/keyrings/bun50918-llvm.gpg
printf 'deb [signed-by=/usr/share/keyrings/bun50918-llvm.gpg] https://apt.llvm.org/noble/ llvm-toolchain-noble-23 main\n' |
    sudo tee /etc/apt/sources.list.d/bun50918-llvm.list >/dev/null
sudo apt-get update -qq
sudo apt-get install -y -qq --no-install-recommends \
  clang-23 lld-23 llvm-23-dev libclang-23-dev build-essential ninja-build \
  cmake golang libtool pkg-config libicu-dev zstd unzip
sudo apt-get clean
/usr/lib/llvm-23/bin/clang --version | sed -n '1p'
export RUSTUP_TOOLCHAIN=nightly-2026-11-14
rustup toolchain install "$RUSTUP_TOOLCHAIN" --profile minimal --component rust-src --target aarch64-unknown-linux-gnu
rustc --version
export PATH="$root/bin:/usr/lib/llvm-23/bin:$PATH"
export CARGO_BUILD_JOBS=1 CMAKE_BUILD_PARALLEL_LEVEL=1
printf 'Build disk preflight: %s KiB\n' "$(available)"
test "$(available)" -ge 10485760 || { echo 'Insufficient disk after installing pinned tools'; exit 12; }
cd source
base64 -d "$bench/regression.patch.b64" > "$root/regression.patch"
printf '%s  %s\n' 37ef4eb9bac566fcb570f556e7298c055d80a964047a3329120665e0a6d20699 "$root/regression.patch" | sha256sum -c -
git apply --check --whitespace=error-all "$root/regression.patch"
git apply "$root/regression.patch"
git diff --check
test "$(git diff --name-only)" = test/js/bun/http/serve.test.ts
test "$(git hash-object test/js/bun/http/serve.test.ts)" = 2d96726f8e6bf4e471f3d2a52e7dc9e422037d94
test "$(git hash-object test/js/bun/http/serve-deferred-blob-response.test.ts)" = 641d9155db3b4ba6582100b507404a652262f415
test -r test/js/bun/http/fetch.js.txt
"$root/bin/bun" -e 'require("node:os").networkInterfaces()' >/dev/null
target=test/js/bun/http/serve.test.ts
filter='batches the headers and body of a large deferred HTTP/1 response'
regression() {
  NO_COLOR=1 BUN_GARBAGE_COLLECTOR_LEVEL=1 BUN_FEATURE_FLAG_INTERNAL_FOR_TESTING=1 "$1" test "$target" -t "$filter"
}
if regression "$root/bin/bun" >"$root/stock-regression.log" 2>&1; then
  cat "$root/stock-regression.log"
  echo 'Invalid baseline: stock unexpectedly passed'
  exit 14
else
  code=$?
fi
cat "$root/stock-regression.log"
test "$code" -eq 1
grep -Eq '^[[:space:]]*1 fail([[:space:]]|$)' "$root/stock-regression.log"
if grep -q 'Unhandled error between tests' "$root/stock-regression.log"; then echo 'Invalid baseline: test registration error' >&2; exit 14; fi
grep -F 'expect(firstAttempts).toEqual' "$root/stock-regression.log"
echo BUN51030_STOCK_RED_FIRST_WRITE
printf 'Building verified source HEAD %s\n' "$(git rev-parse HEAD)"
build=(env -u BUILDKITE_COMMIT -u GITHUB_SHA -u GIT_SHA bun scripts/build.ts --profile=release -j1)
for mode in keep-alive close; do
  baseline_summary=$(BUN50918_REPORTER_HEADERS=1 BUN50918_CONNECTION="$mode" \
    bash "$bench/verify-linux.sh" --measure "$root/bin/bun")
  printf 'Baseline preflight %s: %s\n' "$mode" "$baseline_summary"
  printf '%s\n' "$baseline_summary" |
    grep -Eq 'Server send calls [(]sync 20KB, deferred 20KB, deferred 2KB[)]: 1 ([2-9]|[1-9][0-9]+) 1$' ||
    { echo "Baseline did not show the expected extra deferred writes ($mode)" >&2; exit 13; }
done
"${build[@]}" --configure-only
grep -Fx "pub const SHA: &str = \"$candidate\";" build/release/codegen/build_options.rs ||
  { echo 'Build configuration did not embed the verified candidate revision' >&2; exit 13; }
"${build[@]}"
binary="$PWD/build/release/bun"
test -x "$binary" || { printf 'Missing release executable: %s\n' "$binary" >&2; exit 13; }
built_revision=$("$binary" -e 'console.log(Bun.revision)')
test "$built_revision" = "$candidate" || {
  printf 'Release revision mismatch: expected %s, got %s\n' "$candidate" "$built_revision" >&2
  exit 13
}
printf 'EXACT_ARM64_BINARY_VERIFIED=%s\n' "$candidate"
BUN50918_REPORTER_HEADERS=1 BUN50918_BASE_REV="$base" BUN50918_CANDIDATE_REV="$candidate" \
  bash "$bench/verify-linux.sh" --compare "$root/bin/bun" "$binary"
if ! regression "$binary" >"$root/patched-regression.log" 2>&1; then
  cat "$root/patched-regression.log"
  exit 15
fi
cat "$root/patched-regression.log"
grep -Eq '^[[:space:]]*1 pass([[:space:]]|$)' "$root/patched-regression.log"
grep -Eq '^[[:space:]]*0 fail([[:space:]]|$)' "$root/patched-regression.log"
grep -F "$filter" "$root/patched-regression.log"
echo BUN51030_PATCHED_GREEN_FIRST_WRITE
functional=test/js/bun/http/serve-deferred-blob-response.test.ts
mkdir "$root/functional"
cp "$functional" "$root/functional/"
if ! (cd "$root/functional" && NO_COLOR=1 "$binary" test serve-deferred-blob-response.test.ts) >"$root/patched-functional.log" 2>&1; then
  cat "$root/patched-functional.log"
  exit 16
fi
cat "$root/patched-functional.log"
grep -Eq '^[[:space:]]*1 pass([[:space:]]|$)' "$root/patched-functional.log"
grep -Eq '^[[:space:]]*0 fail([[:space:]]|$)' "$root/patched-functional.log"
grep -Eq '^[[:space:]]*12 expect\(\) calls([[:space:]]|$)' "$root/patched-functional.log"
echo BUN51030_PATCHED_GREEN_ORIGINAL
echo EXACT_ARM64_A_B_VERIFIED
