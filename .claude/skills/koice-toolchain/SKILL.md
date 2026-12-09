---
name: koice-toolchain
description: Orientation map for the KOICE repo — what it is, how it builds/runs, where the source of truth lives, and what bites. Read FIRST in any /arbiters walk, Scout, or Contestant run here.
---

# KOICE toolchain

KOICE is a native macOS hold-to-talk dictation app written in Koru. The app
itself is `app/koice.k`; oshun provides the AppKit/CoreAudio/paste/hotkey host
surface; `koru-libs/stt` provides Whistle and Cohere Nano transcription.

## Commands

- Build: `cd app && koruc build koice.k`
- Install into the local app bundle: `cd app && ./install.sh`
  - installs to `$HOME/Applications/KOICE.app` by default
  - override with `KOICE_APP` and `KOICE_SIGNING_IDENTITY`
- Rewrite smoke test: `koruc run rewrite/smoke.k` — makes one real OpenRouter
  call; do not run casually.
- Runtime log when launched manually: `~/.config/koice/koice.log`

There is no ordinary unit-test suite yet. `SCENE.md` is the product oracle;
its acceptance table defines the release-candidate gates. Treat every claim
about current behavior as unmeasured until reproduced this session.

## Source of truth

- Product ideal: `SCENE.md` — slow clock, where KOICE is going.
- Existing implementation: `app/koice.k`, `oshun/host/index.macos.kz`, and
  `koru-libs/stt/index.kz` — fast clock, read live.
- Koru syntax: passing tests in `../koru/tests/regression`, never invented
  spellings.
- Toolchain rule: a `koruc` wall is a compiler/toolchain finding. Do not
  contort KOICE around it silently; surface the gap.

## What bites

- `zig build` in `app/` does not rebuild Koru source. It only rebuilds the
  already-emitted backend. Use `koruc build koice.k`; `install.sh` exists to
  prevent this trap.
- TCC permissions are signature-sensitive. Ad-hoc or changing signatures lose
  microphone/accessibility grants; use the stable signing identity.
- `app/koice.k` and `rewrite/smoke.k` still contain Lars-local absolute paths.
  This is a known portability gap, not a pattern to copy.
- KOICE now uses oshun `mods.watch` for FN+Shift. Karabiner translation is a
  legacy experiment, not the current input architecture.
- Modifier-only hotkeys are not Carbon hotkeys. Do not “fix” them through
  `hotkey.watch`; use the modifier-chord path.
- The microphone currently binds the default input at startup. Input-device
  hotplug recovery is a known open gap.
- Paste uses clipboard borrowing plus synthetic Cmd+V. Treat it as a
  transaction boundary with keyboard/clipboard races, not a trivial paste call.
- The app may be running outside the repo. Restarting it is a system action;
  verify pid, startup log, and whether the running binary matches the build.

## Arbiter-specific standard

`SCENE.md` is the canonical product standard for premise discrimination. Every
Scout or Contestant must read it plus this file. A move that makes input less
honest — hidden fallback, duplicated paste, silent wrong-device capture,
clipboard loss, invented key events — fights the scene even if it makes a demo
look smoother.
