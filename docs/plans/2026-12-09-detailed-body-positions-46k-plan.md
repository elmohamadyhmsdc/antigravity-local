# Detailed Body Positions, Auto Sub-Clustering & PC Semantic Upgrade (46k Scale) Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans or superpowers:subagent-driven-development to implement this plan task-by-task.

**Goal:** Upgrade the Body Positions system from 11 broad single-select tags (capped at 400 bodies) into a 46,000-body-ready, ultra-detailed position taxonomy (~55 geometric + multi-person tags, multi-filter AND queries, infinite pagination), automatic visual sub-clustering inside every major position with 1-tap user naming for unnamed clusters, and an optional PC `Florence-2` semantic position backfill card.

**Architecture:** Three layered subsystems that compose cleanly without rescanning existing photos or breaking schema v24:
1. **On-Device Detailed Geometry & Indexed Tagging (`mobile/` + Python parity `the app/pose_filters.py`):** Expands `pose_rules.dart` with `detailedPoseTags()` (51 single-body tags across 5 dimensions: Posture/Sub-Posture, Orientation, Legs, Arms, Framing) and `group_poses.dart` (8 multi-person interaction tags). Stores indexed tag rows in idempotent SQLite tables (`body_pose_tags`, `pose_auto_clusters`, `pose_auto_cluster_members`, `body_pose_semantics`) created in `AppDatabase._createPoseTables()` (`onCreate` + `beforeOpen`, keeping Drift schema v24). Replaces `LIKE '%,tag,%'` and `LIMIT 400` with indexed AND-filter queries and cursor/offset pagination (60 items/page).
2. **Scalable 2-Stage Auto Sub-Clustering (`mobile/lib/domain/pose/pose_auto_clusterer.dart`):** Runs in a Dart `Isolate` in `O(N × K)` time (< 3 s for 46k bodies) per parent bucket (`standing`, `sitting`, `lying`, `low_bending`, `other`, plus `upper_only`), forming tight visual clusters (similarity ≥ 0.80, coverage ≥ 0.72), selecting 4 representative preview crops per cluster, persisting them for 0 ms UI open, and letting users 1-tap **Name** (promoting into `pose_categories` + `body_pose_matches`) or **Hide/Dismiss** any unnamed cluster.
3. **Optional PC Semantic Position Upgrade (`the app/pose_semantics.py` + `mobile/lib/domain/pose/pose_semantics_backfill.dart`):** Reuses the already-installed `the app/models/florence-2-base-nsfw-v2-ext` inside a persistent `venv_ai` worker (auto-unloaded on Studio job start), exposed via stateless batched `POST /v1/analyze/pose_semantics` (1–16 body crops per call) and `engines.pose_semantics`. Mobile runs a pausable, foreground-service-backed `PoseSemanticsBackfill` card in Settings → AI Accuracy Upgrades, persisting `source = 'ai'` tags + searchable `summary` in `body_pose_semantics` (included in `.agbackup`).

**Tech Stack:** Flutter / Dart (Riverpod, Drift + SQLCipher, `Isolate.run`), Python 3.10 (`venv` FastAPI/OpenAPI + `venv_ai` PyTorch FP16 `Florence-2`), OpenAPI 3.1 contract + fixtures.

---

## Non-Negotiable Guardrails & Invariants

1. **Zero forced rescan & zero new model downloads:**
   - Phases 1–3 work 100% locally on the user's already-scanned 46,000 bodies (`bodies.kpts`, `bodies.extent`, `faces.yaw/pitch/roll`, `sensitive_regions`).
   - Phase 4 strictly reuses the already-installed `the app/models/florence-2-base-nsfw-v2-ext` in `venv_ai` (never imported into main `venv` to avoid the `onnxruntime-gpu` heap corruption `0xc0000374`).
2. **Preserve existing data & schema stability:**
   - Keep `AppDatabase.currentSchemaVersion = 24` by creating the 4 auxiliary pose tables/indexes idempotently in `_createPoseTables()` (`onCreate` + `beforeOpen`), avoiding risky `ALTER TABLE` or Drift codegen churn.
   - `body_pose_semantics` is added to `backupTables` right after `bodies` so PC AI upgrade work survives `.agbackup` export/restore; older backups without it restore cleanly with 0 rows.
   - `body_pose_tags` (`source = 'geo'`) and `pose_auto_clusters` are local caches rebuilt on demand; rebuilding `'geo'` rows MUST NEVER delete `'ai'` rows or user-named `pose_categories`.
3. **Preserve backward compatibility:**
   - Keep `tierATags(Pose)` returning the exact 11 original tags so `pose_cases_test.dart` and `pose_test.dart` stay green; add `detailedPoseTags(...)` alongside it.
   - Keep existing `PoseTag.posture`, `PoseTag.arms`, `PoseTag.orientation` constants for `rankCandidates(strict: true)` compatibility; add `PoseDetailTag` / `PoseDimension` / `PoseFamily` registries for the expanded taxonomy.
   - Preserve `the app/data/`, `the app/mobile_workspace/`, and all uncommitted local changes on `main`.
4. **46,000-body performance budgets:**
   - Tag count aggregation across 46k bodies: `< 25 ms` (single `GROUP BY tag` on indexed `body_pose_tags`).
   - Multi-tag AND filter query (e.g. 3–4 tags + optional personId + page of 60): `< 20 ms`.
   - Full `PoseIndex.rebuild()` (46k bodies in batches of 800 on Dart Isolate): non-blocking, progress-streamable, ~3–6 s total.
   - Full `PoseAutoClusterer.rebuildAll()` (46k bodies in `O(N × K)` on Dart Isolate): `< 5 s`, bounded memory (`<= 30 MB` peak).

---

## Complete Taxonomy Reference (67 Built-in Tags + Unlimited Unnamed/Named Clusters)

### Single-Body Geometric Tags (`source = 'geo'`, instant on-device)

