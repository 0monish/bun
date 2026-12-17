#!/usr/bin/env bash
set -euo pipefail
usage() { echo "Usage: $0 [--measure] <bun> | --compare <base-bun> <patched-bun>" >&2; exit 64; }
mode=fixed
if [[ ${1:-} == --measure ]]; then mode=measure; shift; fi
if [[ ${1:-} == --compare ]]; then mode=compare; shift; fi
if [[ $mode == compare ]]; then [[ $# == 2 ]] || usage; else [[ $# == 1 ]] || usage; fi
assets="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
cc -O2 -Wall -Wextra -Werror -shared -fPIC -o "$tmp/counter.so" "$assets/local-send-counter.c" -ldl
describe() {
  printf 'Binary: %s | revision: ' "$1" >&2
  "$1" -e 'console.log(Bun.revision)' >&2
  sha256sum "$1" >&2
}
measure() {
  if ! LD_PRELOAD="$tmp/counter.so" "$1" "$assets/repro.ts" 2>"$tmp/trace"; then
    grep -v '^B50918_' "$tmp/trace" >&2 || :
    return 2
  fi
  awk -f "$assets/count-sends.awk" "$tmp/trace"
}
first="$(realpath "$1")"
describe "$first"
if [[ $mode != compare ]]; then
  counts="$(measure "$first")"
  echo "Server send calls (sync 20KB, deferred 20KB, deferred 2KB): $counts"
  [[ $mode == measure || $counts == '1 1 1' ]]
  exit
fi
second="$(realpath "$2")"
describe "$second"
! cmp -s -- "$first" "$second" || { echo "Candidate is byte-identical to base." >&2; exit 2; }
# Build the candidate from the same checkout with the patch applied to the working tree.
rev=${BUN50918_BASE_REV:-70e390db1ab3dff0587d6ec57c81a66c690f9618}
[[ "$("$first" -e 'console.log(Bun.revision)')" == "$rev" &&
   "$("$second" -e 'console.log(Bun.revision)')" == "${BUN50918_CANDIDATE_REV:-$rev}" ]] ||
   { echo "Wrong source revision for a controlled A/B." >&2; exit 2; }
for i in 1 2 3; do
  for BUN50918_CONNECTION in keep-alive close; do
    export BUN50918_CONNECTION
    base="$(measure "$first")"; patched="$(measure "$second")"
    printf 'Round %s %s server send calls (sync 20KB, deferred 20KB, deferred 2KB): base=[%s] patched=[%s]\n' "$i" "$BUN50918_CONNECTION" "$base" "$patched"
    read -r s d sm <<<"$base"
    [[ $s == 1 && $d -gt 1 && $sm == 1 && $patched == '1 1 1' ]] || exit 1
  done
done
