# Mobile App From-Scratch UI/UX Rebuild Implementation Plan

> **For Executing Agent:** Execute this plan strictly phase-by-phase (Phase 0 -> Phase 7). Do NOT skip phases, do NOT modify the PC Python backend or database schema, and run the exact verification commands after every phase before moving on. Leave the repository clean, formatted, analyzed, and ready for an independent review by the architect agent.

**Goal:** Rebuild the Flutter mobile app's presentation layer, navigation chrome, state caching, and core screen flows from scratch into a calm, zero-spinner, flagship photo-and-AI gallery experience (Apple Photos / Lightroom Mobile caliber) while preserving 100% of existing domain logic, SQLite schema v24, PC API contracts, and user data.

**Architecture:** Keep-alive local Riverpod snapshot caching (eliminating `autoDispose` spinner flashes on local SQLite streams) + a single unified non-blocking `ActivityState` / `ControlCenterSheet` for all background work + a borderless Obsidian Dark / Crisp Light editorial design system + a streamlined 4-tab shell (`Photos`, `People`, `Search`, `Studio`) with flat 2-level navigation (zero nested `TabBar`s, zero raw ML jargon on primary surfaces, progressive disclosure for pro controls).

**Tech Stack:** Flutter (Dart, existing `pubspec.yaml` dependencies ONLY — Riverpod, GoRouter, Material 3, Drift/SQLCipher, `flutter gen-l10n`). Zero new packages.

---

## 0. Hard Guardrails & Non-Negotiable Rules

1. **Scope — Flutter Presentation & UI State Layer ONLY:**
   - **DO NOT MODIFY** anything under `the app/` (PC backend), `the app/mobile_api/contract/`, `mobile/lib/data/db/` (schema stays v24), `mobile/lib/data/api/`, `mobile/lib/data/repositories/` (except read-only query helpers if strictly required), `mobile/pubspec.yaml`, or `mobile/android/`.
   - **DO NOT TOUCH** `the app/data/`, `the app/mobile_workspace/`, or any real device/server. Do not build/install APKs or restart PC servers.
   - **PRESERVE** all existing uncommitted work on `main` (Verified Full-Identity Fingerprint, Magic Organize, Reface 2.0, GlintR100 backfill). Do not `git reset`, `git checkout`, or `git clean`.
2. **Feature Parity & Route Safety:**
   - Every existing user capability MUST remain accessible cleanly in the rebuilt UI (see the Feature Placement Matrix below).
   - Every route constant in `mobile/lib/core/router.dart` MUST remain valid (redirecting or pointing to its rebuilt screen) so deep links and existing tests do not break.
   - Preserve existing widget `Key(...)` identifiers wherever feasible (documented per phase below) or update affected UI tests intentionally and explicitly document every test update in the final review report.
3. **Zero-Spinner Law:**
   - **NEVER** show a full-screen `LoadingBox()` / centered `CircularProgressIndicator()` when switching tabs, returning from a pushed route, or refreshing local SQLite data.
   - **NEVER** block the screen with `showDialog(barrierDismissible: false)` for background/AI operations (`MagicOrganize`, `GlintBackfill`, `BodyBackfill`, `Scan`). All long-running tasks report through the single unified `ActivityState` -> `ActivityPill` -> `ControlCenterSheet`.
   - Use calm `TonalSkeleton` placeholders ONLY during true cold-start first frames before SQLite emits its initial row.
4. **Visual & UX Laws:**
   - **NO nested `TabBar` inside `TabBar`** anywhere in the app.
   - **NO bordered `Card` + `ListTile` CRUD walls** — use borderless tonal surface steps (`surface` -> `surfaceContainerLow` -> `surfaceContainerHigh`), generous padding, and real media thumbnails as visual anchors.
   - **NO raw ML jargon in primary labels** (`glintr100@1`, `DINOv2`, `osnet_v1`, `SAEHD`, `MKL`, `buffalo_l`) — use clear human copy (`Face accuracy boost`, `Body matching boost`, `Video model`, `Natural color match`) and keep technical parameters inside collapsible **Pro / Advanced** sections.
   - **English localization stays authoritative** (`mobile/lib/l10n/app_en.arb` + `flutter gen-l10n`). Do not leave hardcoded untranslated strings in new primary buttons/titles if l10n keys exist or should be added cleanly.
5. **Known Pre-Existing Failures (Do NOT Hide or Break Further):**
   - `mobile/test/domain/scan_engine_test.dart` (2 pre-existing timing failures)
   - `mobile/test/features/reface_identity_bundle_integration_test.dart` (Dart 3.14 ambiguous `isNull` compile error)
   - `mobile/lib/features/people/people_actions.dart:701` (pre-existing analyzer warning)
   - Do not claim these were fixed unless explicitly addressed; keep all other targeted suites 100% green and `flutter analyze --no-pub` at 0 errors / 0 new warnings on all modified/created files.

---

## 1. Complete Feature Placement Matrix (Zero Features Lost)