| Dimension | Family / Group | Tag ID | Geometric Rule (pixel-space after denormalisation) |
|---|---|---|---|
| **Posture — Standing** | `standing` | `standing` | Existing Tier-A standing (`phi < 25°`, knees `> 155°`, `hip.y < knee.y < ankle.y`) |
| | | `standing_straight` | `standing` + `phi < 10°` + ankle span `< 1.35 * hipWidth` |
| | | `standing_wide` | `standing` + ankle span `>= 1.55 * hipWidth` |
| | | `standing_leaning` | `standing` + `10° <= phi < 25°` (hip-shifted / contrapposto / leaning) |
| | | `standing_stride` | `phi < 25°`, `legsPossible`, ankles visible, ankle span `> 0.55 * legLen`, one knee `115°..165°` |
| | | `standing_one_leg` | `phi < 25°`, `ankleRulesPossible`, one leg straight (`> 155°`) + other ankle raised above standing ankle by `> 0.30 * torso` |
| **Posture — Sitting** | `sitting` | `sitting` | Existing Tier-A sitting |
| | | `sitting_upright` | `sitting` + `phi < 15°` |
| | | `sitting_reclined` | `legsPossible`, `15° <= phi < 45°`, shoulderMid behind/leaning away from knees + knee bent `65°..145°` |
| | | `sitting_forward` | `sitting` + `15° <= phi < 35°` + shoulderMid closer horizontally to knees than hipMid |
| | | `sitting_legs_apart` | `sitting` + knee span `>= 1.45 * hipWidth` (or ankle span `>= 1.65 * hipWidth`) |
| | | `sitting_legs_crossed` | `sitting` + ankles/knees crossed (opposite-side horizontal swap vs hips, or `dist(lAnkle, rKnee) < 0.35 * torso`) |
| | | `sitting_floor` | `sitting` + `|hipMid.y - min(lAnkle.y, rAnkle.y)| < 0.45 * torso` (hips at ankle level) |
| **Posture — Lying** | `lying` | `lying` | Existing Tier-A lying (`phi > 60°`) |
| | | `lying_supine` | `lying` + (frontal face / eyes+nose visible OR `exposedChest && !exposedButtocks`) + wide shoulders (`>= 0.45 * torso`) |
| | | `lying_prone` | `lying` + (`isBack` OR (no face + nose/eyes `< 0.2`) OR (`exposedButtocks && !exposedChest`)) |
| | | `lying_side` | `lying` + (`isProfile` OR shoulder span `< 0.40 * torso`) |
| | | `lying_propped` | `42° <= phi <= 65°` + hips & shoulders visible + (elbow/wrist below shoulder supporting weight OR legs extended horizontally) |
| | | `lying_legs_bent` | `lying` + at least one knee angle `< 125°` |
| | | `lying_legs_up` | `lying` + at least one ankle/knee strictly higher (`y` smaller) than `hipMid.y - 0.35 * torso` |
| | | `lying_legs_spread` | `lying` + knee/ankle separation perpendicular to spine `>= 1.45 * hipWidth` |
| **Posture — Low & Bending** | `low_bending` | `bent` | Existing Tier-A bent (`25° <= phi <= 60°`) |
| | | `bent_forward` | `25° <= phi <= 65°` + legs straight/near-straight (`knee > 135°`) + `angle(shoulder, hip, knee) < 125°` |
| | | `bent_deep` | `phi > 50°` + `angle(shoulder, hip, knee) < 95°` + standing ankles below hips |
| | | `squatting` | `legsPossible`, both visible knees `< 85°` + `|hipMid.y - ankleMid.y| < 0.65 * torso` + `phi < 45°` |
| | | `kneeling` | `legsPossible`, `phi < 35°`, thighs vertical (`|hip.x - knee.x| < 0.40 * torso`, `knee.y > hip.y`), knees sharply bent `< 95°` with ankles tucked behind/near hip height or unseen |
| | | `all_fours` | `phi >= 50°`, knees below hips (`knee.y > hip.y + 0.15 * torso`), knee bent `< 125°`, wrists below shoulders (`wrist.y > shoulder.y + 0.15 * torso`) |
| | | `arched_back` | `hasShoulders && hasHips`, torso visible, head tilted back or chest pushed forward (nose behind/above shoulder-hip axis + elbows/arms back or high `pitch > 15°`) |
| **Orientation** | `orientation` | `frontal`, `profile`, `back` | Existing Tier-A orientation rules |
| | | `three_quarter` | `faceYaw` in `[25°, 60°]` OR (`0.35 * torso <= shoulderWidth < 0.60 * torso` with face visible) |
| | | `profile_left` | `profile` + subject facing left (`faceYaw < -60°` or `nose.x < shoulderMid.x`) |
| | | `profile_right` | `profile` + subject facing right (`faceYaw > 60°` or `nose.x > shoulderMid.x`) |
| | | `over_shoulder` | Back/profile torso (`shoulderWidth < 0.55 * torso` or back shoulders) WITH visible face looking toward camera (`faceYaw != null && |faceYaw| < 45°`) |
| | | `upside_down` | `hasShoulders && hasHips` and `shoulderMid.y > hipMid.y + 0.25 * torso` |
| **Legs** | `legs` | `legs_together` | Knees & ankles visible, knee span `< 0.75 * hipWidth` and ankle span `< 0.90 * hipWidth` |
| | | `legs_apart` | Knee span `>= 1.35 * hipWidth` OR ankle span `>= 1.60 * hipWidth` |
| | | `legs_crossed` | Left/right ankle or knee horizontal order inverted relative to hips |
| | | `knees_bent` | Both visible knees `< 125°` |
| | | `one_knee_up` | One knee `< 110°` and raised higher than the other knee by `> 0.25 * torso` while other leg is extended (`> 145°`) |
| | | `splits_straddle` | Wide hip opening: `angle(lKnee, hipMid, rKnee) >= 120°` or ankle span `>= 2.4 * torso` |
| | | `leg_raised` | One ankle higher than `hipMid.y` (or within `0.15 * torso` of hip height while other leg is down) |
| **Arms** | `arms` | `arms_up`, `one_arm_up`, `arms_spread`, `hands_on_hips` | Existing Tier-A arm rules |
| | | `hands_behind_head` | Both wrists within `0.45 * torso` of nose/ears + both elbows `< 115°` and wider than shoulders |
| | | `arms_crossed` | Both wrists between shoulder-y and hip-y, each wrist closer to opposite shoulder than its own shoulder |
| | | `hand_to_face` | At least one wrist within `0.35 * torso` of nose/eyes/ears |
| | | `hands_together` | `dist(lWrist, rWrist) < 0.28 * torso` with wrists below shoulders |
| | | `arms_down` | Both wrists below hip/mid-torso (`wrist.y > shoulder.y + 0.55 * torso`), elbows `> 145°`, wrist span `< 1.6 * shoulderWidth` |
| | | `hands_on_thighs` | Wrists within `0.35 * torso` of knee/mid-thigh |
| | | `arms_supporting` | Both wrists below shoulders (`wrist.y > shoulder.y + 0.35 * torso`) during `lying` / `all_fours` / `sitting` / `bent` with straight/braced arms (`> 135°`) |
| **Framing** | `framing` | `extent_full` | `extent == 'full'` |
| | | `extent_knee` | `extent == 'knee'` |
| | | `extent_upper` | `extent == 'upper'` |
| | | `extent_closeup` | `extent == 'head' || extent == 'partial'` |

