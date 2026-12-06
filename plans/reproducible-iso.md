# Reproducible ISO builds — plan

Goal (SIGMAOS_DISTRIBUTION_GAP_PLAN Phase 5 #22): anyone can rebuild a
release ISO from git + public inputs and get a byte-identical artifact,
verified against the published sha256 sidecar.

## What already exists

- `sigmaos-iso-sign` + `sigmaos-iso-release` GPG-sign the ISO and publish
  a `<iso>.sha256` sidecar (checksum names the ISO file only).
- The offline mirror cache (`/var/cache/sigmaos/mirror/offline`,
  `builder/prune-offline-mirror.sh`, `builder/index-offline-mirror.sh`)
  already lets a build consume a fixed package set instead of live mirrors.
- `--rehearsal` / `--edge|--rc|--stable` channel selection pins the SigmaOS
  package channel.

## Gaps to close

1. **Pinned package snapshot per release.** Record the exact offline
   mirror contents (package names + versions + sha256) used for a release
   as `release/<version>/mirror-snapshot.txt`. The release job should
   archive the offline mirror dir alongside the ISO so rebuilds consume
   the same bytes.
2. **Deterministic image assembly.** mkarchiso output embeds timestamps
   (filesystem metadata, squashfs, ISO9660). Audit `builder/build-iso.sh`
   for `mkfs.*`/`mksquashfs`/`xorriso` invocations and pass
   `-all-time`/`-mkfs-time`/`SOURCE_DATE_EPOCH` where supported; where a
   tool lacks a knob, normalize post-build (e.g. `xorriso -indev` remaster
   is NOT byte-stable — prefer fixing at creation).
3. **Reproducibility CI job.** A `workflow_dispatch` job that builds the
   same release twice (or once vs. the published artifact) and diffs
   sha256. Start with "same inputs → same hash on the same runner image";
   cross-runner determinism is a later milestone.
4. **Verification docs.** Handbook page: download ISO + .sha256 +
   detached signature, `sha256sum -c`, `gpg --verify`.

## Non-goals

- Bit-for-bit reproduction across different mkarchiso versions — pin the
  builder image digest in CI instead.
- Reproducing historical releases; the snapshot archive makes future
  releases reproducible, old ones stay as published.
