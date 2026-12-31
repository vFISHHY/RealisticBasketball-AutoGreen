# Realistic Basketball AutoGreen (`larp.cc`)

Menu and simulation engine for **Realistic Basketball**.

Supported places (verified builds):

| Place | placeId | Verified placeVersion |
| --- | --- | --- |
| MyCourt | `134449897209783` | 240 |
| Park | `116959115391591` | 194 |
| Park | `72035145778779` | 398 |
| Blacktop | `71756907519503` | 9 |

`LarpUI.luau` refuses to install on any other place id, and every feature fails closed if the game's modules are missing or changed.

## Features

### AutoGreen

Hold **E** for jumpers, pull-ups, fades and layups; hold **Space** for dunks. The script watches the game's own shot state and releases the matching input action inside the game's green window at `Shot.perfect`.

Releases are deliberately **not** centered on `Shot.perfect`:

- A random timing offset is chosen once per shot as a fraction of a conservative estimate of the live green window, on either side of perfect, so the offset differs on every shot.
- Most shots (about 60%) land inside the window, 25–85% of it off center — a green.
- About 28% of shots land right at the window edge (85–105% of the estimate) — next to the green.
- About 12% of shots land just past the edge (105–130% of the estimate, capped at 36 ms) — a little lower on the meter (slightly early or late), never a full 85 ms off-window brick.
- After 4–6 assisted greens the assist pauses for 12–28 seconds so those shots are taken manually.
- The fraction, side, band and rest length are rerolled every shot, so the timing pattern is not constant.

The goal is a realistic mix of greens and near-green timings instead of the previous every-shot exact `Err = +0.0000` pattern. This is a mitigation against stat-based detection, not a proven bypass of the server check (see **Anti-cheat findings**).

### AutoGuard (steering assist)

Hold **G** to enable the assist. Your own WASD still controls direction and speed:

- With no movement key held, the assist walks toward the nearest opponent at a slow walk and stops on the guard spot on the basket side of them.
- With a movement key held, input is passed through exactly when you push away or sideways. When you push generally toward the guard spot, the assist blends your stick slightly toward it; speed stays what your stick magnitude says.
- The assist never takes over while you have the ball, and releases `MoveAction` back to your physical keys when G is released or the engine stops.

This replaces the earlier AutoGuard version that fully drove movement while G was held, which was visually blatant and would also look like non-human movement to a server check. Tuning constants are at the top of `LarpUI.luau` (`GUARD_*`).

### AutoBlock

While AutoBlock is enabled, hold **G** near an opponent who is shooting (within 8 studs). The engine watches the shooter's shot clip, computes the remaining time until release, and presses the game's block (`BlockAction`) when about 0.45 seconds remain so the chosen block clip's contact lands near release. It releases after 0.28 seconds or when the shot state ends.

AutoBlock is gated on G being physically held because the game's own movement code only turns Space into a block while `StanceAction` (G) is held. A block therefore reads as the normal G+Space input combination.

## Use

1. Join MyCourt, Park or Blacktop on a supported place version.
2. Execute `LarpUI.luau` in your executor. It loads the engine and opens the `larp.cc` window.
3. Controls:
   - **E** shoot / **Space** dunk with AutoGreen
   - **G** guard steering assist
   - hold **G** near a shooter for AutoBlock
4. `RightShift` hides/shows the UI.

