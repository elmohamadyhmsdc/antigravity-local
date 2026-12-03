# Master 4-Phase Plan: Intelligent 20k-Media Identity Grouping, Active Learning Collector, Smart Shared Folders & Dual-Embedding GlintR100

Date: 2026-12-03
Target Branch: `main` (direct workspace execution, no separate worktrees)

## 0. Execution Orchestration & Mandatory Rules

1. **Work directly on `main`** — no separate git worktree or branched workspace (`Workspace: "inherit"`).
2. **Subagent Roles**:
   - **Hydrogen (`hydrogen_implementer`, `Model: "flash"`)**: Executes one phase at a time, writes implementation + tests + codegen, runs verification.
   - **Carbon (`carbon_reviewer`, `Model: "pro"`)**: Audits `git diff` + runs verification checks once after each phase (strictly 4 reviews total).
3. **Sequential Phase Order**: Phase 1 → Phase 2 → Phase 3 → Phase 4, announcing each phase transition in Arabic.
4. **Workspace Safety Invariants**:
   - Never touch real user media, `the app/data/`, `the app/mobile_workspace/`, running PC servers, or connected phones/APKs.
   - Never install new Python or Dart packages or run `download_models.py`.
   - Always run Python tests from an empty scratch folder using `D:\AndroidScan\gallary\the app\venv\Scripts\python.exe`.
   - Preserve all existing Reface `buffalo_l@1` (`w600k_r50`) contracts, golden fixtures, and desktop gallery behavior.

---

## Phase 1: Intelligent Grouping Core, Multi-Prototype Models & Binary Float16 Transport (PC + Mobile)

### Objective
Eliminate both identity fragmentation and cross-person contamination at 20,000+ media scale without requiring a rescan, remove the 3-member cap bottleneck, and make the grouping engine Dual-Embedding ready for Phase 4 (`glintr100@1`).

### 1A. PC Clustering, Multi-Prototype, Purity Split & Dual-Embedding Hook
1. **`the app/person_linking.py`**:
   - Extend `PersonModel` dataclass with optional backward-compatible fields: `sub_protos`, `proto_v2`, `members_v2`, `sub_protos_v2`.
   - Add `build_sub_prototypes(members, qualities=None, max_k=6)`: pure NumPy, deterministic farthest-first seeding + 5 iterations of spherical k-means; returns `None` when `len(members) < 6`.
   - Update `identity_scores` (keep backward-compatible when `sub_protos is None` and `embeddings_v2 is None`) and add `identity_scores_dual` supporting sub-prototype scoring (`0.25 * proto + 0.45 * sub + 0.30 * top_mean`) and dual-model consensus (`0.45 * s_v1 + 0.55 * s_v2` with conservative disagreement veto in `match_faces`).
   - Add `graph_cluster_faces(embeddings, qualities, params, frame_keys=None, *, adaptive=False, embeddings_v2=None, k=30)`:
     - Chunked exact top-k (`1024` chunk), mutual k-NN + shared-neighbor consistency filter (with pair cohesion exception for genuine 2-photo people), constrained weighted label propagation respecting `FRAME_CONFLICT_SHARE` and same-frame exclusions, one-face-per-frame enforcement, loose face attachment, guarded `_merge_alike_groups`, returning `List[Cluster]`.
   - Add `split_contaminated_person(embeddings, qualities, frame_keys=None, confirmed_indices=(), *, embeddings_v2=None, min_intruder_size=2)`:
     - Strict intra-person Mutual k-NN Graph community detection (`edge_floor = 0.42`) anchored on `confirmed_indices` (or largest quality-weighted community), returning `core_indices`, `intruder_groups`, and outlier indices (`sim < 0.25`).
2. **`the app/grouping_core.py`**:
   - Extend `PendingFace` with `embedding_v2`, `Snapshot` with `algorithm: str = "legacy"`, and `plan()` with `graph_v2` branch (`build_sub_prototypes`, `graph_cluster_faces`, dual v2 support).
   - Support optional `algorithm`, `proto_v2`, `members_v2`, `embedding_v2` in `snapshot_from_request`.
   - Add `decode_binary_plan_request` / `snapshot_from_binary` / `plan_binary_request` for `AGGP` v1 header + UTF-8 JSON metadata + contiguous little-endian float16 vectors.
3. **`the app/mobile_api/routes_grouping.py`, `engines.py`, `contract/openapi.yaml`**:
   - Support `Content-Type: application/vnd.antigravity.grouping+bin` (+ gzip) on `POST /v1/grouping/plan`.
   - Add `POST /v1/grouping/purity_split`.
   - Advertise `grouping_graph_v2: true` and `grouping_binary_f16: true` in `CapabilityProbe.snapshot()["engines"]`.
   - Update `openapi.yaml` and verify via `validate_contract.py`.

### 1B. Mobile Binary Float16 Wire Support & Updated Grouping Budget
1. `mobile/lib/data/api/dtos/system.dart`: add `groupingGraphV2`, `groupingBinaryF16`.
2. `mobile/lib/data/api/dtos/embedding.dart` & `grouping.dart`: IEEE-754 float32↔float16 conversion, optional `protoV2`/`membersV2`/`embeddingV2`/`algorithm`, and `encodeBinaryGzip()`.
3. `mobile/lib/data/api/mobile_api.dart`: support `useBinaryF16` in `groupingPlan(...)`.
4. `mobile/lib/domain/grouping/grouping_config.dart`, `grouping_inputs.dart`, `grouping_runner.dart`: add `groupingMemberBudgetBinary = 150000`, `groupingMinMemberCapBinary = 12`, tune `groupEveryNewFaces = 400`, `groupEveryPhotos = 500`, and auto-negotiate `graph_v2` + binary float16 in `GroupingRunner`.