### Multi-Person Tags (`group_poses.dart`, photos with ≥ 2 bodies)
- `duo` (exactly 2 bodies), `group` (≥ 3 bodies), `lineup` (side-by-side level shoulders), `all_facing` (all facing camera), `close_contact` (box IoU > 0.25 or torso centers within `0.85 * medianTorso`), `side_by_side_sitting` (≥ 2 sitting), `mixed_heights` (at least one standing & one sitting/lying/kneeling), `facing_each_other` (2 faces with opposite yaws pointing toward each other), `one_behind_other` (horizontal overlap > 0.45 with vertical shoulder offset).

### PC Semantic AI Tags (`source = 'ai'`, optional Florence-2 upgrade)
- **Surfaces / Scenes (8):** `on_bed`, `on_couch`, `on_chair`, `on_floor`, `against_wall`, `in_water`, `mirror_selfie`, `outdoors`.
- **AI Confirmed Postures / Actions (12):** `ai_kneeling`, `ai_all_fours`, `ai_squatting`, `ai_lying_back`, `ai_lying_stomach`, `ai_lying_side`, `ai_bending_over`, `ai_sitting_floor`, `ai_straddling`, `ai_stretching`, `ai_embracing`, `ai_looking_back`.

---

## Database Storage Design (Additive, Zero Schema Bump — Remains v24)

Added via `AppDatabase._createPoseTables()` called inside `onCreate` and `beforeOpen`:

```sql
-- 1. Fast indexed tag lookup for 46k+ bodies (multi-filter AND + instant GROUP BY counts)
CREATE TABLE IF NOT EXISTS body_pose_tags (
  body_id INTEGER NOT NULL REFERENCES bodies(id) ON DELETE CASCADE,
  tag TEXT NOT NULL,
  source TEXT NOT NULL DEFAULT 'geo', -- 'geo' | 'ai'
  PRIMARY KEY (body_id, tag, source)
);
CREATE INDEX IF NOT EXISTS body_pose_tags_tag_body ON body_pose_tags (tag, body_id);
CREATE INDEX IF NOT EXISTS body_pose_tags_body ON body_pose_tags (body_id);

-- 2. Persistent auto-discovered visual sub-clusters (unnamed until user names them)
CREATE TABLE IF NOT EXISTS pose_auto_clusters (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  bucket TEXT NOT NULL, -- 'standing' | 'sitting' | 'lying' | 'low_bending' | 'other' | 'upper_only'
  scale_source TEXT NOT NULL, -- 'torso' | 'shoulder'
  centroid BLOB NOT NULL, -- 34 x float32
  visible_mask INTEGER NOT NULL,
  sample_body_ids TEXT NOT NULL, -- JSON [id1, id2, id3, id4]
  body_count INTEGER NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'unnamed', -- 'unnamed' | 'promoted' | 'dismissed'
  promoted_category_id INTEGER REFERENCES pose_categories(id) ON DELETE SET NULL,
  tags TEXT NOT NULL DEFAULT '',
  ai_hint TEXT,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS pose_auto_clusters_bucket_status
  ON pose_auto_clusters (bucket, status, body_count DESC);

CREATE TABLE IF NOT EXISTS pose_auto_cluster_members (
  cluster_id INTEGER NOT NULL REFERENCES pose_auto_clusters(id) ON DELETE CASCADE,
  body_id INTEGER NOT NULL REFERENCES bodies(id) ON DELETE CASCADE,
  similarity REAL NOT NULL,
  PRIMARY KEY (cluster_id, body_id)
);
CREATE INDEX IF NOT EXISTS pose_auto_cluster_members_body
  ON pose_auto_cluster_members (body_id);

-- 3. Persistent PC Florence-2 AI pose semantics (backed up in .agbackup!)
CREATE TABLE IF NOT EXISTS body_pose_semantics (
  body_id INTEGER PRIMARY KEY REFERENCES bodies(id) ON DELETE CASCADE,
  version INTEGER NOT NULL DEFAULT 0, -- 0 = pending, >=1 = done, -1 = permanently unreadable/skipped
  tags_json TEXT NOT NULL DEFAULT '[]', -- JSON list of 'ai_*' / surface tags
  summary TEXT, -- short natural-language pose summary for search & naming hints
  updated_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS body_pose_semantics_version
  ON body_pose_semantics (version, body_id);
```

And in `mobile/lib/domain/backup/backup_service.dart`:
- Append `BackupTable('body_pose_semantics')` right after `BackupTable('bodies')`.
- After `restore()`, `PoseIndex.rebuild()` automatically rehydrates `body_pose_tags` (`'geo'` from `bodies.kpts` + `'ai'` from `body_pose_semantics.tags_json`).

---

## Phase 1 — Detailed On-Device Pose Taxonomy, Multi-Person Rules & Fast Indexed Queries

### Task 1.1: Expanded Pose Geometry Helpers & Detailed Taxonomy Rules (Dart + Python Parity)

**Files:**
- Modify: `mobile/lib/domain/pose/pose_geometry.dart`
- Modify: `mobile/lib/domain/pose/pose_rules.dart`
- Modify: `the app/pose_filters.py`
- Test: `mobile/test/domain/pose_detailed_rules_test.dart` (Create)
- Test: `the app/test_pose_filters.py` (Modify)
- Fixture: `the app/mobile_api/contract/fixtures/pose/cases.json` (Regenerate with detailed cases)

