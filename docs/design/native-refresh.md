# Native UI refresh

2026-09-07. Design changes to the macOS browser and photo viewer.

## Browser

- Standard toolbar search and a title for the current library scope.
- Native, resizable inspector; hidden by default, with visibility remembered.
- Minimum width 900pt for browsing and 1100pt with the inspector open, so native columns remain readable.
- Photo grid defaults to 180pt thumbnails, with optional filenames in View Options.
- Selection uses an accent outline without dimming other photos or changing their crop.
- Restrained favorite badges; rating and label badges remain visible with filenames hidden.
- Photo filenames and selection/rating state exposed to accessibility.
- Thumbnail size and month grouping persist across launches.
- Filter chips and clear actions; a quiet footer for photo count and thumbnail size.
- Background activity is grouped in a toolbar popover, preserving import cancellation and job detail/retry actions.
- Inspector section typography and actionable, labeled rating buttons.

## Viewer

- Standard macOS window toolbar for back, filename/position, navigation, favorite, information, and photo actions.
- Window traffic-light controls remain available.
- The image has no full-width floating header over it.
- Larger bottom controls for fit/zoom, slideshow, rating, information, and crop.
- Fit is named explicitly; enlarged display scale is shown as a multiplier.
- Bottom/edge controls hide after inactivity and return on pointer movement or photo navigation.
- Neighbor previews are optional and default off for new preferences.

## Validation

- Swift build and the existing 426-test executable suite pass.
- Debug previews use an isolated sample library via the debug-only LUMEN_PREVIEW_DIRECTORY environment setting, also inherited by helpers.
- Inspected light and dark browser rendering, toolbar search, filename toggle, selection, inspector, activity popover, active-filter/empty state, and viewer chrome.
- Checked inspector clipping at narrow widths and adjusted the native window minimum size.
- Verified the release build with the existing 71,074-photo library, including an album grid and photo viewer.
- Release app is built locally in dist/Lumen.app; no public release or version bump.
- Full accessibility certification, macOS 14 runtime QA, and sustained large-library performance profiling remain separate work.
