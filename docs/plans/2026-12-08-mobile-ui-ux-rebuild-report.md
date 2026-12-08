# Mobile UI and UX rebuild execution and verification report

2026-12-08 · Windows · Flutter 3.50.1 and Dart 3.14.0

The rebuild was implemented directly on `main` in Phase 0 through Phase 7 order. The working tree already held the planning entry in the handoff and the untracked implementation plan. Both were preserved. Startup loaded the full handoff from disk. The terminal truncated the historical output, so the current entries, project rules, and file map were also read separately. All phase paths were inspected before the first source edit.

Source changes are confined to mobile presentation, presentation state, localization, routes, tests, and the two handoff deliverables. The Python backend, OpenAPI contract, SQLite schema v24, data repositories, API layer, dependency manifests, Android project, and real media/workspace directories were untouched. The work used Flutter tests with in-memory databases, synthetic images and fake platform/server seams. No APK, real phone, or live PC server was used.

## Before and after

| Screen or surface | Before | After |
| --- | --- | --- |
| Local view state and background work | Frequently revisited SQLite streams used auto-disposal. A blocking dialog owned Magic Organize progress. | Warm root streams retain their snapshots. Person records have a 30-second retention window. Static skeletons cover first loads. Scan, Studio jobs, face/body upgrades and Magic Organize feed the same activity state. Magic Organize keeps browsing available and still offers Undo. |
| Shell and Control Center | Gallery and Explore labels, a Settings gear, and a pill linking to the full Activity screen. | Photos, People, Search, and Studio. People carries an actionable review badge. The PC badge and activity pill open a scrollable sheet with active and recent work, pause/resume controls, scan, Magic Organize, history, and Settings. The existing direct Settings shortcut remains reachable. |
| Photos and Albums | The Photos/Folders branch mounted only the selected view. Filters were inert labels on the grid. | An indexed stack retains both scroll surfaces. Individual filter chips remove their own filter. The scan invite can be dismissed. Local grids keep existing pages visible while replacements load. Native and database cold loads use tonal placeholders. |
| Viewer and Inspector | A mixed list of overlays and file actions, with separate Links and Activities & Marks headings. | Four-button glass dock, grouped overflow with direct anime-box drawing and system-player entries, and a tonal inspector with detection statuses and People, Links & Marks, AI, and File sections. The legacy overlay and native-player keys remain available. |
| People | Bulk tools, Focus settings and category controls competed for header space. Small identities were mixed into the portrait list when revealed. | Three identity segments, a filter and sort sheet with Focus and All identities, a single Review/Magic Organize strip, portrait-led tiles, and a collapsible Other & Background grid after the main results. |
| Person Detail and Review | Detail nested identity tabs under three main tabs, with a row of separate action buttons. Review had a separate hub for detailed queues. | Two flat tabs, an identity hero with media counts, three actions, inline media filters, and grouped suggestions, identity tools, models and folder actions. Quick Review opens queues directly, with the full and hub routes preserved. Advanced Review preference continues to select detailed Review when enabled. |
| Search | Explore displayed mostly icon cards and one generic crop. | Live people, character, saved pose/outfit, object and named-action search. Built-in pose, group, and lineup previews use library crops and available counts. Color chips and pose/lineup cards open filtered collections. An unscanned library gets a single scan entry point. |
| Studio and model training | Creation and Library were top-level modes. Video models were reached through Reface. | A two-by-two creation grid, inline Results, Models, and Datasets, and a chooser for face, full-body and video training. Photo and video models appear together. The full results vault remains available for the complete list, filtering, and bulk actions. |
| Reface | A working three-step flow presented many knobs together, with quality in a dropdown and video preview inside the scrolling form. | Target, source face and render steps keep the existing source/target controls. Smart Auto selects supported saved models and still offers a manual choice. Per-preset timing is visible on the quality cards. Pro Settings contains technical options, with preview and start in the sticky footer. |
| Photo Edit and Restyle | The editor exposed Remove and Replace. Restyle was a separate entry. | Remove, Replace, and Restyle share the editor entry. Restyle receives the resolved library media or the current picked bytes. The editor can pick its first photo and keeps task progress inline. |
| Settings and connection | The Settings hub split related controls across six groups. Library Settings contained scan, folders, upgrade, repair, and diagnostics logic in one file. | Five hub sections and four independently owned library-settings widgets. PC settings expose both accuracy upgrades together with plain-language labels. Scan, smart folders, and maintenance have focused entries, and legacy library/source links still work. |

