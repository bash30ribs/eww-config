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
  `scss/_powermenu.scss` / `scripts/popup.sh`) now uses the matching
  notch-to-droplet waterfall drop, spring bloom, interruptible exit fall,
  half-notch re-entry, and quick `launch-exit` fade on selection while
  preserving all existing launcher timings and tokens unchanged.