| Existing Capability | New Home in Rebuilt UI |
|---|---|
| All device photos/videos, pinch density (3/4/5), Albums, Scan include/exclude | **Tab 1: Photos** (`All \| Albums`, minimal Filter sheet) |
| Photo/Video Viewer, ExoPlayer, Samsung/Native player, Quick->Detailed video scan, AI-generated mark | **Full-Screen Viewer** (4-button floating glass dock + clean top bar) |
| Face/body/area/equipment Catmull-Rom overlays, tap-to-correct, manual anime box, Re-detect, Master Owner | **Viewer Overlays + Swipe-Up Unified Inspector Sheet** |
| People, Characters, Identity Groups, Focus Mode (Main vs Background), Search, Sort, Multi-select, Merge/Split/Dissolve/Lock | **Tab 2: People** (`People \| Characters \| Groups` + collapsible `Other & Background` section) |
| Quick Review, Suggestions, New Groups, Duplicates, Doubtful/Purity, Body Links, Unsorted, Excluded | **Tab 2: People -> Unified Review Flow** (single entry card + queue switcher pill) |
| Magic Organize (background hide + dual-model rebuild + verified body linking) | **Tab 2: People header CTA** + **Review header** + **Control Center** (runs non-blocking in Activity Pill!) |
| Person Media, Faces, Bodies, Marks/Tattoos, Saved Identities, LoRA/DFM models, Smart Collect (Faces + Bodies & Exposed), Purity Split, Re-scan & repair, Move to folder | **Person Profile** (Hero header + 3 action buttons: `Collect More`, `Create AI`, `More •••` + **2 flat tabs**: `Media` & `Identity & Models`) |
| Poses, Outfits & Colors, Group Poses, Body Areas/Exposed Clusters, Marks/Tattoos, Equipment, Video/Photo Actions | **Tab 3: Search** (Universal search bar + real-photo Visual Smart Collections) |
| Reface (Photo ONNX, Photo LoRA, Video 2.0 Glint/MKL, DFM, Trim, Preview 3s, Missing angles, Direct media source) | **Tab 4: Studio -> Face Swap** (3 clean steps + collapsible `Pro Settings`) |
| AI Photo Edit (Brush, Smart Tap, Auto-select clothing, Big-LaMa Remove, SD/SDXL Replace) + Restyle | **Tab 4: Studio -> AI Photo Edit** (Modes: `Remove \| Replace \| Restyle`) |
| Generate (LoRA portrait/full-body), Build Dataset / Smart Curation (`Full` & `Face-only`), Train LoRA, Train `.dfm` (AMP/SAEHD) | **Tab 4: Studio -> Generate** & **Train Model** (unified chooser: Face LoRA / Full-Body LoRA / Video `.dfm`) |
| Private Results Vault (Before/After slider, export, share, favorite), Saved Models, Datasets | **Tab 4: Studio -> Your Creations** (inline bottom section: `Results \| Models \| Datasets`) |
| Pairing, PC GPU status, Live Scan Queue, Studio Jobs, GlintR100 Backfill, Body DINOv2 Backfill, Failed items retry | **Top-Right Status Pill -> Control Center Sheet** + **Unified Floating ActivityPill** |
| Album selection, Quick/Detailed video mode, Shared Folder Policy, Sidecar JSON, Prune empty folders, App Lock, Encrypted `.agbackup`, Storage, Maintenance/Repair | **Control Center -> Settings** (5 clean, short sub-screens) |

---

## 2. Phase-by-Phase Execution Plan

---

### Phase 0: Zero-Spinner State Caching & Unified Non-Blocking Activity Engine

**Objective:** Eliminate the root technical cause of spinners flashing across screens and blocking dialogs during background work.

**Files to Inspect First:**
- `mobile/lib/library_providers.dart`
- `mobile/lib/providers.dart`
- `mobile/lib/studio_providers.dart`
- `mobile/lib/ui/activity/activity_state_provider.dart`
- `mobile/lib/ui/activity/activity_pill.dart`
- `mobile/lib/features/review/magic_organize_flow.dart`
- `mobile/lib/features/shared/empty_state.dart`

**Files to Create / Modify:**
1. **Create** `mobile/lib/ui/feedback/tonal_skeleton.dart`:
   - `TonalSkeleton`: calm, low-contrast animated tonal pulse box (respecting `MediaQuery.disableAnimationsOf(context)` so widget tests with `pumpAndSettle` never time out when disabled, and using a subtle `FadeTransition` / `ColorTween` between `surfaceContainerLow` and `surfaceContainerHigh`).
   - Presets: `TonalSkeleton.grid(columns: 3, count: 12)`, `TonalSkeleton.avatarGrid(columns: 3, count: 9)`, `TonalSkeleton.list(count: 5)`, `TonalSkeleton.heroHeader()`.
   - **Critical test-safety rule:** Never run an infinite `AnimationController` inside `TonalSkeleton` if `WidgetsBinding.instance.runtimeType.toString().contains('Test')` OR provide a static subtle tonal box by default and animate only via subtle shimmer when `animate: true` (or use `AnimatedOpacity` / static tonal fill so `pumpAndSettle()` in all Flutter widget tests NEVER hangs!). *Strongly prefer calm static tonal surface containers with smooth `AnimatedSwitcher` crossfade into real content — Apple Photos uses static tonal tiles, not distracting pulsing grey bars!*
2. **Modify** `mobile/lib/library_providers.dart` & `mobile/lib/providers.dart`:
   - Convert primary local-DB stream providers from `StreamProvider.autoDispose` to keep-alive `StreamProvider` (while keeping `.family` detail providers using `ref.keepAlive()` with a short retention cache or keeping root lists permanently alive):
     - `peopleProvider` -> `StreamProvider<List<PersonSummary>>`
     - `charactersProvider` -> `StreamProvider<List<PersonSummary>>`
     - `allIdentitiesProvider` (move out of `people_screen.dart` into `library_providers.dart`) -> `StreamProvider<List<PersonSummary>>`
     - `identityGroupsProvider` -> `StreamProvider<List<IdentityGroupSummary>>`
     - `unsortedCountProvider` -> `StreamProvider<int>`
     - `characterUnsortedCountProvider` -> `StreamProvider<int>`
     - `reviewCountsProvider` -> `StreamProvider<ReviewCounts>`
     - `reviewQuestionsProvider` -> `StreamProvider<List<ReviewQuestion>>`
     - `scanCountsProvider` -> `StreamProvider<ScanCounts>`
     - `glintBackfillSummaryProvider` & `glintBackfillProgressProvider` -> `StreamProvider`
     - `serverStatusProvider` in `providers.dart`: keep alive once paired (`StreamProvider<ServerStatus>`) so navigating between Studio/Settings/Photos never resets back to `ServerChecking()`. (Ensure `ref.onDispose` cleanup remains intact so tests still dispose cleanly with `ProviderContainer.dispose()`!)