## Files by phase

Paths in this section are relative to `mobile/` unless explicitly listed under `docs/`. English localization changes in all eight phases affected `lib/l10n/app_en.arb`, `lib/l10n/app_localizations.dart`, and `lib/l10n/app_localizations_en.dart`. The two Dart localization files were generated with `flutter gen-l10n`.

| Phase | Created | Modified |
| --- | --- | --- |
| 0 · State and activity | `lib/ui/feedback/tonal_skeleton.dart`, `test/ui/zero_spinner_activity_test.dart` | `lib/library_providers.dart`, `lib/providers.dart`, `lib/ui/activity/activity_state_provider.dart`, `lib/ui/activity/activity_pill.dart`, `lib/features/people/people_screen.dart`, `lib/features/review/magic_organize_flow.dart`, `test/ui/activity_pill_test.dart` |
| 1 · Theme, shell and Control Center | `lib/ui/chrome/control_center_sheet.dart`, `lib/ui/chrome/status_badge_button.dart`, `lib/ui/activity/activity_presentation.dart`, `test/ui/control_center_sheet_test.dart` | `lib/core/theme.dart`, `lib/ui/scaffolds/tab_root_scaffold.dart`, `lib/ui/activity/activity_pill.dart`, `lib/ui/activity/activity_pill_host.dart`, `lib/features/shell/app_shell.dart`, `test/features/shell_test.dart`, `test/ui/zero_spinner_activity_test.dart`, `test/widget_test.dart` |
| 2 · Photos and viewer | | `lib/features/library/library_screen.dart`, `lib/features/library/media_grid.dart`, `lib/features/library/native_gallery.dart`, `lib/features/library/scan_invite_strip.dart`, `lib/features/media/media_chrome.dart`, `lib/features/inspector/media_inspector.dart`, `test/widget_test.dart` |
| 3 · People, profile and Review | | `lib/features/people/people_screen.dart`, `lib/features/people/person_detail_screen.dart`, `lib/features/people/action_sheet.dart`, `lib/features/people/face_grid.dart`, `lib/features/review/quick_review_screen.dart`, `lib/features/review/review_hub_screen.dart`, `test/features/characters_test.dart`, `test/features/gallery_first_preview_test.dart`, `test/features/identity_set_editor_test.dart`, `test/features/people_actions_test.dart`, `test/features/people_focus_mode_test.dart`, `test/features/people_test.dart`, `test/features/purity_split_screen_test.dart`, `test/features/quick_review_test.dart`, `test/features/smart_collect_screen_test.dart` |
| 4 · Search | | `lib/features/explore/explore_screen.dart`, `lib/features/explore/explore_collection_screen.dart`, `lib/features/bodies/bodies_screen.dart`, `lib/core/router.dart`, `test/support/fakes.dart`, `test/widget_test.dart` |
| 5 · Studio, Reface and Photo Edit | | `lib/features/studio/studio_screen.dart`, `lib/features/reface/reface_screen.dart`, `lib/features/photo_edit/photo_edit_screen.dart`, `lib/features/restyle/restyle_screen.dart`, `lib/core/router.dart`, `test/features/reface_all_faces_test.dart`, `test/features/reface_v2_photo_lora_test.dart`, `test/features/reface_v2_video_test.dart`, `test/features/studio_test.dart` |
| 6 · Settings | `lib/features/settings/sections/ai_upgrades_section.dart`, `lib/features/settings/sections/albums_and_scan_section.dart`, `lib/features/settings/sections/maintenance_section.dart`, `lib/features/settings/sections/smart_folders_section.dart` | `lib/features/settings/settings_screen.dart`, `lib/features/settings/library_settings_screen.dart`, `lib/features/settings/connection_screen.dart`, `lib/ui/settings/setting_group.dart`, `lib/core/router.dart`, `test/features/scan_and_settings_test.dart` |
| 7 · Audit and handoff | `test/ui/mobile_narrow_layout_test.dart`, `docs/plans/2026-12-08-mobile-ui-ux-rebuild-report.md` | `lib/core/router.dart`, `lib/features/bodies/bodies_screen.dart`, `lib/features/explore/explore_collection_screen.dart`, `lib/features/explore/explore_screen.dart`, `lib/features/inspector/media_inspector.dart`, `lib/features/media/media_chrome.dart`, `lib/features/media/media_viewer_screen.dart`, `lib/features/people/face_grid.dart`, `lib/features/people/people_screen.dart`, `lib/features/people/person_detail_screen.dart`, `lib/features/reface/dfm_train_screen.dart`, `lib/features/review/review_screen.dart`, `lib/features/studio/studio_screen.dart`, `lib/ui/feedback/tonal_skeleton.dart`, `lib/ui/pickers/media_picker.dart`, `test/features/characters_test.dart`, `test/features/dfm_train_screen_test.dart`, `test/features/identity_set_editor_test.dart`, `test/features/inspector/media_inspector_test.dart`, `test/features/library_test.dart`, `test/features/people_focus_mode_test.dart`, `test/features/quick_review_test.dart`, `docs/ANTIGRAVITY_HANDOFF.md` |