The menu uses [WindUI](https://github.com/Footagesus/WindUI), an open-source UI library loaded from its latest GitHub release at runtime. It has three sidebar tabs with icons: **AutoGreen** (lightning), **Defense** (shield, AutoGuard toggle) and **AutoBlock** (hand). The window uses a custom `MidnightPurple` theme: window background `#090711`, sidebar `#100D1C`, cards `#191526`, accent `#A855F7`, text `#EDE9F5` and borders `#292238`. The window is 600×470 with a 188 px sidebar and 24 px card padding. `larp` in the title is white and `.cc` is purple. A sparse starfield (a jittered 4×4 grid of small twinkling sparkles plus a few slow drifting motes, white and purple only) is drawn on a clipped layer inside the window frame, behind the controls, so it stays inside the window and moves with it. Re-executing `LarpUI.luau` removes the previous window, decorations and wrapper before installing the new one.

`AutoGreen.luau` is the standalone no-UI version for MyCourt. It has the same humanized AutoGreen logic and no guard or block features.

### API

```lua
local api = getgenv().RB_AutoGreen
print(api.Status())
print(table.concat(api.Events, "\n"))
api.Pause()
api.Resume()
api.Stop()

local ui = getgenv().LarpCC
ui.Engine       -- same engine table
ui.Unload       -- removes engine and window
ui.Window       -- WindUI window handle
```

## How it works

`ReplicatedStorage.Simulation.Movement` exposes `SimulatePlayer`, called for each player each 60 Hz simulation step. The engine wraps it and reads the game's replicated attributes (`ShootAt`, `T0`, `Clip`, `LetGo`, `HasBall`, `Result`, `ResultAt`, `Err`) and modules (`Shot`, `Clips`, `Defense`, `Courts`). It does not modify any module table or write any attribute. The only game calls it makes are the game's own `InputAction:Fire(...)` methods (`ShootAction`, `BlockAction`, `MoveAction`), which are the same methods physical input uses.

- For a shot, it finds the clip definition and calls the game's `Shot.perfect(clip, T0, ShootAt, Beat)`.
- It fires the action 1.5 simulation steps before the planned release time, because `InputAction:Fire(false)` reaches `Movement.SimulatePlayer` on the following 60 Hz step.
- If `LetGo` has not appeared after 2.5 steps, it retries until the shot leaves the state.

## Anti-cheat findings

Observed on 2026-12-29 in the Roblox client log:

```text
Error: Server Kick Message: You were kicked automatically: auto green. If it happens again, you are banned for 1 day.; Metadata:
```

Facts established from the decompiled client scripts and the kicked session log:

- The client `ExploitCheck` script is **not** the source of this kick. It only kicks with `"Exploit tools are not allowed here."` after finding a ScreenGui named like a known exploit tool (`dex`, `darkdex`, `remotespy`, etc.) or seeing `UGCValidationService`. It sends `GiveCash:FireServer(reason)` first. No client script contains an "auto green" kick string, so the check is server-side (or in server-only code, which never replicates to the client).
- The kicked session log contains 42 shot results before the kick: 29 `Perfect`, 12 `Contested`, 1 `Blocked`. 28 of the 42 reported `Err = +0.0000` (exact zero), and the kick arrived 0.78 seconds after the last result, a dunk with `Err=+0.0000`.
- `Movement` reports each shot to the server through `ReplicatedStorage.ShotSeen` with `(key, err, contest, moving, green)`. The server module `ReplicatedStorage.Simulation.Seen` validates the values, stores the client's "told" error, and exposes a `Seen.Shots` callback that server scripts can use. The decompiled file does not show what a server script does with that data, so the exact detection formula could not be read from the client.
- The tightest correlation in the session is the repeated exact-zero timing and long run of green results, so `larp.cc` now breaks that pattern as described above. **This has not been confirmed as a complete bypass**; the only way to confirm is to play sessions on this build and watch whether the server kick recurs.

## Timing facts measured on these builds

- `Shot.Tuning.step` is `0.008333333333333333` (1/120 s), added to the green window for scoring tolerance.
- The simulation step is 1/60 s (`0.0166667` s). `LetGo` lands on the step after `Fire(false)`.
- Open-shot green window at openness 0.75 / contest 0.25 on Park v194: jumper `0.0187` s, dunk (`dunkWide = 1.3`) `0.0359` s, before adding `Shot.Tuning.step`.
- With the estimator constants `GREEN_EST_OPEN = 0.62`, `GREEN_EST_CONTEST = 0.32`, the estimated window is about `0.0088` s for jumpers and `0.0283` s for dunks. Planned offsets are 25–130% of that (the past-edge band capped at 36 ms); the 60 Hz step then adds up to ±8.3 ms of quantization, which keeps attempts inside or right next to a real open window while avoiding zero-centered timing.
- No release is placed at the old 85 ms off-window distance; the farthest planned offset is 36 ms, so a shot can be slightly early or late but not a full brick.

### Live results so far

Park v194, humanized build (`larp.cc`):

- One jumper: planned offset -0.0097 s, result `Contested err=-0.0023 grade=4` (green).
- One dunk: planned +0.0246 s, result `Perfect err=+0.0166 grade=3` (green, not exact zero).
- Two dunks with offsets around 0.024–0.029 s: `Slightly early err=-0.0166` and `Slightly late err=+0.0332` (missed greens, as intended imperfections).
- AutoBlock fired once in range while G was held: `BLOCK attempt #1 clip=12_PULLUP_WHEEL_NORMAL_135R remain=0.383 dist=5.1`, then `BLOCK released (shot over)`.
- Guard assist was observed steering toward the nearest opponent (`GUARD assist on target=... dist=...`) while physical G was held, and releasing to physical keys on release.

Earlier non-humanized build on Park v194: AutoGreen shots and dunks produced `Err=+0.0000` `Perfect`, which is the pattern the new build removes.

MyCourt v240: the earlier non-humanized build was verified `Perfect` on normal shots and 5/5 dunks. The humanized build has not yet been separately verified on MyCourt; the shot module logic is the same as Park but the place has not been re-tested since the rewrite.

## Limits

- Input arrives on a 60 Hz simulation tick, so timing precision cannot go below about one tick; the randomization is on top of that quantization.
- The green window estimate is conservative because the real contest/openness value is computed by the game. Heavily contested or moving shots can still miss even when a shot is planned as a green.
- Shots beyond the game's allowed range (`Shot.Tuning.deep = 6`) cannot be green regardless of timing.
- If the game updates and changes the simulation modules, the script fails closed and normal manual input still works.
- Re-check on a new place version that `Shot.perfect`, `Shot.window`, `Shot.kind`, `Clips.list`, `ShootAction`, `BlockAction`, `MoveAction`, `StanceAction`, `Defense.Man` and the 60 Hz step still exist.

## Files

- `LarpUI.luau` — `larp.cc` WindUI menu plus AutoGreen, AutoGuard steering assist and AutoBlock.
- `AutoGreen.luau` — standalone no-UI humanized AutoGreen (MyCourt only).
- `README.md` — this file.
