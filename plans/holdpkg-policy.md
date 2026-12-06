# HoldPkg / pin policy

EndeavourOS rule: stay close to upstream Arch — SigmaOS divergence lives
only in the `repo.sigmaos` overlay, and Arch packages roll. Every package
we hold back or pin must justify itself here.

## Current holds

`configs/pacman-offline.conf` ships `HoldPkg = pacman glibc` on the live
image's pacman config:

| Package | Reason | Review |
|---------|--------|--------|
| `pacman` | The package manager updating itself mid-transaction is a classic breakage vector; libalpm hooks make self-replacement fragile. | Revisit each SigmaOS release; remove if upstream fixes transactional self-update. |
| `glibc` | libc is the highest-blast-radius package on the system; a bad glibc update bricks every binary. Holding it one cycle lets the community smoke-test first. | Remove once `repo.sigmaos` stable channel exists and glibc updates flow through it. |

## Rules for adding a hold

1. A hold must name a concrete failure mode (self-update, libc breakage,
   known-bad upstream version) — not "feels safer".
2. Every hold gets a row in the table above with a review trigger.
3. Holds apply to the ISO's pacman config only. Installed systems follow
   the user's own `pacman.conf`; `sigmaos-base` documents the recommended
   `IgnorePkg`/`HoldPkg` set rather than enforcing it.
4. Prefer `IgnorePkg` (user-visible, opt-in per package) over `HoldPkg`
   for anything beyond `pacman`/`glibc`.

## Stable vs unstable channels

`repo.sigmaos` has two branches (see `SigmaOS-repo/`):

- `stable` — snapshot-tested overlay; what `sigmaos-base` points at by
  default. Arch packages stay rolling in both channels.
- `unstable` — rolling overlay for enthusiasts; built from `main`.

A hold or pin is the exception path, not the channel mechanism — the
stable branch exists precisely so we don't need holds for SigmaOS's own
packages.