## Tests added and expectations updated

### New tests

- `test/ui/zero_spinner_activity_test.dart` adds three cases covering simultaneous scan, Magic Organize, face/body upgrades and readable job labels, continued interaction and Undo during Magic Organize, and settling every skeleton preset.
- `test/ui/control_center_sheet_test.dart` adds Ready, Busy and Offline cases for badge color, the live task row, and navigation to Settings and history.
- `test/ui/mobile_narrow_layout_test.dart` adds one regression per requested surface at 320×568 and 1.3× text. People exercises selection, Person Detail exercises both tabs and Faces, Studio exercises training and inline models, Search opens a person result, and Control Center scrolls through concurrent tasks to history.

### Existing tests and fixture

| File | Changed expectations or interactions |
| --- | --- |
| `test/ui/activity_pill_test.dart` | Job text asserts “Reface · Photo 75%” for the existing job type. The percentage and progress-bar assertions remain. |
| `test/features/shell_test.dart` | Destination labels assert Photos and Search while retaining People and Studio. |
| `test/widget_test.dart` | Both shell tests use Photos, and the tab-switch test opens Search and checks the unscanned-library state. |
| `test/features/characters_test.dart` | Rescan tests open the profile’s More sheet before using the preserved rescan key. The queued-rescan test checks the profile remains open after the sheet dismisses. The all-identities test opens Filters before choosing All people and characters. |
| `test/features/gallery_first_preview_test.dart` | Captures the combined Identity & models tab in place of the standalone Models tab. |
| `test/features/identity_set_editor_test.dart` | Opens Identity & models, reveals and expands Saved identities, then uses the same edit action. Existing assertions verify retained ID and updated name and faces. This also caught a stored scroll-offset collision in the skeleton. |
| `test/features/people_actions_test.dart` | The face hiding and Undo interaction enters the Faces filter under Media. |
| `test/features/people_focus_mode_test.dart` | Opens Filters to change Focus and reveals Other & background below the main grid. Updated text asserts the same count, while separate assertions check the expanded and collapsed data. |
| `test/features/people_test.dart` | Profile smoke asserts one flat tab bar and visible Media filters. Suggestions are opened through Identity & models. The face-selection helper uses Faces when a profile is open and continues to work on the standalone Unsorted route. |
| `test/features/purity_split_screen_test.dart` | Opens the purity control from Identity & models. |
| `test/features/quick_review_test.dart` | The People entry asserts “Review (3)” and the same count and destination. Two face corrections enter Faces under Media. The viewer correction expands the Inspector before tapping the same correction key. |
| `test/features/smart_collect_screen_test.dart` | Finds Move to folder in More. The unnamed-person prompt and move assertions remain. |
| `test/features/inspector/media_inspector_test.dart` | Checks the new People in this file, Links & marks and File details headings. Existing keys still verify correction, marks, AI actions and file controls. |
| `test/features/library_test.dart` | The viewer test uses the Inspector’s renamed People in this file section. |
| `test/features/reface_all_faces_test.dart` | Selecting Fast or Most detail uses the corresponding preset key. All submit and target-signature assertions remain. |
| `test/features/reface_v2_photo_lora_test.dart` | Verifies Smart Auto selects the owned model, Pro Settings starts collapsed, and the LoRA knobs are present after expansion. Existing queued-job and blob assertions remain. |
| `test/features/reface_v2_video_test.dart` | Opens Pro Settings to see color matching and verifies Smart Auto chooses the owned video model. The pipeline, model blob, and job parameter assertions remain. |
| `test/features/studio_test.dart` | Opens Pro Settings for technical options, taps the Fast preset card, and scopes the time estimate to the Balanced card because estimates are shown for each preset. |
| `test/features/dfm_train_screen_test.dart` | Asserts the plain-language enhanced matching label and opens Pro Settings to switch training architecture. Training inputs and output job assertions remain. |
| `test/features/scan_and_settings_test.dart` | Scopes scan preparation text to the progress card because Activity also displays it. Face upgrade expects the plain-language title and card-scoped Ready label. Backfill is still verified through the SQLite embedding rows and API batch. |
| `test/support/fakes.dart` | Replaced a malformed one-pixel PNG whose IDAT length, CRC, and RGBA payload were invalid with a valid one-pixel RGBA PNG. The existing Actions test now decodes its input deterministically. |

