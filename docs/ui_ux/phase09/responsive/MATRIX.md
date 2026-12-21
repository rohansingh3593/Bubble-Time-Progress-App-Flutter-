# Responsive validation

`V` means the scenario was captured in the release build at that width. `W` means a widget interaction and layout check. `–` means the combination still needs coverage. Widths are logical pixels. A widget layout check covers the tested data and text scale.

| Screen and state | 320 | 360 | 390 | 430 | 768 | 1024 | 1280 | 1440 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Today empty state and navigation shell | V | V | V | V | V | V | V | V |
| Plan period selections, More routes, Progress | – | – | V | – | – | – | – | – |
| Settings appearance and reminders | W | W | V/W | W | W | W | W | W |
| More no-result search and Cloud token form | W | – | V for search | – | – | – | – | – |
| Journey, Goals, Instructions, Tasks and Magic review | W | – | V/W | – | – | – | – | – |

The Settings widget uses 1.0, 1.3, 1.5 and 2.0 text scales at every width. Browser screenshots are at 100% zoom.

Chrome 159.0.8154.112 opened the final release on loopback with a fresh browser context at every size. Today was captured at 320 × 640, 360 × 780, 390 × 844, 430 × 932, 768 × 1024, 1024 × 768, 1280 × 800 and 1440 × 900. All eight settled captures showed the empty state, Add task and the Forest Glow wallpaper behind the app bar. The bottom bar is visible through 768 px. The side rail is visible at 1024 px and above. The completed runs recorded zero harness issues.

Initial captures at some widths preceded wallpaper rendering. The 390 px and 1440 px diagnostics confirmed HTTP 200 and transfer completion for the Forest Glow asset. The desktop screenshots show the rail, and the automated ARIA snapshots omitted its items. Desktop screen-reader navigation remains unverified by this capture run.

The audit workstation keeps `chrome-today-320.jpg`, `chrome-today-768.jpg` and `chrome-today-1440.jpg` in `docs/ui_ux/phase09/responsive/`. To reproduce these views, use the [Chrome capture runner](../reports/GALLERY.md#reproduction) with `MOMENTUM_AUDIT_SHELL_ONLY=1` and set `MOMENTUM_AUDIT_WIDTH` and `MOMENTUM_AUDIT_HEIGHT` to the desired viewport.

## Today themes and wallpapers

The released app rendered all 60 combinations of 12 palettes and the Light, Dark, Gamified, Calm and Minimal themes at 390 × 844. The sweep used the app's Settings selectors in a disposable Chrome context. All 12 mapped image requests completed with HTTP 200. Each screenshot's sampled wallpaper matched its expected mapped asset more closely than the other palette assets. Midnight Navy retains its existing dark presentation in all five settings. The audit workstation keeps the contact sheet at `docs/ui_ux/phase09/responsive/chrome-today-themes-and-palettes.jpg`.

The 60-combination sweep covers Today. The [matched gallery](../reports/GALLERY.md) covers the secondary routes with Forest Glow, and the [accessibility checks](../accessibility/CHECKS.md) record measured contrast for individual light and dark states.