**Step 1: Write failing unit tests in `mobile/test/domain/pose_detailed_rules_test.dart`**
Cover every new family and edge case with synthetic pixel skeletons:
- Standing variants: `standing_straight`, `standing_wide`, `standing_leaning`, `standing_stride`, `standing_one_leg`.
- Sitting variants: `sitting_upright`, `sitting_reclined`, `sitting_forward`, `sitting_legs_apart`, `sitting_legs_crossed`, `sitting_floor`.
- Lying variants: `lying_supine` (frontal face + chest hint), `lying_prone` (back + buttocks hint), `lying_side` (profile/narrow shoulders), `lying_propped`, `lying_legs_bent`, `lying_legs_up`, `lying_legs_spread`.
- Low & Bending: `squatting`, `kneeling`, `all_fours`, `bent_forward`, `bent_deep`, `arched_back`.
- Orientation: `three_quarter`, `profile_left`, `profile_right`, `over_shoulder`, `upside_down`.
- Legs: `legs_together`, `legs_apart`, `legs_crossed`, `knees_bent`, `one_knee_up`, `splits_straddle`, `leg_raised`.
- Arms: `hands_behind_head`, `arms_crossed`, `hand_to_face`, `hands_together`, `arms_down`, `hands_on_thighs`, `arms_supporting`.
- Framing: `extent_full`, `extent_knee`, `extent_upper`, `extent_closeup`.
- Visibility gating: missing ankles/knees never trigger leg sub-tags; `tierATags(pose)` still returns ONLY the original 11 Tier-A tags.

**Step 2: Run test to verify failure**
Run (from `mobile/`):
```powershell
flutter test --no-pub test/domain/pose_detailed_rules_test.dart
```
Expected: FAIL (new constants and `detailedPoseTags` undefined).

**Step 3: Implement geometry helpers & `detailedPoseTags`**
- In `pose_geometry.dart`: add `hipWidth` (`dist(lHip, rHip)` when `hasHips`), `legLength` (average visible `dist(hip, knee) + dist(knee, ankle)`), `facePitch` optional field on `Pose` + `Pose.fromJson(..., facePitch: ...)`, and `pointToSegmentDist` helper.
- In `pose_rules.dart`:
  - Keep `PoseTag` original 11 constants + `all/posture/arms/orientation` untouched for backward compatibility.
  - Add `PoseDimension` enum (`posture`, `orientation`, `legs`, `arms`, `framing`, `aiContext`, `aiPosture`) and `PoseFamily` enum (`standing`, `sitting`, `lying`, `lowBending`, `other`) with canonical tag lists (`PoseTag.standingSub`, `PoseTag.sittingSub`, `PoseTag.lyingSub`, `PoseTag.lowBendingSub`, `PoseTag.orientationDetailed`, `PoseTag.legsDetailed`, `PoseTag.armsDetailed`, `PoseTag.framingDetailed`, `PoseTag.aiSurfaces`, `PoseTag.aiPostures`, `PoseTag.allDetailed`, `PoseTag.familyOf(Set<String> tags)`).
  - Implement `Set<String> detailedPoseTags(Pose pose, {bool exposedChest = false, bool exposedButtocks = false, bool guardRotatedStanding = false})`.
- Mirror `detailed_pose_tags(...)` in `the app/pose_filters.py` and add golden parity checks in `the app/test_pose_filters.py`.

**Step 4: Verify tests pass**
```powershell
# Mobile
flutter test --no-pub test/domain/pose_test.dart test/domain/pose_cases_test.dart test/domain/pose_detailed_rules_test.dart test/domain/pose_matching_precision_test.dart
# PC (from empty temp dir with PYTHONPATH="D:\AndroidScan\gallary\the app")
& "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe" "D:\AndroidScan\gallary\the app\test_pose_filters.py"
```
Expected: All pass, 0 regressions.

---

### Task 1.2: Expanded Multi-Person Interaction Rules (`group_poses.dart`)

**Files:**
- Modify: `mobile/lib/domain/pose/group_poses.dart`
- Test: `mobile/test/domain/group_poses_test.dart` (Modify)

**Step 1: Add failing tests in `group_poses_test.dart`**
- Test `duo` (2 people vs 3+ `group`), `close_contact`, `side_by_side_sitting`, `mixed_heights`, `facing_each_other`, `one_behind_other`, and ensure photos with missing keypoints never falsely emit interaction tags.

**Step 2: Implement in `group_poses.dart`**
- Add `GroupTag.duo`, `closeContact`, `sideBySideSitting`, `mixedHeights`, `facingEachOther`, `oneBehindOther` and update `GroupTag.all` and `multiPersonTags(List<GroupMember>)`.

**Step 3: Run tests**
```powershell
flutter test --no-pub test/domain/group_poses_test.dart test/domain/group_pose_matcher_test.dart
```
Expected: All pass.

---

### Task 1.3: Indexed Pose Tables (`AppDatabase`) & Fast 46k Multi-Filter + Paginated `PoseIndex`

**Files:**
- Modify: `mobile/lib/data/db/app_database.dart` (add `_createPoseTables()`, call from `onCreate` and `beforeOpen`)
- Modify: `mobile/lib/domain/backup/backup_service.dart` (add `BackupTable('body_pose_semantics')` after `bodies`)
- Modify: `mobile/lib/domain/pose/pose_descriptor.dart` (bump `poseFeatureVersion = 3` so existing 46k rows rebuild once with detailed tags)
- Modify: `mobile/lib/domain/pose/pose_index.dart`
- Test: `mobile/test/domain/pose_index_test.dart` (Modify)
- Test: `mobile/test/data/pose_index_46k_query_test.dart` (Create)

