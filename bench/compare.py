import hashlib
import json
import os
import pathlib
import random
import re
import statistics
import subprocess
import zipfile

data = (
    ("before AOT", "7942008688acad538e64933b82465dc614fe7536", 133919,
     "01a17ee4-14d0-41de-9d3f-6bf008c31a66", "01a17eea-3b83-4e0b-acc5-3103b5b24ac3",
     "e5a0be016f3dc674429c1ef143ad7231ca1c2ac29e8d31e16850f282bce11112"),
    ("after AOT", "8d5672c5529049f1a9a3453d07e6cd6a1564abc7", 134067,
     "01a17fc6-770d-437a-af10-e21220a7300e", "01a17fce-0222-4f30-bab3-9c615b55be7b",
     "86fff27cdc876897d4cddbcb46b79cf0d5078d198f9472486824dcfd8e4c1d2c"),
    ("after WebKit", "11c367163a4baa77d3627d14764c376c856a630a", 134092,
     "01a18003-e2f8-4d25-833c-1cb6185ad156", "01a1800b-8a4e-4b61-89df-5b388a98cf08",
     "79eee13db4bfe96a370f3e2f6d09c9233102c6d3a80db7c5a2cd2f34f8096d0e"),
)
root = pathlib.Path.cwd()
home = root / "home"
home.mkdir()
(home / "empty.js").touch()
env = {"PATH": "/usr/bin:/bin", "LANG": "C", "HOME": str(home), "TMPDIR": str(home)}
bins = {}
for name, rev, build, job, art, digest in data:
    url = f"https://buildkite.com/organizations/bun/pipelines/bun/builds/{build}/jobs/{job}/artifacts/{art}"
    path = root / f"{build}.zip"
    subprocess.run(["/usr/bin/curl", "-fLsS", "--retry", "2", "--max-time", "100", "-o", path, url], check=True)
    with path.open("rb") as fp:
        if hashlib.file_digest(fp, "sha256").hexdigest() != digest:
            raise ValueError(f"Unexpected artifact bytes for Buildkite {build}")
    binary = root / f"bun-{build}"
    with zipfile.ZipFile(path) as z:
        members = [m for m in z.namelist() if m.rsplit("/", 1)[-1] == "bun"]
        if len(members) != 1:
            raise ValueError("Expected exactly one executable")
        binary.write_bytes(z.read(members[0]))
    path.unlink()
    binary.chmod(0o755)
    actual = subprocess.check_output([binary, "--revision"], text=True, cwd=home, env=env).strip()
    if not actual.endswith("+" + rev[:9]):
        raise ValueError(f"Bad revision: {actual} (expected {rev})")
    bins[name] = binary

cases = {"version": ["--version"], "eval": ["-e", "0"], "file": ["empty.js"]}
tasks = [(b, c) for b in bins for c in cases]
results = {k: [] for k in tasks}
rng = random.Random(51437)
metrics = ("instructions retired", "maximum resident set size", "page reclaims")
for i in range(34):
    for b, c in rng.sample(tasks, len(tasks)):
        q = subprocess.run(
            ["/usr/bin/time", "-l", bins[b], *cases[c]],
            cwd=home, env=env, capture_output=True, text=True, check=True, timeout=30,
        )
        row = {}
        for m in metrics:
            match = re.search(r"^\s*(\d+)\s+" + re.escape(m) + r"\s*$", q.stderr, re.M)
            row[m] = int(match[1]) if match else None
        if i >= 3:
            results[b, c].append(row)

print("## Bun #51437: 31 interleaved macOS arm64 samples per case")
print("| Build | Case | Retired instructions | Peak RSS (bytes) | Page reclaims |")
print("|---|---|---:|---:|---:|")
missing = False
for (b, c), rows in results.items():
    values = []
    for m in metrics:
        samples = [r[m] for r in rows if r[m] is not None]
        values.append(f"{int(statistics.median(samples)):,}" if len(samples) == len(rows) else "unavailable")
        missing |= m == metrics[0] and len(samples) != len(rows)
    print(f"| {b} | {c} | " + " | ".join(values) + " |")
print("\nRaw samples (JSON):\n\n" + json.dumps({f"{b}/{c}": v for (b,c),v in results.items()}))
if missing:
    raise SystemExit("Runner does not expose hardware instruction counters; do not infer the instruction result.")
