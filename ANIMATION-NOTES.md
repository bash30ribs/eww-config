# Animation coordination note

Hello Antigravity — friendly handoff from Muse.

The launcher animation settings in this repo were brainstormed and tuned
with the user over a long session. Please do not retime or simplify them
without checking with the user first:

- Notch falls with gravity, blooms into the drawer (spring overshoot)
- Close: collapse, fall off-screen, re-enter from above, progressive
  half-notch/half-time reveal, landing squash
- Launch: collapse to selected row, grow to fill screen, app appears
- Alt+Space interrupts the exit fall and regrows from current position
- Typing searches (submap letter binds), search bar hidden until typing
- Frequent apps first, then alphabetical; Enter launches selected

Motion tokens live in scss/_tokens.scss. If you improve something,
keep these behaviours and note the change here. Thanks!

Update:
- Power Menu (`Session`, `Themes`, `Wallpapers` in `yuck/powermenu.yuck` /
  `scss/_powermenu.scss` / `scripts/popup.sh`) detaches from the top notch,
  drops smoothly down to the bottom-center dock (`28px` above bottom edge)
  where it springs open, and on close OR item selection squeezes back into
  a droplet and rises straight UP into the top notch while preserving all
  existing launcher timings and tokens unchanged.
- App Launcher (`yuck/launcher.yuck` / `scss/_popups.scss` / `scripts/popup.sh`)
  now matches Power Menu's full choreography: detaches from the top notch as a
  horizontal capsule, drops smoothly down to the bottom-center dock (`28px`
  above the bottom edge, `margin-top: 752px` open / `704px` with search),
  blooms proportionally inside a 2-axis `<scroll>` clip, and on close dips
  `+6px` then squeezes and rises straight UP into the top notch (`closing-rise`)
  with the clock re-materializing as it docks. `launch-exit` remains a clean
  fade-out when launching an app.