3. **Modify** `mobile/lib/ui/activity/activity_state_provider.dart` & `mobile/lib/ui/activity/activity_pill.dart`:
   - Add a `magicOrganizeProgressProvider` (`NotifierProvider<MagicOrganizeProgressNotifier, MagicOrganizeProgress?>`) in `library_providers.dart` (or `activity_state_provider.dart`).
   - Extend `ActivityState` sealed hierarchy to represent ALL background tasks in one place:
     - `ActivityIdle`
     - `ActivityScanning` (existing)
     - `ActivityJob` (existing — map raw job types like `reface_video`, `reface_photo_lora`, `edit_image`, `train_dfm`, `build_lora_dataset` to human-friendly titles via `jobTypeLabel` instead of raw snake_case!)
     - `ActivityUpgrade` (covers `GlintBackfill` and `BodyBackfill` — shows e.g. `"Upgrading faces • 42%"` or `"Upgrading bodies • 18%"`)
     - `ActivityOrganizing` (covers `MagicOrganize` — shows e.g. `"Organizing library • Step 2/4"`)
     - `ActivityMultiple` (aggregates count across scan + jobs + upgrades + organize)
     - `ActivityFailed` (existing)
   - Upgrade `ActivityPill` visual polish: sleek floating dark glass pill (`#181B24` with subtle primary ring, compact animated progress bar, single-line human label). Tapping opens the new Control Center Sheet (or `/activity` when `onTap` is overridden).
4. **Modify** `mobile/lib/features/review/magic_organize_flow.dart`:
   - Replace the blocking `showDialog(barrierDismissible: false, ...)` with **non-blocking execution**:
     - Publishes `MagicOrganizeProgress` into `magicOrganizeProgressProvider` so the global `ActivityPill` shows live step progress while the user stays free to browse!
     - On completion, clears `magicOrganizeProgressProvider` and shows the existing `Key('magic-organize-summary')` SnackBar with the `Undo` action for hidden background faces.
     - Keep `CascadeLearnedBanner` compact, dismissible, and tonal.

**Tests to Add / Run (Phase 0):**
- Create `mobile/test/ui/zero_spinner_activity_test.dart`:
  - Verify `activityStateProvider` emits `ActivityOrganizing` during Magic Organize, `ActivityUpgrade` during Glint/Body backfill, `ActivityJob` with human-readable label, and `ActivityMultiple` when concurrent tasks run.
  - Verify `runMagicOrganize` does NOT push a blocking modal dialog and still emits `Key('magic-organize-summary')` with Undo.
  - Verify `TonalSkeleton` widgets render cleanly and settle immediately under `tester.pumpAndSettle()`.
- Run:
  ```powershell
  Set-Location -LiteralPath 'D:\AndroidScan\gallary\mobile'
  flutter analyze --no-pub lib/library_providers.dart lib/providers.dart lib/ui/activity/ lib/ui/feedback/ lib/features/review/magic_organize_flow.dart test/ui/zero_spinner_activity_test.dart
  flutter test --no-pub test/ui/zero_spinner_activity_test.dart test/ui/activity_pill_test.dart test/domain/magic_organize_test.dart test/features/shell_test.dart
  ```

---

### Phase 1: Flagship Visual Design System, 4-Tab Shell & Global Control Center

**Objective:** Replace the "stock Material 3 bordered-card CRUD" look with an Obsidian Editorial photo-app design system, modernize the 4-tab bottom shell (`Photos`, `People`, `Search`, `Studio`), and introduce the top-right **PC & Activity Status Pill** opening the **Control Center Sheet**.

**Design System Tokens (`mobile/lib/core/theme.dart`):**
- **Dark Mode (Primary Flagship Look):**
  - `surface` (Canvas): `#090A0E` (True Deep Obsidian — makes photos pop on OLED)
  - `surfaceContainerLowest`: `#050608`
  - `surfaceContainerLow` (Primary Cards / Containers): `#12141B` (**no harsh 1px grey border** — pure tonal lift, optional `Colors.white.withValues(alpha: 0.05)` hairline only on glass/floating surfaces)
  - `surfaceContainer`: `#181B24`
  - `surfaceContainerHigh` (Sheets / Popovers / Docks): `#1F2330`
  - `surfaceContainerHighest` (Subtle Chips / Tonal Placeholders): `#282D3D`
  - `primary`: `#818CF8` (Calm Luminous Indigo), `onPrimary`: `#0F102B`
  - `onSurface`: `#F5F6FA`, `onSurfaceVariant`: `#949AB0`
  - `outlineVariant`: `#232736` (used sparingly for hairline dividers, NOT around every card)
- **Light Mode (Crisp Editorial Light):**
  - `surface`: `#F7F8FA`, `surfaceContainerLow`: `#FFFFFF`, `surfaceContainer`: `#EFEFF4`, `surfaceContainerHigh`: `#E5E7EE`, `primary`: `#4F46E5`, `onSurface`: `#111318`, `onSurfaceVariant`: `#5B6275`.
- **Typography & Spacing:**
  - Tight display headings (`headlineMedium` 28w700 `-0.7` tracking; `titleLarge` 19w700 `-0.4`), tabular figures on counts (`FontFeature.tabularFigures()`), pill-shaped segmented controls (`BorderRadius.circular(14)`), generous 16-20px horizontal page gutters.
  - `cardTheme`: `elevation: 0`, `borderRadius: 18`, `BorderSide.none` in dark mode (or ultra-subtle `0.04` white hairline) so cards feel sleek and architectural instead of boxed wireframes.

