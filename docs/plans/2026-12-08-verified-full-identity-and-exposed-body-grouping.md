# Verified Full-Identity Fingerprint (Face + Exposed Body + Morphology + Session) Plan

**Date:** 2026-12-08
**Status:** Approved & In Implementation

## Goal
Leverage a user's manually verified/named people (e.g., ~300 reviewed photos per person spanning faces, full bodies, back views, nude/partial-nude shots, and close-up exposed body regions) to:
1. Build a richer **Golden Face Fingerprint** for verified people (more sub-prototypes, no diversity penalty, protected confirmed views).
2. Cover **close-up / partial exposed-body shots** where YOLO-Pose finds no full human body by creating a synthetic exposed body box from NudeNet regions (`body_embeddings.py`, `engines.py`, and `EmbeddingBackfill`).
3. Build an on-device **Multi-Signal Exposed Body & Session Fingerprint** (`VerifiedBodyMatcher`) combining already-installed `DINOv2 ViT-S/14` (`chest_embedding`, `buttocks_embedding`), `morphology` (`skin_tone_lab`, `breast_span_ratio`, `buttocks_span_ratio`, `areola_contrast`, `micro_marks`), `osnet_v1`, and shooting-session/video continuity (`taken_at` / `media_id`).
4. Preserve **LoRA purity**:
   - **Auto-Link (`body_session`)** ONLY when multi-signal consensus holds: sole verified person in the same video or ±20 min session + strong visual match (DINOv2 exposed region or OSNet) + rival margin + zero skin-tone/morphology veto.
   - **Body Collector (Smart Collect -> Bodies & Exposed tab)** surfaces same-session, strong cross-session, and possible matches with clear reason badges for 1-tap `Confirm All` / `Reject`, feeding confirmations straight back into the person's fingerprint.
5. Add a **Body & Exposed Fingerprint Backfill Card** in Settings (mirroring the GlintR100 upgrade card) with single-pass `/v1/analyze/sensitive?embeddings=true`, close-up synthetic body creation, pause/resume, and Foreground Service keep-alive.

## Architecture & File Changes

### 1. PC Engine & Contract (`the app/`)
- `the app/mobile_api/contract/openapi.yaml`: add optional `verified: boolean` (default `false`) on `GroupingModel`.
- `the app/person_linking.py`:
  - Add `verified: bool = False` to `PersonModel`.
  - Disable `identity_penalties` for `verified` models in `match_faces` so genuine wide pose diversity does not penalize matching.
- `the app/grouping_core.py`:
  - Parse optional `verified` flag in `snapshot_from_request` and `snapshot_from_binary`.
  - Build up to `max_k = 12` sub-prototypes (on v1 and v2) for `verified` models in `plan()`.
- `the app/body_embeddings.py`:
  - Add `synthetic_exposed_body_box(regions, width, height, pad=0.20, min_score=MIN_SCORE)` for close-up exposed shots with no YOLO body box.
- `the app/mobile_api/engines.py`:
  - In `_sensitive_for`, when `wants_embeddings` and `res.bodies` & `res.characters` are empty and unassigned exposed regions exist, attach a synthetic `partial` body so close-ups receive `chest_embedding`, `buttocks_embedding`, `morphology`, and a crop JPEG.
- Tests: extend `test_grouping_core.py` and `test_body_embeddings.py`.

### 2. Mobile Golden Face Inputs & Body Backfill (`mobile/lib/`)
- `mobile/lib/data/api/dtos/grouping.dart`: optional `bool verified = false` on `GroupingModel` (omitted when `false` in JSON & binary metadata to preserve golden compatibility).
- `mobile/lib/domain/grouping/grouping_inputs.dart`:
  - Mark named or `>= 3`-confirmed people as `verified = true`.
  - For verified people, relax outlier trim floor (`0.22` vs `0.30`) while keeping all confirmed faces untrimmed.
  - Add `'body_session'` to `_derivedLinks`.
- `mobile/lib/domain/grouping/person_collector_service.dart`:
  - Use `maxK = 12` sub-prototypes for large verified people (`>= 30` faces).