## Verification commands and outcomes

All Flutter commands were run from `D:\AndroidScan\gallary\mobile`. `flutter gen-l10n` succeeded after English localization edits, including the final audit. The exact phase commands and final results follow. Flutter's analyzer returned exit 1 when it emitted informational deprecations for the repository's existing Material imports under Flutter 3.50.1.

### Phase 0 · State and activity

Analyzer reported **0 errors, 0 warnings, 5 infos**. Tests reported **18 passed, 0 failed, 0 skipped**.

```powershell
flutter analyze --no-pub lib/library_providers.dart lib/providers.dart lib/ui/activity/ lib/ui/feedback/ lib/features/review/magic_organize_flow.dart test/ui/zero_spinner_activity_test.dart
flutter test --no-pub test/ui/zero_spinner_activity_test.dart test/ui/activity_pill_test.dart test/domain/magic_organize_test.dart test/features/shell_test.dart
```

### Phase 1 · Shell and Control Center

Analyzer reported **0 errors, 0 warnings, 6 infos**. Tests reported **15 passed, 0 failed, 0 skipped**.

```powershell
flutter analyze --no-pub lib/core/theme.dart lib/ui/chrome/ lib/ui/scaffolds/tab_root_scaffold.dart lib/features/shell/app_shell.dart test/ui/control_center_sheet_test.dart
flutter test --no-pub test/ui/control_center_sheet_test.dart test/features/shell_test.dart test/features/settings_hub_test.dart test/ui/activity_pill_test.dart
```

### Phase 2 · Photos and viewer

Analyzer reported **0 errors, 0 warnings, 6 infos**. Tests reported **21 passed, 0 failed, 0 skipped**.

```powershell
flutter analyze --no-pub lib/features/library/ lib/features/media/media_chrome.dart lib/features/inspector/media_inspector.dart
flutter test --no-pub test/features/library_test.dart test/features/scan_invite_strip_test.dart test/features/native_gallery_instant_test.dart test/features/viewer_gestures_test.dart test/features/media_screen_native_player_test.dart test/features/inspector/media_inspector_test.dart test/features/inspector/media_inspector_master_test.dart
```

### Phase 3 · People, profile and Review

Analyzer reported **0 errors, 0 warnings, 4 infos**. Tests reported **76 passed, 0 failed, 1 skipped**.

