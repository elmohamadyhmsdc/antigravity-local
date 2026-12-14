import 'dart:async';
import 'dart:io' show File;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/router.dart';
import '../../data/db/app_database.dart';
import '../../data/media/media_library.dart';
import '../../data/platform/media_delete_channel.dart';
import '../../data/platform/native_video_player.dart';
import '../../data/repositories/media_queries.dart';
import '../../data/repositories/app_settings.dart';
import '../../data/repositories/people_repository.dart';
import '../../domain/actions/action_context.dart';
import '../../domain/actions/action_id.dart';
import '../../domain/actions/entity_ref.dart';
import '../../domain/corrections/correction_target.dart';
import '../../domain/corrections/correction_verb.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../../ui/actions/entity_action_sheet.dart';
import '../../ui/selection/delete_media_dialog.dart';
import '../bodies/body_naming.dart';
import '../bodies/equipment_screens.dart';
import '../bodies/group_pose_screens.dart';
import '../inspector/media_inspector.dart';
import '../marks/mark_tattoo.dart';
import '../people/people_actions.dart' show moveToOtherKind;
import '../scan/redetect_flow.dart';
import '../scan/scan_progress_card.dart' show startScan;
import '../shared/empty_state.dart';
import '../shared/image_preview.dart';
import '../shared/person_picker.dart';
import '../video_actions/video_actions_screen.dart';
import '../inspector/targeted_detect_sheet.dart';
import '../../data/api/dtos/analyze.dart';
import '../../ui/sheets/undo_snackbar.dart';
import 'layers_popover.dart';
import 'media_chrome.dart';
import 'media_page_item.dart';
import 'targeted_region_screen.dart';
import 'detection_actions.dart';

class MediaCollectionContext {
  const MediaCollectionContext({
    required this.assets,
    required this.initialIndex,
    required this.initialMedia,
    this.loadMore,
  });
  final List<AssetInfo> assets;
  final int initialIndex;
  final MediaRow initialMedia;
  final Future<List<AssetInfo>> Function()? loadMore;
}

/// L3 / P5b — MediaViewerScreen: Full screen viewer for photos and videos with layers,
/// horizontal swiping, auto-play zero-copy video, gesture controls, and EntityActionSheet.
class MediaViewerScreen extends ConsumerStatefulWidget {
  const MediaViewerScreen({
    super.key,
    required this.mediaId,
    this.initialTimestampMs,
    this.filter,
    this.collection,
  });

  final int mediaId;
  final int? initialTimestampMs;
  final MediaFilter? filter;
  final MediaCollectionContext? collection;

  @override
  ConsumerState<MediaViewerScreen> createState() => _MediaViewerScreenState();
}

class _MediaViewerScreenState extends ConsumerState<MediaViewerScreen> {
  late List<int> _mediaIds;
  late List<AssetInfo> _assets;
  int _currentIndex = 0;
  int? _initialCollectionIndex;
  late PageController _pageController;
  var _openingVideo = false;
  Offset? _swipeStart;
  int _pointerCount = 0;
  bool _multiTouch = false;
  var _loadingMore = false;
  int? _selectedDetectionId;
  var _chromeVisible = true;
  var _detailsOpen = false;
  var _zoomed = false;
  var _layers = const ViewerLayers(faces: false, bodies: false);
  var _targetedBusy = false;

  int get _pageCount =>
      widget.collection == null ? _mediaIds.length : _assets.length;

  StreamProvider<MediaRow?> _rowAt(int index) {
    final collection = widget.collection;
    if (collection == null) return mediaRowProvider(_mediaIds[index]);
    if (index == _initialCollectionIndex) {
      return mediaRowProvider(widget.mediaId);
    }
    return galleryMediaRowProvider(_assets[index]);
  }

  int? get _activeId => _currentIndex == _initialCollectionIndex
      ? widget.mediaId
      : ref.read(_rowAt(_currentIndex)).value?.id;