**Step 1: Write failing tests**
- Test `body_pose_tags` index creation (`EXPLAIN QUERY PLAN` confirms index usage on `body_pose_tags_tag_body`).
- Test `PoseIndex.rebuild()` writes both `body_pose_features` AND `body_pose_tags` (`source = 'geo'`), reads `exposedChest`/`exposedButtocks` from `sensitive_regions` + `faces.pitch`, and **preserves** existing `source = 'ai'` rows in `body_pose_tags`!
- Test `PoseIndex.queryBodies(tags: {'lying', 'lying_prone', 'back'}, personId: ..., limit: 60, offset: 0)` returns exact paginated slice AND `countBodies(tags: ...)` returns exact total count without any 400 cap!
- Test `PoseIndex.tagCounts(activeTags: {'lying'}, personId: ...)` returns **faceted co-occurrence counts** (i.e., given `lying` is selected, how many bodies also match `lying_supine`, `lying_prone`, `back`, `legs_spread`, `extent_full`, etc.!).
- Test `PoseIndex.familyCounts(personId: ...)` returns counts for `standing`, `sitting`, `lying`, `low_bending`, `other` (bodies with `kpts` that match none of the 4 core families).
- Test `BackupService` exports and restores `body_pose_semantics`, and restores older backups lacking `body_pose_semantics` cleanly.

**Step 2: Implement `_createPoseTables()` and upgraded `PoseIndex`**
- In `app_database.dart`: add `_createPoseTables()` creating `body_pose_tags`, `pose_auto_clusters`, `pose_auto_cluster_members`, `body_pose_semantics` + indexes.
- In `pose_index.dart`:
  - Update `rebuild({int batch = 800, void Function(int done, int total)? onProgress, bool Function()? shouldContinue})`:
    - Query `b.id, b.kpts, b.extent, m.width, m.height, f.yaw, f.pitch`, plus `EXISTS` flags for active exposed chest / lower regions in `sensitive_regions`.
    - Run `_buildIsolated(jobs)` to compute `PoseFeature` + `detailedPoseTags(...)`.
    - In one transaction per batch: upsert `body_pose_features`, replace `DELETE FROM body_pose_tags WHERE body_id IN (...) AND source = 'geo'`, insert new `'geo'` tag rows, and sync any existing `body_pose_semantics.tags_json` into `source = 'ai'` if missing.
  - Add `queryBodies({Set<String> tags = const {}, String? family, String? textQuery, int? personId, int limit = 60, int offset = 0})` returning `({List<int> ids, int total})` using SQL `EXISTS` / `INNER JOIN` on `body_pose_tags` (and `body_pose_semantics.summary LIKE ?` when `textQuery` is set).
  - Add `tagCounts({Set<String> activeTags = const {}, String? family, int? personId})` using indexed `GROUP BY t.tag`.
  - Add `familySampleCrops({int? personId})` returning up to 4 sample crop paths + count per family.
  - Keep existing `bodiesWithTag(String tag, ...)` delegating to `queryBodies(tags: {tag}, ...)` for 100% compatibility with existing callers/tests.

**Step 3: Run tests**
```powershell
flutter test --no-pub test/domain/pose_index_test.dart test/data/pose_index_46k_query_test.dart test/data/app_database_test.dart test/domain/backup_service_test.dart
```
Expected: All pass.

---

## Phase 2 — Scalable Auto Sub-Clustering & User Naming Workflow

### Task 2.1: `PoseAutoClusterer` — 2-Stage `O(N × K)` Visual Sub-Clustering in Dart Isolate

**Files:**
- Create: `mobile/lib/domain/pose/pose_auto_clusterer.dart`
- Modify: `mobile/lib/library_providers.dart` (register `poseAutoClustererProvider`)
- Test: `mobile/test/domain/pose_auto_clusterer_test.dart` (Create)