```powershell
flutter analyze --no-pub lib/features/people/people_screen.dart lib/features/people/person_detail_screen.dart lib/features/review/review_hub_screen.dart lib/features/review/quick_review_screen.dart
flutter test --no-pub test/features/people_test.dart test/features/people_simplified_ux_test.dart test/features/people_focus_mode_test.dart test/features/characters_test.dart test/features/person_media_action_sheet_test.dart test/features/quick_review_test.dart test/features/review_test.dart test/features/smart_collect_screen_test.dart
```

### Phase 4 · Search

Analyzer reported **0 errors, 0 warnings, 1 infos**. Tests reported **15 passed, 0 failed, 0 skipped**.

```powershell
flutter analyze --no-pub lib/features/explore/explore_screen.dart
flutter test --no-pub test/features/bodies_screen_test.dart test/features/actions_screen_test.dart test/features/marks_ui_test.dart
```

### Phase 5 · Studio

Analyzer reported **0 errors, 0 warnings, 3 infos**. Tests reported **45 passed, 0 failed, 0 skipped**.

```powershell
flutter analyze --no-pub lib/features/studio/studio_screen.dart lib/features/reface/reface_screen.dart lib/features/photo_edit/photo_edit_screen.dart
flutter test --no-pub test/features/studio_test.dart test/features/results_screen_test.dart test/features/reface_v2_photo_lora_test.dart test/features/reface_v2_video_test.dart test/features/reface_all_faces_test.dart test/features/reface_direct_identity_test.dart test/features/dfm_train_screen_test.dart test/features/photo_edit_screen_test.dart test/features/photo_edit_navigation_test.dart
```

### Phase 6 · Settings

Analyzer reported **0 errors, 0 warnings, 11 infos**. Tests reported **48 passed, 0 failed, 0 skipped**.

```powershell
flutter analyze --no-pub lib/features/settings/
flutter test --no-pub test/features/settings_hub_test.dart test/features/scan_and_settings_test.dart test/features/connection_screen_test.dart test/features/storage_screen_test.dart test/features/background_test.dart test/features/settings/auto_organize_settings_test.dart
```

### Phase 7 · Final regression

Analyzer reported **0 errors, 0 warnings, 90 infos**. Tests reported **276 passed, 0 failed, 1 skipped**.

```powershell
flutter analyze --no-pub lib/core/theme.dart lib/library_providers.dart lib/providers.dart lib/ui/ lib/features/shell/ lib/features/library/ lib/features/media/media_chrome.dart lib/features/inspector/media_inspector.dart lib/features/people/people_screen.dart lib/features/people/person_detail_screen.dart lib/features/review/ lib/features/explore/explore_screen.dart lib/features/studio/studio_screen.dart lib/features/reface/reface_screen.dart lib/features/photo_edit/photo_edit_screen.dart lib/features/settings/
flutter test --no-pub test/core/router_test.dart test/ui/ test/features/shell_test.dart test/features/library_test.dart test/features/scan_invite_strip_test.dart test/features/native_gallery_instant_test.dart test/features/viewer_gestures_test.dart test/features/media_screen_native_player_test.dart test/features/inspector/ test/features/people_test.dart test/features/people_simplified_ux_test.dart test/features/people_focus_mode_test.dart test/features/characters_test.dart test/features/person_media_action_sheet_test.dart test/features/quick_review_test.dart test/features/review_test.dart test/features/smart_collect_screen_test.dart test/features/bodies_screen_test.dart test/features/actions_screen_test.dart test/features/marks_ui_test.dart test/features/studio_test.dart test/features/results_screen_test.dart test/features/reface_v2_photo_lora_test.dart test/features/reface_v2_video_test.dart test/features/reface_all_faces_test.dart test/features/reface_direct_identity_test.dart test/features/dfm_train_screen_test.dart test/features/photo_edit_screen_test.dart test/features/photo_edit_navigation_test.dart test/features/settings_hub_test.dart test/features/scan_and_settings_test.dart test/features/connection_screen_test.dart test/features/storage_screen_test.dart test/features/background_test.dart test/features/redesign_ux_test.dart test/features/redesign_screens_test.dart test/domain/magic_organize_test.dart
```

