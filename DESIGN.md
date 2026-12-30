# MailToPDF design

Quiet menubar utility: drop a mail, get a PDF, nothing else asks for attention. Neutral surfaces, one
accent mark (the drop highlight), no Signal button. Tokens and components come from the DesignKit
package (`~/Developer/apps/design-kit`, pinned in `project.yml`); this file names choices, never values.

## Layout

- **Page frame.** Popover: `ContentView`, minimum 340 x 340 pt, the drop zone card inset by `DKSpacing.block`,
  its content inset by `DKSpacing.screenPadding`. Settings: `SettingsView`, fixed 420 pt wide, native grouped
  `Form`, the about block inset by `DKSpacing.screenPadding`. Notch drop zone: `ShelfContentView`, frame from
  `NotchGeometry`, content inset by `DKSpacing.block` (sides), `DKSpacing.item` below the notch (top) and
  `DKSpacing.dense` (bottom).
- **Named gaps.** `DKSpacing.dense` between the blocks of the popover state (icon, title, subtitle, button),
  `DKSpacing.item` between preview and caption, `DKSpacing.text` between lines of the notch zone and about
  block, `DKSpacing.block` for the popover card margin and the gear menu inset, `DKSpacing.screenPadding` for
  window padding. No view uses a `spaceN` token.
- **Grid.** None; single column.
- **Radii.** `DKRadius.large` for the popover drop zone, `DKRadius.small` for the page preview thumbnail, always
  `.continuous`. The notch zone uses `NotchGeometry.cornerRadius` (see Deviations).
- **Type role map.** Title: state title, app name in about. Body: subtitle, preview caption, about credit.
  Small (strong for the notch headings): notch zone title and folder label. Micro: hints, captions in settings,
  version. Icons use the display role face at a fixed size.
- **First row.** Not applicable: no screen has a top bar.

## Deviations

- **Notch surface is black.** The zone must look like it grows out of the hardware notch, so the notch variant
  fills `.black` and renders its content in the dark scheme; only its open-top outline carries the accent while
  targeted. The black lives in `NotchSurface.swift`, which the guard allowlist exempts. Its corner radius and frame come from `NotchGeometry`, not `DKRadius`, because they follow the
  hardware.
- **Settings keep the native grouped `Form`, `Toggle` and `Link`.** `platform-macos.md` maps switch and settings
  window to the native controls, and `DKSettingsGroup` is for surfaces with no native control. Buttons and the
  filename field are DK styled.
- **State icons stay SF Symbols.** They need `symbolEffect` (pulse, bounce, replace); the kit icon set has no
  matching glyphs and no 54 pt size. They live in `StateIcon.swift`, which the guard allowlist exempts.
- **Dashed drop border.** The dash pattern and 2 pt line are not tokens; it signals a drop target.
- **Gear menu is a native `Menu` with a plain button style.** The borderless menu style draws the kit gear at the
  asset's native 24 pt.
- **Page preview has a hairline instead of a shadow** (no macOS shadow token).

## DesignKit adoption

Pinned at 0.30.0 (first adoption at 0.19.0, so every release up to it was checked; 0.20.0 to 0.28.0 checked on 2026-12-15;
0.29.0 and 0.30.0 on 2026-12-30).

- 0.30.0 guard with R9 to R12: adopted (`scripts/guard.sh`, run by `scripts/verify-local.sh`); gear menu uses
  `DKIcon`. `DKKicker`, `DKSegmentedControl`, `DKToastItem` changes: not applicable, none used.
- 0.29.0 watchOS, `dkFieldTypography`: not applicable, macOS only and the only field is styled by `dkField`.
- 0.28.0 `surfacePanelCard`, `fontWeightBody`, light-mode surface change: not adopted, no `DKAppPanel` and no
  cards; `textTertiary` stays above 4.5:1 on the changed light surface. The app uses no `surfaceMuted` itself.
- 0.27.0 `DKCalendarField`, `DKCalendarRangeField`, `DKTimeField`: not applicable, no date or time input.
- 0.26.0 `.dkZoomSource`, `.dkZoomDestination`, `.dkSelectionIndicator`: not applicable, no card-to-detail push
  (the zoom is a no-op on macOS anyway) and no custom navigation items.
- 0.24.0 to 0.25.2 `DKAppShell`, `DKShellPalette`: not adopted, a menubar app with a popover, settings window and
  drop panel has no main window with a sidebar; a larger migration is not planned.
- 0.20.0 to 0.23.1 `.dkCheckbox`, `DKSlider`, `DKMetricTileGroup`, `.dkRowShare`, `.dkDestructive`, `.dkIcon`:
  not applicable, no checkboxes, sliders, tiles, share rows or icon-only buttons. Token renames: the drop highlight
  moved from `accentTextOnDark` to `textAccentDisplay`.
- 0.19.0 vertical `TextField` with `dkSubmitOnReturn`: not applicable, the only field (filename template) is a
  fixed-form, single-line field with no submit action.
- 0.18.x hyphenation, `DKBalancedHeading` joints: not applicable, no wrapping German headings; `Text.dk(_:)`
  roles are used for text.
- 0.18.1 taller iOS segmented control: not applicable, macOS only and no segmented control.
- 0.17.1 `DKChipRow` margin: not applicable, no chip rows.
- 0.17.0: `dkTextSelectionTint` not needed, the filename field uses `dkField` which tints the selection;
  `DKChipRow`, `dkSheet`, `dkFormBehavior`, `dkCopyable`, `dkNumericTransition`: not applicable (no chips, sheets,
  codes or counters).
- 0.16.0 `DKRadius` and `DKSpacing`, DK buttons instead of own overrides, continuous corners: adopted.
- 0.15.0 `DKLayout`, `DKBalancedHeading`: not applicable, fixed-size popover and settings window, no page
  breakpoints.
- 0.13.0 `DKSpacing` and the `Layout` section: adopted (this file).
- 0.12.2 `DKSegmentedControl` fill: not applicable, no segmented control.
- 0.12.1 keyboard-only focus ring: adopted through the DK button styles and `dkField` (no own ring).
- 0.12.0 toast host: not applicable, results show on the status item icon and via notifications.
- 0.11.x skeletons, segmented, motion: motion adopted (`dkAnimation(.content)`, Reduce Motion keeps opacity);
  skeletons and segmented not applicable.
- 0.8.x `DKLaunchReveal` (iOS only), `DKLoadingMark`: not applicable, menubar app without launch screen.
- 0.6.0 / 0.7.0 token renames: not applicable, no earlier pin.
- 0.5.x icon alignment, `DKKicker`, `DKStepper`, `DKAvatar`: not applicable, none used.
- 0.3.0 Signal button, `DKEmphasis`, `DKAccentIcon`: not adopted, no Signal call to action (the neutral
  `dkPrimary` is the action), accent stays the drop highlight only.
