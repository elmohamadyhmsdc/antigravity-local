import 'dart:math' as math;
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart';

import '../../data/api/dtos/analyze.dart';
import '../../data/api/dtos/embedding.dart';
import '../../data/db/app_database.dart';
import '../../data/files/file_store.dart';
import '../../data/index/embedding_index.dart';
import '../../data/repositories/library_repository.dart';
import '../../data/repositories/action_frames.dart';
import '../../data/repositories/character_repository.dart';
import '../../data/repositories/character_repair.dart';
import '../../data/repositories/identity_rescan.dart';
import '../../data/repositories/face_refresh.dart';
import '../../data/repositories/kind_corrections.dart';
import '../../data/repositories/face_suppression_store.dart';
import '../../data/repositories/sensitive_store.dart';
import '../sensitive/sensitive_policy.dart';
import '../sensitive/embedding_backfill.dart' show bodyEmbeddingModelVersion;
import 'drawn_faces.dart';
import 'body_face_links.dart';
import 'clean_rescan_service.dart';
import 'scan_math.dart';
import 'video_tracks.dart';
import '../geometry/outline.dart';
import '../organization/dynamic_auto_organizer.dart';

class StoreOutcome {
  const StoreOutcome({
    this.facesSeen = 0,
    this.newFaceIds = const [],
    this.linkedFaces = 0,
    this.newBodies = 0,
    this.newCharacters = 0,
  });

  final int facesSeen; // faces that passed the quality gate
  final List<int> newFaceIds;
  final int linkedFaces; // seen again: linked to a face the library already had
  final int newBodies;
  final int newCharacters;

  int get newFaces => newFaceIds.length;
}

typedef _Box = ({double x, double y, double w, double h});

class _Existing {
  _Existing(
    this.id,
    this.box,
    this.vector,
    this.quality,
    this.version,
    this.track,
  );
  final int id;
  final _Box box;
  final Float32List vector;
  final double quality;
  final int version;
  final int? track;
}