### Supplementary verification

- Narrow-layout suite reported **5 passed, 0 failed**.
- The narrow-layout and saved-identity retest reported **6 passed, 0 failed** following the scroll-state fix.
- The focused final-audit test batch reported **43 passed, 0 failed, 1 skipped**.
- The additional edited-test suite reported **12 passed, 0 failed**.
- Analysis of all touched Dart files reported **0 errors, 0 warnings, 67 Flutter Material deprecation infos**.
- The synthetic Studio preview was visually checked for spacing and row alignment. It uses the Flutter widget-test font.

```powershell
flutter gen-l10n
flutter test --no-pub test/ui/mobile_narrow_layout_test.dart
flutter test --no-pub test/features/identity_set_editor_test.dart test/ui/mobile_narrow_layout_test.dart
flutter test --no-pub test/ui/mobile_narrow_layout_test.dart test/features/people_test.dart test/features/people_simplified_ux_test.dart test/features/people_focus_mode_test.dart test/features/characters_test.dart test/features/library_test.dart test/features/inspector/media_inspector_test.dart test/features/dfm_train_screen_test.dart
flutter test --no-pub test/widget_test.dart test/features/gallery_first_preview_test.dart test/features/identity_set_editor_test.dart test/features/people_actions_test.dart test/features/purity_split_screen_test.dart test/features/settings/auto_organize_settings_test.dart
```

Analyzer command expanded to all touched Dart paths.

```powershell
flutter analyze --no-pub lib/core/router.dart lib/core/theme.dart lib/features/bodies/bodies_screen.dart lib/features/explore/explore_collection_screen.dart lib/features/explore/explore_screen.dart lib/features/inspector/media_inspector.dart lib/features/library/library_screen.dart lib/features/library/media_grid.dart lib/features/library/native_gallery.dart lib/features/library/scan_invite_strip.dart lib/features/media/media_chrome.dart lib/features/media/media_viewer_screen.dart lib/features/people/action_sheet.dart lib/features/people/face_grid.dart lib/features/people/people_screen.dart lib/features/people/person_detail_screen.dart lib/features/photo_edit/photo_edit_screen.dart lib/features/reface/dfm_train_screen.dart lib/features/reface/reface_screen.dart lib/features/restyle/restyle_screen.dart lib/features/review/magic_organize_flow.dart lib/features/review/quick_review_screen.dart lib/features/review/review_hub_screen.dart lib/features/review/review_screen.dart lib/features/settings/connection_screen.dart lib/features/settings/library_settings_screen.dart lib/features/settings/sections/ai_upgrades_section.dart lib/features/settings/sections/albums_and_scan_section.dart lib/features/settings/sections/maintenance_section.dart lib/features/settings/sections/smart_folders_section.dart lib/features/settings/settings_screen.dart lib/features/shell/app_shell.dart lib/features/studio/studio_screen.dart lib/l10n/app_localizations_en.dart lib/l10n/app_localizations.dart lib/library_providers.dart lib/providers.dart lib/ui/activity/activity_pill_host.dart lib/ui/activity/activity_pill.dart lib/ui/activity/activity_presentation.dart lib/ui/activity/activity_state_provider.dart lib/ui/chrome/control_center_sheet.dart lib/ui/chrome/status_badge_button.dart lib/ui/feedback/tonal_skeleton.dart lib/ui/pickers/media_picker.dart lib/ui/scaffolds/tab_root_scaffold.dart lib/ui/settings/setting_group.dart test/features/characters_test.dart test/features/dfm_train_screen_test.dart test/features/gallery_first_preview_test.dart test/features/identity_set_editor_test.dart test/features/inspector/media_inspector_test.dart test/features/library_test.dart test/features/people_actions_test.dart test/features/people_focus_mode_test.dart test/features/people_test.dart test/features/purity_split_screen_test.dart test/features/quick_review_test.dart test/features/reface_all_faces_test.dart test/features/reface_v2_photo_lora_test.dart test/features/reface_v2_video_test.dart test/features/scan_and_settings_test.dart test/features/shell_test.dart test/features/smart_collect_screen_test.dart test/features/studio_test.dart test/support/fakes.dart test/ui/activity_pill_test.dart test/ui/control_center_sheet_test.dart test/ui/mobile_narrow_layout_test.dart test/ui/zero_spinner_activity_test.dart test/widget_test.dart
```

