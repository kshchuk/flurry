# FlurryDesktop — Flurry as a live macOS desktop, in Metal

A faithful port of Calum Robinson's Flurry to Metal that draws on the
desktop, under icons and windows, on every Space and display.

The simulation, colour formulas and procedural smoke texture follow the
original C code line by line (Star, Spark, Smoke and Texture, as kept in
xscreensaver's `hacks/glx/flurry*.c`). Only the drawing moved from OpenGL
to Metal: one textured quad per smoke particle with additive blending,
and a translucent black pass that fades earlier frames into trails, as the
original did with `glRectd`.

## Why

The Flurry module that ships with macOS still renders through OpenGL,
which on Apple Silicon runs on a translation layer over Metal. Set as a
wallpaper it never pauses, even when windows cover the desktop.

Changes made for an all-day wallpaper:

- **Frame-rate cap**, 30 fps by default (the original aimed at ~50 fps).
- **Render at 1x points** instead of Retina pixels; the smoke is soft anyway.
- **Pause while the desktop is fully covered**; paused time is skipped.
- **Measured frame rate** for the physics. The original estimated it as
  frames divided by time since a random seed, which goes wrong after pauses.

On an M4 MacBook it uses about 7–10 % GPU, against 17–23 % for the
built-in Flurry wallpaper on the same screen.

## Install

```sh
cd MetalDesktop
./install.sh
```

This builds with `swiftc` (Xcode command-line tools), copies the binary to
`~/Library/Application Support/FlurryDesktop/` and adds a LaunchAgent so it
starts at every login. Set a plain black desktop picture so no other
animated wallpaper runs underneath.

Options go after `--`:

```sh
./install.sh -- -fps 24 -scale 1 -preset classic
```

| Option | Default | Meaning |
|---|---|---|
| `-fps` | 30 | frame-rate cap, up to 60 |
| `-scale` | 1 | render scale; 2 = full Retina resolution |
| `-preset` | classic | `classic`, `water`, `fire`, `psychedelic`, `rgb`, `binary`, `insane`, `random` |

To try it without installing: `./install.sh --build && ./FlurryDesktop -preset fire`.

To remove: `./install.sh --remove`.

## Licence

Flurry is © 2002 Calum Robinson. This port keeps the BSD-style licence
notice from the xscreensaver copy of the code in the header of
`FlurryDesktop.swift`.
