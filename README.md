# Bun #51437 fork-only diagnostics

This branch contains only a fork-scoped workflow and a benchmark. It independently
measures the three original Darwin release artifacts on GitHub's macOS ARM64 runner
and records free Linux ARM64 runner resources. It does not create a patched Bun,
accept an SDK license, change the default branch, or contact upstream.

The actual controlled build needs the same AOT-enabled Linux-to-Darwin link path
as upstream, a properly authorized Apple SDK, and enough scratch disk and memory
for the release link. Hold inputs and symbol order fixed and compare trimmable on
versus off as a diagnostic only; do not ship the off variant as a fix.

Public provenance: Bun issues #51437 and #45631; upstream Buildkite builds
133919, 134067, and 134092. No repository secrets or external CI runner credentials
are used.