### Earlier verification attempts

| Phase | Test outcome before the passing run and what changed |
| --- | --- |
| 0 | Three attempts each recorded 17 passed and 1 failed while the new stream fixture was adjusted to deliver provider events deterministically. An earlier startup analyzer probe was interrupted before emitting diagnostics. |
| 1 | 9 tests passed and 2 suites failed to load due to the initial scaffold scope integration. The passing run also removed the extra analyzer diagnostics. |
| 2 | 21 passed on both runs. The rerun removed a redundant import and a duplicate localization key. |
| 3 | The first run overlapped an import correction and ended at 53 passed, 8 failures or suite-load failures, and 1 skip. Subsequent runs recorded 67 passed, 9 failed, 1 skipped and 74 passed, 2 failed, 1 skipped before the stable Phase 3 result. Corrections covered state keys, sheet expansion, and the controls moved by the redesign. |
| 4 | An initial command stopped after formatting stalled. The first test attempt recorded 0 passed and 3 suite-load failures from equipment count typing. The next run recorded 14 passed and 1 image decode failure before the malformed fixture was repaired. |
| 5 | The initial run had 5 passed and 7 suite-load failures from a misplaced localization lookup. The second recorded 43 passed and 2 failed before expectations covered Smart Auto and individual preset timing. |
| 6 | 47 passed and 1 failed before the preparing state assertion was scoped to the scan progress card. |
| 7 | Initial comprehensive runs had 276 passes, 0 failures and 1 skip. The supplementary suite recorded 11 passed and 1 failed before the Saved identities reveal change. A focused pair then recorded 5 passed and 1 failed, exposing a skeleton page-storage collision fixed before the 6-pass focused rerun and 12-pass supplementary rerun. |

## Known baseline issues

The three documented issues were reproduced separately and did not enter the Phase 7 pass count.

- `test/domain/scan_engine_test.dart` recorded **48 passed and 2 failed**. The failures were “maintenance waits for the in-flight photo to commit before returning” and “pausing stops after the current photo; a new engine (the app after a restart) finishes the rest exactly once”.
- `test/features/reface_identity_bundle_integration_test.dart` recorded **0 passed and 1 suite-load failure**. The compiler reported ambiguous `isNull` at lines 115 and 121 between Drift and the matcher package.
- `lib/features/people/people_actions.dart:701:9` recorded **0 errors, 1 warning, 1 info**. The warning remains `unawaited_return_in_try_block`. The info is the SDK Material deprecation.

```powershell
flutter analyze --no-pub lib/features/people/people_actions.dart
flutter test --no-pub test/domain/scan_engine_test.dart
flutter test --no-pub test/features/reface_identity_bundle_integration_test.dart
```

## Limits and real-device acceptance

- The inline Studio Results view shows six recent items. The full vault continues to provide the rest of the results, search filters, export, sharing, favorites, and collection actions.
- Pro Settings surfaces the existing Reface controls. The video pipeline’s existing tracking and smoothing defaults remain automatic. Training cards describe the model purpose, with no unvalidated PC training estimates.
- Search lineup previews reuse the existing local group-pose rule and refresh as the indexed body count changes. Full-corpus latency, crop quality, latest-preview selection, and filtering against a real library were unmeasured.
- Verify viewing over very bright and dark images, native media picker and system-player handoffs, real-library scroll latency, GPU status and background task lifecycle on Android, and large text on actual system fonts and insets. Widget tests used Windows and simulated data.
- The test runs use the existing skipped character reference-Reface case. The user’s real library, phone, and running server were outside this execution.