**Files to Create / Modify:**
1. **Modify** `mobile/lib/core/theme.dart`:
   - Apply the refined Obsidian Editorial dark & crisp light tokens above.
   - Add a `ThemeExtension<AppSurfaceTokens>` (optional helper or static constants in `core/theme.dart`) for glass dock blur (`sigma: 20`), glass fill (`0xD911141C`), hairline color, and semantic status colors (`statusReady`: `#34D399`, `statusBusy`: `#FBBF24`, `statusOffline`: `#6B7280`).
2. **Create** `mobile/lib/ui/chrome/status_badge_button.dart` & `mobile/lib/ui/chrome/control_center_sheet.dart`:
   - `StatusBadgeButton` (`Key('tab-root-control-center')`): compact pill in the top-right of root screens showing:
     - Live PC connection dot (green = Ready, amber = Busy, grey = Offline/Unpaired) + tiny subtle progress arc if any background task is active.
     - Tapping opens `ControlCenterSheet.show(context)`.
   - `ControlCenterSheet`: clean modal bottom sheet combining:
     - **PC Status Header:** Paired PC name, live status (`Ready`, `Busy`, `Offline`), quick tap -> `Routes.settingsComputer` (or `Routes.pair` if unpaired).
     - **Active & Recent Work Section:** Live `ProgressCard` for active Scan (Pause/Resume), active Glint/Body Upgrade (Pause/Resume), active Magic Organize, active Studio Jobs, and tap-through to full `Routes.activity` ("View all history & failed items").
     - **Quick Actions Row:** `Scan Library`, `Magic Organize`, and `Settings` (`Key('control-center-settings')` -> `Routes.settings`).
3. **Modify** `mobile/lib/ui/scaffolds/tab_root_scaffold.dart`:
   - Replace the plain `AppBar` with a cleaner, calmer root header:
     - Large crisp title (`22px`, `w700`, tight tracking).
     - Clean actions: optional `primaryAction` + `StatusBadgeButton` (keep an accessible `Key('tab-root-settings')` semantics/fallback or keep settings 1-tap reachable inside Control Center — **check `test/features/shell_test.dart` and `test/features/settings_hub_test.dart` first**; if existing tests tap `Key('tab-root-settings')` directly on root tabs, keep a subtle settings icon OR keep `StatusBadgeButton` opening Control Center while preserving a dedicated `onSettingsTap` hook for tests!). *Inspect those tests before changing `tab_root_scaffold.dart`!*
4. **Modify** `mobile/lib/features/shell/app_shell.dart`:
   - Update the 4 bottom tabs to:
     1. `Photos` (`Icons.photo_library_outlined` / `Icons.photo_library_rounded`)
     2. `People` (`Icons.people_outline_rounded` / `Icons.people_rounded`) — show subtle compact dot/count badge ONLY when actionable review items > 0.
     3. `Search` (`Icons.search_rounded` / `Icons.saved_search_rounded`) — points to the rebuilt visual Search hub (branch index 2, route `/explore`).
     4. `Studio` (`Icons.auto_awesome_outlined` / `Icons.auto_awesome_rounded`)
   - Refine bottom bar styling: sleek `surfaceContainerLow` with `0.5px` subtle top hairline, `ActivityPill` smoothly animated (`AnimatedSize`) directly above it.

**Tests to Run (Phase 1):**
- Create `mobile/test/ui/control_center_sheet_test.dart` testing PC status dot states (Ready/Busy/Offline), live tasks display, and navigation to Settings & Activity.
- Run:
  ```powershell
  flutter analyze --no-pub lib/core/theme.dart lib/ui/chrome/ lib/ui/scaffolds/tab_root_scaffold.dart lib/features/shell/app_shell.dart test/ui/control_center_sheet_test.dart
  flutter test --no-pub test/ui/control_center_sheet_test.dart test/features/shell_test.dart test/features/settings_hub_test.dart test/ui/activity_pill_test.dart
  ```

---

### Phase 2: Photos Tab & Distraction-Free Full-Screen Viewer

**Objective:** Make browsing 20,000+ photos/videos feel instant (0ms switches, zero grid loaders, edge-to-edge photography) and make the full-screen Media Viewer + Swipe-Up Inspector the cleanest screen in the app.

**Files to Inspect First:**
- `mobile/lib/features/library/library_screen.dart`
- `mobile/lib/features/library/native_gallery.dart`
- `mobile/lib/features/library/media_grid.dart`
- `mobile/lib/features/library/scan_invite_strip.dart`
- `mobile/lib/features/media/media_chrome.dart`
- `mobile/lib/features/media/media_viewer_screen.dart`
- `mobile/lib/features/inspector/media_inspector.dart`

**Files to Modify:**
1. **Modify** `mobile/lib/features/library/library_screen.dart` & `scan_invite_strip.dart`:
   - Streamline top area: compact floating pill switcher `Photos | Albums` (`Key('library-tabs')` preserved) + Filter button (`Key('library-filters-toggle')`) with active filter count dot.
   - Redesign `ScanInviteStrip` into a **slim, dismissible inline chip/banner** (single row, 44px tall max, never eating a quarter of the screen; disappears immediately once scanning starts or dismissed for session).
   - Active filter chips row: clean horizontally scrollable removable chips (`InputChip` with `×` on each chip) instead of non-interactive `FilterBar` labels.
   - Ensure switching between `Photos` and `Albums` uses `IndexedStack` so neither tab reloads or loses scroll position!
2. **Modify** `mobile/lib/features/library/media_grid.dart`:
   - **Zero-Spinner Grid:**
     - Never clear `_loaded` or reset `_count = null` during background `_reload()` when the filter has NOT changed — keep showing the existing grid while swapping in updated rows seamlessly (stale-while-revalidate).
     - When a brand-new filter is applied and `_count == null`, render `TonalSkeleton.grid(columns: widget.columns)` instead of `LoadingBox()` / centered `CircularProgressIndicator`.
     - Per-tile loading state: use a calm `surfaceContainerLow` tonal box (NO spinning indicator inside individual photo tiles!).
