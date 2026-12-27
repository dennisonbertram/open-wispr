# Design review: native Apple glass

Date: 2026-12-26. Follows `glass-visual-review.md`, which added glass effects to the existing custom layout.

## Finding

The app applied `glassEffect` to hand-built copies of system parts. On macOS 26+ the system parts already
carry Liquid Glass, along with the right shape, focus, hover and inactive-window behavior. The copies did
not match them and needed workarounds.

| # | Before | Why it looked wrong | Now |
|---|---|---|---|
| 1 | Sidebar drawn as a rounded panel in an `HStack` | Could not collapse or resize, and looked different from other apps | `NavigationSplitView` with a sidebar `List` |
| 2 | Title, search, filters and Record button drawn in the content | Two rows of controls that did not scroll under the toolbar | Window toolbar, `.searchable`, a filter menu and one tinted Record button |
| 3 | A card around every summary section, transcript, setting and dictionary term | Everything had the same weight, so nothing stood out | Plain document layout; grouped `Form` for Settings; `Table` for Dictionary |
| 4 | Glass buttons inside cards | Apple reserves glass for controls that float above content | Standard bordered buttons in content; glass in the toolbar, Flow Bar and banner |
| 5 | Dialogs drawn as overlays on a dimmed window | No Esc or Return handling, and not attached to the window | Sheets, with Cancel and default shortcuts |
| 6 | Whole window see-through | Text contrast depended on what was behind the window | Standard window background; the system tints it from the wallpaper |
| 7 | "Permissions OK" always shown, an "Open Settings" button beside granted permissions, long recovery text always visible | Noise when nothing is wrong | Shown only when something needs attention |

## Bugs fixed on the way

- ⌘K pressed from Dictionary or Settings opened Meetings but did not focus search.
- The meeting banner's main button was gray, because the banner's window never becomes active.
- The elapsed time in the meeting list did not tick during a recording.

`MeetingsShellView` and its helper views were unused and are deleted.

## Evidence

Captured from the real window with sample data, on macOS 27.3. Images are in `glass-visual-review/native/`.

Seen working: all three sections in light and dark, transcript, transcript search through ⌘K, empty state,
speaker sheet, menu bar popover, meeting banner, setup window, Add Term form and erase confirmation.

Not seen: macOS 14–15, a live recording, the limited-permission state in the new Settings form, Reduce
Transparency and Increase Contrast.
