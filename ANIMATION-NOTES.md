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
  stays anchored at its original top-center position (`margin-top: 104px`):
  falls and expands in one continuous rhythmic wave (mid-flight `48px`,
  `270px × 110px` accelerating smoothly into `104px`, `560px × 420px` inside a
  2-axis `<scroll>` clip), and on close returns every edge, radius, and border
  in lockstep (`180ms cubic-bezier(0.32, 0, 0.2, 1)`), with `.launcher-notch-time`
  pixel-aligned to `bar_clock` (`margin-top: 7px`) and `launcher_active=false`
  fired `70ms` before docking so the real notch ears fade in simultaneously
  with arrival (zero post-landing settle or jump). `launch-exit` fades out
  cleanly (`120ms`).