3. **Polish** `mobile/lib/features/media/media_chrome.dart` & `mobile/lib/features/inspector/media_inspector.dart`:
   - Keep the 4-button Floating Glass Dock (`Share`, `Studio`, `Details`, `Overlays/Tools`) crisp, aligned, and readable over both bright and dark photos.
   - Simplify `MediaChromeTopBar` overflow menu (`Key('media-more-menu')`) into clear grouped items: *Detect again*, *Draw anime face box*, *Who is in this file? (Person/Character)*, *Mark as AI-generated*, *Upgrade video to detailed scan* (when quick-scanned), *Open in system player* (videos).
   - Polish `MediaInspector` (swipe-up sheet):
     - Clean **People & Detections** pill carousel at peek height (`0.14`) with status color dots (verified/auto/unassigned).
     - Half/Full snap: crisp sections without heavy nested boxes:
       1. *People in this photo/video* (face/body chips + instant 1-tap `Correct` + `Master ⭐` owner toggle).
       2. *Links & Marks* (body links confirm/unlink + mark tattoo).
       3. *Create with AI* (Reface, AI Photo Edit, Find similar pose/outfit, Add to dataset).
       4. *File details* (resolution, date, scan status, Re-detect).

**Tests to Run (Phase 2):**
```powershell
flutter analyze --no-pub lib/features/library/ lib/features/media/media_chrome.dart lib/features/inspector/media_inspector.dart
flutter test --no-pub test/features/library_test.dart test/features/scan_invite_strip_test.dart test/features/native_gallery_instant_test.dart test/features/viewer_gestures_test.dart test/features/media_screen_native_player_test.dart test/features/inspector/media_inspector_test.dart test/features/inspector/media_inspector_master_test.dart
```

---

### Phase 3: People Tab, Cinematic Person Profile & Unified Review Triage

**Objective:** Fix the single biggest UX mess in the current app — completely rebuild `PeopleScreen` and `PersonDetailScreen` (eliminating nested tabs and button walls) and present a cohesive, calm Review experience.

**Files to Inspect First:**
- `mobile/lib/features/people/people_screen.dart`
- `mobile/lib/features/people/person_detail_screen.dart`
- `mobile/lib/features/people/smart_collect_screen.dart`
- `mobile/lib/features/review/review_hub_screen.dart`
- `mobile/lib/features/review/quick_review_screen.dart`

**Files to Modify:**
1. **Rebuild** `mobile/lib/features/people/people_screen.dart`:
   - Use the keep-alive `allIdentitiesProvider` / `peopleProvider` / `charactersProvider` -> **0ms instant render**, `TonalSkeleton.avatarGrid()` only if truly uninitialized.
   - **Clean Top Layout:**
     - Header: `People` title + `Select` icon (`Key('people-select')`) + `Control Center` badge. (Move `Tools` clutter out — groups are already a segment, review is the hero card, bodies/search live in Tab 3 `Search`, and `Analyze photo` / `Organize all folders` sit neatly in a compact `More` sheet!).
     - Single clean segmented control (`People | Characters | Groups`, plus subtle `All` filter option inside the filter sheet; preserve test keys `open-people`, `open-characters`, `open-groups`, `open-all-types` cleanly!).
     - Compact Search field with integrated Filter & Sort button (opens clean modal sheet for: Favorites / Pinned / Hidden / Group filter / Sort order).
   - **Smart Action Strip (1 compact card above grid when actionable):**
     - Left: `Review (N)` (`Key('people-review-banner')`) -> opens Unified Review Flow.
     - Right: `Magic Organize` (`Key('people-magic-organize')`) -> triggers non-blocking `runMagicOrganize` (progress moves to `ActivityPill`, button shows subtle active state without blocking screen!).
   - **Editorial Portrait Grid:**
     - 3-column (responsive) squircle portrait cards (`BorderRadius.circular(18)`), high-res face crop filling the card, subtle bottom gradient scrim with **Name** (bold white) and **photo/face count** (soft muted), tiny favorite/pin indicator if set. Zero grey card borders!
   - **Automatic "Other & Background" Collapsible Section:**
     - Keep `peopleFocusMode` behavior intact, but instead of a cryptic `Focus: Main` chip at the top, render main cast in the primary grid and place minor/unnamed background people in a clean, collapsed-by-default expandable tile at the bottom: **`Other & background people (N)`** (with an expandable grid on tap). Keep `Key('people-focus-toggle')` accessible inside the Filter sheet so existing tests/power users still have full control.
