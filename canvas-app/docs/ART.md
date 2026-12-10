# Award artwork

The awards use the same shapes and visual weight as the app’s list and settings icons.
Each medal uses a tinted disc with a thin outline and a centered high-contrast mark.
Tabs, buttons and rows continue to use SF Symbols in the Apple apps.

## Award files

- Editable SVG sources use a 128 × 128 viewBox. Every disc is centered at (64, 64) and fills about 90% of the canvas.
- 1024 × 1024 transparent PNG exports sit beside the SVGs.
- No words on the badge. Numbers are fine where listed.
- Must read at 76 pt and at 150 pt, in light and dark mode. Locked badges are shown greyed out
  automatically, so only make the earned (full colour) version.

Edit the SVGs in `art/`, then run `swift scripts/build-award-art.swift` on macOS to refresh the PNG exports and the SVG copies in `ios/CanvasApp/Assets.xcassets`. The web app reads the SVGs directly from `art/`.

| File | Subject | Colour |
|---|---|---|
| `award-first-task.svg` | a bold checkmark | green |
| `award-streak-7.svg` | a flame and “7” | orange |
| `award-streak-30.svg` | a flame and “30” | deep red-orange |
| `award-streak-100.svg` | a flame with laurel marks and “100” | amber |
| `award-perfect-week.svg` | seven small stars in a ring around one large star | yellow gold |
| `award-ahead.svg` | a calendar page with a checkmark and a small forward arrow | mint |
| `award-early-bird.svg` | a sunrise over a horizon line | warm orange |
| `award-focus-10.svg` | a stopwatch showing “10” | cyan |
| `award-focus-50.svg` | a stopwatch with a brain and “50” | deep blue |
| `award-tasks-100.svg` | a checklist and “100” | indigo |

## App icon variants (optional)

The current icon is `ios/CanvasApp/Assets.xcassets/AppIcon.appiconset/icon.png` (light) and `icon-dark.png`.

| File | Size | What |
|---|---|---|
| `icon-tinted.png` | 1024 × 1024 | Greyscale version of the icon on black, for iOS "tinted" home screens |
| `icon-mac.png` | 1024 × 1024 | Same artwork inside a rounded square with ~10% transparent margin (macOS style) |

## Theme app icons (optional)

One 1024 × 1024 PNG per theme you want, same artwork recoloured:
`icon-indigo.png`, `icon-purple.png`, `icon-pink.png`, `icon-orange.png`, `icon-green.png`, `icon-graphite.png`.
Pick 3–4 at most; each one adds to the app size.
