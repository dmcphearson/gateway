# Gateway brand

The icon is a cloud drawn in outline with a keyhole in it. The keyhole's foot comes out through the bottom of the cloud, and the outline stops either side of it with rounded ends, so the keyhole is the way in. The logo pairs it with "Gateway" in Outfit SemiBold, with "CLOUD CREDENTIALS" spaced out beneath in Outfit Medium, both outlined. Outfit is the typeface for every app logo.

| Colour | Hex | Use |
|---|---|---|
| Navy | `#122440` | Bottom of the icon tile, dark backgrounds, the cloud and text on light |
| Harbour blue | `#24456E` | Top of the icon tile |
| Cream | `#F3EEE2` | The cloud and text on dark, light backgrounds |
| Brass | `#E8B34B` | The keyhole and the subtitle on dark |
| Deep brass | `#B07A14` | The keyhole and the subtitle on light |

- `svg/`: the icon (square) and a rounded preview, for press and social posts. `gateway-mark-on-dark` and `-on-light` are the cloud and keyhole alone. A lockup is the icon and the name set together as one image, the same size as the duoTemp and Agent Roost lockups so they line up as cards. Lockups come two ways: `gateway-lockup-dark` and `-light` sit on a navy or cream panel, ready to use as they are; `-on-dark` and `-on-light` are transparent, for placing on your own background. `gateway-logo-on-dark` and `-on-light` are the mark without its tile beside the name, as in the repository README. `gateway-wordmark-on-dark` and `-on-light` are the name and subtitle alone, for places that already show the icon. Text is outlined, so no font is needed.
- `png/`: the icon at 1024 px, the rounded preview at 512 px, and each lockup and logo at twice its SVG size.
- The app icon is `AppIcon.appiconset` in the asset catalogue: the tile on Apple's 1024 px grid with its drop shadow, at every size macOS asks for.
- `AppIcon.appiconset/aws-cli-gateway-app-icon.icon` is the same icon as an Icon Composer file, with the tile and the mark as separate layers. The build uses the PNG set, not this file; open it in Icon Composer to try glass and tinting.
- The menu bar image is `MenuBarIcon.imageset`: the mark in one colour on a 24 pt canvas. The app loads it as a template, so macOS tints it for light and dark menu bars.

Regenerate the SVGs with `python3 Brand/build_brand.py` (needs fontTools; Outfit is in `fonts/`, SIL OFL), and the PNGs, the app icon set, the menu bar image and the Icon Composer file too with `--png` (renders with headless Google Chrome and scales with `sips`).

These files are © David McPhearson, all rights reserved, and are not covered by the repository's GPL-3.0 license. The Outfit font keeps its own SIL Open Font License.
