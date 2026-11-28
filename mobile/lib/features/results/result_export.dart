import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/db/app_database.dart';
import '../../data/repositories/ai_media_repository.dart';
import '../../library_providers.dart';
import '../privacy/app_lock.dart';

bool isGeneratedResult(ResultRow row) =>
    AiMediaRepository.generatedResultTypes.contains(row.type);

Future<bool> saveResultToGallery(WidgetRef ref, ResultRow row) async {
  final file = ref.read(fileStoreProvider).resolve(row.path);
  final platform = ref.read(privacyServiceProvider);
  if (!isGeneratedResult(row)) return platform.exportMedia(file, row.mime);
  final media = ref.read(aiMediaRepositoryProvider);
  return ref.read(scanEngineProvider).runLibraryAction(() async {
    final assetId = await platform.exportGeneratedMedia(file, row.mime);
    if (assetId == null) return false;
    await media.registerStudioExport(assetId, row);
    return true;
  });
}
