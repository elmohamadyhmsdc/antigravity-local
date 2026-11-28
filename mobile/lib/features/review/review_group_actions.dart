import '../../l10n/app_localizations.dart';
import '../shared/person_picker.dart';
import 'review_media_viewer.dart';

ReviewViewerDecisions groupViewerDecisions(
  AppLocalizations l, {
  required String kind,
  required int total,
  required Future<bool> Function(PersonChoice choice) assign,
  required ReviewViewerSave dismiss,
  List<ReviewViewerAction> more = const [],
}) => ReviewViewerDecisions(
  acceptLabel: l.assignTo,
  rejectLabel: l.notAPerson,
  requireSelectionForAccept: true,
  selectionSummary: (selected) => l.reviewGroupSelection(selected, total),
  prepare: (context, accept) async {
    if (!accept) return dismiss;
    final choice = await pickPerson(context, title: l.assignTo, kind: kind);
    return choice == null ? null : () => assign(choice);
  },
  more: more,
);