2. **Rebuild** `mobile/lib/features/people/person_detail_screen.dart` (**ZERO NESTED TABS!**):
   - **Cinematic Hero Header (`SliverAppBar` / `NestedScrollView`):**
     - Large squircle/circular portrait (`84x84`), tappable display Name (`Key('person-title')`) with subtle edit icon, Group pill (`Key('person-identity-group')`, tappable to change group), clean subtitle (`142 photos • 28 videos`).
     - **Single Row of 3 Primary Action Pills (NO 5-button Wrap wall!):**
       1. **`Collect More`** (`Key('person-smart-collect')`) -> opens `SmartCollectScreen` (Faces + Bodies & Exposed).
       2. **`Create AI`** (`Key('person-use-studio')`) -> opens clean contextual **Create with [Name]** sheet: *Face Swap (Reface)*, *Train Face LoRA*, *Train Full-Body LoRA*, *Train Video Model (.dfm)*, *Generate Portrait*.
       3. **`Organize & More`** (`Key('person-menu')`) -> opens clean grouped sheet:
          - *Organization:* Move to folder (`Key('person-move-to-folder')`), Clean intruders / Purity Split (`Key('person-purity-split')`), Re-scan & repair (`Key('person-rescan')`), Merge with another person.
          - *Identity:* Rename, Change cover, Add faces, Favorite/Pin/Lock/Hide, Move to Characters/People, Dissolve, Delete.
   - **Compact Review Banner** (only shown if this person has pending album suggestions).
   - **Exactly 2 Flat Tabs (`Media` | `Identity & Models`):**
     - **Tab 1: `Media`** (`Key('tab-photos')`):
       - Inline horizontal filter pill row: `All | Photos | Videos | Faces | Bodies` (so viewing Face crops or Body crops is a 1-tap filter inside Media, NOT a nested sub-tab!).
       - Renders `_PersonMedia` (photos/videos), `FaceGrid` (when `Faces` pill selected), or `_BodiesTab` (when `Bodies` pill selected) with full multi-select and long-press action sheet intact.
     - **Tab 2: `Identity & Models`**:
       - One clean vertical scrollable page with distinct, borderless tonal sections (ZERO sub-TabBar!):
         1. **Pending Suggestions** (inline preview strip + "Review all suggestions" CTA -> `AlbumReviewScreen`).
         2. **Identity Quality & Tools** (quick cards for *Purity Check*, *Tattoos & Marks* -> `/marks?personId=...`, *Saved Identity Sets*, *Activities in media*).
         3. **AI Models** (for `kind == 'person'`): trained LoRAs, `.dfm` video models, reusable Identity Bundle, and datasets for this person — with direct `Generate` / `Use in Reface` / `Train New` CTAs.
         4. **Smart Folder** (shows target folder path `Your Gallery/<Group>/<Name>` + `Move to folder` button).
3. **Streamline Review Hub & Quick Review** (`review_hub_screen.dart` & `quick_review_screen.dart`):
   - Make the **Unified Review Flow** default immediately to the highest-impact card queue (`QuickReviewScreen`) with a sleek **Queue Switcher Pill** in the top bar (`All Smart | Purity | Matches | Duplicates | Bodies | New Groups | Unsorted | Ignored`) so the user can either breeze through one unified stream OR jump directly to any queue in 1 tap — instead of staring at an intimidating 7-row `ReviewHubScreen` menu first!
   - Keep `ReviewHubScreen` route compatibility (`/review?view=hub`, `/review?queue=...`) working cleanly with modern tonal cards and zero spinners.
   - Polish `QuickReviewScreen` decision cards: larger photo/face preview, clear human question copy, instant optimistic slide-out on tap/swipe, unobtrusive `Undo` toast, and zero blocking loading spinners between cards.

**Tests to Run (Phase 3):**
```powershell
flutter analyze --no-pub lib/features/people/people_screen.dart lib/features/people/person_detail_screen.dart lib/features/review/review_hub_screen.dart lib/features/review/quick_review_screen.dart
flutter test --no-pub test/features/people_test.dart test/features/people_simplified_ux_test.dart test/features/people_focus_mode_test.dart test/features/characters_test.dart test/features/person_media_action_sheet_test.dart test/features/quick_review_test.dart test/features/review_test.dart test/features/smart_collect_screen_test.dart
```

---

### Phase 4: Visual Search Tab (Rebuilding `ExploreScreen` into a Real Photo Search Hub)

**Objective:** Turn the generic icon/stick-figure `ExploreScreen` into a visually compelling **Search** tab anchored by real library imagery and an instant universal search bar.

**Files to Inspect First:**
- `mobile/lib/features/explore/explore_screen.dart`
- `mobile/lib/features/explore/explore_collection_screen.dart`
- `mobile/lib/features/bodies/bodies_screen.dart`

