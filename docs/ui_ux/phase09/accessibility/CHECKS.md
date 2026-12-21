# Accessibility verification scope

The relevant WCAG 2.2 AA criteria include 1.4.1 Use of Color, 1.4.3 Contrast (Minimum), 1.4.4 Resize Text, 1.4.10 Reflow, 1.4.11 Non-text Contrast, 2.1.1 Keyboard, 2.4.7 Focus Visible, 2.5.8 Target Size (Minimum), 3.3.1 Error Identification, 4.1.2 Name, Role, Value and 4.1.3 Status Messages. Normal text generally requires 4.5:1, large text 3:1 and essential control graphics 3:1. Flutter's accessibility tests can also check labels and platform tap-target guidance. [WCAG 2.2](https://www.w3.org/TR/2023/REC-WCAG22-20231005/) · [Contrast guidance](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum) · [Target size guidance](https://www.w3.org/WAI/WCAG22/Understanding/target-size-minimum) · [Flutter accessibility testing](https://docs.flutter.dev/ui/accessibility/accessibility-testing)

| Check | Evidence and limit |
| --- | --- |
| Names, roles and status | Release Chrome captures include the semantics tree for each route. Widget tests check typed and microphone action labels, calendar-day task counts, chart detail interaction and invalid Settings input. |
| Large text and reflow | Settings is exercised at 100%, 130%, 150% and 200% across eight widths. Targeted compact checks exercise task search, Progress and Streak, Goal and Instruction cards, Journey, and Magic Todo preview. See the scope per screen in [responsive coverage](../responsive/MATRIX.md). |
| Contrast | Forest Glow pixel samples cover the Settings accent-palette label, the Instructions pending status and the Add instruction button. Palette tests also check configured text and surface pairs across all theme modes. See the measured samples below. |
| Color-independent states | Period bubbles retain their original geometry and supplement color with fill, outline, selected/current treatments and accessible labels. |
| Keyboard | The browser route probe uses real input and accessibility controls. The token form tests verify keyboard submission and recovery after a blank input. |
| Assistive technology and motion | Complete TalkBack, Narrator and Chrome screen-reader audits, end-to-end keyboard focus order, minimum target-size sweep and OS reduced-motion validation remain open. Existing platform motion settings still apply to the app. |

## Measured contrast

System.Drawing sampled the 780 × 1688 Forest Glow PNGs `00-settings-01.png` and `08-instructions-02.png`. The table reports foreground and adjacent background RGB pixels and their sRGB relative-luminance ratio, rounded to two decimals. The samples use fully colored glyph interiors.

| Text | Baseline light | Candidate light | Baseline dark | Candidate dark |
| --- | --- | --- | --- | --- |
| Settings, Accent palette label | `#4B5D4C` / `#CCD2AE` · 4.51:1 | `#4B5D4C` / `#FFFFFF` · 7.07:1 | `#AEB9A6` / `#32371A` · 6.06:1 | `#AEB9A6` / `#1E3A2E` · 6.05:1 |
| Instructions, Pending status on Daily Wellbeing Checklist | `#9E9E9E` / `#F2F2F2` · 2.39:1 | `#17251C` / `#F2F2F2` · 14.23:1 | `#9E9E9E` / `#2D443A` · 3.92:1 | `#C7C8B8` / `#2D443A` · 6.19:1 |
| Instructions, Add instruction button label | `#FFFFFF` / `#3E5A3F` · 7.67:1 | `#FFFFFF` / `#3E5A3F` · 7.67:1 | `#000000` / `#9EAC9F` · 8.86:1 | `#000000` / `#9EAC9F` · 8.86:1 |

The sampled Pending status was below 4.5:1 in both baseline themes and above it in both candidate themes. The new Settings card increased the sampled light-mode ratio and gave the label a uniform backing in both modes. The dark-mode Settings sample stayed near 6:1.

Coordinates are zero-based `(x, y)` from the top-left pixel. Each pair lists foreground first. The source directories are under `.dart_tool/phase09/`.

| Text | Baseline pixel pair | Candidate pixel pair |
| --- | --- | --- |
| Accent palette | `(79, 449)` / `(79, 447)` | `(111, 489)` / `(111, 487)` |
| Pending status | `(612, 1370)` / `(611, 1368)` | `(518, 1357)` / `(517, 1355)` |
| Add instruction | `(531, 1590)` / `(522, 1588)` | `(531, 1590)` / `(522, 1588)` |

The baseline sources are `capture-before/forestGlow/light` and `capture-dark-baseline/forestGlow/dark`. The candidate sources are `capture-after/forestGlow/light` and `capture-after/forestGlow/dark`. These point samples cover the listed text in the captured states. Other wallpaper regions, palette combinations and interaction states still need rendered contrast measurements.

The appearance tests assert at least 4.5:1 for primary text against configured surface and background colors for each palette and theme mode. They also check muted text against default surfaces, wallpaper asset mapping and persistence of a selected palette and text size across theme and app restarts. The palette tests cover the selectable palette list, legacy preference migration and light and dark style resolution. These assertions use configured colors and asset mappings. [Appearance tests](../../../../test/appearance_preferences_test.dart#L15) · [Palette tests](../../../../test/dashboard_palette_test.dart#L20)
