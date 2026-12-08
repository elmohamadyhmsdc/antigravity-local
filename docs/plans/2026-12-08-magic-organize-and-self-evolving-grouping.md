# Magic Organize & Self-Evolving Dual-Model Grouping Design

Date: 2026-12-08
Target Branch: `main` (direct workspace execution, no separate worktrees)

## Goal
Provide a single **Magic Organize** action and a **self-improving active-learning feedback loop** that:
1. Uses dual-model face consensus (`buffalo_l@1` + `glintr100@1`) across **every** grouping, duplicate-merge, doubt-audit, and video-track stage.
2. Runs bounded **multi-pass convergence** so each wave of confident matches and provisional merges immediately strengthens person multi-prototypes and pulls in the next wave of faces/bodies.
3. Evolves both **face** and **body** (`OSNet` + `weak_face` + `face_body` + confirmed anchors) fingerprints cleanly with LoRA-grade purity (no clothing-only auto-linking).
4. Automatically cascades in the background after manual `Accept` / `Confirm` / `Merge` / `Link body` actions and shows live feedback in Review as the Review count shrinks on its own.

## Architecture

### 1. PC Grouping Engine (`the app/person_linking.py`, `the app/grouping_core.py`)
- **Dual-model `person_pair_score(a, b)`**:
  - When both `PersonModel` instances carry `proto_v2` and `members_v2`, compute `s_v1` and `s_v2` identically, veto strong disagreement (`min(s_v1, s_v2) < 0.25 -> min(s_v1, s_v2)`), else blend `0.45 * s_v1 + 0.55 * s_v2`.
  - Automatically upgrades `suggest_merges`, `auto_merge_people`, `people_merge_threshold`, `_merge_alike_groups`, and `_known_person_for`.
- **Robust `auto_merge_people` member support check**:
  - Use `identity_scores_dual` when both people have `members_v2` / `proto_v2`.
  - For small clusters (`<= 3` members): keep strict `min(scores) >= params.match_auto` and zero vetoes.
  - For larger clusters (`>= 4` members): require `median(scores) >= params.match_auto`, `percentile(scores, 10) >= params.suggest`, and zero disagreement vetoes among the top half of members. This stops a single blurry/profile outlier from blocking valid duplicate merges while preserving strict purity against false merges.
- **Dual-model `_known_person_for` and `_merge_alike_groups`**:
  - Build `proto_v2` / `members_v2` on candidate clusters when `emb_v2` / `e2` is provided so newly clustered groups fold into known people and merge alike groups using both models.
- **No OpenAPI breaking changes**: All wire fields and `BodyLink.method` enums remain 100% contract-compatible and existing golden fixtures remain byte-identical.

### 2. Mobile Domain (`mobile/lib/domain/`)
- **Dual-model `DoubtAudit` (`doubt_audit.dart`)**:
  - Load `glint_embedding` and `glint_model_id` alongside `embedding`.
  - Score outlier checks and better-home suggestions with dual-model consensus (`0.45 * s1 + 0.55 * s2` with disagreement veto `< 0.25 -> min(s1, s2)` when both face and person have GlintR100 vectors). Valid profiles confirmed by GlintR100 are no longer falsely flagged as doubtful.
- **Dual-model Video Track Propagation (`plan_applier.dart`)**:
  - `_matchingTrackViews()` loads optional `glint_embedding` / `glint_model_id` and scores candidate-vs-anchor using dual-model consensus with disagreement veto (`min < 0.25` blocks propagation).
- **Iterative Multi-Pass Convergence (`grouping_runner.dart`)**:
  - Round 1 runs up to `groupingMaxConvergencePasses = 4` iterations when `!incremental`, repeating as long as a pass makes progress (`assigned > 0 || newPeople > 0 || merged > 0`).
- **One-Tap `MagicOrganize` Orchestrator (`mobile/lib/domain/grouping/magic_organize.dart`)**:
  - Streams live `MagicOrganizeProgress(stage, stepIndex, totalSteps)` across 5 stages:
    1. Hide tiny/crowd background faces (`BackgroundFaces.find` + `hide`), retaining IDs for Undo.
    2. Enable `peopleFocusMode = true` (Focus: Main) so minor unnamed transient strangers stay out of daily Review.
    3. Rebuild provisional unnamed groups + multi-pass dual-model face convergence (`GroupingRunner.rebuild()`).
    4. Repair/link bodies + refresh body/exposed suggestions (included inside `rebuild()`).
    5. Summarize exact before/after metrics (`reviewBefore`, `reviewAfter`, `backgroundHidden`, `assigned`, `newPeople`, `peopleMerged`, `facesRepaired`, `bodiesLinked`, `hiddenFaceIds`).
- **Self-Evolving Feedback Cascade (`people_repository.dart`, `app.dart`, `library_providers.dart`)**:
  - `PeopleRepository.mergePeople` & `mergeMany` now trigger `_requestGrouping()` by default (`requestFeedback: true`), while automatic internal merges (`GroupingRunner._applyMerges`) pass `requestFeedback: false`.
  - `app.dart` `_sortFeedback` records `reviewBefore` and `reviewAfter`, runs `grouping.run()` (which converges across multiple passes + links bodies + updates Review), and emits a `GroupingCascadeNotice` via `groupingCascadeNoticeProvider` whenever faces/merges/bodies were auto-learned or Review shrunk.

### 3. Mobile UI & Localization (`mobile/lib/features/`, `mobile/lib/l10n/`)
- **`mobile/lib/features/review/magic_organize_flow.dart`**:
  - Reusable `runMagicOrganize(context, ref)` presenting a live non-janky progress dialog (5 clear stages) followed by a clear result summary sheet/snackbar with **Undo** for hidden background faces.
  - Reusable `CascadeLearnedBanner` widget displaying live auto-learned progress inside `QuickReviewScreen` and `ReviewScreen`.
- **Entry points**:
  - **People screen**: prominent Magic Wand action button (`people-magic-organize`) in AppBar.
  - **Quick Review & Review screens**: upgrade the top Magic Wand button (`review-sort-now`) to run `runMagicOrganize` (single magical action) + display `CascadeLearnedBanner`.
  - **Library Settings → Grouping**: add `Magic Organize` tile (`settings-magic-organize`) and a post-completion **"Magic Organize now"** CTA directly inside `_GlintUpgradeCard` when all faces are upgraded.
- Update `mobile/lib/l10n/app_en.arb` and regenerate `app_localizations*.dart` via `flutter gen-l10n`.

## Verification Plan
- Python (from empty scratch directory, `PYTHONPATH=D:\AndroidScan\gallary\the app`):
  - `test_grouping_core.py` (including new dual-model `person_pair_score`, `auto_merge_people` outlier tolerance + veto, and `_known_person_for` v2 tests)
  - `test_mobile_api_contract.py`, `test_mobile_stateless.py`, `test_body_association.py`, `test_event_linking.py`
  - `mobile_api/contract/validate_contract.py`
- Flutter (`D:\AndroidScan\gallary\mobile`):
  - `flutter gen-l10n`
  - `flutter analyze --no-pub` on all modified/created files
  - `flutter test --no-pub` on existing + new domain/UI suites (`grouping_runner_test`, `magic_organize_test`, `doubt_audit_glint_test`, `quick_review_test`, `review_test`, `people_test`, `scan_and_settings_test`, `grouping_test`).
