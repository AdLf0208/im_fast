# I'm Fast — a Horizon port

**I'm Fast** is a Minecraft mod. It removes Minecraft's server-side player and elytra
movement limits. This repository is a **port of it to
[Horizon](https://github.com/horizon-rust/horizon)**, the Rust engine for Minecraft Java
26.3. It carries the source of the port and installs as a single `.hmod` package.

Upstream: [Gabriel-Hiss/Im-Fast](https://github.com/Gabriel-Hiss/Im-Fast) — licence **MIT**.

| | |
|---|---|
| Upstream mod | I'm Fast ([source](https://github.com/Gabriel-Hiss/Im-Fast)) |
| Ported to | Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` (+ mixins `e59da9094f0c2fdda6c627fe9eff22dec6a906f0`), Minecraft Java 26.3, mod API `0.2` |
| Package | `imfast.hmod` (install it with the Horizon launcher) |
| Licence | **MIT** — the upstream mod's licence; see [Licence and credit](#licence-and-credit) |

## What this port implements

- `player_movement_check` and `elytra_movement_check` are switched off once per open
  world (the engine's own switches for Im-Fast's player 100 and elytra 300 "moved too
  quickly" limits), and switched back on when the session stops so the saved world keeps
  the vanilla values.
- The player's "moved wrongly" limit (Im-Fast's 0.0625) is let stand through the
  `player_move_check` hook: a move the server's collision replay stopped short of the
  client's claim is allowed instead of sending the guest back.

## Not yet ported

- Both vehicle limits (100 "moved too quickly" and 0.0625 "moved wrongly"): the vehicle
  move path asks no hook and reads no rule; `vehicle_moved` only hears the move.

`notes.md` in the campaign port is the authoritative record.

## Installing

1. Install the [Horizon launcher](https://github.com/horizon-rust/horizon/releases).
2. Add `imfast.hmod` to the instance's mods.
3. The package is pinned to a specific Horizon build; the launcher checks that pin.

## Licence and credit

I'm Fast was created by its upstream authors; the code in the original mod remains theirs
and is used here under **MIT**. The Rust in this repository is a clean-room rewrite for
Horizon, not a translation of the original source.

- `LICENSE` — the upstream licence text.
- `LICENSE-NOTICE.md` — what this port carries and where it came from.
- The upstream project: https://github.com/Gabriel-Hiss/Im-Fast

## Technical details

```
horizon-mod.toml   package manifest (id, version, api, [native] pin)
Cargo.toml         the crate; depends on `horizon-mod-api` from the fetched SDK
src/               lib.rs (the one `impl Hooks`), runtime.rs (pure logic + tests)
tools/             the e2e scenario
```

- Build: `cargo horizon-mod build` (packages; it does not compile against the game).
- Test: `cargo test`, `cargo clippy --all-targets -- -D warnings`.
- In game: the harness scenario is `tools/e2e.sh` (host + LAN guest): the guest is made
  blind to a wall (its render distance is 2 chunks) while the server has it, and its
  boosted stride through it is let stand with the port, refused without it.

This repository is generated from the campaign's port at `ports/imfast/`; the port's own
`notes.md` is the full record (decisions, traps, evidence).