---

## Phase 2: Smart Person Collector (Active Learning), Merge Radar, Purity Split & Focus Mode (Mobile)

### Objective
Enable person-first collection across 20,000+ media with instant on-device Active Learning, 1-tap Merge Radar, 1-tap Purity Split, and Focus Mode.

1. `mobile/lib/data/index/embedding_index.dart`: add `topK(...)` to `EmbeddingMatrix`, `EmbeddingIndex`, `InMemoryEmbeddingIndex`, `IsolateEmbeddingIndex`.
2. `mobile/lib/domain/grouping/person_collector_service.dart`:
   - `buildDartSubPrototypes`, `scanForPerson`, `commitBatch` (writes `face_confirmations` + `face_rejections` and triggers Active Learning re-scan), `analyzePurity`, `applyPurityAction`, `MergeRadarCandidate`.
3. Focus Mode in `app_settings.dart`, `review_questions.dart`, `people_screen.dart` (`SettingKeys.peopleFocusMode`, `focusMinFaces`, `people-focus-toggle`, `people-minor-pill`).
4. UI Screens & Wiring:
   - `mobile/lib/features/people/smart_collect_screen.dart`
   - `mobile/lib/features/people/purity_split_screen.dart`
   - `mobile/lib/core/router.dart` (`/people/:id/collect`, `/people/:id/purity`)
   - `mobile/lib/features/people/person_detail_screen.dart` (`person-smart-collect`, `person-purity-split`)
   - `mobile/lib/l10n/app_en.arb` + `flutter gen-l10n`.

---

## Phase 3: Smart Shared Folder Routing & High-Scale Organize UX (20k Media Ready)

### Objective
Automate multi-person photo organization using Smart Shared Folders (`Shared/<A & B>/` and `Shared/Group Photos/`) and make the Organize screen fast at 20,000+ items.

1. `mobile/lib/data/repositories/app_settings.dart`: `SharedFolderPolicy` (`smartShared`, `singleShared`, `primaryOwner`, `askManually`), `sharedPairMinMedia = 3`, `keepOriginalFilenames = false`.
2. `mobile/lib/domain/organization/folder_routing_policy.dart`: pure destination resolver supporting all 4 policies, common-group prefixing, sanitized `NameA & NameB`, and original-filename option.
3. `mobile/lib/domain/organization/person_media_organizer.dart`, `dynamic_auto_organizer.dart`, and `MediaOrganizerBridge.kt`:
   - Inspect ALL named owners even when organizing a single person so shared photos are never misrouted.
   - Preserve backward-compatible defaults in raw constructors while injecting `SettingsSnapshot.sharedFolderPolicy` (`smartShared`) via provider.
   - Verify Android path segment bounds in `MediaOrganizerBridge.kt`.
4. UI:
   - `mobile/lib/features/people/organize_media_screen.dart`: `CustomScrollView` + Summary Dashboard Sliver + destination breakdown + `SliverList.builder`.
   - Direct "Move to Folder" entry on `person_detail_screen.dart` and `smart_collect_screen.dart` (prompting `NameSheet` if unnamed).
   - Settings UI in `library_settings_screen.dart` + ARB strings + `flutter gen-l10n`.

---

## Phase 4: Dual-Embedding `glintr100.onnx` Engine & High-Speed Batched Backfill (PC + Mobile Schema v24)

### Objective
Activate `the app/models/eval/glintr100.onnx` as a secondary consensus embedding alongside `buffalo_l@1` without affecting Reface, backed by a fast batched face-crop backfill worker.

1. PC:
   - `the app/face_embedder_v2.py`: `GlintR100Embedder` (`glintr100@1`, 512-d, 5-point ArcFace affine alignment, batch up to 64, `unload()`).
   - `the app/mobile_api/engines.py` & `scan_worker.py`: integrate optional `return_glint_embedding`, `compute_face_embeddings_v2`, `unload()` cleanup, and `face_glint_v2` capability.
   - `the app/mobile_api/routes_analyze.py`, `schemas.py`, `contract/openapi.yaml`: `POST /v1/analyze/face_embeddings_v2` + `embedding_v2` / `model_v2_id` in analyze response.
2. Mobile:
   - Schema v24 (`tables.dart`, `app_database.dart`, `app_database.g.dart` via `build_runner`): nullable `glintEmbedding`, `glintModelId` on `Faces`; backup-compatible & `SidecarFace` updated.
   - DTOs & `MobileApi.analyzeFaceEmbeddingsV2` + `PhotoResultStore` storage.
   - `mobile/lib/domain/scan/glint_backfill.dart`: resumable 64-crop batched backfill service using saved crops / `CropCache` + mapped crop-local 5-point landmarks.
   - Wire `glintEmbedding` into `GroupingInputs` (`protoV2`, `membersV2`, `embeddingV2`) and `PersonCollectorService` (dual-model consensus).
   - Settings UI in `library_settings_screen.dart` ("Upgrade face accuracy (GlintR100)") + ARB strings + `flutter gen-l10n`.
