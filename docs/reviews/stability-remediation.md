# Stability remediation

Baseline: 2026-09-07 audit, after native UI refresh. Implementation completed; local verification results below.

- [x] Safe deletion service and persistent recovery records
- [x] Commit-first metadata writes, explicit database health, automatic backup and restore
- [x] Conflict-aware field-level history reversal and accurate undo availability
- [x] Shared Photos/file collections and permission recovery
- [x] Cancellable isolated image loading, errors/retry, actual-pixel zoom
- [x] Persistent job totals and complete retry tracking; truthful update checks
- [x] Keyboard/accessible photo, rating, and label controls
- [x] Persistent review progress and resume
- [x] Import time and capture-time semantics
- [x] Background file operations and coordinated, bounded thumbnail cache
- [x] One safe release path, PR CI, packaged-app verification
- [x] Shared action menus, service boundaries, current README/TODO

## Local verification

- macOS 26.4.1: `swift build` and `./Scripts/test.sh` pass (459 tests; baseline 426).
- Added regression coverage for commit-first writes, conflicting undo, damaged DB/backup recovery, durable deletion records, destination identity/collision checks, cancellation/timeouts, complete retry membership, job interruption, import/capture dates, review persistence, cache epochs/budgets, and source snapshot observation.
- Synthetic 100,000-photo capture-date sort: approximately 80–90 ms in the local debug test. This measures value-model sorting, not disk import or UI frame rate.
- Local release bundle built; `Scripts/verify_app.sh` verifies all four executables, resources, signatures, and an actual image-helper decode.
- UI checked before a window-capture failure: corrupt-photo error/retry controls, accessibility Open Photo action, keyboard paging to a valid photo, and original-resolution zoom.
- UI testing found stale sidebar counts after a cached read and auto-hide while reading a menu. Both were corrected and covered by actual-model observation / shared-policy regression tests.

## Limits of verification

- Later UI capture attempts returned `cgWindowNotFound`, including after resetting the UI session and reopening isolated QA apps. The QA process was sampled and was idle, with no crash report; the capture failure was not treated as proof that the UI passed.
- Restarted Recently Deleted and Settings recovery flows still need final click-through verification when a usable app window is available. Backend restart/restore behavior is covered by isolated-file/database tests.
- Live NAS disconnect/reconnect, iCloud-only PhotoKit downloads, macOS 14 hardware, and full VoiceOver speech testing were not performed.
- No public release, notarization submission, GitHub push, or Homebrew publication was performed.

## Behavioral changes

- All file deletion now stages into Lumen Trash on the same volume. There is no permanent-delete fallback and no automatic expiration/purge. Files from prior versions remain in their original recovery locations.
- Restore never overwrites a replacement file. File identities and write-ahead records protect interrupted operations; metadata recovery can be retried after storage is repaired.
- Legacy history without safe field-level payloads is intentionally not reversible. New changes preserve unrelated later metadata and report conflicts.
- Existing photos without recorded import dates are not falsely marked as imported today. Capture-date fallback is explicitly labeled.
- The thumbnail cleanup target is applied after a warming pass or on demand; it is not a per-write hard quota. Oldest generated previews are removed first; originals remain untouched.
- PhotoKit access is read-only, and file-only menu actions are identified explicitly. UI text is consistently English; existing localized toasts remain supported.