- `mobile/lib/domain/sensitive/embedding_backfill.dart`:
  - Support unified single-request backfill (`sensitive_version == 0` OR `body_embedding_version == 0` via `/v1/analyze/sensitive?embeddings=true`), storing both `sensitive_regions` and body embeddings in one pass.
  - Support synthetic close-up `bodies` creation (`extent = 'partial'`) when `bodies.isEmpty` and exposed regions (`score >= 0.5`) exist, including optional crop cutting.
  - Add `BodyBackfillSummary`, `BodyBackfillProgress`, `watchSummary()`, `progressStream`, `pause()`, and optional `ScanKeepAlive`.

### 3. On-Device Multi-Signal Verified Body Matcher (`mobile/lib/domain/grouping/verified_body_matcher.dart`)
- Pure isolate math + DB orchestration:
  - Builds `VerifiedBodyProfile` per verified person from confirmed face-linked bodies and `manual` bodies (never derived links): chest DINOv2 multi-prototype, buttocks DINOv2 multi-prototype, OSNet bank, `skin_tone_lab` profile, `kpts` span ratios, `micro_marks` mole constellations, and `taken_at`/video session anchors.
  - Scores every unassigned faceless person body (`hidden = 0`, `ownership != 'none'`, not in `body_rejections` / `body_distinct` / same-frame conflict).
  - Enforces strict `skinVeto` (`dSkin > 18.0`), `morphVeto`, and rival margin protection.
  - `applyAutoLinks()`: clears old `body_session` derived links (preserving `manual`), applies high-confidence sole-person same-session/same-video multi-signal links as `link_method = 'body_session'`.
  - `publishSuggestions()`: publishes strong cross-session matches to `review_body_links` (`method = 'exposed_body'`, `INSERT OR IGNORE`).
  - `scanForPerson(personId)`: returns `BodyCollectSnapshot` (`sameSession`, `strongMatch`, `possible`) with human-readable match reasons (`Session`, `Chest`, `Lower`, `Skin`, `Moles`, `OSNet`).
  - `commitBatch(personId, acceptBodyIds, rejectBodyIds)`: links accepted bodies as `'manual'` (checking frame conflicts), records `body_rejections` for rejected bodies, notifies `PeopleRepository` active-learning cascade, and rescans.

### 4. Wiring & UI (`mobile/lib/`)
- `mobile/lib/domain/grouping/plan_applier.dart`: include `'body_session'` in derived link cleanup (keeping `appearance`, `event_outfit`, and raw `body_reid` suggestion-only).
- `mobile/lib/domain/grouping/grouping_runner.dart`: call `VerifiedBodyMatcher(_db).applyAutoLinks()` after `relinkBodies()` and `publishSuggestions()` after `replaceAll(review)` for `kind == 'person'`.
- `mobile/lib/library_providers.dart`: wire `verifiedBodyMatcherProvider`, `bodyKeepAliveProvider`, `bodyBackfillSummaryProvider`, `bodyBackfillProgressProvider`, and pass `FileStore` + `SensitiveStore` + `keepAlive` into `embeddingBackfillProvider`.
- `mobile/lib/features/people/smart_collect_screen.dart`: add **Faces** / **Bodies & Exposed** segmented view with `Same Session`, `Strong Match`, and `Possible` bands, reason badges, full-photo inspection, and 1-tap `Confirm` / `Reject`.
- `mobile/lib/features/settings/library_settings_screen.dart`: add `_BodyFingerprintUpgradeCard` under `_GlintUpgradeCard`.
- `mobile/lib/l10n/app_en.arb` + `flutter gen-l10n`.

## Verification Plan
- PC Python tests: `validate_contract.py`, `test_grouping_core.py`, `test_body_embeddings.py`, `test_mobile_api_contract.py`, `test_mobile_sensitive.py`, `test_mobile_stateless.py`, `test_body_association.py`, `test_event_linking.py`.
- Mobile Flutter tests: new `verified_body_matcher_test.dart`, updated `embedding_backfill_test.dart`, `magic_organize_test.dart`, `grouping_runner_test.dart`, `smart_collect_screen` / `scan_and_settings_test.dart`, plus `flutter analyze --no-pub`.