  @override
  void initState() {
    super.initState();
    _mediaIds = [widget.mediaId];
    _assets = widget.collection?.assets ?? const [];
    _currentIndex = widget.collection?.initialIndex ?? 0;
    _initialCollectionIndex = widget.collection?.initialIndex;
    _pageController = PageController(
      initialPage: _currentIndex,
      keepPage: false,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.collection == null) {
        unawaited(_loadIds());
      } else if (_currentIndex >= _pageCount - 1) {
        unawaited(_loadMore());
      }
    });
  }

  Future<void> _loadIds() async {
    try {
      final media = await ref.read(mediaRowProvider(widget.mediaId).future);
      if (!mounted || media == null) return;
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final queries = ref.read(mediaQueriesProvider);
      final filter = widget.filter ?? const MediaFilter();
      final list = await queries.ids(filter);
      if (!mounted) return;
      final index = list.indexOf(widget.mediaId);
      if (index < 0) return;
      final previousController = _pageController;
      setState(() {
        _mediaIds = list;
        _currentIndex = index;
        if (index != 0) {
          _zoomed = false;
          _pageController = PageController(initialPage: index, keepPage: false);
        }
      });
      if (previousController != _pageController) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          previousController.dispose();
        });
      }
    } catch (_) {
      // The selected item is still available if its collection cannot load.
    }
  }

  Future<void> _loadMore() async {
    final load = widget.collection?.loadMore;
    if (load == null || _loadingMore) return;
    _loadingMore = true;
    try {
      final assets = await load();
      if (mounted && assets.isNotEmpty) {
        setState(() {
          _assets = [..._assets, ...assets];
        });
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not load more photos. Return to Gallery to retry.',
            ),
          ),
        );
      }
    } finally {
      _loadingMore = false;
    }
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _searchGoogleLens(BuildContext context, MediaRow media) async {
    await searchPreviewImage(
      context,
      ref,
      ImagePreviewSource.asset(media.assetId, video: media.kind == 'video'),
    );
  }

  Future<void> _playVideo(
    BuildContext context,
    MediaRow media, {
    bool external = false,
    int? positionMs,
  }) async {
    if (_openingVideo) return;
    setState(() => _openingVideo = true);
    final l10n = AppLocalizations.of(context);
    try {
      final uri = await resolveVideoSource(
        ref.read(mediaLibraryProvider),
        media.assetId,
      );
      if (!context.mounted || !mounted || _activeId != media.id) {
        return;
      }
      if (uri != null) {
        final launched = external
            ? await NativeVideoPlayer.openVideo(
                uri.toString(),
                title: l10n.videoTitle,
              )
            : await NativeVideoPlayer.playVideo(
                uri.toString(),
                positionMs: positionMs,
              );
        if (launched) return;
      }
    } catch (_) {
      // A revoked permission or missing player is reported below.
    } finally {
      if (mounted) setState(() => _openingVideo = false);
    }
    if (context.mounted && mounted && _activeId == media.id) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.videoUnavailable)));
    }
  }

  Future<void> _shareOriginal(BuildContext context, MediaRow media) async {
    try {
      final asset = await AssetEntity.fromId(media.assetId);
      final file = await asset?.originFile;
      if (file == null) throw StateError('Original file unavailable');
      await SharePlus.instance.share(ShareParams(files: [XFile(file.path)]));
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }
  }

  Future<void> _deleteCurrentMedia(BuildContext context, MediaRow media) async {
    final result = await confirmAndDeleteMedia(
      context,
      ref,
      [
        MediaDeleteTarget(
          assetId: media.assetId,
          kind: media.kind,
          mediaId: media.id,
        ),
      ],
    );
    if (!mounted || result.cancelled || !result.hasDeleted) return;

    if (widget.collection == null) {
      if (_mediaIds.length <= 1) {
        if (context.mounted) Navigator.of(context).maybePop();
        return;
      }
      final removeIndex = _mediaIds.indexOf(media.id);
      final idx = removeIndex >= 0 ? removeIndex : _currentIndex;
      final nextIds = List<int>.from(_mediaIds)..removeAt(idx);
      final nextIndex = idx.clamp(0, nextIds.length - 1);
      final previousController = _pageController;
      setState(() {
        _mediaIds = nextIds;
        _currentIndex = nextIndex;
        _selectedDetectionId = null;
        _zoomed = false;
        _pageController = PageController(
          initialPage: nextIndex,
          keepPage: false,
        );
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        previousController.dispose();
      });
      return;
    }

    if (_assets.length <= 1) {
      if (context.mounted) Navigator.of(context).maybePop();
      return;
    }
    final removeIndex = _assets.indexWhere((a) => a.id == media.assetId);
    final idx = removeIndex >= 0 ? removeIndex : _currentIndex;
    if (idx == _initialCollectionIndex) {
      _initialCollectionIndex = null;
    } else if (_initialCollectionIndex != null &&
        idx < _initialCollectionIndex!) {
      _initialCollectionIndex = _initialCollectionIndex! - 1;
    }
    final nextAssets = List<AssetInfo>.from(_assets)..removeAt(idx);
    final nextIndex = idx.clamp(0, nextAssets.length - 1);
    final previousController = _pageController;
    setState(() {
      _assets = nextAssets;
      _currentIndex = nextIndex;
      _selectedDetectionId = null;
      _zoomed = false;
      _pageController = PageController(
        initialPage: nextIndex,
        keepPage: false,
      );
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      previousController.dispose();
    });
  }

  Future<void> _requestDetailedScan(
    BuildContext context,
    MediaRow media,
  ) async {
    final l = AppLocalizations.of(context);
    if (ref.read(mobileApiProvider) == null) {
      context.push(Routes.connection);
      return;
    }
    try {
      final queued = await ref
          .read(videoScanCoverageProvider)
          .requestDetailed(media.id);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            queued ? l.videoDetailedQueued : l.videoDetailedAlready,
          ),
        ),
      );
      if (queued && !ref.read(scanEngineProvider).isRunning) {
        await startScan(ref, enumerate: false, resumeRepairs: false);
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l.peopleActionError('$e'))));
      }
    }
  }

  Future<void> _toggleAiLabel(BuildContext context, MediaRow media) async {
    final l = AppLocalizations.of(context);
    final marking = media.aiOrigin == null;
    if (marking) {
      final agreed = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(l.aiGeneratedMark),
          content: Text(l.aiGeneratedMarkHelp),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(l.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(l.aiGeneratedMark),
            ),
          ],
        ),
      );
      if (agreed != true || !mounted) return;
    }
    try {
      final repo = ref.read(aiMediaRepositoryProvider);
      final library = ref.read(mediaLibraryProvider);
      File? original;
      if (marking && library is OriginalMediaLibrary) {
        try {
          original = await (library as OriginalMediaLibrary).originalFile(
            media.assetId,
          );
        } on Exception {
          // The stored MediaStore ID still protects a file without a readable original.
        }
      }
      if (!mounted) return;
      await ref
          .read(scanEngineProvider)
          .runLibraryAction(
            () => marking
                ? repo.mark(media.id, original: original)
                : repo.unmark(media.id),
          );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              marking ? l.aiGeneratedExcluded : l.aiGeneratedQueued,
            ),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l.peopleActionError('$e'))));
      }
    }
  }

  Future<void> _addAiAlbum(BuildContext context, MediaRow media) async {
    final l = AppLocalizations.of(context);
    final choice = await pickPerson(
      context,
      title: l.aiGeneratedAlbums,
      allowNew: false,
      kind: 'all',
    );
    final person = choice?.personId;
    if (!mounted || person == null) return;
    await ref.read(aiMediaRepositoryProvider).addToAlbum(media.id, person);
  }

  Future<void> _fileKindMenu(BuildContext context, MediaRow media) async {
    final l10n = AppLocalizations.of(context);
    final corrections = ref.read(kindCorrectionsProvider);
    final current = await corrections.mediaKind(media.id);
    if (!context.mounted) return;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                l10n.mediaKindTitle,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              subtitle: Text(l10n.mediaKindNote),
            ),
            const Divider(height: 1),
            for (final (value, label, icon) in [
              ('auto', l10n.mediaKindAuto, Icons.auto_awesome),
              ('person', l10n.mediaKindPeople, Icons.person_outline),
              ('character', l10n.mediaKindCharacters, Icons.draw_outlined),
            ])
              ListTile(
                key: Key('media-kind-$value'),
                leading: Icon(icon),
                title: Text(label),
                trailing: (current ?? 'auto') == value
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.pop(context, value),
              ),
          ],
        ),
      ),
    );
    if (choice == null || choice == (current ?? 'auto')) return;
    await corrections.setMediaKind(media.id, choice == 'auto' ? null : choice);
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(l10n.kindMoved(1))));
    await startScan(ref, enumerate: false);
  }

  void _showStudioMenu(BuildContext context, MediaRow media) {
    if (media.aiOrigin != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context).aiGeneratedExcluded),
        ),
      );
      return;
    }
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;

    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 8, bottom: 12),
                  child: Row(
                    children: [
                      Icon(Icons.auto_awesome, color: primary, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'AI Studio & Creative Tools',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                if (media.kind == 'photo') ...[
                  _StudioToolTile(
                    key: const Key('action-ai-photo-edit'),
                    icon: Icons.auto_fix_high,
                    accentColor: const Color(0xFF8B5CF6),
                    title: 'AI Edit (تعديل بالذكاء الاصطناعي)',
                    subtitle:
                        'Erase or replace objects and clothing with a prompt',
                    onTap: () {
                      Navigator.pop(sheetContext);
                      context.push('${Routes.photoEdit}?media=${media.id}');
                    },
                  ),
                ],
                _StudioToolTile(
                  icon: Icons.face_retouching_natural,
                  accentColor: const Color(0xFF10B981),
                  title: 'Reface',
                  subtitle: 'Seamless face swap with high identity fidelity',
                  onTap: () {
                    Navigator.pop(sheetContext);
                    context.push(
                      '${Routes.studioReface}?target=media:${media.id}',
                    );
                  },
                ),
                if (media.kind == 'photo') ...[
                  _StudioToolTile(
                    icon: Icons.checkroom_outlined,
                    accentColor: const Color(0xFFF59E0B),
                    title: 'Restyle',
                    subtitle:
                        'Transform outfits and generate styled fashion shots',
                    onTap: () {
                      Navigator.pop(sheetContext);
                      context.push('${Routes.restyle}?media=${media.id}');
                    },
                  ),
                  _StudioToolTile(
                    icon: Icons.folder_outlined,
                    accentColor: const Color(0xFF3B82F6),
                    title: 'Add to training dataset',
                    subtitle: 'Add as a LoRA model training reference',
                    onTap: () {
                      Navigator.pop(sheetContext);
                      context.push(
                        '${Routes.studioDatasetsNew}?media=${media.id}',
                      );
                    },
                  ),
                  _StudioToolTile(
                    icon: Icons.auto_awesome_outlined,
                    accentColor: const Color(0xFFEC4899),
                    title: 'Generate with this reference',
                    subtitle: 'Use as inspiration for new image generation',
                    onTap: () {
                      Navigator.pop(sheetContext);
                      context.push(
                        '${Routes.studioGenerate}?media=${media.id}',
                      );
                    },
                  ),
                ],
                _StudioToolTile(
                  icon: Icons.motion_photos_on_outlined,
                  accentColor: const Color(0xFF06B6D4),
                  title: 'Name an action',
                  subtitle: 'Label poses, activities and key movements',
                  onTap: () {
                    Navigator.pop(sheetContext);
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ActionExampleScreen(media: media),
                      ),
                    );
                  },
                ),
                _StudioToolTile(
                  key: const Key('action-delete-media'),
                  icon: Icons.delete_outline,
                  accentColor: theme.colorScheme.error,
                  title: 'Delete from device',
                  subtitle: 'Move to Android Trash or delete permanently',
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _deleteCurrentMedia(context, media);
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showTools(BuildContext context, MediaRow media) {
    _showStudioMenu(context, media);
  }

  void _showDetectionActions(
    BuildContext context,
    MediaDetection d,
    Map<int, PersonSummary> people,
  ) {
    final EntityRef entity;
    final String title;
    if (d.isFace) {
      entity = FaceEntityRef(
        d.refId,
        mediaId: widget.mediaId,
        personId: d.personId,
      );
      title = 'Face actions';
    } else if (d.isBody) {
      entity = BodyEntityRef(
        d.refId,
        mediaId: widget.mediaId,
        personId: d.personId,
      );
      title = 'Body actions';
    } else if (d.isArea) {
      entity = SensitiveRegionEntityRef(
        d.refId,
        mediaId: widget.mediaId,
        bodyId: d.personId,
      );
      title = d.label != null && d.label!.isNotEmpty
          ? d.label!
          : 'Area actions';
    } else {
      entity = EquipmentEntityRef(
        d.refId,
        mediaId: widget.mediaId,
        bodyId: d.personId,
        name: d.label,
      );
      title = d.label != null && d.label!.isNotEmpty
          ? d.label!
          : 'Equipment actions';
    }

    final actionContext = ActionContext(
      isMultiSelect: false,
      isVideo: d.frameNumber != null,
      hasPerson: d.personId != null,
      isPcConnected: ref.read(mobileApiProvider) != null,
    );

    EntityActionSheet.show(
      context: context,
      entity: entity,
      supportedActions: detectionActionsFor(d),
      title: title,
      actionContext: actionContext,
      onActionSelected: (id) =>
          _dispatchDetectionAction(context, d, id, people),
    );
  }

  Future<void> _dispatchDetectionAction(
    BuildContext context,
    MediaDetection d,
    ActionId action,
    Map<int, PersonSummary> people,
  ) async {
    final l10n = AppLocalizations.of(context);
    final repo = ref.read(peopleRepositoryProvider);

    final activeId = _activeId;
    if (activeId == null) return;
    switch (action) {
      case ActionId.open:
        if (d.personId != null) {
          context.push('${Routes.people}/${d.personId}');
        }
      case ActionId.assignPerson:
        final choice = await pickPerson(
          context,
          excludePersonId: d.personId,
          allowNew: d.isFace,
          kind: d.figure,
        );
        if (choice == null) return;
        if (d.isFace) {
          final target = await resolveChoice(
            ref,
            choice,
            faceIds: [d.refId],
            kind: d.figure,
          );
          if (!choice.isNew) await repo.assignFaces([d.refId], target);
        } else if (choice.personId != null) {
          await repo.linkBody(d.refId, choice.personId!);
        }
      case ActionId.notThisPerson:
        if (d.personId != null) {
          if (d.isFace) {
            await repo.rejectFaces([d.refId], fromPersonId: d.personId!);
          } else {
            await repo.rejectBody(d.refId, personId: d.personId!);
          }
        }
      case ActionId.changeKind:
        await moveToOtherKind(
          context,
          ref,
          fromKind: d.figure,
          faceIds: d.isFace ? [d.refId] : const [],
          bodyIds: d.isFace ? const [] : [d.refId],
        );
      case ActionId.refaceThis:
        context.push(
          '${Routes.studioReface}?target=media:$activeId,det:${d.id}',
        );
      case ActionId.restyleThis:
        context.push('${Routes.restyle}?media=$activeId&target=${d.id}');
      case ActionId.similarPose:
        context.push('${Routes.bodies}?similar=${d.refId}');
      case ActionId.similarColours:
        context.push('${Routes.bodies}?colours=${d.refId}');
      case ActionId.namePose:
        await nameBodyPose(context, ref, d.refId);
      case ActionId.nameOutfit:
        await nameBodyOutfit(context, ref, d.refId);
      case ActionId.nameGroupPose:
        await nameGroupPose(context, ref, activeId);
      case ActionId.markTattoo:
        await showMarkTattoo(context, ref, d.refId);
      case ActionId.boxEquipment:
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => EquipmentPhotoScreen(mediaId: activeId),
          ),
        );
      case ActionId.delete:
        if (!d.isFace) return;
        final ok = await confirm(
          context,
          title: l10n.deleteFacesTitle(1),
          body: l10n.deleteFacesBody,
          confirmLabel: l10n.delete,
          cancelLabel: l10n.cancel,
          destructive: true,
        );
        if (ok) await repo.deleteFaces([d.refId]);
      case ActionId.notARealThing:
        final service = ref.read(correctionServiceProvider);
        final CorrectionTarget target = d.isFace
            ? FaceLinkTarget(
                faceId: d.refId,
                mediaId: activeId,
                personId: d.personId,
              )
            : d.isBody
            ? BodyLinkTarget(
                bodyId: d.refId,
                mediaId: activeId,
                personId: d.personId,
              )
            : d.isArea
            ? SensitiveRegionTarget(regionId: d.refId, mediaId: activeId)
            : EquipmentOwnerTarget(objectId: d.refId, mediaId: activeId);
        try {
          final result = await service.apply(
            target,
            CorrectionVerb.notARealThing,
          );
          if (!mounted) return;
          UndoSnackbar.show(
            context: this.context,
            message: 'Detection excluded',
            onUndo: () async {
              await service.undo(result.undoToken);
            },
          );
        } catch (_) {
          if (mounted) {
            ScaffoldMessenger.of(this.context).showSnackBar(
              const SnackBar(
                content: Text("Couldn't update this detection. Try again."),
              ),
            );
          }
        }
      default:
        break;
    }
  }

  void _showDetails(
    BuildContext context,
    MediaRow media,
    List<MediaDetection> faces,
    List<MediaDetection> bodies,
    List<MediaDetection> areas,
    List<MediaDetection> equipment,
    Map<int, PersonSummary> people,
  ) {
    setState(() => _detailsOpen = true);
    MediaInspector.show(
      context: context,
      media: media,
      faces: faces,
      bodies: bodies,
      areas: areas,
      equipment: equipment,
      people: people,
      selectedDetectionId: _selectedDetectionId,
      onSelectDetection: (d) => setState(() => _selectedDetectionId = d.id),
      onAction: (d, action) =>
          _dispatchDetectionAction(context, d, action, people),
      durationMs: media.durationMs,
      onDetect: media.aiOrigin == null
          ? () => _startTargetedDetect(context, media)
          : null,
    ).whenComplete(() {
      if (mounted) setState(() => _detailsOpen = false);
    });
  }

  void _startTargetedDetect(BuildContext context, MediaRow media) {
    if (_targetedBusy || media.aiOrigin != null) return;
    TargetedDetectSheet.show(
      context: context,
      allowAnimeFaces: media.kind == 'photo',
      onStart: (kind, isRoiMode) =>
          _prepareTargetedDetect(media, kind, isRoiMode),
    );
  }

  Future<void> _prepareTargetedDetect(
    MediaRow media,
    String kind,
    bool selectArea,
  ) async {
    if (_targetedBusy) return;
    setState(() => _targetedBusy = true);
    try {
      final bytes = await ref
          .read(mediaLibraryProvider)
          .viewerImage(media.assetId, maxSide: 2560);
      if (!mounted) return;
      if (bytes == null) throw StateError('Could not open this photo.');
      BBox? roi;
      if (selectArea) {
        roi = await Navigator.of(context).push<BBox>(
          MaterialPageRoute(
            builder: (_) => TargetedRegionScreen(bytes: bytes, kind: kind),
          ),
        );
        if (roi == null || !mounted) return;
      }
      await _submitTargetedDetect(media, kind, roi, bytes);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not scan this area: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _targetedBusy = false);
    }
  }

  Future<void> _submitTargetedDetect(
    MediaRow media,
    String kind,
    BBox? roi,
    Uint8List bytes,
  ) async {
    final api = ref.read(mobileApiProvider);
    if (api == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Connect to your PC first to run AI detection'),
        ),
      );
      return;
    }
    final engine = ref.read(scanEngineProvider);
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          engine.isRunning
              ? AppLocalizations.of(context).scanPhotoActionWaiting
              : 'Scanning selected area...',
        ),
        duration: const Duration(days: 1),
      ),
    );
    final response = await engine.runLibraryAction(() async {
      if (mounted) {
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Scanning selected area...'),
            duration: Duration(days: 1),
          ),
        );
      }
      return api.analyzeTargeted(bytes, targetKind: kind, roi: roi);
    });
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    if (_activeId != media.id) return;
    final first = response.detections.firstOrNull;
    if (kind == 'anime_face' &&
        (first?.embedding == null || first?.cropJpeg == null)) {
      throw StateError(
        'The PC returned no character identity. Update the PC server and retry.',
      );
    }
    final targetBBox = first?.bbox ?? roi;
    if (targetBBox == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No detection found. Try selecting a smaller area.'),
        ),
      );
      return;
    }
    await TargetedNameSheet.show(
      context: context,
      kind: kind,
      bbox: targetBBox,
      initialName: kind == 'anime_face' ? '' : (first?.label ?? ''),
      cropJpeg: first?.cropJpeg,
      manual: first?.manual ?? false,
      isVideo: media.kind == 'video',
      onSave: (name, personId, scope) async {
        final entry = TargetedEntry(
          mediaId: media.id,
          kind: kind,
          bbox: targetBBox,
          label: kind == 'anime_face'
              ? name
              : (name.isNotEmpty ? name : (first?.label ?? 'custom')),
          personId: personId,
          outline: first?.outline,
          keypoints: first?.keypoints,
          embedding: first?.embedding,
          embeddingModelId: first?.embeddingModelId,
          cropJpeg: first?.cropJpeg,
          score: first?.score ?? 1.0,
          facePx: first?.facePx ?? 100.0,
          manual: first?.manual ?? false,
          scope: scope,
        );
        final service = ref.read(targetedDetectionServiceProvider);
        final res = await ref
            .read(scanEngineProvider)
            .runLibraryAction(() => service.apply(entry));
        if (!mounted) return;
        setState(() {
          if (kind == 'area') {
            _layers = _layers.copyWith(areas: true);
          } else if (kind == 'object') {
            _layers = _layers.copyWith(equipment: true);
          } else if (kind == 'body') {
            _layers = _layers.copyWith(bodies: true);
          } else if (kind == 'face' || kind == 'anime_face') {
            _layers = _layers.copyWith(faces: true);
          }
        });
        UndoSnackbar.show(
          context: context,
          message: kind == 'anime_face'
              ? 'Saved anime face'
              : 'Saved detection',
          onUndo: () =>
              engine.runLibraryAction(() => service.undo(res.undoToken)),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final watchedRow = ref.watch(_rowAt(_currentIndex));
    final collection = widget.collection;
    final row =
        watchedRow.isLoading && _currentIndex == _initialCollectionIndex
        ? AsyncData<MediaRow?>(collection!.initialMedia)
        : watchedRow;
    final media = row.value;
    final detections = media == null
        ? const <MediaDetection>[]
        : ref.watch(detectionsProvider(media.id)).value ??
              const <MediaDetection>[];
    final personIds = {
      for (final d in detections)
        if (d.personId != null) d.personId!,
    }.toList()..sort();
    final people = personIds.isEmpty
        ? const <int, PersonSummary>{}
        : ref.watch(mediaPeopleProvider(personIds.join(','))).value ??
              const <int, PersonSummary>{};
    final videoCoverage = media?.kind == 'video'
        ? ref.watch(videoCoverageModeProvider(media!)).value
        : null;
    final takenAt = media?.takenAt;
    final taken = takenAt == null
        ? null
        : DateFormat.yMMMd().add_Hm().format(
            DateTime.fromMillisecondsSinceEpoch(takenAt),
          );
    final faces = [
      for (final d in detections)
        if (d.isFace) d,
    ];
    final bodies = [
      for (final d in detections)
        if (d.isBody) d,
    ];
    final areas = [
      for (final d in detections)
        if (d.isArea) d,
    ];
    final equipment = [
      for (final d in detections)
        if (d.isEquipment) d,
    ];

    final availability = LayerAvailability(
      hasFaces: faces.isNotEmpty,
      hasBodies: bodies.isNotEmpty,
      hasAreas: areas.isNotEmpty,
      hasEquipment: equipment.isNotEmpty,
    );

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: PreferredSize(
        preferredSize: Size.fromHeight(_chromeVisible ? kToolbarHeight : 0),
        child: media == null
            ? AppBar(
                backgroundColor: Colors.black,
                foregroundColor: Colors.white,
              )
            : MediaChromeTopBar(
                media: media,
                title:
                    taken ??
                    (media.kind == 'video' ? l10n.videoTitle : l10n.photoTitle),
                layers: _layers,
                availability: availability,
                visible: _chromeVisible,
                onLayersChanged: (updated) => setState(() => _layers = updated),
                onOpenNativePlayer: () =>
                    _playVideo(context, media, external: true),
                onRedetect: () => redetectFlow(context, ref, mediaId: media.id),
                onChangeFileKind: () => _fileKindMenu(context, media),
                onLens: () => _searchGoogleLens(context, media),
                onDrawAnimeFace:
                    media.aiOrigin == null &&
                        media.kind == 'photo' &&
                        !_targetedBusy
                    ? () => _prepareTargetedDetect(media, 'anime_face', true)
                    : null,
                onDetailedScan:
                    media.aiOrigin == null &&
                        videoCoverage != VideoScanMode.detailed
                    ? () => _requestDetailedScan(context, media)
                    : null,
                onAiLabel: media.aiOrigin == 'studio'
                    ? null
                    : () => _toggleAiLabel(context, media),
                onAiAlbum: media.aiOrigin != null
                    ? () => _addAiAlbum(context, media)
                    : null,
                videoScanLabel: videoCoverage == VideoScanMode.quick
                    ? l10n.videoQuickComplete
                    : videoCoverage == VideoScanMode.detailed
                    ? l10n.videoDetailedComplete
                    : null,
              ),
      ),
      body: Column(
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) => AnimatedPadding(
                duration: const Duration(milliseconds: 200),
                padding: EdgeInsets.only(
                  bottom: _detailsOpen
                      ? (constraints.maxHeight -
                                (MediaQuery.sizeOf(context).height * .25 -
                                    kToolbarHeight))
                            .clamp(0.0, constraints.maxHeight)
                      : 0,
                ),
                child: Listener(
                  onPointerDown: (event) {
                    _pointerCount++;
                    if (_pointerCount == 1) {
                      _swipeStart = event.position;
                      _multiTouch = false;
                    } else {
                      _multiTouch = true;
                    }
                  },
                  onPointerUp: (event) {
                    _pointerCount--;
                    final start = _swipeStart;
                    if (!_multiTouch &&
                        !_zoomed &&
                        media != null &&
                        media.kind == 'photo' &&
                        start != null &&
                        start.dy > MediaQuery.sizeOf(context).height * .65 &&
                        start.dy - event.position.dy > 80 &&
                        (start.dx - event.position.dx).abs() < 60) {
                      _showDetails(
                        context,
                        media,
                        faces,
                        bodies,
                        areas,
                        equipment,
                        people,
                      );
                    }
                    if (_pointerCount == 0) _swipeStart = null;
                  },
                  onPointerCancel: (_) {
                    _pointerCount = 0;
                    _swipeStart = null;
                    _multiTouch = true;
                  },
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      KeyedSubtree(
                        key: ValueKey(_pageController),
                        child: PageView.builder(
                          key: const Key('media-page-view'),
                          controller: _pageController,
                          allowImplicitScrolling: true,
                          physics: _zoomed
                              ? const NeverScrollableScrollPhysics()
                              : null,
                          itemCount: _pageCount,
                          onPageChanged: (i) {
                            if (i >= _pageCount || i == _currentIndex) {
                              return;
                            }
                            setState(() {
                              _currentIndex = i;
                              _selectedDetectionId = null;
                              _zoomed = false;
                            });
                            if (i >= _pageCount - 3) {
                              unawaited(_loadMore());
                            }
                          },
                          itemBuilder: (context, i) {
                            final asset = widget.collection == null
                                ? null
                                : _assets[i];
                            final isActive = i == _currentIndex;
                            return MediaPageViewItem(
                              key: ValueKey(asset?.id ?? _mediaIds[i]),
                              media: isActive ? row : const AsyncLoading(),
                              asset: asset,
                              inactiveMediaId: asset == null
                                  ? _mediaIds[i]
                                  : null,
                              isActive: isActive,
                              layers: _layers,
                              people: people,
                              detections: isActive ? detections : const [],
                              openingVideo: _openingVideo,
                              onRetry: () => ref.invalidate(_rowAt(i)),
                              onToggleChrome: () => setState(
                                () => _chromeVisible = !_chromeVisible,
                              ),
                              onZoomChanged: (zoomed) {
                                if (_zoomed != zoomed && i == _currentIndex) {
                                  setState(() => _zoomed = zoomed);
                                }
                              },
                              onTapBox: (d) =>
                                  _showDetectionActions(context, d, people),
                              initialTimestampMs:
                                  media?.id == widget.mediaId && isActive
                                  ? widget.initialTimestampMs
                                  : null,
                              onPlayVideo: (row, position) => _playVideo(
                                context,
                                row,
                                positionMs: position,
                              ),
                            );
                          },
                        ),
                      ),
                      if (media != null)
                        PositionedDirectional(
                          top: 12,
                          end: 12,
                          child: AnimatedOpacity(
                            opacity: _chromeVisible ? 1.0 : 0.0,
                            duration: const Duration(milliseconds: 180),
                            curve: Curves.easeInOut,
                            child: IgnorePointer(
                              ignoring: !_chromeVisible,
                              child: ClipOval(
                                child: Material(
                                  color: Colors.black.withValues(alpha: 0.55),
                                  child: IconButton(
                                    key: const Key('media-viewer-delete'),
                                    tooltip: 'Delete',
                                    icon: const Icon(
                                      Icons.delete_outline,
                                      color: Colors.white,
                                      size: 20,
                                    ),
                                    onPressed: () =>
                                        _deleteCurrentMedia(context, media),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (media != null)
            MediaChromeBottomBar(
              media: media,
              visible: _chromeVisible,
              onShare: () => _shareOriginal(context, media),
              onStudio: () => _showStudioMenu(context, media),
              onTools: () => _showTools(context, media),
              onDetect: () => _startTargetedDetect(context, media),
              onDetails: () => _showDetails(
                context,
                media,
                faces,
                bodies,
                areas,
                equipment,
                people,
              ),
              onLens: () => _searchGoogleLens(context, media),
              onOpenNativePlayer: () =>
                  _playVideo(context, media, external: true),
            ),
        ],
      ),
    );
  }
}

class _StudioToolTile extends StatelessWidget {
  const _StudioToolTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.accentColor,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final Color? accentColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = accentColor ?? theme.colorScheme.primary;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: theme.colorScheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
            width: 0.8,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, color: accent, size: 22),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.1,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          height: 1.25,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right,
                  color: theme.colorScheme.onSurfaceVariant.withValues(
                    alpha: 0.6,
                  ),
                  size: 20,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