/// Writes what the PC found in one photo: faces, bodies, crops and the detections that tie them to
/// the photo - all in ONE transaction, so a photo is either fully scanned or not at all (the scan
/// is resumable and re-running it for the same photo changes nothing).
///
/// Mirrors LibraryScanner._scan_frame / _FileState.store_face / store_body on the PC.
class PhotoResultStore {
  PhotoResultStore({
    required this.db,
    required this.files,
    required this.index,
    this.autoOrganizer,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final AppDatabase db;
  final FileStore files;
  final EmbeddingIndex index;
  final DynamicAutoOrganizer? autoOrganizer;

  /// Photos scanned since the last [flushOrganization]; they wait for the end of the scan.
  final Set<int> pendingOrganize = {};

  /// Moves the scanned photos into their people's folders, [chunk] at a time. Needs no human: it runs only
  /// when Android lets the app move photos silently, otherwise it leaves them pending and asks nothing
  /// (the Organize screen, or a later scan once the access is granted, handles them). Never throws.
  Future<void> flushOrganization({
    int chunk = 200,
    bool Function()? shouldStop,
  }) async {
    final organizer = autoOrganizer;
    if (organizer == null || pendingOrganize.isEmpty) return;
    try {
      if (!await organizer.canMoveSilently()) return;
      while (pendingOrganize.isNotEmpty && !(shouldStop?.call() ?? false)) {
        final ids = pendingOrganize.take(chunk).toList();
        try {
          await organizer.syncBatch(ids);
        } catch (_) {
          // one bad chunk (a file removed meanwhile, a provider error) must not block the rest
        }
        pendingOrganize.removeAll(ids);
      }
    } catch (_) {
      // organizing is a courtesy after the scan; the scan itself already succeeded
    }
  }

  final DateTime Function() _clock;

  AppDatabase get _db => db;
  FileStore get _files => files;
  EmbeddingIndex get _index => index;

  Future<StoreOutcome> store(
    MediaRow media,
    AnalyzeImageResponse analysis, {
    bool repairCharacters = false,
    bool facesOnly = false,
    int? frameNumber,
    int? timestampMs,
    bool complete = true,
  }) async {
    if (media.aiOrigin != null) return const StoreOutcome();
    final w = analysis.imageW, h = analysis.imageH;
    final now = _clock().millisecondsSinceEpoch;
    // Drawn (anime/cartoon) faces score like good faces but are never people; older PC
    // servers still send them.
    final drawn = {
      for (var i = 0; i < analysis.faces.length; i++)
        // the drawn-face test needs a face with detail: tiny / blurred real faces drift toward it
        if (!analysis.faces[i].forced &&
            analysis.faces[i].quality.facePx >= drawnTestMinPx &&
            isDrawnFace(analysis.faces[i].embedding))
          i,
    };
    final gated = [
      for (var i = 0; i < analysis.faces.length; i++)
        if (analysis.faces[i].passesGate && !drawn.contains(i)) i,
    ];

    final hits = await _index.nearest([
      for (final i in gated) analysis.faces[i].embedding,
    ]);

    final video = media.kind == 'video' && frameNumber != null;
    final newIds = <int>[];
    final newVectors = <(int, Float32List)>[];
    final replaced = <(int, Float32List)>[];
    final removed = <int>{};
    var linked = 0, newBodies = 0, newCharacters = 0;

    await _db.transaction(() async {
      final current = await (_db.select(
        _db.media,
      )..where((m) => m.id.equals(media.id))).getSingleOrNull();
      if (current == null || current.aiOrigin != null) return;
      final inFile = await _facesOfMedia(media.id, frameNumber);
      final faceDbId = <int, int>{}; // analysis face index -> faces.id
      final suppressed = await FaceSuppressionStore(
        _db,
      ).forAsset(media.assetId);
      final ignored = <int>{};
      final used = <int>{};
      final targets =
          <int, int>{}; // gated position -> existing face of this frame
      final sameObservation = <int>{};

      // A rescan of the same frame finds its own faces again first.
      for (var k = 0; k < gated.length; k++) {
        final i = gated[k];
        final face = analysis.faces[i];
        if (FaceSuppressionStore.matches(
          suppressed,
          asset: media.assetId,
          model: analysis.modelId,
          embedding: face.embedding,
          box: _box(face.bbox, w, h),
          video: media.kind == 'video',
          frame: frameNumber,
        )) {
          ignored.add(i);
          continue;
        }
        // Ignore deleted detections before they can consume an existing match
        // belonging to another face in this same frame.
        final box = _box(face.bbox, w, h);
        int? target;
        var overlap = sameBoxIou;
        for (final c in inFile) {
          final score = iou(box, c.box);
          if (!used.contains(c.id) && score >= overlap) {
            target = c.id;
            if (!facesOnly) break;
            overlap = score;
          }
        }
        if (facesOnly && target != null) sameObservation.add(target);
        if (target == null) {
          _Existing? closest;
          var best = -1.0;
          for (final c in inFile) {
            if (used.contains(c.id)) continue;
            final sim = cosine(c.vector, face.embedding);
            if (sim > best) {
              best = sim;
              closest = c;
            }
          }
          if (closest != null && best >= sameFileCosine) target = closest.id;
        }
        if (target != null) {
          used.add(target);
          targets[k] = target;
        }
      }

      // In a video, the others continue a track of an earlier frame.
      final tracks = video
          ? await _faceTracks(media.id, frameNumber, timestampMs)
          : const <int, Track<Float32List>>{};
      final trackOf = <int, Track<Float32List>?>{};
      if (tracks.isNotEmpty) {
        final taken = {
          for (final c in inFile)
            if (used.contains(c.id)) c.track,
        };
        final open = [
          for (var k = 0; k < gated.length; k++)
            if (!ignored.contains(gated[k]) && !targets.containsKey(k)) k,
        ];
        final assigned = assignTracks<Float32List>(
          values: [for (final k in open) analysis.faces[gated[k]].embedding],
          boxes: [
            for (final k in open) _box(analysis.faces[gated[k]].bbox, w, h),
          ],
          timestampMs: timestampMs,
          tracks: tracks.values.where((t) => !taken.contains(t.id)),
          similarity: faceSimilarity,
          identity: trackIdentityCosine,
          motion: trackMotionCosine,
        );
        for (var n = 0; n < open.length; n++) {
          trackOf[open[n]] = assigned[n];
        }
      }

      for (var k = 0; k < gated.length; k++) {
        final i = gated[k];
        if (ignored.contains(i)) continue;
        final face = analysis.faces[i];
        final box = _box(face.bbox, w, h);
        var target = targets[k];
        final rescanned = target != null;
        if (target != null) {
          // Only replace the vector measured at this face's own location.
          // An alias or another frame of a track can link to it, but is not
          // a replacement for its representative crop and embedding.
          if (sameObservation.contains(target)) {
            await _replaceView(
              target,
              face,
              box,
              w,
              h,
              frameNumber,
              timestampMs,
              modelId: analysis.modelId,
            );
            replaced.add((target, face.embedding));
            faceDbId[i] = target;
            linked++;
            continue;
          }
          if (await _refreshLinkedFace(target, face)) {
            faceDbId[i] = target;
            linked++;
            continue;
          }
          target = null;
        }
        var track = trackOf[k];
        if (track != null &&
            track.views.length >= maxFacesPerTrack &&
            !supportsFaceCompaction(track, face.embedding, faceSimilarity)) {
          track = null;
        }
        if (track != null) {
          switch (placeInTrack<Float32List>(
            track,
            face.embedding,
            face.quality.score,
            similarity: faceSimilarity,
            maxViews: maxFacesPerTrack,
            diverse: trackDiverseCosine,
          )) {
            case LinkView(:final view):
              faceDbId[i] = view.id;
              linked++;
              continue;
            case ReplaceView(:final view):
              await _replaceView(
                view.id,
                face,
                box,
                w,
                h,
                frameNumber,
                timestampMs,
              );
              replaced.add((view.id, face.embedding));
              view
                ..value = face.embedding
                ..quality = face.quality.score;
              faceDbId[i] = view.id;
              linked++;
              continue;
            case InsertView():
              break;
          }
        }
        final hit = hits[k];
        if (!rescanned &&
            !video &&
            track == null &&
            hit != null &&
            hit.cosine >= duplicateCosine &&
            !used.contains(hit.id)) {
          target = hit.id;
          used.add(target);
          if (await _refreshLinkedFace(target, face)) {
            faceDbId[i] = target;
            linked++;
            continue;
          }
        }
        // A stale index hit cannot recreate a deletion: suppression was checked
        // inside this write transaction, after any manual correction committed.
        final id = await _db
            .into(_db.faces)
            .insert(
              FacesCompanion.insert(
                mediaId: Value(media.id),
                frameNumber: Value(frameNumber),
                timestampMs: Value(timestampMs),
                modelId: analysis.modelId,
                embedding: embeddingToBlob(face.embedding),
                glintEmbedding: Value(
                  face.embeddingV2 == null
                      ? null
                      : embeddingToBlob(face.embeddingV2!),
                ),
                glintModelId: Value(
                  face.embeddingV2 == null
                      ? null
                      : (face.modelV2Id ?? 'glintr100@1'),
                ),
                qualityScore: face.quality.score,
                qualityVersion: face.quality.version,
                detScore: face.detScore,
                facePx: face.quality.facePx,
                sharpness: face.quality.sharpness,
                embeddingNorm: Value(face.quality.embeddingNorm),
                yaw: Value(face.quality.pose?.yaw),
                pitch: Value(face.quality.pose?.pitch),
                roll: Value(face.quality.pose?.roll),
                bboxX: box.x,
                bboxY: box.y,
                bboxW: box.w,
                bboxH: box.h,
                kps: Value(_kpsJson(face, w, h)),
                createdAt: now,
              ),
            );
        if (video) {
          await (_db.update(_db.faces)..where((f) => f.id.equals(id))).write(
            FacesCompanion(trackId: Value(track?.id ?? id)),
          );
          if (track != null) {
            track.views.add(
              TrackView(
                id: id,
                value: face.embedding,
                quality: face.quality.score,
              ),
            );
          }
        }
        final faceOverrides = await (_db.select(
          _db.faceOverrides,
        )..where((o) => o.assetId.equals(media.assetId))).get();
        for (final o in faceOverrides) {
          if (sameDetectionBox((x: o.x, y: o.y, w: o.w, h: o.h), box, 'face') ||
              (video && o.scope == 'track' && track != null)) {
            await (_db.update(_db.faces)..where((f) => f.id.equals(id))).write(
              FacesCompanion(ownership: Value(o.ownership)),
            );
            break;
          }
        }
        if (face.cropJpeg != null) {
          final path = await _files.writeFaceCrop(id, face.cropJpeg!);
          await (_db.update(_db.faces)..where((f) => f.id.equals(id))).write(
            FacesCompanion(cropPath: Value(path)),
          );
        }
        faceDbId[i] = id;
        newIds.add(id);
        newVectors.add((id, face.embedding));
      }

      // detections of the faces, replacing earlier rows for the same (photo, face)
      for (final i in gated) {
        if (!faceDbId.containsKey(i)) continue;
        final face = analysis.faces[i];
        final box = _box(face.bbox, w, h);
        await _putDetection(
          media.id,
          'f',
          faceDbId[i]!,
          box,
          frameNumber,
          timestampMs,
          encodeOutline(face.outline, face.bbox),
          facesOnly,
        );
      }

      if (facesOnly) {
        final measured = {...newIds, for (final (id, _) in replaced) id};
        newCharacters = await CharacterRepository(_db, _files).store(
          media,
          analysis,
          frameNumber: frameNumber,
          timestampMs: timestampMs,
          facesOnly: true,
          measuredFaces: measured,
          suppressions: suppressed,
        );
        await KindOverrideStore(_db).applyTargets(
          media,
          frameNumber: frameNumber,
          timestampMs: timestampMs,
          facesOnly: true,
        );
        final refresh = FaceRefresh(_db);
        await refresh.recordFaces(measured, now);
        if (frameNumber != null) {
          await refresh.advance(media, frameNumber);
        } else if (complete) {
          await refresh.finish(media.id);
        }
        return;
      }

      // ---- bodies --------------------------------------------------------------------
      final faceOfBody = {
        for (final p in analysis.pairs)
          if (p.faceIndex >= 0 &&
              p.faceIndex < analysis.faces.length &&
              p.bodyIndex >= 0 &&
              p.bodyIndex < analysis.bodies.length &&
              p.score.isFinite)
            p.bodyIndex: p.faceIndex,
      };
      final bodyLinks = BodyFaceLinks(_db);
      final existingBodies = await _bodiesOfMedia(media.id, frameNumber);
      final usedBodies = <int>{};
      var keptFaceless = existingBodies.where((b) => b.faceId == null).length;
      final bodyTracks = video
          ? await _bodyTracks(media.id, frameNumber, timestampMs)
          : const <int, Track<List<double>?>>{};
      final faceTrackOf = video
          ? await _trackIds(faceDbId.values)
          : const <int, int>{};
      final usedTracks = {
        for (final e in existingBodies)
          if (e.track != null) e.track!,
      };

      final bodyDbIds =
          <
            int,
            int
          >{}; // analysis body index -> bodies.id (for sensitive regions)
      // Resolve all faceless bodies together. Iterating one body at a time lets
      // detector order steal another body's only viable track in a crowd.
      final openBodies = <int>[
        if (video)
          for (var bi = 0; bi < analysis.bodies.length; bi++)
            if (!drawn.contains(faceOfBody[bi]) &&
                faceDbId[faceOfBody[bi]] == null &&
                !existingBodies.any(
                  (e) =>
                      iou(_box(analysis.bodies[bi].bbox, w, h), e.box) >=
                      sameBoxIou,
                ))
              bi,
      ];
      final assignedBodies = assignTracks<List<double>?>(
        values: [for (final bi in openBodies) analysis.bodies[bi].appearance],
        boxes: [
          for (final bi in openBodies) _box(analysis.bodies[bi].bbox, w, h),
        ],
        timestampMs: timestampMs,
        tracks: bodyTracks.values.where(
          (t) => t.faceTrack == null && !usedTracks.contains(t.id),
        ),
        similarity: outfitSimilarity,
        identity: sameOutfitSimilarity,
        motion: trackMotionOutfit,
        requireMotion: true,
      );
      final facelessTrackOf = {
        for (var i = 0; i < openBodies.length; i++)
          openBodies[i]: assignedBodies[i],
      };
      for (var bi = 0; bi < analysis.bodies.length; bi++) {
        final body = analysis.bodies[bi];
        final fi = faceOfBody[bi];
        if (drawn.contains(fi)) continue; // a drawn figure, not a person's body
        final faceId = fi == null ? null : faceDbId[fi];
        final box = _box(body.bbox, w, h);

        _ExistingBody? same;
        var bestOverlap = sameBoxIou;
        for (final e in existingBodies) {
          if (usedBodies.contains(e.id)) continue;
          final overlap = iou(box, e.box);
          if (overlap >= bestOverlap) {
            same = e;
            bestOverlap = overlap;
          }
        }
        if (same != null) {
          usedBodies.add(same.id);
          bodyDbIds[bi] = same.id;
          // the keypoints may have moved: the cached pose descriptor is rebuilt lazily
          await _db.customUpdate(
            'DELETE FROM body_pose_features WHERE body_id = ?',
            variables: [Variable.withInt(same.id)],
            updates: {_db.bodyPoseFeatures},
          );
          await _db.customUpdate(
            "DELETE FROM body_pose_tags WHERE body_id = ? AND source = 'geo'",
            variables: [Variable.withInt(same.id)],
          );
          await _db.customUpdate(
            '''
            UPDATE bodies SET score = ?, extent = ?, kpts = ?, appearance = ?,
              osnet_v1 = COALESCE(?, osnet_v1),
              chest_embedding = COALESCE(?, chest_embedding),
              buttocks_embedding = COALESCE(?, buttocks_embedding),
              morphology = COALESCE(?, morphology) WHERE id = ?
            ''',
            variables: [
              Variable.withReal(body.score),
              Variable<String>(body.extent),
              Variable<String>(_kpts(body, w, h)),
              Variable<Uint8List>(
                body.appearance == null
                    ? null
                    : appearanceToBlob(body.appearance!),
              ),
              Variable<Uint8List>(body.osnetV1),
              Variable<Uint8List>(_blobOf(body.chestEmbedding)),
              Variable<Uint8List>(_blobOf(body.buttocksEmbedding)),
              Variable<String>(_morphologyJson(body.morphology)),
              Variable.withInt(same.id),
            ],
            updates: {_db.bodies},
          );
          if (faceId != null) await bodyLinks.attach(same.id, faceId);
          await _putDetection(
            media.id,
            'b',
            same.id,
            box,
            frameNumber,
            timestampMs,
            encodeOutline(body.outline, body.bbox),
          );
          continue;
        }

        Track<List<double>?>? bodyTrack;
        final faceTrack = faceId == null ? null : faceTrackOf[faceId];
        if (video) {
          if (faceTrack != null) {
            bodyTrack = bodyTracks.values
                .where(
                  (t) => t.faceTrack == faceTrack && !usedTracks.contains(t.id),
                )
                .firstOrNull;
          } else if (faceId == null) {
            bodyTrack = facelessTrackOf[bi];
          }
          if (bodyTrack != null) {
            usedTracks.add(bodyTrack.id);
            final placement = placeInTrack<List<double>?>(
              bodyTrack,
              body.appearance,
              body.score,
              similarity: outfitSimilarity,
              maxViews: maxBodiesPerTrack,
              diverse: trackDiverseOutfit,
            );
            if (placement
                case LinkView(:final view) || ReplaceView(:final view)) {
              bodyDbIds[bi] = view.id;
              await _putDetection(
                media.id,
                'b',
                view.id,
                box,
                frameNumber,
                timestampMs,
                encodeOutline(body.outline, body.bbox),
              );
              continue;
            }
          } else if (faceId == null &&
              bodyTracks.values.where((t) => t.faceTrack == null).length >=
                  maxFacelessBodiesPerMedia) {
            continue;
          }
        } else if (faceId == null) {
          // Clothing is shared evidence, never a duplicate-person test.
          if (keptFaceless >= maxFacelessBodiesPerMedia) continue;
        }

        Float32List? weak;
        double? weakQuality;
        if (fi != null && faceId == null && !ignored.contains(fi)) {
          weak = analysis
              .faces[fi]
              .embedding; // a face the quality gate refused: weak evidence
          weakQuality = analysis.faces[fi].quality.score;
        }
        final id = await _db
            .into(_db.bodies)
            .insert(
              BodiesCompanion.insert(
                mediaId: Value(media.id),
                frameNumber: Value(frameNumber),
                timestampMs: Value(timestampMs),
                faceId: Value(faceId),
                bboxX: box.x,
                bboxY: box.y,
                bboxW: box.w,
                bboxH: box.h,
                score: body.score,
                kpts: Value(_kpts(body, w, h)),
                extent: Value(body.extent),
                appearance: Value(
                  body.appearance == null
                      ? null
                      : appearanceToBlob(body.appearance!),
                ),
                weakFaceEmbedding: Value(
                  weak == null ? null : embeddingToBlob(weak),
                ),
                weakFaceQuality: Value(weakQuality),
                osnetV1: Value(body.osnetV1),
                chestEmbedding: Value(_blobOf(body.chestEmbedding)),
                buttocksEmbedding: Value(_blobOf(body.buttocksEmbedding)),
                morphology: Value(_morphologyJson(body.morphology)),
                createdAt: now,
              ),
            );
        if (video) {
          await (_db.update(_db.bodies)..where((b) => b.id.equals(id))).write(
            BodiesCompanion(trackId: Value(bodyTrack?.id ?? id)),
          );
          final track =
              bodyTrack ?? (bodyTracks[id] = Track(id, faceTrack: faceTrack));
          track.views.add(
            TrackView(id: id, value: body.appearance, quality: body.score),
          );
          usedTracks.add(track.id);
        }
        final bOverrides = await (_db.select(
          _db.bodyOverrides,
        )..where((o) => o.assetId.equals(media.assetId))).get();
        for (final o in bOverrides) {
          if (sameDetectionBox((x: o.x, y: o.y, w: o.w, h: o.h), box, 'body') ||
              (video && o.scope == 'track' && bodyTrack != null)) {
            await (_db.update(_db.bodies)..where((b) => b.id.equals(id))).write(
              BodiesCompanion(
                ownership: Value(o.ownership),
                hidden: Value(o.hidden),
              ),
            );
            break;
          }
        }
        if (body.cropJpeg != null) {
          final path = await _files.writeBodyCrop(id, body.cropJpeg!);
          await (_db.update(_db.bodies)..where((b) => b.id.equals(id))).write(
            BodiesCompanion(cropPath: Value(path)),
          );
        }
        await _putDetection(
          media.id,
          'b',
          id,
          box,
          frameNumber,
          timestampMs,
          encodeOutline(body.outline, body.bbox),
        );
        bodyDbIds[bi] = id;
        newBodies++;
        if (faceId == null) {
          keptFaceless++;
        }
      }

      if (analysis.bodies.any(
            (b) => b.chestEmbedding != null || b.buttocksEmbedding != null,
          ) ||
          analysis.characters.any(
            (c) =>
                c.body?.chestEmbedding != null ||
                c.body?.buttocksEmbedding != null,
          )) {
        await (_db.update(
          _db.media,
        )..where((m) => m.id.equals(media.id))).write(
          const MediaCompanion(
            bodyEmbeddingVersion: Value(bodyEmbeddingModelVersion),
          ),
        );
      }

      final actionBodies = {
        for (final e in bodyDbIds.entries) e.value: analysis.bodies[e.key],
      };
      final characterBodyIds = <int, int>{};
      newCharacters = await CharacterRepository(_db, _files).store(
        media,
        analysis,
        frameNumber: frameNumber,
        timestampMs: timestampMs,
        bodyEvidence: actionBodies,
        bodyIdOf: characterBodyIds,
      );
      // Roadmap section 8: exposed / covered regions, only when the PC was asked for them. Written
      // after the characters so a region on a drawn figure's body can point at its stored body.
      final sensitive = analysis.sensitiveRegions;
      if (sensitive != null) {
        await SensitiveStore(_db, clock: _clock).replaceRegions(
          media.id,
          sensitive,
          imageW: w,
          imageH: h,
          bodyIds: bodyDbIds,
          characterBodyIds: characterBodyIds,
          modelVersion: sensitiveModelVersion,
          frameNumber: frameNumber,
          timestampMs: timestampMs,
        );
      }
      if (video && timestampMs != null) {
        await ActionFrameStore(_db).put(
          media,
          frameNumber: frameNumber,
          timeMs: timestampMs,
          width: w,
          height: h,
          bodies: [
            for (final entry in actionBodies.entries)
              {
                'body': entry.key,
                'kpts': jsonDecode(_kpts(entry.value, w, h)),
                'extent': entry.value.extent,
              },
          ],
        );
      }

      if (repairCharacters) {
        final repair = CharacterRepair(_db);
        final rescan = IdentityRescan(_db);
        removed.addAll(
          await repair.reconcile(
            media,
            analysis,
            humanFaces: faceDbId.keys.toSet(),
            frameNumber: frameNumber,
            timestampMs: timestampMs,
            bothKinds: await rescan.pending(media.id),
          ),
        );
        if (complete) await repair.finish(media.id);
        if (complete) await rescan.finish(media.id);
      }

      // Detections the user moved to a person or character join it.
      await KindOverrideStore(
        _db,
      ).applyTargets(media, frameNumber: frameNumber, timestampMs: timestampMs);
      // During a clean rescan, snap confirmed face & manual body anchors back immediately.
      await CleanRescanService.applyAnchorsForMedia(
        _db,
        media,
        frameNumber: frameNumber,
        timestampMs: timestampMs,
        now: now,
      );
      if (frameNumber == null) {
        // A new pose/body pass invalidates automatic equipment associations.
        // User corrections and removals survive the next recognition pass.
        await (_db.delete(
          _db.equipmentPhotos,
        )..where((e) => e.mediaId.equals(media.id))).go();
        await (_db.delete(_db.equipmentObjects)..where(
              (e) => e.mediaId.equals(media.id) & e.state.equals('suggested'),
            ))
            .go();
      }
      await (_db.update(_db.media)..where((m) => m.id.equals(media.id))).write(
        MediaCompanion(
          scanStatus: Value(complete ? 'done' : 'scanning'),
          lastScannedFrame: frameNumber == null
              ? const Value.absent()
              : Value(frameNumber + 1),
          scanVersion: const Value(scanVersion),
          scannedAt: Value(now),
          scanError: const Value(null),
        ),
      );
    });

    if (replaced.isNotEmpty || removed.isNotEmpty) {
      await _index.remove([...removed, for (final (id, _) in replaced) id]);
    }
    await _index.addAll([...newVectors, ...replaced]);
    // Not moved now: a photo moved right after its scan has usually no person yet (grouping runs later), and a
    // move per photo means a system sheet per photo. The scan moves them all, in chunks, once it has grouped.
    if (!facesOnly && !repairCharacters && autoOrganizer != null) {
      pendingOrganize.add(media.id);
    }
    return StoreOutcome(
      facesSeen: gated.length,
      newFaceIds: newIds,
      linkedFaces: linked,
      newBodies: newBodies,
      newCharacters: newCharacters,
    );
  }

  // ---- helpers ---------------------------------------------------------------------

  _Box _box(BBox pixels, int w, int h) {
    final n = pixels.normalized(w, h);
    return clampBox(n.x, n.y, n.w, n.h);
  }

  static Uint8List? _blobOf(Float32List? v) =>
      v == null ? null : embeddingToBlob(v);

  static String? _morphologyJson(Map<String, dynamic>? m) =>
      m == null ? null : jsonEncode(m);

  static double _r(double v) => (v * 10000).roundToDouble() / 10000;

  static String _kpsJson(DetectedFace face, int w, int h) => jsonEncode([
    for (final p in face.kps) [_r(p[0] / w), _r(p[1] / h)],
  ]);

  // ---- video tracks ---------------------------------------------------------------

  /// Embeddings change in place only through [_replaceView], so each is read once per video.
  final _vectors = <int, Float32List>{};
  int? _vectorsMedia;

  /// The face tracks of this video, with where each was seen shortly before [frameNumber].
  Future<Map<int, Track<Float32List>>> _faceTracks(
    int mediaId,
    int frameNumber,
    int? timestampMs,
  ) async {
    if (_vectorsMedia != mediaId) {
      _vectors.clear();
      _vectorsMedia = mediaId;
    }
    final rows = await _db
        .customSelect(
          '''
          SELECT f.id, f.track_id, f.quality_score,
            (f.person_id IS NULL AND f.review_dismissed = 0 AND f.hidden = 0
              AND NOT EXISTS (SELECT 1 FROM face_rejections r WHERE r.face_id = f.id)
              AND NOT EXISTS (SELECT 1 FROM identity_set_faces s WHERE s.face_id = f.id)
              AND NOT EXISTS (SELECT 1 FROM persons p WHERE p.avatar_face_id = f.id)) AS free
          FROM faces f WHERE f.media_id = ? AND f.kind = 'person' AND f.track_id IS NOT NULL ORDER BY f.id
          ''',
          variables: [Variable.withInt(mediaId)],
          readsFrom: {_db.faces},
        )
        .get();
    final missing = [
      for (final r in rows)
        if (!_vectors.containsKey(r.read<int>('id'))) r.read<int>('id'),
    ];
    for (var i = 0; i < missing.length; i += 500) {
      final chunk = missing.sublist(i, math.min(i + 500, missing.length));
      for (final r
          in await _db
              .customSelect(
                'SELECT id, embedding FROM faces WHERE id IN (${List.filled(chunk.length, '?').join(',')})',
                variables: [for (final id in chunk) Variable.withInt(id)],
                readsFrom: {_db.faces},
              )
              .get()) {
        _vectors[r.read<int>('id')] = embeddingFromBlob(
          r.read<Uint8List>('embedding'),
        );
      }
    }
    final tracks = <int, Track<Float32List>>{};
    for (final r in rows) {
      final id = r.read<int>('id');
      final trackId = r.read<int>('track_id');
      tracks
          .putIfAbsent(trackId, () => Track(trackId))
          .views
          .add(
            TrackView(
              id: id,
              value: _vectors[id]!,
              quality: r.read<double>('quality_score'),
              replaceable: r.read<bool>('free'),
            ),
          );
    }
    await _lastSeen('f', 'faces', mediaId, frameNumber, timestampMs, tracks);
    return tracks;
  }

  Future<Map<int, Track<List<double>?>>> _bodyTracks(
    int mediaId,
    int frameNumber,
    int? timestampMs,
  ) async {
    final rows = await _db
        .customSelect(
          '''
          SELECT b.id, b.track_id, b.appearance, b.score, f.track_id AS face_track
          FROM bodies b LEFT JOIN faces f ON f.id = b.face_id
          WHERE b.media_id = ? AND b.kind = 'person' AND b.track_id IS NOT NULL ORDER BY b.id
          ''',
          variables: [Variable.withInt(mediaId)],
          readsFrom: {_db.bodies, _db.faces},
        )
        .get();
    final tracks = <int, Track<List<double>?>>{};
    for (final r in rows) {
      final appearance = r.readNullable<Uint8List>('appearance');
      final trackId = r.read<int>('track_id');
      final track = tracks.putIfAbsent(trackId, () => Track(trackId));
      track.faceTrack ??= r.readNullable<int>('face_track');
      track.views.add(
        TrackView(
          id: r.read<int>('id'),
          value: appearance == null ? null : appearanceFromBlob(appearance),
          quality: r.read<double>('score'),
        ),
      );
    }
    await _lastSeen('b', 'bodies', mediaId, frameNumber, timestampMs, tracks);
    return tracks;
  }

  /// Fills each track's most recent box before [frameNumber], within the motion gap.
  Future<void> _lastSeen(
    String kind,
    String table,
    int mediaId,
    int frameNumber,
    int? timestampMs,
    Map<int, Track<Object?>> tracks,
  ) async {
    if (tracks.isEmpty) return;
    final rows = await _db
        .customSelect(
          '''
          SELECT t.track_id, d.x, d.y, d.w, d.h, d.timestamp_ms
          FROM media_detections d JOIN $table t ON t.id = d.ref_id
          WHERE d.media_id = ? AND d.kind = ? AND d.frame_number < ?
            AND (?4 IS NULL OR d.timestamp_ms IS NULL OR d.timestamp_ms >= ?4 - $trackMotionGapMs)
            AND t.track_id IS NOT NULL AND t.kind = 'person'
          ORDER BY d.frame_number DESC
          ''',
          variables: [
            Variable.withInt(mediaId),
            Variable.withString(kind),
            Variable.withInt(frameNumber),
            Variable<int>(timestampMs),
          ],
          readsFrom: {_db.mediaDetections},
        )
        .get();
    for (final r in rows) {
      final track = tracks[r.read<int>('track_id')];
      if (track == null || track.lastBox != null) continue;
      track
        ..lastBox = (
          x: r.read<double>('x'),
          y: r.read<double>('y'),
          w: r.read<double>('w'),
          h: r.read<double>('h'),
        )
        ..lastTimestampMs = r.readNullable<int>('timestamp_ms');
    }
  }

  Future<Map<int, int>> _trackIds(Iterable<int> faceIds) async {
    final ids = faceIds.toSet().toList();
    if (ids.isEmpty) return const {};
    return {
      for (final r
          in await _db
              .customSelect(
                'SELECT id, track_id FROM faces WHERE track_id IS NOT NULL AND id IN (${List.filled(ids.length, '?').join(',')})',
                variables: [for (final id in ids) Variable.withInt(id)],
                readsFrom: {_db.faces},
              )
              .get())
        r.read<int>('id'): r.read<int>('track_id'),
    };
  }

  /// A clearly better view takes the place of the track's weakest untouched one. Detections
  /// that pointed at it still show the same person.
  Future<void> _replaceView(
    int faceId,
    DetectedFace face,
    _Box box,
    int w,
    int h,
    int? frameNumber,
    int? timestampMs, {
    String? modelId,
  }) async {
    await (_db.update(_db.faces)..where((f) => f.id.equals(faceId))).write(
      FacesCompanion(
        modelId: modelId == null ? const Value.absent() : Value(modelId),
        embedding: Value(embeddingToBlob(face.embedding)),
        glintEmbedding: Value(
          face.embeddingV2 == null ? null : embeddingToBlob(face.embeddingV2!),
        ),
        glintModelId: Value(
          face.embeddingV2 == null ? null : (face.modelV2Id ?? 'glintr100@1'),
        ),
        qualityScore: Value(face.quality.score),
        qualityVersion: Value(face.quality.version),
        detScore: Value(face.detScore),
        facePx: Value(face.quality.facePx),
        sharpness: Value(face.quality.sharpness),
        embeddingNorm: Value(face.quality.embeddingNorm),
        yaw: Value(face.quality.pose?.yaw),
        pitch: Value(face.quality.pose?.pitch),
        roll: Value(face.quality.pose?.roll),
        bboxX: Value(box.x),
        bboxY: Value(box.y),
        bboxW: Value(box.w),
        bboxH: Value(box.h),
        kps: Value(_kpsJson(face, w, h)),
        frameNumber: Value(frameNumber),
        timestampMs: Value(timestampMs),
      ),
    );
    if (frameNumber != null) _vectors[faceId] = face.embedding;
    if (face.cropJpeg != null) {
      final path = await _files.writeFaceCrop(faceId, face.cropJpeg!);
      await (_db.update(_db.faces)..where((f) => f.id.equals(faceId))).write(
        FacesCompanion(cropPath: Value(path)),
      );
    }
  }

  String _kpts(DetectedBody body, int w, int h) => jsonEncode([
    for (final k in body.kpts ?? const <List<double>>[])
      [_r(k[0] / w), _r(k[1] / h), k[2]],
  ]);

  Future<List<_Existing>> _facesOfMedia(int mediaId, int? frameNumber) async {
    final rows = await _db
        .customSelect(
          "SELECT id, bbox_x, bbox_y, bbox_w, bbox_h, embedding, quality_score, quality_version, track_id FROM faces WHERE media_id = ? AND frame_number IS ? AND kind = 'person'",
          variables: [Variable.withInt(mediaId), Variable<int>(frameNumber)],
          readsFrom: {_db.faces},
        )
        .get();
    return [
      for (final r in rows)
        _Existing(
          r.read<int>('id'),
          (
            x: r.read<double>('bbox_x'),
            y: r.read<double>('bbox_y'),
            w: r.read<double>('bbox_w'),
            h: r.read<double>('bbox_h'),
          ),
          embeddingFromBlob(r.read<Uint8List>('embedding')),
          r.read<double>('quality_score'),
          r.read<int>('quality_version'),
          r.readNullable<int>('track_id'),
        ),
    ];
  }

  Future<List<_ExistingBody>> _bodiesOfMedia(
    int mediaId,
    int? frameNumber,
  ) async {
    final rows = await _db
        .customSelect(
          "SELECT id, face_id, bbox_x, bbox_y, bbox_w, bbox_h, appearance, track_id FROM bodies WHERE media_id = ? AND frame_number IS ? AND kind = 'person'",
          variables: [Variable.withInt(mediaId), Variable<int>(frameNumber)],
          readsFrom: {_db.bodies},
        )
        .get();
    return [
      for (final r in rows)
        _ExistingBody(
          r.read<int>('id'),
          r.readNullable<int>('face_id'),
          (
            x: r.read<double>('bbox_x'),
            y: r.read<double>('bbox_y'),
            w: r.read<double>('bbox_w'),
            h: r.read<double>('bbox_h'),
          ),
          r.readNullable<Uint8List>('appearance') == null
              ? null
              : appearanceFromBlob(r.read<Uint8List>('appearance')),
          r.readNullable<int>('track_id'),
        ),
    ];
  }

  /// A face seen again keeps its home photo; only a better view of it (higher quality, or scored by a
  /// newer quality version) refreshes its quality fields.
  /// False when that face no longer exists.
  Future<bool> _refreshLinkedFace(int faceId, DetectedFace face) async {
    final row = await (_db.select(
      _db.faces,
    )..where((f) => f.id.equals(faceId))).getSingleOrNull();
    if (row == null) return false;
    if (row.qualityVersion < face.quality.version ||
        face.quality.score > row.qualityScore) {
      await (_db.update(_db.faces)..where((f) => f.id.equals(faceId))).write(
        FacesCompanion(
          qualityScore: Value(face.quality.score),
          qualityVersion: Value(face.quality.version),
          detScore: Value(face.detScore),
          facePx: Value(face.quality.facePx),
          sharpness: Value(face.quality.sharpness),
          embeddingNorm: Value(face.quality.embeddingNorm),
          yaw: Value(face.quality.pose?.yaw),
          pitch: Value(face.quality.pose?.pitch),
          roll: Value(face.quality.pose?.roll),
        ),
      );
    }
    return true;
  }

  Future<void> _putDetection(
    int mediaId,
    String kind,
    int refId,
    _Box box,
    int? frameNumber,
    int? timestampMs, [
    String? outline,
    bool keepOutline = false,
  ]) async {
    if (keepOutline && outline == null) {
      final previous =
          await (_db.select(_db.mediaDetections)
                ..where(
                  (d) =>
                      d.mediaId.equals(mediaId) &
                      d.kind.equals(kind) &
                      d.refId.equals(refId) &
                      (frameNumber == null
                          ? d.frameNumber.isNull()
                          : d.frameNumber.equals(frameNumber)),
                )
                ..limit(1))
              .getSingleOrNull();
      outline = previous?.outline;
    }
    await _db.customUpdate(
      'DELETE FROM media_detections WHERE media_id = ? AND kind = ? AND ref_id = ? AND frame_number IS ?',
      variables: [
        Variable.withInt(mediaId),
        Variable.withString(kind),
        Variable.withInt(refId),
        Variable<int>(frameNumber),
      ],
      updates: {_db.mediaDetections},
    );
    await _db
        .into(_db.mediaDetections)
        .insert(
          MediaDetectionsCompanion.insert(
            mediaId: mediaId,
            frameNumber: Value(frameNumber),
            timestampMs: Value(timestampMs),
            kind: kind,
            refId: refId,
            x: box.x,
            y: box.y,
            w: box.w,
            h: box.h,
            outline: Value(outline),
          ),
        );
  }
}

class _ExistingBody {
  _ExistingBody(this.id, this.faceId, this.box, this.appearance, this.track);
  final int id;
  final int? faceId;
  final _Box box;
  final List<double>? appearance;
  final int? track;
}