**Step 1: Write failing tests in `pose_auto_clusterer_test.dart`**
- Synthetic test with 6 distinct repeating pose shapes across `standing`, `lying`, and `other` (including mirrored copies of the same pose):
  - Verifies identical + mirrored poses land in the SAME cluster (`status = 'unnamed'`), while distinct poses (e.g., arms up vs arms down, frontal vs back, knees bent vs straight) land in SEPARATE clusters.
  - Verifies `sampleBodyIds` contains up to 4 closest-to-centroid bodies sorted by similarity DESC.
  - Verifies bodies already matched to a user-named `pose_categories` row are excluded from unnamed clusters (or skipped when computing unnamed clusters so named poses aren't duplicated).
  - Verifies **1-tap `promoteToNamedPose(clusterId, name, {Set<int> removed})`**:
    - Creates a permanent `pose_categories` row (copying centroid `exemplarFeature`, `exemplarMask`, `exemplarScaleSource`, `threshold: 0.78`, `exemplarBodyId: sampleBodyIds.first`) + inserts all cluster members into `body_pose_matches` (`'auto'`, `'manual'` for exemplar, `'rejected'` for removed).
    - Marks the auto-cluster `status = 'promoted'`, `promoted_category_id = newCategoryId`.
  - Verifies **`dismissCluster(clusterId)`** sets `status = 'dismissed'` and preserves dismissal across subsequent rebuilds (by matching dismissed centroid `similarity >= 0.88`).
  - Verifies **`mergeClusters(sourceId, targetId)`** combines members & recomputes centroid + top 4 samples.
  - Scale test: runs pure isolate clustering function on **10,000 synthetic 34-d descriptors** and asserts completion in `< 2000 ms` with accurate cluster count and bounded prototype cap.

**Step 2: Implement `pose_auto_clusterer.dart`**
- Data classes:
  - `PoseAutoClusterSummary({int id, String bucket, String scaleSource, List<int> sampleBodyIds, int bodyCount, String status, int? promotedCategoryId, List<String> tags, String? aiHint})`
  - `AutoClusterProgress({bool running, int doneBuckets, int totalBuckets, int clustersFound})`
- Isolate algorithm `_clusterBucket(List<_ClusterInput> items, {double matchThreshold = 0.80, double mergeThreshold = 0.88, double minCoverage = 0.72, int maxPrototypes = 64, int minClusterSize = 3})`:
  1. Sort items by `visibleCount` DESC (fullest skeletons become seeds first).
  2. **Stage 1 (Leader Pass):** For each item, compare (`comparePoses`, mirror-aware + strict orientation check so frontal never merges with back!) against existing active prototypes. If best match `>= matchThreshold && coverage >= minCoverage`, assign & update running average centroid (aligning mirrored points before averaging!); else if `prototypes.length < maxPrototypes`, seed new prototype.
  3. **Stage 2 (Merge & Medoid Pass):** Merge prototype pairs with `comparePoses(pA, pB).similarity >= mergeThreshold`; re-assign items to closest surviving prototype; discard clusters with `< minClusterSize`; compute consensus tags (tags present in `>= 60%` of members) and select top 4 highest-similarity members as `sampleBodyIds`.
  4. Pick `aiHint` from the most frequent non-empty `body_pose_semantics.summary` among the cluster's top 12 members (if PC AI upgrade has run).
- Methods on `PoseAutoClusterer`:
  - `Future<int> rebuild({String? bucket, void Function(AutoClusterProgress)? onProgress, bool Function()? shouldContinue})`
  - `Future<List<PoseAutoClusterSummary>> listClusters({String? bucket, String status = 'unnamed', int? personId, int limit = 100, int offset = 0})`
  - `Future<({List<int> ids, int total})> clusterBodies(int clusterId, {int? personId, int limit = 60, int offset = 0})`
  - `Future<int> promoteToNamedPose(int clusterId, String name, {Set<int> removed = const {}})`
  - `Future<void> dismissCluster(int clusterId)`
  - `Future<void> restoreDismissed({String? bucket})`
  - `Future<int> mergeClusters(int sourceId, int targetId)`

**Step 3: Run tests**
```powershell
flutter test --no-pub test/domain/pose_auto_clusterer_test.dart
```
Expected: All pass including the 10k-body timing assertion.

---

## Phase 3 — Detailed Positions UI, Drill-Down Navigation, Multi-Filter Bar & Infinite Pagination

### Task 3.1: Localization Strings & Pose Diagrams (`app_en.arb`, `pose_visuals.dart`)

**Files:**
- Modify: `mobile/lib/l10n/app_en.arb` + regenerate via `flutter gen-l10n`
- Modify: `mobile/lib/features/bodies/pose_visuals.dart`

**Details:**
- Add human-readable English labels (following the project's English-only UI convention in `ANTIGRAVITY_HANDOFF.md`) for all ~55 detailed single-body tags, 8 multi-person tags, 20 AI semantic tags, family titles (`Standing`, `Sitting`, `Lying`, `Low & Bending`, `Other / Unclassified`), cluster UI (`Unnamed Pose #N`, `Auto-discovered groups`, `Name this pose`, `Hide group`, `Refresh auto-groups`, `Filters (N)`, `Clear filters`, `Showing X of Y bodies`), and AI Pose Upgrade card strings.
- Extend `poseLabel(l, tag)` and `_PosePainter` in `pose_visuals.dart` to draw accurate skeleton stick diagrams for key new postures (`squatting`, `kneeling`, `all_fours`, `lying_supine`, `lying_prone`, `lying_side`, `lying_propped`, `standing_wide`, `hands_behind_head`, `arms_crossed`, `over_shoulder`, `splits_straddle`, `upside_down`, plus generic `PoseFeature` centroid rendering so every Auto Sub-Cluster can render its ACTUAL discovered average skeleton!).

---

### Task 3.2: Dedicated Position Family Drill-Down Screen & Auto-Cluster Detail Screen

**Files:**
- Create: `mobile/lib/features/bodies/pose_family_screen.dart`
- Create: `mobile/lib/features/bodies/pose_cluster_screen.dart`
- Create: `mobile/lib/features/bodies/pose_filter_bar.dart`
- Modify: `mobile/lib/features/bodies/body_naming.dart` (support naming directly from an Auto Cluster with optional `aiHint` pre-fill + preview removal!)
- Test: `mobile/test/features/pose_drilldown_and_clusters_test.dart` (Create)

**UI Architecture (`pose_family_screen.dart`):**
When user taps any family (`Standing`, `Sitting`, `Lying`, `Low & Bending`, `Other / Unclassified`) from the Poses tab or Search screen:
1. **Header + Live Count:** e.g., `Lying · 8,420 bodies` with optional person scope badge and a `Refresh groups` icon button.
2. **Sub-Positions Horizontal/Grid Strip:** All sub-postures of that family (`On Back`, `On Stomach`, `On Side`, `Propped Up`, `Legs Bent`, `Legs Up`, `Legs Spread`) with real sample crop + exact count; tapping toggles that sub-posture filter in-place (instant drill-down!).
3. **Auto-Discovered Sub-Clusters Section (`Unnamed Groups`):**
   - Shows tight visual clusters discovered inside this family (e.g., `Pose #1 · 640`, `Pose #2 · 412`, ...).
   - Each card displays: **2×2 preview collage of the 4 closest crops**, discovered consensus tags pill (e.g., `Back · Legs apart`), optional AI hint subtitle (if Florence-2 ran), **`Name` button** (`Key('cluster-name-${c.id}')`), and overflow **`Hide`** / **`Merge`**.
   - Tapping the card opens `PoseClusterScreen` showing **all paginated bodies** in that cluster, with multi-select remove + prominent **`Name this pose`** FAB/AppBar action!
   - Tapping **`Name`** opens `nameAutoPoseCluster(context, ref, cluster)` → dialog with 4-crop preview + pre-filled editable name (from `aiHint` if present, blank otherwise) → promotes to `pose_categories`, refreshes list, and shows Undo-friendly SnackBar!
4. **Faceted Multi-Filter Bar (`PoseFilterBar`):**
   - Expandable/scrollable chip groups for **Orientation**, **Legs**, **Arms**, **Framing**, and **AI Context** (when AI upgrade has tagged bodies).
   - Multi-select AND semantics with live per-chip co-occurrence counts! Chips with 0 matches in the current intersection dim or hide cleanly; active chips appear pinned at the top with `×` removal and `Clear all`.
5. **Infinite-Scroll Paginated Body Grid:**
   - Loads 60 bodies per page (`ScrollController` triggers next page at `extentAfter < 800`), zero 400-body cap!
   - Displays `"Showing 60 of 8,420"` (or total count badge) and supports full existing `SelectionCollection<int>` multiselect + `BodyInspectionSheet` on tap.

---

### Task 3.3: Upgrade `BodiesScreen` & `ExploreScreen` (46k Pagination + Multi-Filter + Unnamed Discovery Entry)

**Files:**
- Modify: `mobile/lib/features/bodies/bodies_screen.dart`
- Modify: `mobile/lib/features/explore/explore_screen.dart`
- Modify: `mobile/lib/features/explore/explore_collection_screen.dart`
- Modify: `mobile/lib/core/router.dart` (optional query support for `family=` and comma-separated `poses=`)
- Test: `mobile/test/features/bodies_screen_test.dart` (Update & expand)

**Details:**
- **`BodiesScreen` (`All` tab):**
  - Replace single `String? _tag` with `Set<String> _tags` (multi-filter AND) + `String _searchQuery` (matches AI pose summaries + saved pose names) + paginated `_ids` (60/page infinite scroll instead of `LIMIT 400` / `ids.take(400)`!).
  - Replace the single flat tag row inside `ExpansionTile` with `PoseFilterBar` grouped cleanly by dimension (Posture, Orientation, Legs, Arms, Framing, AI Context).
  - Keep all existing widget keys (`pose-chip-$tag`, `bodies-tab-all`, `bodies-tab-poses`, `body-$id`, `bodies-filters`) intact so existing tests pass!
- **`BodiesScreen` (`Poses` tab — `_CategoryList`):**
  - Top: **Your Named Poses** (`pose_categories`) with counts and rename/delete.
  - Next: **Auto-Discovered Unnamed Poses** preview strip (top unnamed clusters across the library + `"See all unnamed (N)"` button opening `PoseFamilyScreen(bucket: null, unnamedOnly: true)` so the user can name unknown poses right away!).
  - Next: **Position Families** (big visual cards for `Standing`, `Sitting`, `Lying`, `Low & Bending`, `Other / Unclassified` with exact counts + real photo crops — tapping opens `PoseFamilyScreen`!).
  - Below: Collapsible quick-access cards for **Orientation**, **Legs**, **Arms**, **Framing**, and **AI Context** (preserving `Key('pose-visual-$tag')`).
- **`BodyCategoryScreen`:**
  - Replace `ids.take(400)` with 60/page infinite scroll pagination so large named poses (thousands of bodies) show every single body!
- **`ExploreScreen` (Search tab):**
  - Show all 5 Position Families (`Standing`, `Sitting`, `Lying`, `Low & Bending`, `Unnamed Auto-Poses`) in the Movement carousel + make the top Search bar also search `body_pose_semantics.summary` and detailed tag names!

**Verification for Phase 3:**
```powershell
cd D:\AndroidScan\gallary\mobile
flutter gen-l10n
flutter analyze --no-pub
flutter test --no-pub test/features/bodies_screen_test.dart test/features/pose_drilldown_and_clusters_test.dart test/features/body_universal_naming_test.dart test/features/group_pose_ux_test.dart test/core/router_test.dart
```

---

## Phase 4 — Optional PC Semantic AI Position Upgrade (`Florence-2`)

### Task 4.1: Persistent `venv_ai` Florence-2 Pose Semantics Worker (`the app/pose_semantics.py`)

**Files:**
- Create: `the app/pose_semantics.py`
- Modify: `the app/mobile_api/engines.py` (add lazy `compute_pose_semantics(crops)` + unload in `InsightEngines.unload()` + `engines.pose_semantics` capability in `CapabilityProbe`)
- Modify: `the app/mobile_api/routes_analyze.py` (add `POST /v1/analyze/pose_semantics`)
- Modify: `the app/mobile_api/contract/openapi.yaml` + `the app/mobile_api/contract/make_fixtures.py` + `the app/mobile_api/contract/validate_contract.py`
- Test: `the app/test_pose_semantics.py` (Create)
- Test: `the app/test_mobile_api_contract.py`, `the app/test_mobile_stateless.py` (Extend)

**Architecture (`the app/pose_semantics.py`):**
- `POSE_SEMANTICS_VERSION = 1`, `MAX_POSE_CROPS = 16`.
- `model_available()`: checks `WORKER_PYTHON` (`venv_ai/Scripts/python.exe`) and `models/florence-2-base-nsfw-v2-ext/model.safetensors`.
- **Persistent Worker (`PoseSemanticsWorker`):**
  - Spawns `venv_ai/Scripts/python.exe -u pose_semantics.py --worker` once on first request and communicates line-delimited JSON over stdin/stdout pipes (so the 2.2 GB Florence-2 model loads ONCE in ~3s instead of reloading per batch!).
  - Auto-shuts down on `unload()` (called by `InsightEngines.unload()` right before any Studio job so 100% of RTX 4050 6 GB VRAM is freed!) and after 120s idle timeout.
  - Inside `--worker`: runs batched `FlorenceCaptioner` inference at `384x384` (or `512x512`) with `task="<DETAILED_CAPTION>"`, `num_beams=1`, `max_new_tokens=56` in FP16 CUDA (CPU fallback if VRAM < 1.5 GB free).
- **Deterministic Caption → Tag Extractor (`extract_pose_tags(caption: str) -> list[str]`):**
  - Pure Python regex/phrase matcher (100% unit-testable on CPU without GPU!) mapping Florence-2 captions to canonical semantic tags:
    - Surfaces: `on_bed`, `on_couch`, `on_chair`, `on_floor`, `against_wall`, `in_water`, `mirror_selfie`, `outdoors`.
    - Postures: `ai_kneeling`, `ai_all_fours`, `ai_squatting`, `ai_lying_back`, `ai_lying_stomach`, `ai_lying_side`, `ai_bending_over`, `ai_sitting_floor`, `ai_straddling`, `ai_stretching`, `ai_embracing`, `ai_looking_back`.
  - Returns `{"tags": sorted_tags, "summary": clean_summary}` per crop (or `None` if an individual crop fails to decode).
- **Route (`POST /v1/analyze/pose_semantics`):**
  - Multipart `crops` (1..16 JPEG/PNG body crops, ≤ 4 MB each).
  - Checks `_require_pose_semantics_model(ctx)` (409 `model_missing` if unavailable), `ctx.gpu.require_free()`, acquires `ctx.compute_lock`.
  - Stateless: closes all uploads before GPU work, stores zero files on disk.
  - Response: `{"model_version": 1, "bodies": [{"tags": [...], "summary": "..."} | null]}`.

**Verification for Task 4.1:**
```powershell
# Run from an empty temp dir with PYTHONPATH="D:\AndroidScan\gallary\the app"
$py = "D:\AndroidScan\gallary\the app\venv\Scripts\python.exe"
& $py "D:\AndroidScan\gallary\the app\mobile_api\contract\validate_contract.py"
& $py "D:\AndroidScan\gallary\the app\test_pose_semantics.py"
& $py "D:\AndroidScan\gallary\the app\test_mobile_api_contract.py"
& $py "D:\AndroidScan\gallary\the app\test_mobile_stateless.py"
```

---

### Task 4.2: Mobile `PoseSemanticsBackfill` Service, DTO & Settings AI Upgrade Card

**Files:**
- Modify: `mobile/lib/data/api/dtos/system.dart` (add `Engines.poseSemantics`)
- Modify: `mobile/lib/data/api/dtos/analyze.dart` (add `PoseSemanticsBodyDto`, `AnalyzePoseSemanticsResponse`)
- Modify: `mobile/lib/data/api/mobile_api.dart` (add `analyzePoseSemantics({required List<Uint8List> crops})`)
- Create: `mobile/lib/domain/pose/pose_semantics_backfill.dart`
- Modify: `mobile/lib/library_providers.dart` (register `poseSemanticsKeepAliveProvider`, `poseSemanticsBackfillProvider`, `poseSemanticsSummaryProvider`, `poseSemanticsProgressProvider`)
- Modify: `mobile/lib/features/settings/sections/ai_upgrades_section.dart` (add `_PoseSemanticsUpgradeCard` under `_BodyFingerprintUpgradeCard`)
- Modify: `mobile/lib/ui/chrome/control_center_sheet.dart` & `mobile/lib/ui/activity/activity_state_provider.dart` (surface running/paused Pose Semantics upgrade in Activity Pill & Control Center!)
- Modify: `mobile/test/support/fakes.dart` (add `analyzePoseSemantics` to `FakeMobileApi`)
- Test: `mobile/test/domain/pose_semantics_backfill_test.dart` (Create)
- Test: `mobile/test/features/scan_and_settings_test.dart` (Extend with `_PoseSemanticsUpgradeCard` tests)

**Resilience Design (applying all lessons from the 2026-12-09 `GlintBackfill` / `EmbeddingBackfill` fix!):**
- `poseSemanticsUnavailableVersion = -1`.
- Eligible bodies: `bodies WHERE kind = 'person' AND hidden = 0`.
- Pending bodies: eligible bodies with NO row in `body_pose_semantics` OR `version == 0` (excluding `version == -1` and `version >= 1`).
- Keyset pagination on `(b.media_id ASC, b.id ASC)` so bodies from the same photo/video regenerate evicted crops in ONE decode in memory (zero disk bloat in `bodies/`).
- Crop resolution order per body:
  1. Existing non-empty disk crop (`files.file(cropPath)`).
  2. In-memory regeneration from original photo (`viewerImage` → `downscaledJpeg` fallback) or video frame (`AndroidVideoFrames` chunked to 8 timestamps + `close()` in `finally`).
  3. If unreadable/corrupt or server returns `null` or isolated per-crop `400`/`413`: mark `body_pose_semantics.version = -1` so the card NEVER gets stuck at `45992 / 46000`!
- Transient errors (`model_missing`, `gpu_busy`, network drop, user Pause) leave bodies pending for Resume.
- On success per batch: single transaction writes `body_pose_semantics` (`version = 1`, `tags_json`, `summary`) + replaces `body_pose_tags` (`source = 'ai'`) for those bodies without touching `source = 'geo'`.
- Foreground service `ScanKeepAlive` (channel `antigravity_pose_semantics_backfill`) so screen-off runs cleanly on Samsung One UI.
- Card in `Settings → AI Accuracy Upgrades` (`Key('settings-pose-semantics-upgrade')`) shows:
  - Progress (`X / 46,000 bodies`), `Start` / `Pause` / `Resume`, `Skipped (N)` + `Retry skipped`, and once done: `Browse Detailed Positions` CTA!

**Verification for Task 4.2:**
```powershell
cd D:\AndroidScan\gallary\mobile
flutter gen-l10n
flutter analyze --no-pub
flutter test --no-pub test/domain/pose_semantics_backfill_test.dart test/features/scan_and_settings_test.dart test/features/control_center_sheet_test.dart
```

---

## Final End-to-End Verification Checklist (Before Declaring Complete)

1. **Python Backend (from empty temp dir, `PYTHONPATH="D:\AndroidScan\gallary\the app"`):**
   - `validate_contract.py` (all `$ref`s, schemas, fixtures, negative cases PASS)
   - `test_pose_filters.py`, `test_pose_semantics.py`, `test_mobile_api_contract.py`, `test_mobile_stateless.py`
   - `py_compile` on all modified/created `.py` files
2. **Flutter Mobile (`D:\AndroidScan\gallary\mobile`):**
   - `flutter gen-l10n` (exit 0)
   - `flutter analyze --no-pub` (`No issues found!`, exit 0)
   - Full targeted Flutter test run covering:
     - `pose_test`, `pose_cases_test`, `pose_detailed_rules_test`, `pose_matching_precision_test`, `pose_index_test`, `pose_index_46k_query_test`, `pose_auto_clusterer_test`, `pose_semantics_backfill_test`, `group_poses_test`, `group_pose_matcher_test`, `body_categories_test`, `bodies_screen_test`, `pose_drilldown_and_clusters_test`, `body_universal_naming_test`, `group_pose_ux_test`, `scan_and_settings_test`, `control_center_sheet_test`, `app_database_test`, `backup_service_test`, `router_test`
3. **Real-Device Acceptance (user step after APK build & PC server restart):**
   - Rebuild & install APK; open **Search → Movement** or **Bodies → Poses**; confirm instant rebuild of all 46,000 bodies + Auto Sub-Clusters with zero OOM/freeze.
   - Verify scrolling past 400 bodies, combining 3+ filter chips, naming an unnamed cluster and seeing it move into **Your Named Poses**.
   - Restart PC Mobile API server; run a test batch of **Detailed Position AI Upgrade (Florence-2)** from Settings → verify Pause/Resume, VRAM unload before a Studio job, and AI tags + search summaries appearing on the phone.
4. **Handoff Update:** Record exact changed files, test counts, unrun/device checks, and untouched baseline failures in `docs/ANTIGRAVITY_HANDOFF.md`.