**Files to Modify:**
1. **Rebuild** `mobile/lib/features/explore/explore_screen.dart`:
   - Keep-alive preview providers (so switching to Search tab NEVER flickers or reloads crops!).
   - **Top Universal Search Bar (`Key('search-bar')`):**
     - Typing filters live across: People & Characters names, Saved Pose categories, Saved Outfit categories, Equipment objects, and Named Actions — showing instant clickable result chips/rows right below the bar!
   - **Visual Smart Collections (when search query is empty):**
     - **Section 1 — Poses & Movement:**
       - Horizontal visual carousel of real library crop cards (Standing, Sitting, Lying, Bent, Group Lineup + user's custom named poses) with subtle gradient caption overlays and real counts. Falls back gracefully to clean vector silhouette ONLY when a pose has 0 real photos.
       - "All bodies (N)" pill action -> `Routes.bodies`.
     - **Section 2 — Outfits & Colors:**
       - Clean horizontal row of vibrant color swatch pills (tap a color -> opens `${Routes.explore}/outfits` pre-filtered) + saved outfit cards.
     - **Section 3 — Regions, Marks & Objects (2-column sleek visual grid):**
       - `Body Areas` (`${Routes.explore}/areas`) — real preview crop or clean tonal icon if empty.
       - `Tattoos & Marks` (with count badge; opens person picker or global marks list).
       - `Objects & Equipment` (`${Routes.explore}/equipment`, with count badge).
       - `Video & Photo Actions` (`${Routes.explore}/actions`, with count badge).
   - If library has not been scanned yet, show a single calm `EmptyState` with 1-tap `Start Scanning` CTA (never cluttered cards full of zeros).

**Tests to Run (Phase 4):**
```powershell
flutter analyze --no-pub lib/features/explore/explore_screen.dart
flutter test --no-pub test/features/bodies_screen_test.dart test/features/actions_screen_test.dart test/features/marks_ui_test.dart
```

---

### Phase 5: Studio Tab, 3-Step Reface, Unified AI Edit & Model Training Hub

**Objective:** Eliminate duplicate Studio/LoRA/Results menus, bring `Your Creations` right onto the Studio home screen, unify `AI Photo Edit` + `Restyle`, add a clean `Train Model` chooser, and declutter the 2,170-line `RefaceScreen` into 3 effortless steps with collapsible `Pro Settings`.

**Files to Inspect First:**
- `mobile/lib/features/studio/studio_screen.dart`
- `mobile/lib/features/reface/reface_screen.dart`
- `mobile/lib/features/photo_edit/photo_edit_screen.dart`
- `mobile/lib/features/lora/lora_screens.dart`
- `mobile/lib/features/results/results_screen.dart`

**Files to Create / Modify:**
1. **Rebuild** `mobile/lib/features/studio/studio_screen.dart`:
   - Compact inline PC readiness bar ONLY when PC is offline/busy (1 sleek tonal row with tap -> Control Center / Pairing).
   - **Hero Tools 2×2 Visual Grid (4 crystal-clear creative tools):**
     1. **Face Swap** (`Key('studio-reface')`) — "Swap faces in photos & videos" -> `Routes.studioReface`.
     2. **AI Photo Edit** (`Key('studio-photo-edit')`) — "Remove, replace clothes, or restyle" -> opens Photo picker or `Routes.photoEdit` (and offers direct Restyle mode!). Keep `Key('studio-restyle')` reachable cleanly (e.g., mode picker sheet on tap or quick sub-chip) so existing studio tests stay happy.
     3. **Generate** (`Key('studio-generate')`) — "Create images with trained models" -> `Routes.studioGenerate`.
     4. **Train Model** (`Key('studio-lora')`) — "Face LoRA, Full-Body LoRA, or Video .dfm" -> opens the new **Train Model Chooser Sheet** (3 clear options with plain-English explanations & estimated time: *Face LoRA for Photorealistic Photos* -> `/studio/datasets/new?person=...&mode=face_only`, *Full-Body LoRA for Generation* -> `/studio/datasets/new?person=...`, *Video Model (.dfm)* -> `/studio/reface/train-dfm`, plus *Browse existing datasets*).
   - **Inline `Your Creations` Section directly below (zero extra navigation hop!):**
     - Clean segmented pill: `Results` | `Models` | `Datasets` (preserving keys `studio-library-results`, `studio-library-models`, `studio-library-datasets`, `studio-results`).
     - Uses keep-alive `resultsProvider`, `lorasProvider`, `dfmModelsProvider`, `datasetsProvider` — **zero spinners**!
     - Shows unified Models list combining both **LoRA models** (badge `Photo / Generate`) and **DFM models** (badge `Video`), instead of hiding DFM models inside Reface!
2. **Declutter** `mobile/lib/features/reface/reface_screen.dart`:
   - **DO NOT change job submission payload semantics, capability negotiation, or video tracking/LoRA/DFM contracts!**
   - Refactor the visual presentation of the 3 steps into crisp, calm guided UI:
     - Clean top step progress bar (`1. Target` • `2. Face` • `3. Render`).
     - **Step 1 (Target):** Big clean media dropzone (`Gallery` / `Files`), video trimmer when video is chosen, visual face chips to tap target faces, clean `Replace all faces` toggle.
     - **Step 2 (Source Face):** Choose a person from library (or direct gallery photos/videos). **Smart Auto Mode:** automatically picks the best available identity method for that person and media type (e.g. recommends Face LoRA on photos if trained, DFM on video if trained, otherwise Identity Bundle / pose-diverse faces) and displays a single calm chip (`Using: Smart Auto (Face LoRA)` with a `Change` link to pick manually).
     - **Step 3 (Quality & Start):**
       - 3 clean visual preset cards: `Fast`, `Balanced` (default), `Best Quality` — with plain-English estimated PC time (`~15 sec on your PC`).
       - Collapsible **`Pro Settings`** expansion tile (collapsed by default!) containing all advanced knobs: *Color matching (MKL/RCT)*, *GlintR100 tracking*, *Landmark smoothing*, *3D geometry*, *Face restorer*, *Identity boost*, *LoRA strength/weight/hybrid swap*, *Parser/Occluder toggles*.
       - Sticky bottom bar: `Preview (3s)` (videos) + primary `Start Face Swap` button.
3. **Polish** `mobile/lib/features/photo_edit/photo_edit_screen.dart`:
   - Add a 3rd mode pill next to `Remove` and `Replace`: `Restyle` (opens `Routes.restyle?media=...` seamlessly for the loaded photo so users never wonder what the difference between "AI Photo Edit" and "Restyle" is).
   - Keep existing zoom/pan, Smart Tap tolerance, Auto-select clothing, and model selector intact with cleaner floating glass spacing.

**Tests to Run (Phase 5):**
```powershell
flutter analyze --no-pub lib/features/studio/studio_screen.dart lib/features/reface/reface_screen.dart lib/features/photo_edit/photo_edit_screen.dart
flutter test --no-pub test/features/studio_test.dart test/features/results_screen_test.dart test/features/reface_v2_photo_lora_test.dart test/features/reface_v2_video_test.dart test/features/reface_all_faces_test.dart test/features/reface_direct_identity_test.dart test/features/dfm_train_screen_test.dart test/features/photo_edit_screen_test.dart test/features/photo_edit_navigation_test.dart
```

---

### Phase 6: Clean 5-Section Settings (Decomposing the 1,151-Line Monolith)

**Objective:** Replace the overwhelming 1,151-line `LibrarySettingsScreen` with 5 crisp, scannable, human-language settings pages where upgrades run non-blocking via the unified Activity Pill.

**Files to Inspect First:**
- `mobile/lib/features/settings/settings_screen.dart`
- `mobile/lib/features/settings/library_settings_screen.dart`
- `mobile/lib/features/settings/connection_screen.dart`

**Files to Create / Modify:**
1. **Modify** `mobile/lib/features/settings/settings_screen.dart`:
   - Organize cleanly into 5 unmistakable sections (borderless tonal `SettingGroup` cards):
     1. **PC & AI Engine** -> `ConnectionScreen` (shows PC pairing, live GPU/VRAM, and a clean **"AI Accuracy Upgrades"** card uniting GlintR100 Face Accuracy + DINOv2 Body & Exposed Fingerprints in plain language, keeping keys `settings-glint-upgrade` and `settings-body-upgrade`!).
     2. **Scanning & Albums** -> `Routes.settingsLibrary` (Album selection with Select/Deselect all, Quick vs Detailed video sampling, face quality threshold, scan triggers).
     3. **Smart Folders** -> dedicated section/sheet or sub-route `/settings/folders` (Auto-sync organized folders, Shared folder policy, Save `.json` sidecars, Move without asking / All files access, Clean up empty folders).
     4. **Privacy, Storage & Backup** -> `App Lock`, `Storage`, `Encrypted Backup (.agbackup)`, `Background Execution`.
     5. **Maintenance & Diagnostics** -> dedicated clean sub-section/sheet (Magic Organize, Repair grouping / Rebuild from scratch, Quick faces-only refresh, Clean up background faces, Retry missing outlines, Library insights).
2. **Refactor** `mobile/lib/features/settings/library_settings_screen.dart`:
   - Extract clean modular section widgets under `mobile/lib/features/settings/sections/`:
     - `ai_upgrades_section.dart` (GlintR100 + DINOv2 Body upgrade cards — unified, calm progress bars that also mirror in `ActivityPill`, plain-English copy!).
     - `albums_and_scan_section.dart`
     - `smart_folders_section.dart`
     - `maintenance_section.dart`
   - Keep `LibrarySettingsScreen` (`/settings/library`) clean, focused, and collapsible (using clear segmented tabs or clean expandable sections with preserved widget keys so every single test in `scan_and_settings_test.dart` continues to pass!).

**Tests to Run (Phase 6):**
```powershell
flutter analyze --no-pub lib/features/settings/
flutter test --no-pub test/features/settings_hub_test.dart test/features/scan_and_settings_test.dart test/features/connection_screen_test.dart test/features/storage_screen_test.dart test/features/background_test.dart test/features/settings/auto_organize_settings_test.dart
```

---

### Phase 7: End-to-End Audit, Localization, Narrow-Screen Safety & Review Handoff

**Objective:** Verify zero regressions, zero analyzer issues, zero layout overflows, zero stray spinners, and generate a clear review artifact for the architect agent.

**Checklist & Verification Commands:**
1. Run localization generator if any ARB keys were added:
   ```powershell
   Set-Location -LiteralPath 'D:\AndroidScan\gallary\mobile'
   flutter gen-l10n
   ```
2. Audit for remaining anti-patterns across modified screens:
   - Zero `LoadingBox()` on root tabs (`Photos`, `People`, `Search`, `Studio`) or `PersonDetailScreen` once data exists.
   - Zero `showDialog(barrierDismissible: false)` in `magic_organize_flow.dart`.
   - Zero nested `DefaultTabController` inside `person_detail_screen.dart`.
   - Test narrow viewport (`320x568`) and large text (`textScaler: 1.3`) in widget tests for `PeopleScreen`, `PersonDetailScreen`, `StudioScreen`, `ExploreScreen`, and `ControlCenterSheet` — zero `RenderFlex overflowed` errors.
3. Run static analysis on all touched files:
   ```powershell
   flutter analyze --no-pub lib/core/theme.dart lib/library_providers.dart lib/providers.dart lib/ui/ lib/features/shell/ lib/features/library/ lib/features/media/media_chrome.dart lib/features/inspector/media_inspector.dart lib/features/people/people_screen.dart lib/features/people/person_detail_screen.dart lib/features/review/ lib/features/explore/explore_screen.dart lib/features/studio/studio_screen.dart lib/features/reface/reface_screen.dart lib/features/photo_edit/photo_edit_screen.dart lib/features/settings/
   ```
   Expected: **0 errors, 0 warnings** (existing Flutter SDK `material.dart` deprecation infos only).
4. Run comprehensive Flutter test suites (excluding only the 2 pre-existing known broken files `test/domain/scan_engine_test.dart` and `test/features/reface_identity_bundle_integration_test.dart`):
   ```powershell
   flutter test --no-pub test/core/router_test.dart test/ui/ test/features/shell_test.dart test/features/library_test.dart test/features/scan_invite_strip_test.dart test/features/native_gallery_instant_test.dart test/features/viewer_gestures_test.dart test/features/media_screen_native_player_test.dart test/features/inspector/ test/features/people_test.dart test/features/people_simplified_ux_test.dart test/features/people_focus_mode_test.dart test/features/characters_test.dart test/features/person_media_action_sheet_test.dart test/features/quick_review_test.dart test/features/review_test.dart test/features/smart_collect_screen_test.dart test/features/bodies_screen_test.dart test/features/actions_screen_test.dart test/features/marks_ui_test.dart test/features/studio_test.dart test/features/results_screen_test.dart test/features/reface_v2_photo_lora_test.dart test/features/reface_v2_video_test.dart test/features/reface_all_faces_test.dart test/features/reface_direct_identity_test.dart test/features/dfm_train_screen_test.dart test/features/photo_edit_screen_test.dart test/features/photo_edit_navigation_test.dart test/features/settings_hub_test.dart test/features/scan_and_settings_test.dart test/features/connection_screen_test.dart test/features/storage_screen_test.dart test/features/background_test.dart test/features/redesign_ux_test.dart test/features/redesign_screens_test.dart test/domain/magic_organize_test.dart
   ```
5. Update `D:\AndroidScan\gallary\docs\ANTIGRAVITY_HANDOFF.md` with a concise, honest summary of:
   - Every file created/modified
   - Exact test suites run and exact pass/fail counts
   - Any widget test expectations updated and why
   - Confirmation that backend, schema v24, real media/workspace, and APK/server state were left untouched.
6. Write a structured **Execution Report** at `docs/plans/2026-12-08-mobile-ui-ux-rebuild-report.md` so the architect agent can review every phase systematically.
