import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[Locale('en')];

  /// No description provided for @scanPhotoActionWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for the current scan item to finish…'**
  String get scanPhotoActionWaiting;

  /// No description provided for @scanPhotoActionRunning.
  ///
  /// In en, this message translates to:
  /// **'Applying photo action…'**
  String get scanPhotoActionRunning;

  /// No description provided for @redetectCancelled.
  ///
  /// In en, this message translates to:
  /// **'Detection cancelled.'**
  String get redetectCancelled;

  /// No description provided for @bulkOpen.
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get bulkOpen;

  /// No description provided for @bulkActions.
  ///
  /// In en, this message translates to:
  /// **'Actions ({count})'**
  String bulkActions(int count);

  /// No description provided for @bulkCompleted.
  ///
  /// In en, this message translates to:
  /// **'Completed for {count} selected items'**
  String bulkCompleted(int count);

  /// No description provided for @bulkSelectLoaded.
  ///
  /// In en, this message translates to:
  /// **'Select loaded items ({count})'**
  String bulkSelectLoaded(int count);

  /// No description provided for @reviewSaving.
  ///
  /// In en, this message translates to:
  /// **'Saving decisions…'**
  String get reviewSaving;

  /// No description provided for @reviewOpenInGallery.
  ///
  /// In en, this message translates to:
  /// **'Open in gallery'**
  String get reviewOpenInGallery;

  /// No description provided for @reviewOpenProfile.
  ///
  /// In en, this message translates to:
  /// **'Open profile'**
  String get reviewOpenProfile;

  /// No description provided for @reviewKeepSelected.
  ///
  /// In en, this message translates to:
  /// **'Keep selected'**
  String get reviewKeepSelected;

  /// No description provided for @reviewRemoveSelected.
  ///
  /// In en, this message translates to:
  /// **'Remove selected'**
  String get reviewRemoveSelected;

  /// No description provided for @reviewMoveToPerson.
  ///
  /// In en, this message translates to:
  /// **'Move to {name}'**
  String reviewMoveToPerson(String name);

  /// No description provided for @reviewSuggestedPerson.
  ///
  /// In en, this message translates to:
  /// **'Suggested person · {name}'**
  String reviewSuggestedPerson(String name);

  /// No description provided for @reviewAssignmentOutcome.
  ///
  /// In en, this message translates to:
  /// **'{kept} to keep · {removed} to remove'**
  String reviewAssignmentOutcome(int kept, int removed);

  /// No description provided for @reviewGroupSelection.
  ///
  /// In en, this message translates to:
  /// **'{selected} of {total} faces selected'**
  String reviewGroupSelection(int selected, int total);

  /// No description provided for @reviewLoadMore.
  ///
  /// In en, this message translates to:
  /// **'Load more'**
  String get reviewLoadMore;

  /// No description provided for @reviewItemsCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 item} other{{count} items}}'**
  String reviewItemsCount(int count);

  /// No description provided for @reviewNoExcludedEntries.
  ///
  /// In en, this message translates to:
  /// **'No items in this category'**
  String get reviewNoExcludedEntries;

  /// No description provided for @reviewRestoreToUnsorted.
  ///
  /// In en, this message translates to:
  /// **'Return to Unsorted'**
  String get reviewRestoreToUnsorted;

  /// No description provided for @reviewRestoredToUnsorted.
  ///
  /// In en, this message translates to:
  /// **'Returned to Unsorted'**
  String get reviewRestoredToUnsorted;

  /// No description provided for @reviewRelatedPhoto.
  ///
  /// In en, this message translates to:
  /// **'Source photo'**
  String get reviewRelatedPhoto;

  /// No description provided for @reviewRelatedVideo.
  ///
  /// In en, this message translates to:
  /// **'Source video'**
  String get reviewRelatedVideo;

  /// No description provided for @reviewMergeReview.
  ///
  /// In en, this message translates to:
  /// **'Review merge'**
  String get reviewMergeReview;

  /// No description provided for @reviewPreparingPhotos.
  ///
  /// In en, this message translates to:
  /// **'Preparing photo list…'**
  String get reviewPreparingPhotos;

  /// No description provided for @reviewPreparingProgress.
  ///
  /// In en, this message translates to:
  /// **'Preparing photo list · {loaded} of {total} items'**
  String reviewPreparingProgress(int loaded, int total);

  /// No description provided for @reviewLoadingOriginal.
  ///
  /// In en, this message translates to:
  /// **'Loading original…'**
  String get reviewLoadingOriginal;

  /// No description provided for @reviewLoadingReference.
  ///
  /// In en, this message translates to:
  /// **'Loading reference…'**
  String get reviewLoadingReference;

  /// No description provided for @reviewLoadingSuggestions.
  ///
  /// In en, this message translates to:
  /// **'Loading suggestions…'**
  String get reviewLoadingSuggestions;

  /// No description provided for @reviewBrowsePhotos.
  ///
  /// In en, this message translates to:
  /// **'Photo grid'**
  String get reviewBrowsePhotos;

  /// No description provided for @reviewDeselectVisible.
  ///
  /// In en, this message translates to:
  /// **'Deselect all shown'**
  String get reviewDeselectVisible;

  /// No description provided for @reviewSelectionOutcome.
  ///
  /// In en, this message translates to:
  /// **'{added} selected · {rejected} marked as someone else'**
  String reviewSelectionOutcome(int added, int rejected);

  /// No description provided for @peopleFilters.
  ///
  /// In en, this message translates to:
  /// **'Filters'**
  String get peopleFilters;

  /// No description provided for @imageExpand.
  ///
  /// In en, this message translates to:
  /// **'Expand image'**
  String get imageExpand;

  /// No description provided for @imagePreviewTitle.
  ///
  /// In en, this message translates to:
  /// **'Image preview'**
  String get imagePreviewTitle;

  /// No description provided for @imageResetZoom.
  ///
  /// In en, this message translates to:
  /// **'Fit image to screen'**
  String get imageResetZoom;

  /// No description provided for @imageUnavailable.
  ///
  /// In en, this message translates to:
  /// **'This image is unavailable.'**
  String get imageUnavailable;

  /// No description provided for @peopleCharacters.
  ///
  /// In en, this message translates to:
  /// **'Characters'**
  String get peopleCharacters;

  /// No description provided for @peopleSearchCharacters.
  ///
  /// In en, this message translates to:
  /// **'Search characters'**
  String get peopleSearchCharacters;

  /// No description provided for @peopleOrganize.
  ///
  /// In en, this message translates to:
  /// **'Organize'**
  String get peopleOrganize;

  /// No description provided for @peopleMatching.
  ///
  /// In en, this message translates to:
  /// **'Matching & corrections'**
  String get peopleMatching;

  /// No description provided for @peopleTools.
  ///
  /// In en, this message translates to:
  /// **'Photos, export & tools'**
  String get peopleTools;

  /// No description provided for @reviewPhotos.
  ///
  /// In en, this message translates to:
  /// **'Review photos'**
  String get reviewPhotos;

  /// No description provided for @reviewQueues.
  ///
  /// In en, this message translates to:
  /// **'Review queues'**
  String get reviewQueues;

  /// No description provided for @reviewFacesTab.
  ///
  /// In en, this message translates to:
  /// **'Faces'**
  String get reviewFacesTab;

  /// No description provided for @reviewGroupsTab.
  ///
  /// In en, this message translates to:
  /// **'New people'**
  String get reviewGroupsTab;

  /// No description provided for @reviewDuplicatesTab.
  ///
  /// In en, this message translates to:
  /// **'Same person?'**
  String get reviewDuplicatesTab;

  /// No description provided for @reviewBodiesTab.
  ///
  /// In en, this message translates to:
  /// **'Bodies'**
  String get reviewBodiesTab;

  /// No description provided for @reviewCheckTab.
  ///
  /// In en, this message translates to:
  /// **'Check'**
  String get reviewCheckTab;

  /// No description provided for @reviewSearchQueue.
  ///
  /// In en, this message translates to:
  /// **'Search this tab'**
  String get reviewSearchQueue;

  /// No description provided for @reviewSearchName.
  ///
  /// In en, this message translates to:
  /// **'Search by name'**
  String get reviewSearchName;

  /// No description provided for @reviewSelectCases.
  ///
  /// In en, this message translates to:
  /// **'Select'**
  String get reviewSelectCases;

  /// No description provided for @reviewSuggestedOrder.
  ///
  /// In en, this message translates to:
  /// **'Suggested order'**
  String get reviewSuggestedOrder;

  /// No description provided for @reviewMostFaces.
  ///
  /// In en, this message translates to:
  /// **'Most faces first'**
  String get reviewMostFaces;

  /// No description provided for @reviewLargestGroups.
  ///
  /// In en, this message translates to:
  /// **'Largest groups first'**
  String get reviewLargestGroups;

  /// No description provided for @reviewSmallestGroups.
  ///
  /// In en, this message translates to:
  /// **'Smallest groups first'**
  String get reviewSmallestGroups;

  /// No description provided for @reviewAllEvidence.
  ///
  /// In en, this message translates to:
  /// **'All evidence'**
  String get reviewAllEvidence;

  /// No description provided for @reviewEvidenceClothes.
  ///
  /// In en, this message translates to:
  /// **'Clothing'**
  String get reviewEvidenceClothes;

  /// No description provided for @reviewEvidenceEvent.
  ///
  /// In en, this message translates to:
  /// **'Same event'**
  String get reviewEvidenceEvent;

  /// No description provided for @reviewEvidenceBody.
  ///
  /// In en, this message translates to:
  /// **'Body appearance'**
  String get reviewEvidenceBody;

  /// No description provided for @reviewEvidenceArea.
  ///
  /// In en, this message translates to:
  /// **'Body area'**
  String get reviewEvidenceArea;

  /// No description provided for @reviewEvidenceTattoo.
  ///
  /// In en, this message translates to:
  /// **'Tattoo'**
  String get reviewEvidenceTattoo;

  /// No description provided for @reviewEvidenceFace.
  ///
  /// In en, this message translates to:
  /// **'Face evidence'**
  String get reviewEvidenceFace;

  /// No description provided for @reviewWithMove.
  ///
  /// In en, this message translates to:
  /// **'Suggested moves'**
  String get reviewWithMove;

  /// No description provided for @reviewWithoutMove.
  ///
  /// In en, this message translates to:
  /// **'No suggested move'**
  String get reviewWithoutMove;

  /// No description provided for @reviewAllChecks.
  ///
  /// In en, this message translates to:
  /// **'All checks'**
  String get reviewAllChecks;

  /// No description provided for @reviewNoFilteredCases.
  ///
  /// In en, this message translates to:
  /// **'No cases match these filters'**
  String get reviewNoFilteredCases;

  /// No description provided for @reviewResetFilters.
  ///
  /// In en, this message translates to:
  /// **'Reset filters'**
  String get reviewResetFilters;

  /// No description provided for @reviewNoAssignmentsToCheck.
  ///
  /// In en, this message translates to:
  /// **'No assignments to check'**
  String get reviewNoAssignmentsToCheck;

  /// No description provided for @reviewFaceOverview.
  ///
  /// In en, this message translates to:
  /// **'{faces, plural, =1{1 face} other{{faces} faces}} · {people, plural, =1{1 person} other{{people} people}}'**
  String reviewFaceOverview(int faces, int people);

  /// No description provided for @reviewGroupsOverview.
  ///
  /// In en, this message translates to:
  /// **'{groups, plural, =1{1 group} other{{groups} groups}} · {faces, plural, =1{1 face} other{{faces} faces}}'**
  String reviewGroupsOverview(int groups, int faces);

  /// No description provided for @reviewPairsOverview.
  ///
  /// In en, this message translates to:
  /// **'{pairs, plural, =1{1 pair to compare} other{{pairs} pairs to compare}}'**
  String reviewPairsOverview(int pairs);

  /// No description provided for @reviewBodyOverview.
  ///
  /// In en, this message translates to:
  /// **'{bodies, plural, =1{1 body} other{{bodies} bodies}} · {people, plural, =1{1 person} other{{people} people}}'**
  String reviewBodyOverview(int bodies, int people);

  /// No description provided for @reviewKnownFaceLabel.
  ///
  /// In en, this message translates to:
  /// **'Known face'**
  String get reviewKnownFaceLabel;

  /// No description provided for @reviewCandidatesLabel.
  ///
  /// In en, this message translates to:
  /// **'Suggested faces'**
  String get reviewCandidatesLabel;

  /// No description provided for @reviewSuggestedMovesCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 suggested move} other{{count} suggested moves}}'**
  String reviewSuggestedMovesCount(int count);

  /// No description provided for @reviewBodyCandidate.
  ///
  /// In en, this message translates to:
  /// **'Body in review'**
  String get reviewBodyCandidate;

  /// No description provided for @reviewPersonPair.
  ///
  /// In en, this message translates to:
  /// **'Compare identities'**
  String get reviewPersonPair;

  /// No description provided for @reviewAcceptShownBody.
  ///
  /// In en, this message translates to:
  /// **'Add all matches in these results to their suggested profiles, including any faces unchecked within a case.'**
  String get reviewAcceptShownBody;

  /// No description provided for @reviewAcceptCases.
  ///
  /// In en, this message translates to:
  /// **'Accept matches in these cases'**
  String get reviewAcceptCases;

  /// No description provided for @reviewRejectCases.
  ///
  /// In en, this message translates to:
  /// **'Reject matches in these cases'**
  String get reviewRejectCases;

  /// No description provided for @reviewRejectCasesBody.
  ///
  /// In en, this message translates to:
  /// **'Mark every face in the chosen cases as someone else.'**
  String get reviewRejectCasesBody;

  /// No description provided for @reviewCreateSelectedGroups.
  ///
  /// In en, this message translates to:
  /// **'Create one profile per group'**
  String get reviewCreateSelectedGroups;

  /// No description provided for @reviewDismissGroups.
  ///
  /// In en, this message translates to:
  /// **'Dismiss these groups'**
  String get reviewDismissGroups;

  /// No description provided for @reviewAcceptSelectedBodies.
  ///
  /// In en, this message translates to:
  /// **'Accept selected links'**
  String get reviewAcceptSelectedBodies;

  /// No description provided for @reviewRejectSelectedBodies.
  ///
  /// In en, this message translates to:
  /// **'Reject selected links'**
  String get reviewRejectSelectedBodies;

  /// No description provided for @reviewQueueMatches.
  ///
  /// In en, this message translates to:
  /// **'Suggested matches'**
  String get reviewQueueMatches;

  /// No description provided for @reviewQueueGroups.
  ///
  /// In en, this message translates to:
  /// **'New identities'**
  String get reviewQueueGroups;

  /// No description provided for @reviewQueueDuplicates.
  ///
  /// In en, this message translates to:
  /// **'Possible duplicates'**
  String get reviewQueueDuplicates;

  /// No description provided for @reviewQueueBodies.
  ///
  /// In en, this message translates to:
  /// **'Body matches'**
  String get reviewQueueBodies;

  /// No description provided for @reviewQueueDoubtful.
  ///
  /// In en, this message translates to:
  /// **'Check assignments'**
  String get reviewQueueDoubtful;

  /// No description provided for @reviewTabDoubtful.
  ///
  /// In en, this message translates to:
  /// **'Check ({count})'**
  String reviewTabDoubtful(int count);

  /// No description provided for @reviewQueueExcluded.
  ///
  /// In en, this message translates to:
  /// **'Excluded & corrected'**
  String get reviewQueueExcluded;

  /// No description provided for @reviewExcludedFaces.
  ///
  /// In en, this message translates to:
  /// **'Faces with no owner'**
  String get reviewExcludedFaces;

  /// No description provided for @reviewDismissedFaces.
  ///
  /// In en, this message translates to:
  /// **'Dismissed faces'**
  String get reviewDismissedFaces;

  /// No description provided for @reviewExcludedBodies.
  ///
  /// In en, this message translates to:
  /// **'Bodies with no owner'**
  String get reviewExcludedBodies;

  /// No description provided for @reviewHiddenBodies.
  ///
  /// In en, this message translates to:
  /// **'Hidden bodies'**
  String get reviewHiddenBodies;

  /// No description provided for @reviewRejectedEquipment.
  ///
  /// In en, this message translates to:
  /// **'Rejected equipment'**
  String get reviewRejectedEquipment;

  /// No description provided for @reviewDismissedRegions.
  ///
  /// In en, this message translates to:
  /// **'Dismissed regions'**
  String get reviewDismissedRegions;

  /// No description provided for @reviewCompareToggle.
  ///
  /// In en, this message translates to:
  /// **'Compare with known photos'**
  String get reviewCompareToggle;

  /// No description provided for @reviewCompareCandidate.
  ///
  /// In en, this message translates to:
  /// **'In review'**
  String get reviewCompareCandidate;

  /// No description provided for @reviewCompareReference.
  ///
  /// In en, this message translates to:
  /// **'Known face'**
  String get reviewCompareReference;

  /// No description provided for @reviewNoReference.
  ///
  /// In en, this message translates to:
  /// **'No known photo available'**
  String get reviewNoReference;

  /// No description provided for @reviewPreviousReference.
  ///
  /// In en, this message translates to:
  /// **'Previous known photo'**
  String get reviewPreviousReference;

  /// No description provided for @reviewNextReference.
  ///
  /// In en, this message translates to:
  /// **'Next known photo'**
  String get reviewNextReference;

  /// No description provided for @reviewCloseComparison.
  ///
  /// In en, this message translates to:
  /// **'Close comparison'**
  String get reviewCloseComparison;

  /// No description provided for @reviewPinPhoto.
  ///
  /// In en, this message translates to:
  /// **'Pin this photo for comparison'**
  String get reviewPinPhoto;

  /// No description provided for @reviewPinnedPhoto.
  ///
  /// In en, this message translates to:
  /// **'Pinned photo'**
  String get reviewPinnedPhoto;

  /// No description provided for @reviewJumpPhoto.
  ///
  /// In en, this message translates to:
  /// **'Go to photo'**
  String get reviewJumpPhoto;

  /// No description provided for @reviewPhotoNumber.
  ///
  /// In en, this message translates to:
  /// **'Photo number (1–{count})'**
  String reviewPhotoNumber(int count);

  /// No description provided for @reviewFullPhoto.
  ///
  /// In en, this message translates to:
  /// **'Show full photo'**
  String get reviewFullPhoto;

  /// No description provided for @reviewCrop.
  ///
  /// In en, this message translates to:
  /// **'Show close-up'**
  String get reviewCrop;

  /// No description provided for @reviewNoPhotos.
  ///
  /// In en, this message translates to:
  /// **'No photos are available for this suggestion.'**
  String get reviewNoPhotos;

  /// No description provided for @reviewFaceHighlighted.
  ///
  /// In en, this message translates to:
  /// **'Review the face inside the yellow box'**
  String get reviewFaceHighlighted;

  /// No description provided for @reviewBodyHighlighted.
  ///
  /// In en, this message translates to:
  /// **'Review the body inside the yellow box'**
  String get reviewBodyHighlighted;

  /// No description provided for @reviewViewerHint.
  ///
  /// In en, this message translates to:
  /// **'Swipe to see every photo. Pinch a photo to zoom. Use the crop button for a close-up.'**
  String get reviewViewerHint;

  /// No description provided for @reviewVideoHint.
  ///
  /// In en, this message translates to:
  /// **'The video opens at the highlighted sample. Use the crop button for a close-up, or move to the next photo.'**
  String get reviewVideoHint;

  /// No description provided for @reviewOriginalMissing.
  ///
  /// In en, this message translates to:
  /// **'The original is unavailable. This is the saved crop only.'**
  String get reviewOriginalMissing;

  /// No description provided for @reviewPreviousPhoto.
  ///
  /// In en, this message translates to:
  /// **'Previous photo'**
  String get reviewPreviousPhoto;

  /// No description provided for @reviewNextPhoto.
  ///
  /// In en, this message translates to:
  /// **'Next photo'**
  String get reviewNextPhoto;

  /// No description provided for @reviewFace.
  ///
  /// In en, this message translates to:
  /// **'This face'**
  String get reviewFace;

  /// No description provided for @reviewBody.
  ///
  /// In en, this message translates to:
  /// **'This body'**
  String get reviewBody;

  /// No description provided for @reviewViewAll.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1 {View photo} other {View all {count} photos}}'**
  String reviewViewAll(int count);

  /// No description provided for @reviewMatchQuestion.
  ///
  /// In en, this message translates to:
  /// **'Is this {name}?'**
  String reviewMatchQuestion(String name);

  /// No description provided for @reviewGroupQuestion.
  ///
  /// In en, this message translates to:
  /// **'Are these the same person?'**
  String get reviewGroupQuestion;

  /// No description provided for @reviewMatchHelp.
  ///
  /// In en, this message translates to:
  /// **'Open a photo to inspect it. Use the checkboxes to choose which faces to add or reject.'**
  String get reviewMatchHelp;

  /// No description provided for @reviewGroupHelp.
  ///
  /// In en, this message translates to:
  /// **'Review every photo and uncheck any face that does not belong. Then create a person or add the selected faces to someone you know.'**
  String get reviewGroupHelp;

  /// No description provided for @reviewOutfitQuestion.
  ///
  /// In en, this message translates to:
  /// **'Does this body belong to {name}?'**
  String reviewOutfitQuestion(String name);

  /// No description provided for @reviewOutfitHelp.
  ///
  /// In en, this message translates to:
  /// **'Check the highlighted body in the original and compare the identity evidence before deciding. Similar clothing alone is not an identity match.'**
  String get reviewOutfitHelp;

  /// No description provided for @reviewYesPerson.
  ///
  /// In en, this message translates to:
  /// **'Yes, {name}'**
  String reviewYesPerson(String name);

  /// No description provided for @reviewNotPerson.
  ///
  /// In en, this message translates to:
  /// **'No, someone else'**
  String get reviewNotPerson;

  /// No description provided for @reviewIncludeFace.
  ///
  /// In en, this message translates to:
  /// **'Include this face'**
  String get reviewIncludeFace;

  /// No description provided for @reviewIncludeBody.
  ///
  /// In en, this message translates to:
  /// **'Include this body'**
  String get reviewIncludeBody;

  /// No description provided for @reviewApplySelection.
  ///
  /// In en, this message translates to:
  /// **'Apply selection'**
  String get reviewApplySelection;

  /// No description provided for @reviewIgnoreFaces.
  ///
  /// In en, this message translates to:
  /// **'Ignore these faces'**
  String get reviewIgnoreFaces;

  /// No description provided for @reviewSelectVisible.
  ///
  /// In en, this message translates to:
  /// **'Select all shown'**
  String get reviewSelectVisible;

  /// No description provided for @reviewAlbumFaces.
  ///
  /// In en, this message translates to:
  /// **'Faces'**
  String get reviewAlbumFaces;

  /// No description provided for @reviewAlbumBodies.
  ///
  /// In en, this message translates to:
  /// **'Bodies'**
  String get reviewAlbumBodies;

  /// No description provided for @reviewReferencePhotos.
  ///
  /// In en, this message translates to:
  /// **'Known photos'**
  String get reviewReferencePhotos;

  /// No description provided for @peopleAction.
  ///
  /// In en, this message translates to:
  /// **'{action, select, selection {Select multiple} open {Open person} merge {Merge with…} rename {Rename} hide {Hide} show {Show again} pin {Pin to top} unpin {Unpin} favorite {Add to favorites} unfavorite {Remove from favorites} media {Photos and videos} add {Add faces…} split {Split into new person…} suggestions {Review match suggestions} distinct {Different from…} lock {Lock automatic matching} unlock {Unlock automatic matching} studio {Use in Studio} export {Export / share…} details {Details} cover {Change cover…} bestCover {Choose best cover automatically} chooseCover {Choose cover face…} deletePerson {Delete person grouping} dissolve {Dissolve person (faces go back to be sorted)} original {Open original} assign {Assign / move to person…} create {Create new person…} reject {Not this person} remove {Remove from person…} someoneElse {This is someone else} notAFace {Not a face} moveTo {Move to…} unassign {Remove assignment} similar {Find similar faces} save {Save crop to gallery} deleteFace {Delete detection} ignore {Not a face / ignore detection} hidden {Hidden} all {All} favorites {Favorites} pinned {Pinned} invert {Invert selection} more {More actions} done {Done} undo {Undo} updated {Updated} noResults {No items in this view} exportCrops {Face crops and details} exportOriginals {Face crops and original media} lockedNote {Automatic matching cannot add faces or change derived body links for a locked person. Manual corrections remain available.} dissolveNote {Remove these people and send every face and body back to be sorted again: grouping and Review will consider them as if they were new. Nothing is hidden. Original photos and videos are kept.} deletePersonNote {Remove these person groupings and return their faces to Unsorted. Original photos and videos are kept.} deleteFaceNote {Remove these detections and their private crops. Rescanning will not recreate them. Original photos and videos are kept.} mergeNote {All selected people will be merged into the chosen person. Review the resulting name and cover before confirming.} similarNote {Similarity is a suggestion. Open an original or assign selected faces after checking them.} emptyExport {No readable files were available to export.} redetect {Detect faces / bodies again…} toCharacters {Move to Characters} toPeople {Move to People} kindMoveNote {The PC measures them again with the other model, so their files are scanned again first. Names are kept; until the scan finishes they are not shown.} other {More actions}}'**
  String peopleAction(String action);

  /// No description provided for @kindMoved.
  ///
  /// In en, this message translates to:
  /// **'Moved. {count, plural, =0{Nothing to scan again} =1{1 file is scanned again} other{{count} files are scanned again}}.'**
  String kindMoved(int count);

  /// No description provided for @redetectTitle.
  ///
  /// In en, this message translates to:
  /// **'Detect again'**
  String get redetectTitle;

  /// No description provided for @redetectNote.
  ///
  /// In en, this message translates to:
  /// **'Looks harder than the scan: full resolution and lower thresholds, so small or partly hidden faces and bodies are found. The old boxes are replaced; names and decisions stay with the new box at the same place.'**
  String get redetectNote;

  /// No description provided for @redetectFaces.
  ///
  /// In en, this message translates to:
  /// **'Faces'**
  String get redetectFaces;

  /// No description provided for @redetectBodies.
  ///
  /// In en, this message translates to:
  /// **'Bodies'**
  String get redetectBodies;

  /// No description provided for @redetectBoth.
  ///
  /// In en, this message translates to:
  /// **'Faces and bodies'**
  String get redetectBoth;

  /// No description provided for @redetectProgress.
  ///
  /// In en, this message translates to:
  /// **'Detecting again… {done} of {total} photos'**
  String redetectProgress(int done, int total);

  /// No description provided for @redetectDone.
  ///
  /// In en, this message translates to:
  /// **'Now {faces} faces and {bodies} bodies.'**
  String redetectDone(int faces, int bodies);

  /// No description provided for @redetectVideosSkipped.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 video was skipped: only photos can be detected again for now.} other{{count} videos were skipped: only photos can be detected again for now.}}'**
  String redetectVideosSkipped(int count);

  /// No description provided for @boxIsCharacter.
  ///
  /// In en, this message translates to:
  /// **'This is a character (drawn)'**
  String get boxIsCharacter;

  /// No description provided for @boxIsPerson.
  ///
  /// In en, this message translates to:
  /// **'This is a real person'**
  String get boxIsPerson;

  /// No description provided for @mediaKindTitle.
  ///
  /// In en, this message translates to:
  /// **'Who is in this file?'**
  String get mediaKindTitle;

  /// No description provided for @mediaKindAuto.
  ///
  /// In en, this message translates to:
  /// **'Decide automatically'**
  String get mediaKindAuto;

  /// No description provided for @mediaKindPeople.
  ///
  /// In en, this message translates to:
  /// **'Real people only'**
  String get mediaKindPeople;

  /// No description provided for @mediaKindCharacters.
  ///
  /// In en, this message translates to:
  /// **'Characters only (anime / cartoon)'**
  String get mediaKindCharacters;

  /// No description provided for @mediaKindNote.
  ///
  /// In en, this message translates to:
  /// **'Everything in the file is scanned again as you choose.'**
  String get mediaKindNote;

  /// No description provided for @peopleActionError.
  ///
  /// In en, this message translates to:
  /// **'Could not complete the action: {reason}'**
  String peopleActionError(String reason);

  /// No description provided for @videoOpening.
  ///
  /// In en, this message translates to:
  /// **'Opening video…'**
  String get videoOpening;

  /// No description provided for @videoLastRecorded.
  ///
  /// In en, this message translates to:
  /// **'Last recorded progress · scan is not currently advancing'**
  String get videoLastRecorded;

  /// No description provided for @videoWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for PC analysis…'**
  String get videoWaiting;

  /// No description provided for @videoVerifying.
  ///
  /// In en, this message translates to:
  /// **'Verifying downloaded results…'**
  String get videoVerifying;

  /// No description provided for @videoFinishing.
  ///
  /// In en, this message translates to:
  /// **'Finalizing video results…'**
  String get videoFinishing;

  /// No description provided for @videoStepPrepare.
  ///
  /// In en, this message translates to:
  /// **'Prepare'**
  String get videoStepPrepare;

  /// No description provided for @videoStepUpload.
  ///
  /// In en, this message translates to:
  /// **'Upload'**
  String get videoStepUpload;

  /// No description provided for @videoStepAnalyze.
  ///
  /// In en, this message translates to:
  /// **'Analyze'**
  String get videoStepAnalyze;

  /// No description provided for @videoStepSave.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get videoStepSave;

  /// No description provided for @videoPrepareDetail.
  ///
  /// In en, this message translates to:
  /// **'Reading the video on this phone and calculating its fingerprint before upload. Large videos take longer here.'**
  String get videoPrepareDetail;

  /// No description provided for @videoUploadDetail.
  ///
  /// In en, this message translates to:
  /// **'Sending the original video to your PC in resumable chunks. Analysis starts after the upload finishes.'**
  String get videoUploadDetail;

  /// No description provided for @videoUploadConfirming.
  ///
  /// In en, this message translates to:
  /// **'Video bytes sent. Waiting for the PC to confirm the upload.'**
  String get videoUploadConfirming;

  /// No description provided for @videoQueueDetail.
  ///
  /// In en, this message translates to:
  /// **'The video request is on the PC. Waiting for the analysis worker to start or resume.'**
  String get videoQueueDetail;

  /// No description provided for @videoDecodeDetail.
  ///
  /// In en, this message translates to:
  /// **'The PC is reading and decoding the next sampled frame.'**
  String get videoDecodeDetail;

  /// No description provided for @videoInferenceDetail.
  ///
  /// In en, this message translates to:
  /// **'The PC is detecting faces and people in the current sampled frame.'**
  String get videoInferenceDetail;

  /// No description provided for @videoAnalyzeDetail.
  ///
  /// In en, this message translates to:
  /// **'The PC is analyzing sampled frames. The video is still in progress even while new results are saved below.'**
  String get videoAnalyzeDetail;

  /// No description provided for @videoDownloadDetail.
  ///
  /// In en, this message translates to:
  /// **'Receiving the completed detections from your PC before saving them on this phone.'**
  String get videoDownloadDetail;

  /// No description provided for @videoVerifyDetail.
  ///
  /// In en, this message translates to:
  /// **'Checking the result file size and fingerprint before importing detections.'**
  String get videoVerifyDetail;

  /// No description provided for @videoImportDetail.
  ///
  /// In en, this message translates to:
  /// **'Saving verified detections and crops into this phone’s library.'**
  String get videoImportDetail;

  /// No description provided for @videoFinishDetail.
  ///
  /// In en, this message translates to:
  /// **'Finishing the result file and confirming the saved video. This can take a moment for large videos.'**
  String get videoFinishDetail;

  /// No description provided for @videoStagePercent.
  ///
  /// In en, this message translates to:
  /// **'{percent}% of this stage'**
  String videoStagePercent(int percent);

  /// No description provided for @videoElapsed.
  ///
  /// In en, this message translates to:
  /// **'Time on this video'**
  String get videoElapsed;

  /// No description provided for @videoFile.
  ///
  /// In en, this message translates to:
  /// **'Video file'**
  String get videoFile;

  /// No description provided for @videoSource.
  ///
  /// In en, this message translates to:
  /// **'Original video'**
  String get videoSource;

  /// No description provided for @videoStageElapsed.
  ///
  /// In en, this message translates to:
  /// **'Time in this stage'**
  String get videoStageElapsed;

  /// No description provided for @videoBytesRead.
  ///
  /// In en, this message translates to:
  /// **'Video data read'**
  String get videoBytesRead;

  /// No description provided for @videoBytesSent.
  ///
  /// In en, this message translates to:
  /// **'Video data sent'**
  String get videoBytesSent;

  /// No description provided for @videoBytesReceived.
  ///
  /// In en, this message translates to:
  /// **'Results received'**
  String get videoBytesReceived;

  /// No description provided for @videoTransferSpeed.
  ///
  /// In en, this message translates to:
  /// **'Average transfer speed'**
  String get videoTransferSpeed;

  /// No description provided for @videoStageRemaining.
  ///
  /// In en, this message translates to:
  /// **'Estimated time left in this stage'**
  String get videoStageRemaining;

  /// No description provided for @videoMeasuring.
  ///
  /// In en, this message translates to:
  /// **'Measuring…'**
  String get videoMeasuring;

  /// No description provided for @videoApproximate.
  ///
  /// In en, this message translates to:
  /// **'About {time}'**
  String videoApproximate(String time);

  /// No description provided for @videoPosition.
  ///
  /// In en, this message translates to:
  /// **'Analyzed video position'**
  String get videoPosition;

  /// No description provided for @videoSamplesAnalyzed.
  ///
  /// In en, this message translates to:
  /// **'Samples processed (including skipped)'**
  String get videoSamplesAnalyzed;

  /// No description provided for @videoSampling.
  ///
  /// In en, this message translates to:
  /// **'Sampling interval'**
  String get videoSampling;

  /// No description provided for @videoSamplingSeconds.
  ///
  /// In en, this message translates to:
  /// **'One frame every {seconds} s'**
  String videoSamplingSeconds(String seconds);

  /// No description provided for @videoLiveSaving.
  ///
  /// In en, this message translates to:
  /// **'Available results are saved as the PC works. Counts below are for this video session.'**
  String get videoLiveSaving;

  /// No description provided for @videoSavedSamples.
  ///
  /// In en, this message translates to:
  /// **'Samples saved on this phone'**
  String get videoSavedSamples;

  /// No description provided for @videoLiveDetections.
  ///
  /// In en, this message translates to:
  /// **'New detections saved'**
  String get videoLiveDetections;

  /// No description provided for @videoDetectionCounts.
  ///
  /// In en, this message translates to:
  /// **'{faces} faces · {bodies} bodies · {characters} characters'**
  String videoDetectionCounts(int faces, int bodies, int characters);

  /// No description provided for @videoSkippedSamples.
  ///
  /// In en, this message translates to:
  /// **'Unreadable samples skipped'**
  String get videoSkippedSamples;

  /// No description provided for @videoPcUpdate.
  ///
  /// In en, this message translates to:
  /// **'Last PC response'**
  String get videoPcUpdate;

  /// No description provided for @videoSecondsAgo.
  ///
  /// In en, this message translates to:
  /// **'{seconds} s ago'**
  String videoSecondsAgo(int seconds);

  /// No description provided for @videoAwaitingUpdate.
  ///
  /// In en, this message translates to:
  /// **'No new progress for {seconds} s. Waiting for the current operation to respond; you can pause the scan.'**
  String videoAwaitingUpdate(int seconds);

  /// No description provided for @videoLibraryProgress.
  ///
  /// In en, this message translates to:
  /// **'Overall library progress'**
  String get videoLibraryProgress;

  /// No description provided for @scanItemsOf.
  ///
  /// In en, this message translates to:
  /// **'{done} of {total} items complete'**
  String scanItemsOf(int done, int total);

  /// No description provided for @videoAdaptiveSampling.
  ///
  /// In en, this message translates to:
  /// **'Automatic video sampling'**
  String get videoAdaptiveSampling;

  /// No description provided for @videoScanModeTitle.
  ///
  /// In en, this message translates to:
  /// **'Video scanning'**
  String get videoScanModeTitle;

  /// No description provided for @videoScanQuick.
  ///
  /// In en, this message translates to:
  /// **'Quick scan'**
  String get videoScanQuick;

  /// No description provided for @videoScanDetailed.
  ///
  /// In en, this message translates to:
  /// **'Detailed scan'**
  String get videoScanDetailed;

  /// No description provided for @videoScanQuickHint.
  ///
  /// In en, this message translates to:
  /// **'Up to 60 samples spread across each video. Faster indexing, but brief appearances may be missed. Videos already in progress keep their saved sampling plan.'**
  String get videoScanQuickHint;

  /// No description provided for @videoScanDetailedHint.
  ///
  /// In en, this message translates to:
  /// **'New scans use denser samples and take longer. To upgrade a completed quick scan, open the video and choose Run detailed scan.'**
  String get videoScanDetailedHint;

  /// No description provided for @videoQuickComplete.
  ///
  /// In en, this message translates to:
  /// **'Quick scan complete'**
  String get videoQuickComplete;

  /// No description provided for @videoDetailedComplete.
  ///
  /// In en, this message translates to:
  /// **'Detailed scan complete'**
  String get videoDetailedComplete;

  /// No description provided for @videoDetailedRequest.
  ///
  /// In en, this message translates to:
  /// **'Run detailed scan'**
  String get videoDetailedRequest;

  /// No description provided for @videoDetailedQueued.
  ///
  /// In en, this message translates to:
  /// **'Detailed scan queued. An active video finishes its current pass first.'**
  String get videoDetailedQueued;

  /// No description provided for @videoDetailedAlready.
  ///
  /// In en, this message translates to:
  /// **'This video already has detailed scan coverage.'**
  String get videoDetailedAlready;

  /// No description provided for @scanContinueQueue.
  ///
  /// In en, this message translates to:
  /// **'Continue remaining items'**
  String get scanContinueQueue;

  /// No description provided for @videoAdaptiveSamplingHint.
  ///
  /// In en, this message translates to:
  /// **'Short clips use closer samples; longer videos use wider intervals. About 0.5 s for a short clip and 5 s for a 40-minute video.'**
  String get videoAdaptiveSamplingHint;

  /// No description provided for @scanCurrentPhoto.
  ///
  /// In en, this message translates to:
  /// **'Current photo'**
  String get scanCurrentPhoto;

  /// No description provided for @scanCurrentVideo.
  ///
  /// In en, this message translates to:
  /// **'Current video frame'**
  String get scanCurrentVideo;

  /// No description provided for @scanPreviewUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Preview unavailable'**
  String get scanPreviewUnavailable;

  /// App name shown in the title bar and task switcher.
  ///
  /// In en, this message translates to:
  /// **'Your Gallery'**
  String get appTitle;

  /// No description provided for @navHome.
  ///
  /// In en, this message translates to:
  /// **'Home'**
  String get navHome;

  /// No description provided for @navPeople.
  ///
  /// In en, this message translates to:
  /// **'People'**
  String get navPeople;

  /// No description provided for @navLibrary.
  ///
  /// In en, this message translates to:
  /// **'Library'**
  String get navLibrary;

  /// No description provided for @navStudio.
  ///
  /// In en, this message translates to:
  /// **'Studio'**
  String get navStudio;

  /// No description provided for @navJobs.
  ///
  /// In en, this message translates to:
  /// **'Jobs'**
  String get navJobs;

  /// No description provided for @settings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settings;

  /// No description provided for @cancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get cancel;

  /// No description provided for @retry.
  ///
  /// In en, this message translates to:
  /// **'Try again'**
  String get retry;

  /// No description provided for @back.
  ///
  /// In en, this message translates to:
  /// **'Back'**
  String get back;

  /// Placeholder shown on screens that are not built yet.
  ///
  /// In en, this message translates to:
  /// **'Coming in phase {phase}'**
  String comingInPhase(String phase);

  /// No description provided for @peoplePlaceholder.
  ///
  /// In en, this message translates to:
  /// **'Everyone found in your photos and videos, grouped by identity.'**
  String get peoplePlaceholder;

  /// No description provided for @libraryPlaceholder.
  ///
  /// In en, this message translates to:
  /// **'Your photos and videos, with who is in each one.'**
  String get libraryPlaceholder;

  /// No description provided for @studioPlaceholder.
  ///
  /// In en, this message translates to:
  /// **'Reface, Restyle and Character LoRA.'**
  String get studioPlaceholder;

  /// No description provided for @jobsPlaceholder.
  ///
  /// In en, this message translates to:
  /// **'Running, queued, paused and finished GPU jobs.'**
  String get jobsPlaceholder;

  /// No description provided for @settingsPlaceholder.
  ///
  /// In en, this message translates to:
  /// **'Pairing, grouping, scan defaults and app lock.'**
  String get settingsPlaceholder;

  /// No description provided for @welcomeTitle.
  ///
  /// In en, this message translates to:
  /// **'Connect to your PC'**
  String get welcomeTitle;

  /// No description provided for @welcomeBody.
  ///
  /// In en, this message translates to:
  /// **'Your Gallery does the heavy AI work on your Windows PC. Your photos, faces and results stay on this phone - the PC only computes.'**
  String get welcomeBody;

  /// No description provided for @welcomeSameWifi.
  ///
  /// In en, this message translates to:
  /// **'Your phone and PC must be on the same Wi-Fi.'**
  String get welcomeSameWifi;

  /// No description provided for @welcomeScan.
  ///
  /// In en, this message translates to:
  /// **'Scan QR code'**
  String get welcomeScan;

  /// No description provided for @welcomeManual.
  ///
  /// In en, this message translates to:
  /// **'Enter address manually'**
  String get welcomeManual;

  /// No description provided for @welcomeStep.
  ///
  /// In en, this message translates to:
  /// **'On the PC, run run_mobile_api.bat. It opens a page with a QR code.'**
  String get welcomeStep;

  /// No description provided for @scanTitle.
  ///
  /// In en, this message translates to:
  /// **'Scan the QR code'**
  String get scanTitle;

  /// No description provided for @scanHint.
  ///
  /// In en, this message translates to:
  /// **'Point the camera at the QR code on your PC\'s pairing page.'**
  String get scanHint;

  /// No description provided for @scanNotPairingCode.
  ///
  /// In en, this message translates to:
  /// **'That is not a Your Gallery pairing code.'**
  String get scanNotPairingCode;

  /// No description provided for @scanCameraDenied.
  ///
  /// In en, this message translates to:
  /// **'Camera access is needed to scan the code. You can also enter the address manually.'**
  String get scanCameraDenied;

  /// No description provided for @scanEnterManually.
  ///
  /// In en, this message translates to:
  /// **'Enter address manually'**
  String get scanEnterManually;

  /// No description provided for @manualTitle.
  ///
  /// In en, this message translates to:
  /// **'Enter the address'**
  String get manualTitle;

  /// No description provided for @manualIntro.
  ///
  /// In en, this message translates to:
  /// **'Type the address and pairing code shown on your PC\'s pairing page.'**
  String get manualIntro;

  /// No description provided for @manualHostLabel.
  ///
  /// In en, this message translates to:
  /// **'PC address'**
  String get manualHostLabel;

  /// No description provided for @manualHostHint.
  ///
  /// In en, this message translates to:
  /// **'192.168.1.20'**
  String get manualHostHint;

  /// No description provided for @manualPortLabel.
  ///
  /// In en, this message translates to:
  /// **'Port'**
  String get manualPortLabel;

  /// No description provided for @manualCodeLabel.
  ///
  /// In en, this message translates to:
  /// **'Pairing code'**
  String get manualCodeLabel;

  /// No description provided for @manualCodeHint.
  ///
  /// In en, this message translates to:
  /// **'K7QM-3XRD'**
  String get manualCodeHint;

  /// No description provided for @manualConnect.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get manualConnect;

  /// No description provided for @errHostEmpty.
  ///
  /// In en, this message translates to:
  /// **'Enter the PC\'s address.'**
  String get errHostEmpty;

  /// No description provided for @errHostInvalid.
  ///
  /// In en, this message translates to:
  /// **'That is not a valid address.'**
  String get errHostInvalid;

  /// No description provided for @errHostNotLan.
  ///
  /// In en, this message translates to:
  /// **'The PC must be on your Wi-Fi (an address like 192.168.x.x or 10.x.x.x).'**
  String get errHostNotLan;

  /// No description provided for @errPortInvalid.
  ///
  /// In en, this message translates to:
  /// **'Enter a port between 1 and 65535.'**
  String get errPortInvalid;

  /// No description provided for @errCodeInvalid.
  ///
  /// In en, this message translates to:
  /// **'The code has 8 letters and digits, like K7QM-3XRD.'**
  String get errCodeInvalid;

  /// No description provided for @confirmFingerprintTitle.
  ///
  /// In en, this message translates to:
  /// **'Is this your PC?'**
  String get confirmFingerprintTitle;

  /// No description provided for @confirmFingerprintBody.
  ///
  /// In en, this message translates to:
  /// **'Compare this fingerprint with the one on your PC\'s pairing page. Only continue if they are identical.'**
  String get confirmFingerprintBody;

  /// No description provided for @confirmFingerprintYes.
  ///
  /// In en, this message translates to:
  /// **'They match - pair'**
  String get confirmFingerprintYes;

  /// No description provided for @pairLinkTitle.
  ///
  /// In en, this message translates to:
  /// **'Pair with {host}?'**
  String pairLinkTitle(String host);

  /// No description provided for @pairLinkBody.
  ///
  /// In en, this message translates to:
  /// **'A link asked this phone to pair with a PC at {host}. Only continue if you started this on your own PC.'**
  String pairLinkBody(String host);

  /// No description provided for @pairLinkInvalid.
  ///
  /// In en, this message translates to:
  /// **'That pairing link is not valid, or it does not point to a PC on your Wi-Fi.'**
  String get pairLinkInvalid;

  /// No description provided for @pairLinkContinue.
  ///
  /// In en, this message translates to:
  /// **'Pair'**
  String get pairLinkContinue;

  /// No description provided for @pairingConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting to {host}…'**
  String pairingConnecting(String host);

  /// No description provided for @permissionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Permissions'**
  String get permissionsTitle;

  /// No description provided for @permissionsIntro.
  ///
  /// In en, this message translates to:
  /// **'Your Gallery asks only for what it needs. You can change these later in Android settings.'**
  String get permissionsIntro;

  /// No description provided for @permMediaTitle.
  ///
  /// In en, this message translates to:
  /// **'Photos and videos'**
  String get permMediaTitle;

  /// No description provided for @permMediaWhy.
  ///
  /// In en, this message translates to:
  /// **'To find faces in your library. Files are read in place and never copied or uploaded in full - only downscaled pictures are sent to your own PC.'**
  String get permMediaWhy;

  /// No description provided for @permCameraTitle.
  ///
  /// In en, this message translates to:
  /// **'Camera'**
  String get permCameraTitle;

  /// No description provided for @permCameraWhy.
  ///
  /// In en, this message translates to:
  /// **'Only to scan the pairing QR code.'**
  String get permCameraWhy;

  /// No description provided for @permNotificationsTitle.
  ///
  /// In en, this message translates to:
  /// **'Notifications'**
  String get permNotificationsTitle;

  /// No description provided for @permNotificationsWhy.
  ///
  /// In en, this message translates to:
  /// **'So you hear when a long job on your PC has finished.'**
  String get permNotificationsWhy;

  /// No description provided for @permAllow.
  ///
  /// In en, this message translates to:
  /// **'Allow'**
  String get permAllow;

  /// No description provided for @permGranted.
  ///
  /// In en, this message translates to:
  /// **'Allowed'**
  String get permGranted;

  /// No description provided for @permBlocked.
  ///
  /// In en, this message translates to:
  /// **'Blocked - open settings'**
  String get permBlocked;

  /// No description provided for @permContinue.
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get permContinue;

  /// No description provided for @homeStatusChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking…'**
  String get homeStatusChecking;

  /// No description provided for @homeStatusConnected.
  ///
  /// In en, this message translates to:
  /// **'{name}'**
  String homeStatusConnected(String name);

  /// No description provided for @homeStatusBusy.
  ///
  /// In en, this message translates to:
  /// **'{name} - busy'**
  String homeStatusBusy(String name);

  /// No description provided for @homeStatusOffline.
  ///
  /// In en, this message translates to:
  /// **'PC offline'**
  String get homeStatusOffline;

  /// No description provided for @homeStatusRevoked.
  ///
  /// In en, this message translates to:
  /// **'Pairing revoked'**
  String get homeStatusRevoked;

  /// No description provided for @homeStatusTooltip.
  ///
  /// In en, this message translates to:
  /// **'Tap to check the connection'**
  String get homeStatusTooltip;

  /// No description provided for @homeBusyBanner.
  ///
  /// In en, this message translates to:
  /// **'Your PC\'s GPU is busy with a {job} job.'**
  String homeBusyBanner(String job);

  /// No description provided for @homeOfflineBanner.
  ///
  /// In en, this message translates to:
  /// **'Cannot reach your PC. Is the server running and is this phone on the same Wi-Fi?'**
  String get homeOfflineBanner;

  /// No description provided for @homeRevokedBanner.
  ///
  /// In en, this message translates to:
  /// **'This phone was removed on the PC. Pair again to continue.'**
  String get homeRevokedBanner;

  /// No description provided for @homePairAgain.
  ///
  /// In en, this message translates to:
  /// **'Pair again'**
  String get homePairAgain;

  /// No description provided for @statPeople.
  ///
  /// In en, this message translates to:
  /// **'People'**
  String get statPeople;

  /// No description provided for @statFaces.
  ///
  /// In en, this message translates to:
  /// **'Faces'**
  String get statFaces;

  /// No description provided for @statPhotos.
  ///
  /// In en, this message translates to:
  /// **'Photos'**
  String get statPhotos;

  /// No description provided for @statVideos.
  ///
  /// In en, this message translates to:
  /// **'Videos'**
  String get statVideos;

  /// No description provided for @unsortedFaces.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No unsorted faces} =1{1 unsorted face} other{{count} unsorted faces}}'**
  String unsortedFaces(int count);

  /// No description provided for @emptyLibraryTitle.
  ///
  /// In en, this message translates to:
  /// **'Your library is empty'**
  String get emptyLibraryTitle;

  /// No description provided for @emptyLibraryBody.
  ///
  /// In en, this message translates to:
  /// **'Choose albums to scan and the people in your photos show up here. You can also test face detection on a single photo.'**
  String get emptyLibraryBody;

  /// No description provided for @tryDetectionTitle.
  ///
  /// In en, this message translates to:
  /// **'Detect faces in a photo'**
  String get tryDetectionTitle;

  /// No description provided for @tryDetectionBody.
  ///
  /// In en, this message translates to:
  /// **'Sends one downscaled photo to your PC and shows what it finds.'**
  String get tryDetectionBody;

  /// No description provided for @forgetPc.
  ///
  /// In en, this message translates to:
  /// **'Forget this PC'**
  String get forgetPc;

  /// No description provided for @forgetPcTitle.
  ///
  /// In en, this message translates to:
  /// **'Forget {name}?'**
  String forgetPcTitle(String name);

  /// No description provided for @forgetPcBody.
  ///
  /// In en, this message translates to:
  /// **'This phone will be unpaired. Everything in your library stays on the phone.'**
  String get forgetPcBody;

  /// No description provided for @forgetPcConfirm.
  ///
  /// In en, this message translates to:
  /// **'Forget'**
  String get forgetPcConfirm;

  /// No description provided for @analyzeTitle.
  ///
  /// In en, this message translates to:
  /// **'Detect faces'**
  String get analyzeTitle;

  /// No description provided for @analyzePick.
  ///
  /// In en, this message translates to:
  /// **'Choose a photo'**
  String get analyzePick;

  /// No description provided for @analyzePickAnother.
  ///
  /// In en, this message translates to:
  /// **'Choose another photo'**
  String get analyzePickAnother;

  /// No description provided for @analyzeIdle.
  ///
  /// In en, this message translates to:
  /// **'Pick a photo from your gallery. It is downscaled and analysed on your PC; nothing is stored there.'**
  String get analyzeIdle;

  /// No description provided for @analyzing.
  ///
  /// In en, this message translates to:
  /// **'Analysing on {name}…'**
  String analyzing(String name);

  /// No description provided for @analyzeFacesFound.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No faces found} =1{1 face found} other{{count} faces found}}'**
  String analyzeFacesFound(int count);

  /// No description provided for @analyzeBodiesFound.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{no bodies} =1{1 body} other{{count} bodies}}'**
  String analyzeBodiesFound(int count);

  /// No description provided for @analyzeSummary.
  ///
  /// In en, this message translates to:
  /// **'{faces} · {bodies} · {width}×{height} · {ms} ms'**
  String analyzeSummary(
    String faces,
    String bodies,
    int width,
    int height,
    int ms,
  );

  /// No description provided for @analyzeFaceTitle.
  ///
  /// In en, this message translates to:
  /// **'Face {number}'**
  String analyzeFaceTitle(int number);

  /// No description provided for @analyzeFaceDetail.
  ///
  /// In en, this message translates to:
  /// **'{pixels} px · detector {det}'**
  String analyzeFaceDetail(int pixels, String det);

  /// No description provided for @analyzeQuality.
  ///
  /// In en, this message translates to:
  /// **'{tier} {score}'**
  String analyzeQuality(String tier, String score);

  /// No description provided for @analyzeMeetsGate.
  ///
  /// In en, this message translates to:
  /// **'Would be saved'**
  String get analyzeMeetsGate;

  /// No description provided for @analyzeBelowGate.
  ///
  /// In en, this message translates to:
  /// **'Too small or unclear - skipped'**
  String get analyzeBelowGate;

  /// No description provided for @tierGreat.
  ///
  /// In en, this message translates to:
  /// **'Great'**
  String get tierGreat;

  /// No description provided for @tierGood.
  ///
  /// In en, this message translates to:
  /// **'Good'**
  String get tierGood;

  /// No description provided for @tierFair.
  ///
  /// In en, this message translates to:
  /// **'Fair'**
  String get tierFair;

  /// No description provided for @tierPoor.
  ///
  /// In en, this message translates to:
  /// **'Poor'**
  String get tierPoor;

  /// No description provided for @analyzeNoFaces.
  ///
  /// In en, this message translates to:
  /// **'No faces were found in this photo.'**
  String get analyzeNoFaces;

  /// No description provided for @gpuBusyMessage.
  ///
  /// In en, this message translates to:
  /// **'Your PC\'s GPU is busy right now. Try again in a moment.'**
  String get gpuBusyMessage;

  /// No description provided for @analyzeFailed.
  ///
  /// In en, this message translates to:
  /// **'Analysis failed'**
  String get analyzeFailed;

  /// No description provided for @startupErrorTitle.
  ///
  /// In en, this message translates to:
  /// **'Your Gallery could not open its database'**
  String get startupErrorTitle;

  /// No description provided for @startupErrorBody.
  ///
  /// In en, this message translates to:
  /// **'Your library is stored encrypted on this phone and could not be opened. Details:'**
  String get startupErrorBody;

  /// No description provided for @accept.
  ///
  /// In en, this message translates to:
  /// **'Accept'**
  String get accept;

  /// No description provided for @acceptAllMatches.
  ///
  /// In en, this message translates to:
  /// **'Accept all {count, plural, =1{1 match} other{{count} matches}}'**
  String acceptAllMatches(int count);

  /// No description provided for @acceptAllMatchesBody.
  ///
  /// In en, this message translates to:
  /// **'Every suggested face is added to the person it looks like. You can still move faces afterwards.'**
  String get acceptAllMatchesBody;

  /// No description provided for @acceptAllOutfits.
  ///
  /// In en, this message translates to:
  /// **'Accept all {count, plural, =1{1 outfit match} other{{count} outfit matches}}'**
  String acceptAllOutfits(int count);

  /// No description provided for @addFacesTo.
  ///
  /// In en, this message translates to:
  /// **'Add {count, plural, =1{1 face} other{{count} faces}}'**
  String addFacesTo(int count);

  /// No description provided for @addToPerson.
  ///
  /// In en, this message translates to:
  /// **'Add to a person…'**
  String get addToPerson;

  /// No description provided for @albumsHint.
  ///
  /// In en, this message translates to:
  /// **'Choose the albums whose items should be scanned. Photos stay on this phone; only a downscaled copy of each is sent to your PC.'**
  String get albumsHint;

  /// No description provided for @albumsTitle.
  ///
  /// In en, this message translates to:
  /// **'Albums to scan'**
  String get albumsTitle;

  /// No description provided for @allPhotos.
  ///
  /// In en, this message translates to:
  /// **'All photos'**
  String get allPhotos;

  /// No description provided for @allowPhotoAccess.
  ///
  /// In en, this message translates to:
  /// **'Allow photo access'**
  String get allowPhotoAccess;

  /// No description provided for @assignFacesTitle.
  ///
  /// In en, this message translates to:
  /// **'Move {count, plural, =1{1 face} other{{count} faces}} to…'**
  String assignFacesTitle(int count);

  /// No description provided for @assignTo.
  ///
  /// In en, this message translates to:
  /// **'Assign to…'**
  String get assignTo;

  /// No description provided for @backupDone.
  ///
  /// In en, this message translates to:
  /// **'Backup saved to the location you chose in Files.'**
  String get backupDone;

  /// No description provided for @backupFailed.
  ///
  /// In en, this message translates to:
  /// **'Backup problem: {error}'**
  String backupFailed(String error);

  /// No description provided for @backupIntro.
  ///
  /// In en, this message translates to:
  /// **'Your library, private results, datasets and trained LoRAs live on this phone. Export a backup to keep another copy; PC connections and active jobs are excluded.'**
  String get backupIntro;

  /// No description provided for @backupKeepSafe.
  ///
  /// In en, this message translates to:
  /// **'Backups are encrypted by default. Keep the password safe; it is never stored by the app. Older unencrypted backups can still be restored.'**
  String get backupKeepSafe;

  /// No description provided for @backupLibrarySummary.
  ///
  /// In en, this message translates to:
  /// **'{people} people · {faces} faces · {photos} photos'**
  String backupLibrarySummary(int people, int faces, int photos);

  /// No description provided for @backupNow.
  ///
  /// In en, this message translates to:
  /// **'Back up now'**
  String get backupNow;

  /// No description provided for @backupReminderBody.
  ///
  /// In en, this message translates to:
  /// **'Your library exists only on this phone. Save a backup file somewhere safe.'**
  String get backupReminderBody;

  /// No description provided for @backupReminderNever.
  ///
  /// In en, this message translates to:
  /// **'You have never made a backup'**
  String get backupReminderNever;

  /// No description provided for @backupReminderOld.
  ///
  /// In en, this message translates to:
  /// **'Your last backup is more than 2 weeks old'**
  String get backupReminderOld;

  /// No description provided for @backupSettingsHint.
  ///
  /// In en, this message translates to:
  /// **'Save or restore your whole library'**
  String get backupSettingsHint;

  /// No description provided for @backupStageCrops.
  ///
  /// In en, this message translates to:
  /// **'Saving face pictures…'**
  String get backupStageCrops;

  /// No description provided for @backupStageDatabase.
  ///
  /// In en, this message translates to:
  /// **'Saving your library…'**
  String get backupStageDatabase;

  /// No description provided for @backupStageFinishing.
  ///
  /// In en, this message translates to:
  /// **'Finishing…'**
  String get backupStageFinishing;

  /// No description provided for @backupStageRestoring.
  ///
  /// In en, this message translates to:
  /// **'Restoring your library…'**
  String get backupStageRestoring;

  /// No description provided for @backupTitle.
  ///
  /// In en, this message translates to:
  /// **'Backup & restore'**
  String get backupTitle;

  /// No description provided for @backupWhatIsIncluded.
  ///
  /// In en, this message translates to:
  /// **'What is in a backup'**
  String get backupWhatIsIncluded;

  /// No description provided for @backupWhatIsIncludedBody.
  ///
  /// In en, this message translates to:
  /// **'People, faces, body links, media records, corrections, grouping settings, saved identity sets, private results, datasets, captions and trained LoRAs. Your original gallery photos, PC connections and active jobs are excluded.'**
  String get backupWhatIsIncludedBody;

  /// No description provided for @bodyBox.
  ///
  /// In en, this message translates to:
  /// **'Body'**
  String get bodyBox;

  /// No description provided for @bodyLinkDetail.
  ///
  /// In en, this message translates to:
  /// **'{method} · {percent}% sure'**
  String bodyLinkDetail(String method, int percent);

  /// No description provided for @bodyLinkTitle.
  ///
  /// In en, this message translates to:
  /// **'Looks like {person}'**
  String bodyLinkTitle(String person);

  /// No description provided for @chooseAlbums.
  ///
  /// In en, this message translates to:
  /// **'Choose albums'**
  String get chooseAlbums;

  /// No description provided for @chooseAlbumsFirst.
  ///
  /// In en, this message translates to:
  /// **'Choose albums first'**
  String get chooseAlbumsFirst;

  /// No description provided for @clearSelection.
  ///
  /// In en, this message translates to:
  /// **'Clear selection'**
  String get clearSelection;

  /// No description provided for @deselectAll.
  ///
  /// In en, this message translates to:
  /// **'Deselect all'**
  String get deselectAll;

  /// No description provided for @compare.
  ///
  /// In en, this message translates to:
  /// **'Compare'**
  String get compare;

  /// No description provided for @coverChanged.
  ///
  /// In en, this message translates to:
  /// **'Cover photo changed'**
  String get coverChanged;

  /// No description provided for @create.
  ///
  /// In en, this message translates to:
  /// **'Create'**
  String get create;

  /// No description provided for @createAllGroups.
  ///
  /// In en, this message translates to:
  /// **'Create {count, plural, =1{1 person} other{{count} people}}'**
  String createAllGroups(int count);

  /// No description provided for @createPerson.
  ///
  /// In en, this message translates to:
  /// **'Create person'**
  String get createPerson;

  /// No description provided for @delete.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get delete;

  /// No description provided for @deleteFace.
  ///
  /// In en, this message translates to:
  /// **'Delete this face'**
  String get deleteFace;

  /// No description provided for @deleteFacesBody.
  ///
  /// In en, this message translates to:
  /// **'The face pictures are removed from this phone. Your original photos are not touched.'**
  String get deleteFacesBody;

  /// No description provided for @deleteFacesTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete {count, plural, =1{this face} other{{count} faces}}?'**
  String deleteFacesTitle(int count);

  /// No description provided for @deletePerson.
  ///
  /// In en, this message translates to:
  /// **'Delete person'**
  String get deletePerson;

  /// No description provided for @deletePersonBody.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Their 1 face becomes unsorted and stays out of automatic groups.} other{Their {count} faces become unsorted and stay out of automatic groups.}} You can still assign them manually. Nothing else is deleted.'**
  String deletePersonBody(int count);

  /// No description provided for @deletePersonTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete {name}?'**
  String deletePersonTitle(String name);

  /// No description provided for @differentPeople.
  ///
  /// In en, this message translates to:
  /// **'They are different people'**
  String get differentPeople;

  /// No description provided for @etaHours.
  ///
  /// In en, this message translates to:
  /// **'about {hours} h {minutes} min left'**
  String etaHours(int hours, int minutes);

  /// No description provided for @etaMinutes.
  ///
  /// In en, this message translates to:
  /// **'about {minutes} min left'**
  String etaMinutes(int minutes);

  /// No description provided for @etaSeconds.
  ///
  /// In en, this message translates to:
  /// **'about {seconds} s left'**
  String etaSeconds(int seconds);

  /// No description provided for @faceBox.
  ///
  /// In en, this message translates to:
  /// **'Face'**
  String get faceBox;

  /// No description provided for @facesCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No faces} =1{1 face} other{{count} faces}}'**
  String facesCount(int count);

  /// No description provided for @facesMoved.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 face moved} other{{count} faces moved}}'**
  String facesMoved(int count);

  /// No description provided for @facesRejected.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 face removed from this person} other{{count} faces removed from this person}}'**
  String facesRejected(int count);

  /// No description provided for @filterAll.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get filterAll;

  /// No description provided for @filterFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed'**
  String get filterFailed;

  /// No description provided for @filterHasFaces.
  ///
  /// In en, this message translates to:
  /// **'Has faces'**
  String get filterHasFaces;

  /// No description provided for @filterNotScanned.
  ///
  /// In en, this message translates to:
  /// **'Not scanned'**
  String get filterNotScanned;

  /// No description provided for @filterPerson.
  ///
  /// In en, this message translates to:
  /// **'Person'**
  String get filterPerson;

  /// No description provided for @filterScanned.
  ///
  /// In en, this message translates to:
  /// **'Scanned'**
  String get filterScanned;

  /// No description provided for @groupCardTitle.
  ///
  /// In en, this message translates to:
  /// **'New person? {count, plural, =1{1 face} other{{count} faces}}'**
  String groupCardTitle(int count);

  /// No description provided for @hideBodies.
  ///
  /// In en, this message translates to:
  /// **'Hide bodies'**
  String get hideBodies;

  /// No description provided for @hideFaces.
  ///
  /// In en, this message translates to:
  /// **'Hide faces'**
  String get hideFaces;

  /// No description provided for @keepPerson.
  ///
  /// In en, this message translates to:
  /// **'Keep {label}'**
  String keepPerson(String label);

  /// No description provided for @lastBackup.
  ///
  /// In en, this message translates to:
  /// **'Last backup: {date}'**
  String lastBackup(String date);

  /// No description provided for @libraryEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'Scan your albums to find the faces in them. Your photos stay on this phone.'**
  String get libraryEmptyBody;

  /// No description provided for @libraryEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No photos yet'**
  String get libraryEmptyTitle;

  /// No description provided for @linkManual.
  ///
  /// In en, this message translates to:
  /// **'By hand'**
  String get linkManual;

  /// No description provided for @linkOutfit.
  ///
  /// In en, this message translates to:
  /// **'Same outfit'**
  String get linkOutfit;

  /// No description provided for @linkWeakFace.
  ///
  /// In en, this message translates to:
  /// **'Blurry face'**
  String get linkWeakFace;

  /// No description provided for @matchCardTitle.
  ///
  /// In en, this message translates to:
  /// **'{person} · {count, plural, =1{1 face looks like them} other{{count} faces look like them}}'**
  String matchCardTitle(String person, int count);

  /// No description provided for @merge.
  ///
  /// In en, this message translates to:
  /// **'Merge'**
  String get merge;

  /// No description provided for @mergeConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'{source} ({count, plural, =1{1 face} other{{count} faces}}) becomes part of {target}, and {source} disappears. You can still move faces back one by one.'**
  String mergeConfirmBody(String source, int count, String target);

  /// No description provided for @mergeConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Merge these people?'**
  String get mergeConfirmTitle;

  /// No description provided for @mergeInto.
  ///
  /// In en, this message translates to:
  /// **'Merge {source} into {target}'**
  String mergeInto(String source, String target);

  /// No description provided for @mergeNotFlagged.
  ///
  /// In en, this message translates to:
  /// **'Not flagged by your PC'**
  String get mergeNotFlagged;

  /// No description provided for @mergeScoreHint.
  ///
  /// In en, this message translates to:
  /// **'How alike your PC thinks the two people are'**
  String get mergeScoreHint;

  /// No description provided for @mergeTitle.
  ///
  /// In en, this message translates to:
  /// **'Merge people'**
  String get mergeTitle;

  /// No description provided for @mergeWith.
  ///
  /// In en, this message translates to:
  /// **'Merge with…'**
  String get mergeWith;

  /// No description provided for @mergedInto.
  ///
  /// In en, this message translates to:
  /// **'Merged into {name}'**
  String mergedInto(String name);

  /// No description provided for @needsReview.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 decision needs you} other{{count} decisions need you}}'**
  String needsReview(int count);

  /// No description provided for @neverBackedUp.
  ///
  /// In en, this message translates to:
  /// **'No backup yet'**
  String get neverBackedUp;

  /// No description provided for @newPerson.
  ///
  /// In en, this message translates to:
  /// **'New person'**
  String get newPerson;

  /// No description provided for @noBodiesBody.
  ///
  /// In en, this message translates to:
  /// **'Bodies are found next to faces and matched by outfit.'**
  String get noBodiesBody;

  /// No description provided for @noBodiesTitle.
  ///
  /// In en, this message translates to:
  /// **'No body shots yet'**
  String get noBodiesTitle;

  /// No description provided for @noFacesInPhoto.
  ///
  /// In en, this message translates to:
  /// **'No faces were found in this photo.'**
  String get noFacesInPhoto;

  /// No description provided for @noFacesYet.
  ///
  /// In en, this message translates to:
  /// **'No faces yet'**
  String get noFacesYet;

  /// No description provided for @noPeopleBody.
  ///
  /// In en, this message translates to:
  /// **'Scan your photos and the people in them show up here.'**
  String get noPeopleBody;

  /// No description provided for @noPeopleTitle.
  ///
  /// In en, this message translates to:
  /// **'No people yet'**
  String get noPeopleTitle;

  /// No description provided for @noPeopleYet.
  ///
  /// In en, this message translates to:
  /// **'No people yet'**
  String get noPeopleYet;

  /// No description provided for @noPhotoAccessBody.
  ///
  /// In en, this message translates to:
  /// **'Your Gallery needs permission to read your photos before it can scan them.'**
  String get noPhotoAccessBody;

  /// No description provided for @noPhotoAccessTitle.
  ///
  /// In en, this message translates to:
  /// **'No photo access'**
  String get noPhotoAccessTitle;

  /// No description provided for @noPhotosMatch.
  ///
  /// In en, this message translates to:
  /// **'No photos match these filters'**
  String get noPhotosMatch;

  /// No description provided for @noPhotosOfPerson.
  ///
  /// In en, this message translates to:
  /// **'No photos of this person yet'**
  String get noPhotosOfPerson;

  /// No description provided for @noSuggestionsBody.
  ///
  /// In en, this message translates to:
  /// **'Nothing needs your decision for this person right now.'**
  String get noSuggestionsBody;

  /// No description provided for @noSuggestionsTitle.
  ///
  /// In en, this message translates to:
  /// **'No suggestions'**
  String get noSuggestionsTitle;

  /// No description provided for @profileLoadingSavedSuggestions.
  ///
  /// In en, this message translates to:
  /// **'Loading saved suggestions…'**
  String get profileLoadingSavedSuggestions;

  /// No description provided for @profileSuggestionsLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not load some suggestions.'**
  String get profileSuggestionsLoadFailed;

  /// No description provided for @noUnsortedFaces.
  ///
  /// In en, this message translates to:
  /// **'No unsorted faces'**
  String get noUnsortedFaces;

  /// No description provided for @notAPerson.
  ///
  /// In en, this message translates to:
  /// **'Not a person'**
  String get notAPerson;

  /// No description provided for @notPaired.
  ///
  /// In en, this message translates to:
  /// **'Not paired'**
  String get notPaired;

  /// No description provided for @notPerson.
  ///
  /// In en, this message translates to:
  /// **'Not {name}'**
  String notPerson(String name);

  /// No description provided for @notScannedYet.
  ///
  /// In en, this message translates to:
  /// **'This photo has not been scanned yet.'**
  String get notScannedYet;

  /// No description provided for @notThem.
  ///
  /// In en, this message translates to:
  /// **'Not them ({count})'**
  String notThem(int count);

  /// No description provided for @notThisPerson.
  ///
  /// In en, this message translates to:
  /// **'Not this person'**
  String get notThisPerson;

  /// No description provided for @openPerson.
  ///
  /// In en, this message translates to:
  /// **'Open {name}'**
  String openPerson(String name);

  /// No description provided for @optionBodies.
  ///
  /// In en, this message translates to:
  /// **'Find bodies'**
  String get optionBodies;

  /// No description provided for @optionBodiesHint.
  ///
  /// In en, this message translates to:
  /// **'Also detect people\'s bodies, so photos where a face is hidden can be matched by outfit.'**
  String get optionBodiesHint;

  /// No description provided for @optionImageSize.
  ///
  /// In en, this message translates to:
  /// **'Picture size sent to your PC'**
  String get optionImageSize;

  /// No description provided for @optionImageSizeHint.
  ///
  /// In en, this message translates to:
  /// **'Longest side. Bigger finds smaller faces but is slower.'**
  String get optionImageSizeHint;

  /// No description provided for @outfitMatchesTitle.
  ///
  /// In en, this message translates to:
  /// **'Same outfit'**
  String get outfitMatchesTitle;

  /// No description provided for @pause.
  ///
  /// In en, this message translates to:
  /// **'Pause'**
  String get pause;

  /// No description provided for @personFallbackName.
  ///
  /// In en, this message translates to:
  /// **'Person {id}'**
  String personFallbackName(int id);

  /// No description provided for @personGone.
  ///
  /// In en, this message translates to:
  /// **'This person no longer exists.'**
  String get personGone;

  /// No description provided for @personNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get personNameLabel;

  /// No description provided for @personNameOptional.
  ///
  /// In en, this message translates to:
  /// **'Optional'**
  String get personNameOptional;

  /// No description provided for @photoGone.
  ///
  /// In en, this message translates to:
  /// **'Photo not found'**
  String get photoGone;

  /// No description provided for @photoGoneBody.
  ///
  /// In en, this message translates to:
  /// **'The original is no longer on this phone. The faces found in it are still in your library.'**
  String get photoGoneBody;

  /// No description provided for @photoTitle.
  ///
  /// In en, this message translates to:
  /// **'Photo'**
  String get photoTitle;

  /// No description provided for @photosCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 photo} other{{count} photos}}'**
  String photosCount(int count);

  /// No description provided for @pickPersonTitle.
  ///
  /// In en, this message translates to:
  /// **'Choose a person'**
  String get pickPersonTitle;

  /// No description provided for @possibleSamePerson.
  ///
  /// In en, this message translates to:
  /// **'May be the same person'**
  String get possibleSamePerson;

  /// No description provided for @qualityGateValue.
  ///
  /// In en, this message translates to:
  /// **'Minimum quality {value}'**
  String qualityGateValue(String value);

  /// No description provided for @reject.
  ///
  /// In en, this message translates to:
  /// **'Reject'**
  String get reject;

  /// No description provided for @rename.
  ///
  /// In en, this message translates to:
  /// **'Rename'**
  String get rename;

  /// No description provided for @restore.
  ///
  /// In en, this message translates to:
  /// **'Restore'**
  String get restore;

  /// No description provided for @restoreConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'This replaces everything in the app with the backup from {date}: {people} people, {faces} faces, {photos} photos. Anything added since then is lost.'**
  String restoreConfirmBody(String date, int people, int faces, int photos);

  /// No description provided for @restoreConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Replace your library?'**
  String get restoreConfirmTitle;

  /// No description provided for @restoreDone.
  ///
  /// In en, this message translates to:
  /// **'Restored {people} people and {faces} faces.'**
  String restoreDone(int people, int faces);

  /// No description provided for @restoreFromBackup.
  ///
  /// In en, this message translates to:
  /// **'Restore from a backup'**
  String get restoreFromBackup;

  /// No description provided for @resume.
  ///
  /// In en, this message translates to:
  /// **'Resume'**
  String get resume;

  /// No description provided for @reviewDecisions.
  ///
  /// In en, this message translates to:
  /// **'{count} to review'**
  String reviewDecisions(int count);

  /// No description provided for @reviewDuplicatesEmpty.
  ///
  /// In en, this message translates to:
  /// **'No people look like duplicates'**
  String get reviewDuplicatesEmpty;

  /// No description provided for @reviewGroupsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No new groups to review'**
  String get reviewGroupsEmpty;

  /// No description provided for @reviewMatchesEmpty.
  ///
  /// In en, this message translates to:
  /// **'No faces waiting to be matched'**
  String get reviewMatchesEmpty;

  /// No description provided for @reviewOutfitsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No body identity matches to review'**
  String get reviewOutfitsEmpty;

  /// No description provided for @reviewTabDuplicates.
  ///
  /// In en, this message translates to:
  /// **'Same person? ({count})'**
  String reviewTabDuplicates(int count);

  /// No description provided for @reviewTabGroups.
  ///
  /// In en, this message translates to:
  /// **'New people ({count})'**
  String reviewTabGroups(int count);

  /// No description provided for @reviewTabMatches.
  ///
  /// In en, this message translates to:
  /// **'Faces ({count})'**
  String reviewTabMatches(int count);

  /// No description provided for @reviewTabOutfits.
  ///
  /// In en, this message translates to:
  /// **'Bodies ({count})'**
  String reviewTabOutfits(int count);

  /// No description provided for @reviewTitle.
  ///
  /// In en, this message translates to:
  /// **'Review'**
  String get reviewTitle;

  /// No description provided for @reviewTitleCount.
  ///
  /// In en, this message translates to:
  /// **'Review ({count})'**
  String reviewTitleCount(int count);

  /// No description provided for @save.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get save;

  /// No description provided for @scanChannelDescription.
  ///
  /// In en, this message translates to:
  /// **'Progress while your photos are scanned'**
  String get scanChannelDescription;

  /// No description provided for @scanChannelName.
  ///
  /// In en, this message translates to:
  /// **'Library scan'**
  String get scanChannelName;

  /// No description provided for @scanCountsLine.
  ///
  /// In en, this message translates to:
  /// **'{done} scanned · {waiting} waiting · {failed} failed'**
  String scanCountsLine(int done, int waiting, int failed);

  /// No description provided for @scanDone.
  ///
  /// In en, this message translates to:
  /// **'Scan finished'**
  String get scanDone;

  /// No description provided for @scanError.
  ///
  /// In en, this message translates to:
  /// **'The scan stopped: {message}'**
  String scanError(String message);

  /// No description provided for @scanFacesFound.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No new faces} =1{1 new face} other{{count} new faces}}'**
  String scanFacesFound(int count);

  /// No description provided for @scanFacesLinked.
  ///
  /// In en, this message translates to:
  /// **'{count} seen before'**
  String scanFacesLinked(int count);

  /// No description provided for @scanFailedCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 photo could not be read} other{{count} photos could not be read}}'**
  String scanFailedCount(int count);

  /// No description provided for @scanFootnote.
  ///
  /// In en, this message translates to:
  /// **'Scanning keeps going with the screen off. Photos already scanned are skipped, so you can run it again whenever new items arrive.'**
  String get scanFootnote;

  /// No description provided for @scanFound.
  ///
  /// In en, this message translates to:
  /// **'{count} photos found'**
  String scanFound(int count);

  /// No description provided for @scanLibrary.
  ///
  /// In en, this message translates to:
  /// **'Scan library'**
  String get scanLibrary;

  /// No description provided for @scanLibraryHint.
  ///
  /// In en, this message translates to:
  /// **'Find the faces in your items'**
  String get scanLibraryHint;

  /// No description provided for @scanModelMismatch.
  ///
  /// In en, this message translates to:
  /// **'Your PC now uses a different face-recognition model than this library. Switch the PC back, or start a new library.'**
  String get scanModelMismatch;

  /// No description provided for @scanNoAccess.
  ///
  /// In en, this message translates to:
  /// **'Photo access is off. Allow it in Android settings.'**
  String get scanNoAccess;

  /// No description provided for @scanNoAlbums.
  ///
  /// In en, this message translates to:
  /// **'No albums chosen.'**
  String get scanNoAlbums;

  /// No description provided for @scanNotPaired.
  ///
  /// In en, this message translates to:
  /// **'Pair with your PC first.'**
  String get scanNotPaired;

  /// No description provided for @scanNotificationText.
  ///
  /// In en, this message translates to:
  /// **'{done}/{total} items · {faces} faces'**
  String scanNotificationText(int done, int total, int faces);

  /// No description provided for @scanNotificationTitle.
  ///
  /// In en, this message translates to:
  /// **'Scanning your items'**
  String get scanNotificationTitle;

  /// No description provided for @scanNow.
  ///
  /// In en, this message translates to:
  /// **'Scan now'**
  String get scanNow;

  /// No description provided for @scanOffline.
  ///
  /// In en, this message translates to:
  /// **'The PC could not be reached. Check that the server is running on the same Wi-Fi, then resume.'**
  String get scanOffline;

  /// No description provided for @scanPaused.
  ///
  /// In en, this message translates to:
  /// **'Scan paused'**
  String get scanPaused;

  /// No description provided for @scanPausedUser.
  ///
  /// In en, this message translates to:
  /// **'You paused the scan.'**
  String get scanPausedUser;

  /// No description provided for @scanPcBusy.
  ///
  /// In en, this message translates to:
  /// **'Your PC\'s GPU stayed busy for several minutes. Resume when its other job is done.'**
  String get scanPcBusy;

  /// No description provided for @scanPhotosOf.
  ///
  /// In en, this message translates to:
  /// **'{done} of {total} photos'**
  String scanPhotosOf(int done, int total);

  /// No description provided for @scanPreparing.
  ///
  /// In en, this message translates to:
  /// **'Listing your photos…'**
  String get scanPreparing;

  /// No description provided for @scanRevoked.
  ///
  /// In en, this message translates to:
  /// **'This phone was removed on the PC. Pair again to scan.'**
  String get scanRevoked;

  /// No description provided for @scanRunning.
  ///
  /// In en, this message translates to:
  /// **'Scanning…'**
  String get scanRunning;

  /// No description provided for @scanSorting.
  ///
  /// In en, this message translates to:
  /// **'Sorting faces into people…'**
  String get scanSorting;

  /// No description provided for @scanSummary.
  ///
  /// In en, this message translates to:
  /// **'{photos} photos scanned · {faces} new faces'**
  String scanSummary(int photos, int faces);

  /// No description provided for @scanWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for your PC…'**
  String get scanWaiting;

  /// No description provided for @searchPeopleHint.
  ///
  /// In en, this message translates to:
  /// **'Search people'**
  String get searchPeopleHint;

  /// No description provided for @selectAll.
  ///
  /// In en, this message translates to:
  /// **'Select all'**
  String get selectAll;

  /// No description provided for @selectedCount.
  ///
  /// In en, this message translates to:
  /// **'{count} selected'**
  String selectedCount(int count);

  /// No description provided for @setAsCover.
  ///
  /// In en, this message translates to:
  /// **'Use as cover photo'**
  String get setAsCover;

  /// No description provided for @settingsGrouping.
  ///
  /// In en, this message translates to:
  /// **'Grouping'**
  String get settingsGrouping;

  /// No description provided for @settingsPc.
  ///
  /// In en, this message translates to:
  /// **'Your PC'**
  String get settingsPc;

  /// No description provided for @settingsQualityGate.
  ///
  /// In en, this message translates to:
  /// **'Scan face quality'**
  String get settingsQualityGate;

  /// No description provided for @settingsQualityGateHint.
  ///
  /// In en, this message translates to:
  /// **'Minimum detection quality for saving faces in new scans.'**
  String get settingsQualityGateHint;

  /// No description provided for @settingsScanDefaults.
  ///
  /// In en, this message translates to:
  /// **'Scanning'**
  String get settingsScanDefaults;

  /// No description provided for @showBodies.
  ///
  /// In en, this message translates to:
  /// **'Show bodies'**
  String get showBodies;

  /// No description provided for @showFaces.
  ///
  /// In en, this message translates to:
  /// **'Show faces'**
  String get showFaces;

  /// No description provided for @searchGoogleLens.
  ///
  /// In en, this message translates to:
  /// **'Search with Google Lens'**
  String get searchGoogleLens;

  /// No description provided for @googleLensError.
  ///
  /// In en, this message translates to:
  /// **'Could not launch Google Lens'**
  String get googleLensError;

  /// No description provided for @similarityPercent.
  ///
  /// In en, this message translates to:
  /// **'{percent}% alike'**
  String similarityPercent(int percent);

  /// No description provided for @sortBy.
  ///
  /// In en, this message translates to:
  /// **'Sort'**
  String get sortBy;

  /// No description provided for @sortDone.
  ///
  /// In en, this message translates to:
  /// **'Assigned {assigned} faces, created {created} profiles, corrected {repaired} face assignments, {review} to review'**
  String sortDone(int assigned, int created, int review, int repaired);

  /// No description provided for @sortMostFaces.
  ///
  /// In en, this message translates to:
  /// **'Most faces'**
  String get sortMostFaces;

  /// No description provided for @sortName.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get sortName;

  /// No description provided for @sortNeedsPc.
  ///
  /// In en, this message translates to:
  /// **'Existing people were checked on this phone. Pair with your PC to apply corrections and sort new faces.'**
  String get sortNeedsPc;

  /// No description provided for @sortNewest.
  ///
  /// In en, this message translates to:
  /// **'Newest'**
  String get sortNewest;

  /// No description provided for @sortNow.
  ///
  /// In en, this message translates to:
  /// **'Sort faces now'**
  String get sortNow;

  /// No description provided for @sortNowHint.
  ///
  /// In en, this message translates to:
  /// **'Sort unassigned faces and correct clear mistakes in People and Characters.'**
  String get sortNowHint;

  /// No description provided for @sortFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not sort the library. Try Sort now again.'**
  String get sortFailed;

  /// No description provided for @sorting.
  ///
  /// In en, this message translates to:
  /// **'Sorting faces…'**
  String get sorting;

  /// No description provided for @sourcesTitle.
  ///
  /// In en, this message translates to:
  /// **'Sources & scan'**
  String get sourcesTitle;

  /// No description provided for @groupingAutomaticHint.
  ///
  /// In en, this message translates to:
  /// **'Matching adapts to each detection, the identity’s saved examples and how closely other identities match.'**
  String get groupingAutomaticHint;

  /// No description provided for @groupingRepairTitle.
  ///
  /// In en, this message translates to:
  /// **'Repair grouping'**
  String get groupingRepairTitle;

  /// No description provided for @groupingRepairHint.
  ///
  /// In en, this message translates to:
  /// **'Rebuild automatic groups or re-scan People and Characters.'**
  String get groupingRepairHint;

  /// No description provided for @regroupTitle.
  ///
  /// In en, this message translates to:
  /// **'Rebuild automatic groups'**
  String get regroupTitle;

  /// No description provided for @regroupHint.
  ///
  /// In en, this message translates to:
  /// **'Use saved detections to rebuild provisional groups and update body links.'**
  String get regroupHint;

  /// No description provided for @regroupConfirmation.
  ///
  /// In en, this message translates to:
  /// **'Rebuild grouping using the detections already saved. Named people, Characters, manual corrections and original files are kept. Clear mistakes are corrected automatically and uncertain matches go to Review. Keep the PC connected while grouping runs.'**
  String get regroupConfirmation;

  /// No description provided for @regroupAction.
  ///
  /// In en, this message translates to:
  /// **'Regroup library'**
  String get regroupAction;

  /// No description provided for @regroupNeedsPc.
  ///
  /// In en, this message translates to:
  /// **'Connect to your PC to regroup the library.'**
  String get regroupNeedsPc;

  /// No description provided for @libraryIdentityRepairTitle.
  ///
  /// In en, this message translates to:
  /// **'Re-scan and repair People & Characters'**
  String get libraryIdentityRepairTitle;

  /// No description provided for @libraryIdentityRepairHint.
  ///
  /// In en, this message translates to:
  /// **'Recheck media linked to identities and scan saved bodies that still need appearance data for comparison.'**
  String get libraryIdentityRepairHint;

  /// No description provided for @libraryIdentityRepairConfirmation.
  ///
  /// In en, this message translates to:
  /// **'The PC re-analyzes photos and videos linked to identities or containing saved bodies that need comparison data. Detailed video analysis can take time. Confirmed faces and profile covers guide grouping. Manual corrections, locked groups and original files are kept, and uncertain matches go to Review. You can pause and resume without redoing completed files.'**
  String get libraryIdentityRepairConfirmation;

  /// No description provided for @libraryIdentityRepairStart.
  ///
  /// In en, this message translates to:
  /// **'Start library repair'**
  String get libraryIdentityRepairStart;

  /// No description provided for @libraryIdentityRepairContinue.
  ///
  /// In en, this message translates to:
  /// **'Resume library repair'**
  String get libraryIdentityRepairContinue;

  /// No description provided for @libraryIdentityRepairQueued.
  ///
  /// In en, this message translates to:
  /// **'Library repair is queued or running.'**
  String get libraryIdentityRepairQueued;

  /// No description provided for @libraryIdentityRepairDone.
  ///
  /// In en, this message translates to:
  /// **'Library repair complete'**
  String get libraryIdentityRepairDone;

  /// No description provided for @cleanRescanTitle.
  ///
  /// In en, this message translates to:
  /// **'Clean rescan from scratch'**
  String get cleanRescanTitle;

  /// No description provided for @cleanRescanContinueTitle.
  ///
  /// In en, this message translates to:
  /// **'Continue clean rescan'**
  String get cleanRescanContinueTitle;

  /// No description provided for @cleanRescanHint.
  ///
  /// In en, this message translates to:
  /// **'Re-detect all faces and bodies while keeping all named people, characters, groups, LoRAs, and tattoos.'**
  String get cleanRescanHint;

  /// No description provided for @cleanRescanActiveBanner.
  ///
  /// In en, this message translates to:
  /// **'Clean rescan is in progress. Named people & character seeds stay active until every item finishes.'**
  String get cleanRescanActiveBanner;

  /// No description provided for @cleanRescanConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Clean rescan from scratch?'**
  String get cleanRescanConfirmTitle;

  /// No description provided for @cleanRescanConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'This will preserve {namedPeople} named people, {namedCharacters} named characters, and {confirmedAnchors} confirmed anchors, then clear old boxes and provisional groups and rescan {totalMedia} items from scratch. Original files, groups, LoRAs, datasets, and tattoos are kept.'**
  String cleanRescanConfirmBody(
    int namedPeople,
    int namedCharacters,
    int confirmedAnchors,
    int totalMedia,
  );

  /// No description provided for @cleanRescanNeedsPc.
  ///
  /// In en, this message translates to:
  /// **'Connect to your PC before starting a clean rescan.'**
  String get cleanRescanNeedsPc;

  /// No description provided for @cleanRescanNoMedia.
  ///
  /// In en, this message translates to:
  /// **'No scanned library items found to rescan.'**
  String get cleanRescanNoMedia;

  /// No description provided for @cleanRescanBackupFirst.
  ///
  /// In en, this message translates to:
  /// **'Back up first'**
  String get cleanRescanBackupFirst;

  /// No description provided for @cleanRescanConfirmAction.
  ///
  /// In en, this message translates to:
  /// **'Clean & rescan'**
  String get cleanRescanConfirmAction;

  /// No description provided for @cleanRescanStarted.
  ///
  /// In en, this message translates to:
  /// **'Clean rescan started. Named people & characters are preserved.'**
  String get cleanRescanStarted;

  /// No description provided for @faceRefreshTitle.
  ///
  /// In en, this message translates to:
  /// **'Quick faces-only scan'**
  String get faceRefreshTitle;

  /// No description provided for @faceRefreshHint.
  ///
  /// In en, this message translates to:
  /// **'Refresh face measurements across the library, including quick samples from videos.'**
  String get faceRefreshHint;

  /// No description provided for @faceRefreshConfirmation.
  ///
  /// In en, this message translates to:
  /// **'Recheck saved photos and videos and any new files in your selected albums. This updates People and Character face measurements and keeps current grouping and body analysis. Short appearances between video samples may be missed. You can regroup using the updated measurements after the scan.'**
  String get faceRefreshConfirmation;

  /// No description provided for @faceRefreshStart.
  ///
  /// In en, this message translates to:
  /// **'Start face scan'**
  String get faceRefreshStart;

  /// No description provided for @faceRefreshResume.
  ///
  /// In en, this message translates to:
  /// **'Resume face scan'**
  String get faceRefreshResume;

  /// No description provided for @faceRefreshQueued.
  ///
  /// In en, this message translates to:
  /// **'Face scan is queued or running.'**
  String get faceRefreshQueued;

  /// No description provided for @faceRefreshDone.
  ///
  /// In en, this message translates to:
  /// **'Face scan complete'**
  String get faceRefreshDone;

  /// No description provided for @faceRefreshChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking faces…'**
  String get faceRefreshChecking;

  /// No description provided for @faceRefreshFullScanPending.
  ///
  /// In en, this message translates to:
  /// **'Full scan pending'**
  String get faceRefreshFullScanPending;

  /// No description provided for @faceRefreshCheckedAt.
  ///
  /// In en, this message translates to:
  /// **'Faces checked {date}'**
  String faceRefreshCheckedAt(String date);

  /// No description provided for @regroupFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not regroup the library. Try again when the PC is connected.'**
  String get regroupFailed;

  /// No description provided for @regroupDone.
  ///
  /// In en, this message translates to:
  /// **'Grouping rebuilt. {repaired} face assignments corrected, {bodies} bodies linked, {review} decisions in Review.'**
  String regroupDone(int repaired, int bodies, int review);

  /// No description provided for @suggestedFacesTitle.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 face may be {name}} other{{count} faces may be {name}}}'**
  String suggestedFacesTitle(String name, int count);

  /// No description provided for @tabBodies.
  ///
  /// In en, this message translates to:
  /// **'Bodies'**
  String get tabBodies;

  /// No description provided for @tabFaces.
  ///
  /// In en, this message translates to:
  /// **'Faces ({count})'**
  String tabFaces(int count);

  /// No description provided for @tabPhotos.
  ///
  /// In en, this message translates to:
  /// **'Photos'**
  String get tabPhotos;

  /// No description provided for @tabSuggestions.
  ///
  /// In en, this message translates to:
  /// **'Suggestions'**
  String get tabSuggestions;

  /// No description provided for @thisIsPerson.
  ///
  /// In en, this message translates to:
  /// **'This is…'**
  String get thisIsPerson;

  /// No description provided for @unsortedCardTitle.
  ///
  /// In en, this message translates to:
  /// **'Unsorted'**
  String get unsortedCardTitle;

  /// No description provided for @unsortedFace.
  ///
  /// In en, this message translates to:
  /// **'Unsorted face'**
  String get unsortedFace;

  /// No description provided for @unsortedFacesInPhoto.
  ///
  /// In en, this message translates to:
  /// **'{count} unsorted'**
  String unsortedFacesInPhoto(int count);

  /// No description provided for @whoIsHere.
  ///
  /// In en, this message translates to:
  /// **'Who is here'**
  String get whoIsHere;

  /// No description provided for @close.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get close;

  /// No description provided for @allMedia.
  ///
  /// In en, this message translates to:
  /// **'All photos & videos'**
  String get allMedia;

  /// No description provided for @mediaCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 item} other{{count} items}}'**
  String mediaCount(int count);

  /// No description provided for @includeVideos.
  ///
  /// In en, this message translates to:
  /// **'Scan videos too'**
  String get includeVideos;

  /// No description provided for @includeVideosHint.
  ///
  /// In en, this message translates to:
  /// **'Videos upload to your paired PC. Progress resumes after interruptions.'**
  String get includeVideosHint;

  /// No description provided for @scanMediaType.
  ///
  /// In en, this message translates to:
  /// **'Media to scan'**
  String get scanMediaType;

  /// No description provided for @scanMediaAll.
  ///
  /// In en, this message translates to:
  /// **'Photos and videos'**
  String get scanMediaAll;

  /// No description provided for @scanMediaPhotos.
  ///
  /// In en, this message translates to:
  /// **'Photos only'**
  String get scanMediaPhotos;

  /// No description provided for @scanMediaVideos.
  ///
  /// In en, this message translates to:
  /// **'Videos only'**
  String get scanMediaVideos;

  /// No description provided for @scanVideoLength.
  ///
  /// In en, this message translates to:
  /// **'Video duration'**
  String get scanVideoLength;

  /// No description provided for @scanVideoDurationAny.
  ///
  /// In en, this message translates to:
  /// **'All videos'**
  String get scanVideoDurationAny;

  /// No description provided for @scanVideoDurationUnder.
  ///
  /// In en, this message translates to:
  /// **'Under {minutes} min'**
  String scanVideoDurationUnder(int minutes);

  /// No description provided for @scanVideoDurationCount.
  ///
  /// In en, this message translates to:
  /// **'{duration} · {count}'**
  String scanVideoDurationCount(String duration, int count);

  /// No description provided for @scanVideoCountsScope.
  ///
  /// In en, this message translates to:
  /// **'Counts in selected albums'**
  String get scanVideoCountsScope;

  /// No description provided for @scanVideoCountsLoading.
  ///
  /// In en, this message translates to:
  /// **'Counting videos…'**
  String get scanVideoCountsLoading;

  /// No description provided for @scanVideoCountsError.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t count videos in the selected albums.'**
  String get scanVideoCountsError;

  /// No description provided for @scanVideoCountsRefresh.
  ///
  /// In en, this message translates to:
  /// **'Refresh video counts'**
  String get scanVideoCountsRefresh;

  /// No description provided for @scanListingVideos.
  ///
  /// In en, this message translates to:
  /// **'Listing your videos…'**
  String get scanListingVideos;

  /// No description provided for @scanVideosFound.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 video found} other{{count} videos found}}'**
  String scanVideosFound(int count);

  /// No description provided for @scanVideosOf.
  ///
  /// In en, this message translates to:
  /// **'{done} of {total} videos'**
  String scanVideosOf(int done, int total);

  /// No description provided for @scanVideosFailed.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 video could not be read} other{{count} videos could not be read}}'**
  String scanVideosFailed(int count);

  /// No description provided for @videoFrameInterval.
  ///
  /// In en, this message translates to:
  /// **'Sample video frames'**
  String get videoFrameInterval;

  /// No description provided for @videoEverySeconds.
  ///
  /// In en, this message translates to:
  /// **'Every {seconds} s'**
  String videoEverySeconds(String seconds);

  /// No description provided for @videoPreparing.
  ///
  /// In en, this message translates to:
  /// **'Preparing video · {percent}%'**
  String videoPreparing(int percent);

  /// No description provided for @videoUploading.
  ///
  /// In en, this message translates to:
  /// **'Uploading video · {percent}%'**
  String videoUploading(int percent);

  /// No description provided for @videoAnalyzing.
  ///
  /// In en, this message translates to:
  /// **'Analyzing video · {percent}%'**
  String videoAnalyzing(int percent);

  /// No description provided for @videoDownloading.
  ///
  /// In en, this message translates to:
  /// **'Downloading video detections…'**
  String get videoDownloading;

  /// No description provided for @videoImporting.
  ///
  /// In en, this message translates to:
  /// **'Saving video detections on this phone…'**
  String get videoImporting;

  /// No description provided for @videoTitle.
  ///
  /// In en, this message translates to:
  /// **'Video'**
  String get videoTitle;

  /// No description provided for @videoUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Video unavailable'**
  String get videoUnavailable;

  /// No description provided for @videoUnavailableBody.
  ///
  /// In en, this message translates to:
  /// **'The original may have been removed, access may have changed, or this format cannot be played.'**
  String get videoUnavailableBody;

  /// No description provided for @videoPlay.
  ///
  /// In en, this message translates to:
  /// **'Play'**
  String get videoPlay;

  /// No description provided for @videoPause.
  ///
  /// In en, this message translates to:
  /// **'Pause playback'**
  String get videoPause;

  /// No description provided for @videoDetectedFrames.
  ///
  /// In en, this message translates to:
  /// **'Jump to a detected frame'**
  String get videoDetectedFrames;

  /// No description provided for @videoNoDetections.
  ///
  /// In en, this message translates to:
  /// **'No detections yet. Scan this video to find people.'**
  String get videoNoDetections;

  /// No description provided for @insightsTitle.
  ///
  /// In en, this message translates to:
  /// **'Library insights'**
  String get insightsTitle;

  /// No description provided for @insightsHint.
  ///
  /// In en, this message translates to:
  /// **'Scan coverage, identified faces and people in your library.'**
  String get insightsHint;

  /// No description provided for @insightsCoverage.
  ///
  /// In en, this message translates to:
  /// **'Scan coverage'**
  String get insightsCoverage;

  /// No description provided for @insightsScanned.
  ///
  /// In en, this message translates to:
  /// **'{done} of {total} items scanned'**
  String insightsScanned(int done, int total);

  /// No description provided for @insightsFaces.
  ///
  /// In en, this message translates to:
  /// **'Identified faces'**
  String get insightsFaces;

  /// No description provided for @insightsBodies.
  ///
  /// In en, this message translates to:
  /// **'Identified bodies'**
  String get insightsBodies;

  /// No description provided for @insightsTopPeople.
  ///
  /// In en, this message translates to:
  /// **'Most seen people'**
  String get insightsTopPeople;

  /// No description provided for @insightsPersonMedia.
  ///
  /// In en, this message translates to:
  /// **'{count} media items'**
  String insightsPersonMedia(int count);

  /// No description provided for @insightsEmpty.
  ///
  /// In en, this message translates to:
  /// **'Scan your library to see insights'**
  String get insightsEmpty;

  /// No description provided for @insightsAssigned.
  ///
  /// In en, this message translates to:
  /// **'{identified} of {total} identified'**
  String insightsAssigned(int identified, int total);

  /// No description provided for @insightsUnsorted.
  ///
  /// In en, this message translates to:
  /// **'Unsorted faces'**
  String get insightsUnsorted;

  /// No description provided for @insightsFailed.
  ///
  /// In en, this message translates to:
  /// **'Items needing another scan'**
  String get insightsFailed;

  /// No description provided for @tabMedia.
  ///
  /// In en, this message translates to:
  /// **'Photos & videos'**
  String get tabMedia;

  /// No description provided for @studioTitle.
  ///
  /// In en, this message translates to:
  /// **'Studio'**
  String get studioTitle;

  /// No description provided for @studioHint.
  ///
  /// In en, this message translates to:
  /// **'Create with your private library'**
  String get studioHint;

  /// No description provided for @studioNeedsPc.
  ///
  /// In en, this message translates to:
  /// **'Connect to your paired PC to detect faces and start a new job.'**
  String get studioNeedsPc;

  /// No description provided for @studioBusyHint.
  ///
  /// In en, this message translates to:
  /// **'The GPU is busy. New Studio jobs will wait in the queue.'**
  String get studioBusyHint;

  /// No description provided for @refaceTitle.
  ///
  /// In en, this message translates to:
  /// **'Reface'**
  String get refaceTitle;

  /// No description provided for @refaceHint.
  ///
  /// In en, this message translates to:
  /// **'Swap a person into a photo or video'**
  String get refaceHint;

  /// No description provided for @privateResults.
  ///
  /// In en, this message translates to:
  /// **'Private results'**
  String get privateResults;

  /// No description provided for @privateResultsHint.
  ///
  /// In en, this message translates to:
  /// **'Outputs stay inside Your Gallery until you choose to share them.'**
  String get privateResultsHint;

  /// No description provided for @refaceTarget.
  ///
  /// In en, this message translates to:
  /// **'Target'**
  String get refaceTarget;

  /// No description provided for @refaceIdentity.
  ///
  /// In en, this message translates to:
  /// **'Source identity'**
  String get refaceIdentity;

  /// No description provided for @refaceModelSource.
  ///
  /// In en, this message translates to:
  /// **'Face references'**
  String get refaceModelSource;

  /// No description provided for @refaceModelSourceHint.
  ///
  /// In en, this message translates to:
  /// **'Choose a trained model to create face references for the angles in your target.'**
  String get refaceModelSourceHint;

  /// No description provided for @refaceModelStart.
  ///
  /// In en, this message translates to:
  /// **'Prepare and review references'**
  String get refaceModelStart;

  /// No description provided for @refaceModelCheckingTarget.
  ///
  /// In en, this message translates to:
  /// **'Checking the face angles in your target…'**
  String get refaceModelCheckingTarget;

  /// No description provided for @refaceModelVerifying.
  ///
  /// In en, this message translates to:
  /// **'Checking that the generated faces match the person…'**
  String get refaceModelVerifying;

  /// No description provided for @refaceModelPaused.
  ///
  /// In en, this message translates to:
  /// **'Reference preparation is paused. Resume it in Activity, then return here to review.'**
  String get refaceModelPaused;

  /// No description provided for @refaceModelFailed.
  ///
  /// In en, this message translates to:
  /// **'Face references could not be prepared. Try again or choose gallery faces.'**
  String get refaceModelFailed;

  /// No description provided for @refaceModelNeedsReference.
  ///
  /// In en, this message translates to:
  /// **'Add a clear face for this person or use a model with a readable training dataset to verify the generated faces.'**
  String get refaceModelNeedsReference;

  /// No description provided for @refaceModelUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The connected PC cannot generate faces with this model.'**
  String get refaceModelUnavailable;

  /// No description provided for @refaceModelBaseUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The base checkpoint used to train this model is unavailable on this PC.'**
  String get refaceModelBaseUnavailable;

  /// No description provided for @refaceModelFileUnavailable.
  ///
  /// In en, this message translates to:
  /// **'This model file is unavailable. Choose another model.'**
  String get refaceModelFileUnavailable;

  /// No description provided for @refacePoseUpdatePc.
  ///
  /// In en, this message translates to:
  /// **'Update the PC server to measure all frames and review Reface references.'**
  String get refacePoseUpdatePc;

  /// No description provided for @refacePoseReviewHint.
  ///
  /// In en, this message translates to:
  /// **'Reface checks each frame and prepares references for the measured head angles. You can review them before it swaps any faces.'**
  String get refacePoseReviewHint;

  /// No description provided for @refacePoseReviewTitle.
  ///
  /// In en, this message translates to:
  /// **'Review Reface references'**
  String get refacePoseReviewTitle;

  /// No description provided for @refacePosePortraits.
  ///
  /// In en, this message translates to:
  /// **'Verified references to use'**
  String get refacePosePortraits;

  /// No description provided for @refacePoseMeasured.
  ///
  /// In en, this message translates to:
  /// **'Measured head angles'**
  String get refacePoseMeasured;

  /// No description provided for @refacePoseGrouping.
  ///
  /// In en, this message translates to:
  /// **'Near-identical angles are grouped in 15° yaw and pitch steps and 25° roll steps. Coverage compares the measured reference to the angle shown.'**
  String get refacePoseGrouping;

  /// No description provided for @refacePoseRetry.
  ///
  /// In en, this message translates to:
  /// **'Generate missing references'**
  String get refacePoseRetry;

  /// No description provided for @refacePoseStartPartial.
  ///
  /// In en, this message translates to:
  /// **'Start Reface with this coverage'**
  String get refacePoseStartPartial;

  /// No description provided for @refacePoseMatched.
  ///
  /// In en, this message translates to:
  /// **'Covered'**
  String get refacePoseMatched;

  /// No description provided for @refacePoseMissing.
  ///
  /// In en, this message translates to:
  /// **'Missing reference'**
  String get refacePoseMissing;

  /// No description provided for @refacePoseUnknown.
  ///
  /// In en, this message translates to:
  /// **'Angle unavailable'**
  String get refacePoseUnknown;

  /// No description provided for @refacePoseNoPortraits.
  ///
  /// In en, this message translates to:
  /// **'None of the generated portraits matched the selected person.'**
  String get refacePoseNoPortraits;

  /// No description provided for @refacePoseNoMeasurements.
  ///
  /// In en, this message translates to:
  /// **'No face angle was measurable in this selection.'**
  String get refacePoseNoMeasurements;

  /// No description provided for @refacePoseFrames.
  ///
  /// In en, this message translates to:
  /// **'{decoded} of {total} frames decoded and checked'**
  String refacePoseFrames(int decoded, int total);

  /// No description provided for @refacePoseCoverage.
  ///
  /// In en, this message translates to:
  /// **'{covered} of {total} measured angle groups covered'**
  String refacePoseCoverage(int covered, int total);

  /// No description provided for @refacePoseUnreadable.
  ///
  /// In en, this message translates to:
  /// **'Unreadable frames ({count})'**
  String refacePoseUnreadable(int count);

  /// No description provided for @refacePoseNoFrame.
  ///
  /// In en, this message translates to:
  /// **'Frames with no measurable selected face ({count})'**
  String refacePoseNoFrame(int count);

  /// No description provided for @refacePoseNoFace.
  ///
  /// In en, this message translates to:
  /// **'Detected faces without a reliable angle ({count})'**
  String refacePoseNoFace(int count);

  /// No description provided for @refacePoseAngles.
  ///
  /// In en, this message translates to:
  /// **'Yaw {yaw}° · Pitch {pitch}° · Roll {roll}°'**
  String refacePoseAngles(String yaw, String pitch, String roll);

  /// No description provided for @refacePoseObservations.
  ///
  /// In en, this message translates to:
  /// **'{count} observations · {time} · {status}'**
  String refacePoseObservations(int count, String time, String status);

  /// No description provided for @refacePoseGeneratingBatch.
  ///
  /// In en, this message translates to:
  /// **'Generating face references ({batch} of {total})…'**
  String refacePoseGeneratingBatch(int batch, int total);

  /// No description provided for @refaceQuality.
  ///
  /// In en, this message translates to:
  /// **'Engine & quality'**
  String get refaceQuality;

  /// No description provided for @refaceReview.
  ///
  /// In en, this message translates to:
  /// **'Review & create'**
  String get refaceReview;

  /// No description provided for @chooseTargetPhoto.
  ///
  /// In en, this message translates to:
  /// **'Choose a photo'**
  String get chooseTargetPhoto;

  /// No description provided for @chooseTargetVideo.
  ///
  /// In en, this message translates to:
  /// **'Choose a video'**
  String get chooseTargetVideo;

  /// No description provided for @selectedTargetFaces.
  ///
  /// In en, this message translates to:
  /// **'Choose the faces to swap'**
  String get selectedTargetFaces;

  /// No description provided for @videoSwapsAllFaces.
  ///
  /// In en, this message translates to:
  /// **'Video Reface swaps every detected face in the selected clip.'**
  String get videoSwapsAllFaces;

  /// No description provided for @videoTrimStart.
  ///
  /// In en, this message translates to:
  /// **'Start (seconds)'**
  String get videoTrimStart;

  /// No description provided for @videoTrimEnd.
  ///
  /// In en, this message translates to:
  /// **'End (seconds, optional)'**
  String get videoTrimEnd;

  /// No description provided for @selectSourcePerson.
  ///
  /// In en, this message translates to:
  /// **'Choose source person'**
  String get selectSourcePerson;

  /// No description provided for @refaceBuildGalleryProfile.
  ///
  /// In en, this message translates to:
  /// **'Build profile from selected faces'**
  String get refaceBuildGalleryProfile;

  /// No description provided for @refaceBuildImportedProfile.
  ///
  /// In en, this message translates to:
  /// **'Build profile from other media'**
  String get refaceBuildImportedProfile;

  /// No description provided for @refaceProfileBuilding.
  ///
  /// In en, this message translates to:
  /// **'Building face profile…'**
  String get refaceProfileBuilding;

  /// No description provided for @refaceProfileNoCrops.
  ///
  /// In en, this message translates to:
  /// **'No saved face crops are available for this selection. Choose other faces or add source media.'**
  String get refaceProfileNoCrops;

  /// No description provided for @refaceProfileSourcesChanged.
  ///
  /// In en, this message translates to:
  /// **'The selected faces changed. Choose the source person or faces again.'**
  String get refaceProfileSourcesChanged;

  /// No description provided for @refaceUseSavedProfile.
  ///
  /// In en, this message translates to:
  /// **'Use saved face profile when available'**
  String get refaceUseSavedProfile;

  /// No description provided for @sourceFacesHint.
  ///
  /// In en, this message translates to:
  /// **'Select clear faces of the same person. The best 20 are selected by default.'**
  String get sourceFacesHint;

  /// No description provided for @refaceHd.
  ///
  /// In en, this message translates to:
  /// **'V3 · HD'**
  String get refaceHd;

  /// No description provided for @refaceLegacy.
  ///
  /// In en, this message translates to:
  /// **'V2'**
  String get refaceLegacy;

  /// No description provided for @refacePro.
  ///
  /// In en, this message translates to:
  /// **'Pro · DFM'**
  String get refacePro;

  /// No description provided for @refaceEngine.
  ///
  /// In en, this message translates to:
  /// **'Engine'**
  String get refaceEngine;

  /// No description provided for @dfmModel.
  ///
  /// In en, this message translates to:
  /// **'DFM model'**
  String get dfmModel;

  /// No description provided for @refaceRestorer.
  ///
  /// In en, this message translates to:
  /// **'Sharpening'**
  String get refaceRestorer;

  /// No description provided for @restorerAuto.
  ///
  /// In en, this message translates to:
  /// **'Automatic'**
  String get restorerAuto;

  /// No description provided for @restorerNatural.
  ///
  /// In en, this message translates to:
  /// **'Sharp and natural'**
  String get restorerNatural;

  /// No description provided for @restorerExtraSharp.
  ///
  /// In en, this message translates to:
  /// **'Extra sharp for big faces'**
  String get restorerExtraSharp;

  /// No description provided for @restorerRebuild.
  ///
  /// In en, this message translates to:
  /// **'Rebuilds blurry faces'**
  String get restorerRebuild;

  /// No description provided for @restorerSmooth.
  ///
  /// In en, this message translates to:
  /// **'Smooth and clean'**
  String get restorerSmooth;

  /// No description provided for @restorerAlternative.
  ///
  /// In en, this message translates to:
  /// **'Alternative finish'**
  String get restorerAlternative;

  /// No description provided for @restorerNone.
  ///
  /// In en, this message translates to:
  /// **'No sharpening'**
  String get restorerNone;

  /// No description provided for @refacePreset.
  ///
  /// In en, this message translates to:
  /// **'Skin finish'**
  String get refacePreset;

  /// No description provided for @presetNatural.
  ///
  /// In en, this message translates to:
  /// **'Natural (recommended)'**
  String get presetNatural;

  /// No description provided for @presetDetail.
  ///
  /// In en, this message translates to:
  /// **'Extra skin texture'**
  String get presetDetail;

  /// No description provided for @presetClean.
  ///
  /// In en, this message translates to:
  /// **'Smooth and clean'**
  String get presetClean;

  /// No description provided for @protectOcclusions.
  ///
  /// In en, this message translates to:
  /// **'Protect glasses and occlusions'**
  String get protectOcclusions;

  /// No description provided for @useFaceParser.
  ///
  /// In en, this message translates to:
  /// **'Use face region mask'**
  String get useFaceParser;

  /// No description provided for @submitReface.
  ///
  /// In en, this message translates to:
  /// **'Create Reface job'**
  String get submitReface;

  /// No description provided for @refaceReviewHint.
  ///
  /// In en, this message translates to:
  /// **'The target is copied to private phone storage so this request survives closing the app. The PC uses temporary files and deletes them after this phone confirms the result is saved.'**
  String get refaceReviewHint;

  /// No description provided for @selectFaceRequired.
  ///
  /// In en, this message translates to:
  /// **'Select at least one target face.'**
  String get selectFaceRequired;

  /// No description provided for @selectIdentityRequired.
  ///
  /// In en, this message translates to:
  /// **'Choose a source person and at least one face.'**
  String get selectIdentityRequired;

  /// No description provided for @chooseTargetRequired.
  ///
  /// In en, this message translates to:
  /// **'Choose and detect a photo, or choose a video.'**
  String get chooseTargetRequired;

  /// No description provided for @invalidTrimRange.
  ///
  /// In en, this message translates to:
  /// **'Enter a valid trim range: end must be greater than start.'**
  String get invalidTrimRange;

  /// No description provided for @fileTooLarge.
  ///
  /// In en, this message translates to:
  /// **'This file exceeds the PC upload limit.'**
  String get fileTooLarge;

  /// No description provided for @studioNoEngine.
  ///
  /// In en, this message translates to:
  /// **'No Reface engine is available. Check the models on your PC.'**
  String get studioNoEngine;

  /// No description provided for @jobsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No Studio jobs yet'**
  String get jobsEmpty;

  /// No description provided for @jobsEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Start a Reface job from Studio. Progress and results will appear here.'**
  String get jobsEmptyHint;

  /// No description provided for @jobDetails.
  ///
  /// In en, this message translates to:
  /// **'Job details'**
  String get jobDetails;

  /// No description provided for @jobPause.
  ///
  /// In en, this message translates to:
  /// **'Pause'**
  String get jobPause;

  /// No description provided for @jobResume.
  ///
  /// In en, this message translates to:
  /// **'Resume'**
  String get jobResume;

  /// No description provided for @jobRetry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get jobRetry;

  /// No description provided for @jobRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove job'**
  String get jobRemove;

  /// No description provided for @jobSync.
  ///
  /// In en, this message translates to:
  /// **'Sync now'**
  String get jobSync;

  /// No description provided for @jobResult.
  ///
  /// In en, this message translates to:
  /// **'Open result'**
  String get jobResult;

  /// No description provided for @statusUploading.
  ///
  /// In en, this message translates to:
  /// **'Uploading'**
  String get statusUploading;

  /// No description provided for @statusQueued.
  ///
  /// In en, this message translates to:
  /// **'Queued'**
  String get statusQueued;

  /// No description provided for @statusRunning.
  ///
  /// In en, this message translates to:
  /// **'Running'**
  String get statusRunning;

  /// No description provided for @statusPaused.
  ///
  /// In en, this message translates to:
  /// **'Paused'**
  String get statusPaused;

  /// No description provided for @statusDownloading.
  ///
  /// In en, this message translates to:
  /// **'Saving result'**
  String get statusDownloading;

  /// No description provided for @statusCompleted.
  ///
  /// In en, this message translates to:
  /// **'Completed'**
  String get statusCompleted;

  /// No description provided for @statusFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed'**
  String get statusFailed;

  /// No description provided for @statusLost.
  ///
  /// In en, this message translates to:
  /// **'PC job expired'**
  String get statusLost;

  /// No description provided for @resultEmpty.
  ///
  /// In en, this message translates to:
  /// **'No private results yet'**
  String get resultEmpty;

  /// No description provided for @resultEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Finished outputs are saved here automatically.'**
  String get resultEmptyHint;

  /// No description provided for @resultBefore.
  ///
  /// In en, this message translates to:
  /// **'Before'**
  String get resultBefore;

  /// No description provided for @resultAfter.
  ///
  /// In en, this message translates to:
  /// **'After'**
  String get resultAfter;

  /// No description provided for @resultCompare.
  ///
  /// In en, this message translates to:
  /// **'Before / after'**
  String get resultCompare;

  /// No description provided for @resultShare.
  ///
  /// In en, this message translates to:
  /// **'Share output'**
  String get resultShare;

  /// No description provided for @resultFavourite.
  ///
  /// In en, this message translates to:
  /// **'Favourite'**
  String get resultFavourite;

  /// No description provided for @resultDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete result'**
  String get resultDelete;

  /// No description provided for @resultDeleteBody.
  ///
  /// In en, this message translates to:
  /// **'Delete this private output and its comparison original from the phone?'**
  String get resultDeleteBody;

  /// No description provided for @jobRemoveBody.
  ///
  /// In en, this message translates to:
  /// **'Remove this job and its temporary input? Saved results are kept.'**
  String get jobRemoveBody;

  /// No description provided for @next.
  ///
  /// In en, this message translates to:
  /// **'Next'**
  String get next;

  /// No description provided for @createAnother.
  ///
  /// In en, this message translates to:
  /// **'Create another'**
  String get createAnother;

  /// No description provided for @allResults.
  ///
  /// In en, this message translates to:
  /// **'All results'**
  String get allResults;

  /// No description provided for @favouriteResults.
  ///
  /// In en, this message translates to:
  /// **'Favourites'**
  String get favouriteResults;

  /// No description provided for @resultPhoto.
  ///
  /// In en, this message translates to:
  /// **'Photo'**
  String get resultPhoto;

  /// No description provided for @resultVideo.
  ///
  /// In en, this message translates to:
  /// **'Video'**
  String get resultVideo;

  /// No description provided for @jobErrorHint.
  ///
  /// In en, this message translates to:
  /// **'Your target remains on the phone. Reconnect or retry to continue.'**
  String get jobErrorHint;

  /// No description provided for @useInStudio.
  ///
  /// In en, this message translates to:
  /// **'Use in Studio'**
  String get useInStudio;

  /// No description provided for @studioResultReady.
  ///
  /// In en, this message translates to:
  /// **'Your result is ready and saved privately on this phone.'**
  String get studioResultReady;

  /// No description provided for @restyleTitle.
  ///
  /// In en, this message translates to:
  /// **'Clothes restyle'**
  String get restyleTitle;

  /// No description provided for @restyleHint.
  ///
  /// In en, this message translates to:
  /// **'Change clothing while protecting the face'**
  String get restyleHint;

  /// No description provided for @restylePrompt.
  ///
  /// In en, this message translates to:
  /// **'Describe the clothing'**
  String get restylePrompt;

  /// No description provided for @restyleDefaultPrompt.
  ///
  /// In en, this message translates to:
  /// **'Photorealistic fashion photo, wearing an elegant blue tailored suit, natural fabric texture and folds, preserve the same person, pose, lighting and background'**
  String get restyleDefaultPrompt;

  /// No description provided for @restyleNegative.
  ///
  /// In en, this message translates to:
  /// **'Negative prompt'**
  String get restyleNegative;

  /// No description provided for @restyleNegativeDefault.
  ///
  /// In en, this message translates to:
  /// **'nudity, underwear, deformed hands, bad anatomy, blurry, plastic skin, watermark'**
  String get restyleNegativeDefault;

  /// No description provided for @restyleStrength.
  ///
  /// In en, this message translates to:
  /// **'Change strength'**
  String get restyleStrength;

  /// No description provided for @restyleFace.
  ///
  /// In en, this message translates to:
  /// **'Protected face'**
  String get restyleFace;

  /// No description provided for @restylePadding.
  ///
  /// In en, this message translates to:
  /// **'Extra face protection'**
  String get restylePadding;

  /// No description provided for @restyleReferences.
  ///
  /// In en, this message translates to:
  /// **'Clothing references'**
  String get restyleReferences;

  /// No description provided for @addReference.
  ///
  /// In en, this message translates to:
  /// **'Add a reference photo'**
  String get addReference;

  /// No description provided for @restyleCreate.
  ///
  /// In en, this message translates to:
  /// **'Create restyle job'**
  String get restyleCreate;

  /// No description provided for @engineUnavailable.
  ///
  /// In en, this message translates to:
  /// **'This tool is unavailable on your PC. Check its environment and model files.'**
  String get engineUnavailable;

  /// No description provided for @advancedOptions.
  ///
  /// In en, this message translates to:
  /// **'Advanced options'**
  String get advancedOptions;

  /// No description provided for @seed.
  ///
  /// In en, this message translates to:
  /// **'Seed (-1 = random)'**
  String get seed;

  /// No description provided for @steps.
  ///
  /// In en, this message translates to:
  /// **'Steps'**
  String get steps;

  /// No description provided for @guidance.
  ///
  /// In en, this message translates to:
  /// **'Guidance'**
  String get guidance;

  /// No description provided for @refineOutput.
  ///
  /// In en, this message translates to:
  /// **'Refine at original resolution'**
  String get refineOutput;

  /// No description provided for @promptRequired.
  ///
  /// In en, this message translates to:
  /// **'Describe the clothing before submitting.'**
  String get promptRequired;

  /// No description provided for @loraTitle.
  ///
  /// In en, this message translates to:
  /// **'Character LoRA'**
  String get loraTitle;

  /// No description provided for @loraHint.
  ///
  /// In en, this message translates to:
  /// **'Build a dataset, train a character and generate portraits'**
  String get loraHint;

  /// No description provided for @loraDatasetTitle.
  ///
  /// In en, this message translates to:
  /// **'Character dataset'**
  String get loraDatasetTitle;

  /// No description provided for @loraDatasetBuild.
  ///
  /// In en, this message translates to:
  /// **'Build dataset'**
  String get loraDatasetBuild;

  /// No description provided for @loraChoosePhotos.
  ///
  /// In en, this message translates to:
  /// **'Choose training photos'**
  String get loraChoosePhotos;

  /// No description provided for @loraPhotoHint.
  ///
  /// In en, this message translates to:
  /// **'Choose 5–64 clear photos of the selected person. The PC matches that identity before cropping.'**
  String get loraPhotoHint;

  /// No description provided for @loraTrigger.
  ///
  /// In en, this message translates to:
  /// **'Trigger word'**
  String get loraTrigger;

  /// No description provided for @loraTriggerHint.
  ///
  /// In en, this message translates to:
  /// **'3–64 letters, digits or underscores; start with a letter'**
  String get loraTriggerHint;

  /// No description provided for @loraRepeats.
  ///
  /// In en, this message translates to:
  /// **'Repeats per image'**
  String get loraRepeats;

  /// No description provided for @loraTrain.
  ///
  /// In en, this message translates to:
  /// **'Train LoRA'**
  String get loraTrain;

  /// No description provided for @loraGenerate.
  ///
  /// In en, this message translates to:
  /// **'Generate portraits'**
  String get loraGenerate;

  /// No description provided for @loraNoDatasets.
  ///
  /// In en, this message translates to:
  /// **'No character datasets yet'**
  String get loraNoDatasets;

  /// No description provided for @loraNoModels.
  ///
  /// In en, this message translates to:
  /// **'No trained LoRAs yet'**
  String get loraNoModels;

  /// No description provided for @loraDatasetEditor.
  ///
  /// In en, this message translates to:
  /// **'Edit dataset'**
  String get loraDatasetEditor;

  /// No description provided for @loraCaption.
  ///
  /// In en, this message translates to:
  /// **'Caption'**
  String get loraCaption;

  /// No description provided for @loraIncluded.
  ///
  /// In en, this message translates to:
  /// **'Include in training'**
  String get loraIncluded;

  /// No description provided for @loraExport.
  ///
  /// In en, this message translates to:
  /// **'Export training zip'**
  String get loraExport;

  /// No description provided for @loraTrainHint.
  ///
  /// In en, this message translates to:
  /// **'Training uses the included images and edited captions. The finished LoRA is saved on this phone.'**
  String get loraTrainHint;

  /// No description provided for @loraEpochs.
  ///
  /// In en, this message translates to:
  /// **'Epochs'**
  String get loraEpochs;

  /// No description provided for @loraTrainingSteps.
  ///
  /// In en, this message translates to:
  /// **'About {steps} training steps'**
  String loraTrainingSteps(int steps);

  /// No description provided for @loraUseRecommendedEpochs.
  ///
  /// In en, this message translates to:
  /// **'Use recommended epochs'**
  String get loraUseRecommendedEpochs;

  /// No description provided for @loraDim.
  ///
  /// In en, this message translates to:
  /// **'Network dimension'**
  String get loraDim;

  /// No description provided for @loraLearningRate.
  ///
  /// In en, this message translates to:
  /// **'Learning rate'**
  String get loraLearningRate;

  /// No description provided for @loraResolution.
  ///
  /// In en, this message translates to:
  /// **'Resolution'**
  String get loraResolution;

  /// No description provided for @loraBase.
  ///
  /// In en, this message translates to:
  /// **'Look of the pictures'**
  String get loraBase;

  /// No description provided for @loraBaseRealistic.
  ///
  /// In en, this message translates to:
  /// **'Realistic photos'**
  String get loraBaseRealistic;

  /// No description provided for @loraBaseAnime.
  ///
  /// In en, this message translates to:
  /// **'Anime and drawings'**
  String get loraBaseAnime;

  /// No description provided for @loraModel.
  ///
  /// In en, this message translates to:
  /// **'Trained LoRA'**
  String get loraModel;

  /// No description provided for @loraCount.
  ///
  /// In en, this message translates to:
  /// **'Number of images'**
  String get loraCount;

  /// No description provided for @loraPrompt.
  ///
  /// In en, this message translates to:
  /// **'Prompt'**
  String get loraPrompt;

  /// No description provided for @loraFraming.
  ///
  /// In en, this message translates to:
  /// **'Framing'**
  String get loraFraming;

  /// No description provided for @loraPortrait.
  ///
  /// In en, this message translates to:
  /// **'Portrait'**
  String get loraPortrait;

  /// No description provided for @loraFullBody.
  ///
  /// In en, this message translates to:
  /// **'Full body (head to toe)'**
  String get loraFullBody;

  /// No description provided for @loraFullBodyPrompt.
  ///
  /// In en, this message translates to:
  /// **'Full-length photograph of {trigger} person, head and both feet visible, realistic proportions, natural pose and lighting'**
  String loraFullBodyPrompt(Object trigger);

  /// No description provided for @loraDefaultPrompt.
  ///
  /// In en, this message translates to:
  /// **'A natural studio portrait of {trigger} person, neutral expression, realistic skin texture, soft daylight, fully clothed, photorealistic'**
  String loraDefaultPrompt(Object trigger);

  /// No description provided for @loraReferenceMode.
  ///
  /// In en, this message translates to:
  /// **'Follow the reference'**
  String get loraReferenceMode;

  /// No description provided for @referenceComposition.
  ///
  /// In en, this message translates to:
  /// **'Pose & composition'**
  String get referenceComposition;

  /// No description provided for @referenceStyle.
  ///
  /// In en, this message translates to:
  /// **'Style & clothing'**
  String get referenceStyle;

  /// No description provided for @referenceBoth.
  ///
  /// In en, this message translates to:
  /// **'Both'**
  String get referenceBoth;

  /// No description provided for @loraIdentity.
  ///
  /// In en, this message translates to:
  /// **'Use generated portraits in Reface'**
  String get loraIdentity;

  /// No description provided for @loraBuildIdentity.
  ///
  /// In en, this message translates to:
  /// **'Build Reface identity'**
  String get loraBuildIdentity;

  /// No description provided for @loraIdentityHint.
  ///
  /// In en, this message translates to:
  /// **'Generated faces are added only when they match the person’s real face identity.'**
  String get loraIdentityHint;

  /// No description provided for @loraIdentityReady.
  ///
  /// In en, this message translates to:
  /// **'Reface identity saved'**
  String get loraIdentityReady;

  /// No description provided for @loraChooseDataset.
  ///
  /// In en, this message translates to:
  /// **'Choose a dataset'**
  String get loraChooseDataset;

  /// No description provided for @loraMinImages.
  ///
  /// In en, this message translates to:
  /// **'Include at least five images before training.'**
  String get loraMinImages;

  /// No description provided for @invalidForm.
  ///
  /// In en, this message translates to:
  /// **'Check the form values and try again.'**
  String get invalidForm;

  /// No description provided for @loraNoBase.
  ///
  /// In en, this message translates to:
  /// **'No compatible base checkpoint is available on this PC.'**
  String get loraNoBase;

  /// No description provided for @privateArtifact.
  ///
  /// In en, this message translates to:
  /// **'Private model or dataset'**
  String get privateArtifact;

  /// No description provided for @openDataset.
  ///
  /// In en, this message translates to:
  /// **'Open dataset editor'**
  String get openDataset;

  /// No description provided for @openLora.
  ///
  /// In en, this message translates to:
  /// **'Open Character LoRA'**
  String get openLora;

  /// No description provided for @trainingDetails.
  ///
  /// In en, this message translates to:
  /// **'Training progress'**
  String get trainingDetails;

  /// No description provided for @loss.
  ///
  /// In en, this message translates to:
  /// **'Loss'**
  String get loss;

  /// No description provided for @epoch.
  ///
  /// In en, this message translates to:
  /// **'Epoch'**
  String get epoch;

  /// No description provided for @totalSteps.
  ///
  /// In en, this message translates to:
  /// **'Steps'**
  String get totalSteps;

  /// No description provided for @saveToGallery.
  ///
  /// In en, this message translates to:
  /// **'Save to gallery'**
  String get saveToGallery;

  /// No description provided for @savedToGallery.
  ///
  /// In en, this message translates to:
  /// **'Saved to gallery'**
  String get savedToGallery;

  /// No description provided for @storageTitle.
  ///
  /// In en, this message translates to:
  /// **'Storage'**
  String get storageTitle;

  /// No description provided for @appLockTitle.
  ///
  /// In en, this message translates to:
  /// **'App lock'**
  String get appLockTitle;

  /// No description provided for @appLockHint.
  ///
  /// In en, this message translates to:
  /// **'Use your phone’s screen lock when opening Your Gallery.'**
  String get appLockHint;

  /// No description provided for @unlockApp.
  ///
  /// In en, this message translates to:
  /// **'Unlock Your Gallery'**
  String get unlockApp;

  /// No description provided for @unlockBody.
  ///
  /// In en, this message translates to:
  /// **'Confirm your phone screen lock to open your private library.'**
  String get unlockBody;

  /// No description provided for @unlockFailed.
  ///
  /// In en, this message translates to:
  /// **'Unlock was cancelled, or a phone screen lock is not set up.'**
  String get unlockFailed;

  /// No description provided for @storageHint.
  ///
  /// In en, this message translates to:
  /// **'Manage private outputs, datasets and trained models.'**
  String get storageHint;

  /// No description provided for @storageUsed.
  ///
  /// In en, this message translates to:
  /// **'Private files'**
  String get storageUsed;

  /// No description provided for @storageDeleteResults.
  ///
  /// In en, this message translates to:
  /// **'Delete private results'**
  String get storageDeleteResults;

  /// No description provided for @storageDeleteDatasets.
  ///
  /// In en, this message translates to:
  /// **'Delete datasets'**
  String get storageDeleteDatasets;

  /// No description provided for @storageDeleteLoras.
  ///
  /// In en, this message translates to:
  /// **'Delete trained LoRAs'**
  String get storageDeleteLoras;

  /// No description provided for @storageDeleteTemporary.
  ///
  /// In en, this message translates to:
  /// **'Clean temporary files'**
  String get storageDeleteTemporary;

  /// No description provided for @storageConfirm.
  ///
  /// In en, this message translates to:
  /// **'Delete the selected private files from this phone? Export a backup first if you want to keep them.'**
  String get storageConfirm;

  /// No description provided for @storageBusy.
  ///
  /// In en, this message translates to:
  /// **'Pause scans and active Studio jobs before cleaning storage.'**
  String get storageBusy;

  /// No description provided for @storageCleaned.
  ///
  /// In en, this message translates to:
  /// **'Storage updated'**
  String get storageCleaned;

  /// No description provided for @connectionTitle.
  ///
  /// In en, this message translates to:
  /// **'Connection help'**
  String get connectionTitle;

  /// No description provided for @connectionFix.
  ///
  /// In en, this message translates to:
  /// **'Fix connection'**
  String get connectionFix;

  /// No description provided for @connectionIntro.
  ///
  /// In en, this message translates to:
  /// **'Connect locally over a router, either device\'s hotspot, or USB. Internet access is not required. If the PC address changes, search again without forgetting your pairing.'**
  String get connectionIntro;

  /// No description provided for @connectionFind.
  ///
  /// In en, this message translates to:
  /// **'Find my PC on this network'**
  String get connectionFind;

  /// No description provided for @connectionTest.
  ///
  /// In en, this message translates to:
  /// **'Verify and save PC address'**
  String get connectionTest;

  /// No description provided for @connectionPairAtAddress.
  ///
  /// In en, this message translates to:
  /// **'Pair at this address'**
  String get connectionPairAtAddress;

  /// No description provided for @connectionRestored.
  ///
  /// In en, this message translates to:
  /// **'Connected to the same verified PC. Your pairing and library are preserved.'**
  String get connectionRestored;

  /// No description provided for @connectionNothingFound.
  ///
  /// In en, this message translates to:
  /// **'No PC answered local discovery. Check the current address in the PC dashboard and try it below. Discovery may be blocked even when direct connection works.'**
  String get connectionNothingFound;

  /// No description provided for @connectionVerifyFailed.
  ///
  /// In en, this message translates to:
  /// **'The discovered addresses could not be verified as your paired PC. Check that the server is running and use its current address.'**
  String get connectionVerifyFailed;

  /// No description provided for @connectionFailed.
  ///
  /// In en, this message translates to:
  /// **'Connection could not be completed. Check the server, local address and firewall settings below.'**
  String get connectionFailed;

  /// No description provided for @connectionInvalidAddress.
  ///
  /// In en, this message translates to:
  /// **'Enter a private-network PC address and a port from 1 to 65535.'**
  String get connectionInvalidAddress;

  /// No description provided for @connectionPhoneAddresses.
  ///
  /// In en, this message translates to:
  /// **'This phone\'s local addresses'**
  String get connectionPhoneAddresses;

  /// No description provided for @connectionNoLan.
  ///
  /// In en, this message translates to:
  /// **'No local Wi-Fi, hotspot or USB interface was found. Turn on the hotspot or connect to a local network. A cellular connection alone cannot reach the PC.'**
  String get connectionNoLan;

  /// No description provided for @connectionPhoneHotspotTitle.
  ///
  /// In en, this message translates to:
  /// **'Phone shares its hotspot'**
  String get connectionPhoneHotspotTitle;

  /// No description provided for @connectionPhoneHotspot.
  ///
  /// In en, this message translates to:
  /// **'Connect the PC to this phone\'s hotspot. On the PC open Mobile Devices and use the PC\'s Wi-Fi address shown there. Keep the hotspot enabled; some phones turn it off automatically. Mobile data can stay enabled.'**
  String get connectionPhoneHotspot;

  /// No description provided for @connectionPcHotspotTitle.
  ///
  /// In en, this message translates to:
  /// **'PC shares its hotspot'**
  String get connectionPcHotspotTitle;

  /// No description provided for @connectionPcHotspot.
  ///
  /// In en, this message translates to:
  /// **'Connect the phone to the PC hotspot. Use the hotspot adapter\'s PC address from Mobile Devices. It can differ from the PC\'s router or Ethernet address.'**
  String get connectionPcHotspot;

  /// No description provided for @connectionRouterTitle.
  ///
  /// In en, this message translates to:
  /// **'Router, guest Wi-Fi or VPN'**
  String get connectionRouterTitle;

  /// No description provided for @connectionRouter.
  ///
  /// In en, this message translates to:
  /// **'Use the same local network and allow the Python server through Windows Firewall. Guest isolation and some VPNs block device traffic; enable local-network access or use another local network. An Internet connection is not a connectivity test.'**
  String get connectionRouter;

  /// No description provided for @connectionUsbTitle.
  ///
  /// In en, this message translates to:
  /// **'USB fallback'**
  String get connectionUsbTitle;

  /// No description provided for @connectionUsb.
  ///
  /// In en, this message translates to:
  /// **'Connect a USB cable, enable and authorize USB debugging, then run the command below on the PC. Use 127.0.0.1 and the PC server\'s port here. This avoids Wi-Fi isolation and uses no mobile data.'**
  String get connectionUsb;

  /// No description provided for @connectionPinSafety.
  ///
  /// In en, this message translates to:
  /// **'Finding a device never changes the saved certificate or sends media to an unverified PC. If the PC certificate was replaced, confirm its new QR on the PC before pairing again.'**
  String get connectionPinSafety;

  /// No description provided for @backgroundTitle.
  ///
  /// In en, this message translates to:
  /// **'Background work'**
  String get backgroundTitle;

  /// No description provided for @backgroundIntro.
  ///
  /// In en, this message translates to:
  /// **'Allow notifications and unrestricted battery use so scans, uploads and result downloads can continue when you leave the app or lock the screen. An ongoing notification shows when work is active.'**
  String get backgroundIntro;

  /// No description provided for @backgroundSettingsHint.
  ///
  /// In en, this message translates to:
  /// **'Keep work going with the screen off'**
  String get backgroundSettingsHint;

  /// No description provided for @backgroundLater.
  ///
  /// In en, this message translates to:
  /// **'Continue for now'**
  String get backgroundLater;

  /// No description provided for @backgroundEnable.
  ///
  /// In en, this message translates to:
  /// **'Allow background work'**
  String get backgroundEnable;

  /// No description provided for @backgroundRefresh.
  ///
  /// In en, this message translates to:
  /// **'Refresh status'**
  String get backgroundRefresh;

  /// No description provided for @backgroundNotifications.
  ///
  /// In en, this message translates to:
  /// **'Progress notifications allowed'**
  String get backgroundNotifications;

  /// No description provided for @backgroundBattery.
  ///
  /// In en, this message translates to:
  /// **'Battery use unrestricted'**
  String get backgroundBattery;

  /// No description provided for @backgroundBatteryWarning.
  ///
  /// In en, this message translates to:
  /// **'Battery optimization is on. Allow unrestricted battery so scanning continues when your screen is locked.'**
  String get backgroundBatteryWarning;

  /// No description provided for @backgroundRunning.
  ///
  /// In en, this message translates to:
  /// **'Background service is running'**
  String get backgroundRunning;

  /// No description provided for @backgroundIdle.
  ///
  /// In en, this message translates to:
  /// **'Ready to start when there is active work'**
  String get backgroundIdle;

  /// No description provided for @backgroundOpenSettings.
  ///
  /// In en, this message translates to:
  /// **'Open Android app settings'**
  String get backgroundOpenSettings;

  /// No description provided for @backgroundAndroidOnly.
  ///
  /// In en, this message translates to:
  /// **'Background permissions are available on Android.'**
  String get backgroundAndroidOnly;

  /// No description provided for @backgroundServiceFailed.
  ///
  /// In en, this message translates to:
  /// **'Android could not start the background service. Keep the app open and check notifications and battery settings.'**
  String get backgroundServiceFailed;

  /// No description provided for @backgroundLimits.
  ///
  /// In en, this message translates to:
  /// **'A force stop, phone shutdown or Android background time limit can stop phone work. Open the app to resume its saved queue. Some phones also require allowing auto-start in the manufacturer\'s battery settings. The PC must stay on and connected to the phone.'**
  String get backgroundLimits;

  /// No description provided for @identitySaved.
  ///
  /// In en, this message translates to:
  /// **'Saved identity sets'**
  String get identitySaved;

  /// No description provided for @identitySave.
  ///
  /// In en, this message translates to:
  /// **'Save selected faces'**
  String get identitySave;

  /// No description provided for @identityName.
  ///
  /// In en, this message translates to:
  /// **'Identity set name'**
  String get identityName;

  /// No description provided for @identityDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete identity set'**
  String get identityDelete;

  /// No description provided for @identityDeleteBody.
  ///
  /// In en, this message translates to:
  /// **'Remove this saved selection? The person and source faces will be kept.'**
  String get identityDeleteBody;

  /// No description provided for @backupEncryption.
  ///
  /// In en, this message translates to:
  /// **'Encrypt backup'**
  String get backupEncryption;

  /// No description provided for @backupEncryptionHint.
  ///
  /// In en, this message translates to:
  /// **'Protect this backup with a password. You will need it to restore on any phone.'**
  String get backupEncryptionHint;

  /// No description provided for @backupPlaintextHint.
  ///
  /// In en, this message translates to:
  /// **'This backup will be readable without a password. Keep it in a private location.'**
  String get backupPlaintextHint;

  /// No description provided for @backupPasswordCreate.
  ///
  /// In en, this message translates to:
  /// **'Protect your backup'**
  String get backupPasswordCreate;

  /// No description provided for @backupPasswordEnter.
  ///
  /// In en, this message translates to:
  /// **'Unlock backup'**
  String get backupPasswordEnter;

  /// No description provided for @backupPasswordReminder.
  ///
  /// In en, this message translates to:
  /// **'Keep your password somewhere safe. A forgotten password cannot be recovered.'**
  String get backupPasswordReminder;

  /// No description provided for @backupPassword.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get backupPassword;

  /// No description provided for @backupPasswordConfirm.
  ///
  /// In en, this message translates to:
  /// **'Confirm password'**
  String get backupPasswordConfirm;

  /// No description provided for @backupPasswordVisibility.
  ///
  /// In en, this message translates to:
  /// **'Show or hide password'**
  String get backupPasswordVisibility;

  /// No description provided for @backupPasswordLength.
  ///
  /// In en, this message translates to:
  /// **'Use 12–1024 characters.'**
  String get backupPasswordLength;

  /// No description provided for @backupPasswordMismatch.
  ///
  /// In en, this message translates to:
  /// **'The passwords do not match.'**
  String get backupPasswordMismatch;

  /// No description provided for @backupUnlock.
  ///
  /// In en, this message translates to:
  /// **'Unlock'**
  String get backupUnlock;

  /// No description provided for @backupStageEncrypting.
  ///
  /// In en, this message translates to:
  /// **'Encrypting backup…'**
  String get backupStageEncrypting;

  /// No description provided for @backupStageDecrypting.
  ///
  /// In en, this message translates to:
  /// **'Unlocking backup…'**
  String get backupStageDecrypting;

  /// No description provided for @jobStage.
  ///
  /// In en, this message translates to:
  /// **'Stage'**
  String get jobStage;

  /// No description provided for @jobEpoch.
  ///
  /// In en, this message translates to:
  /// **'Epoch'**
  String get jobEpoch;

  /// No description provided for @jobTotalEpochs.
  ///
  /// In en, this message translates to:
  /// **'Total epochs'**
  String get jobTotalEpochs;

  /// No description provided for @jobStep.
  ///
  /// In en, this message translates to:
  /// **'Step'**
  String get jobStep;

  /// No description provided for @jobTotalSteps.
  ///
  /// In en, this message translates to:
  /// **'Total steps'**
  String get jobTotalSteps;

  /// No description provided for @jobLoss.
  ///
  /// In en, this message translates to:
  /// **'Loss'**
  String get jobLoss;

  /// No description provided for @jobSecondsPerStep.
  ///
  /// In en, this message translates to:
  /// **'Seconds per step'**
  String get jobSecondsPerStep;

  /// No description provided for @jobHistory.
  ///
  /// In en, this message translates to:
  /// **'Activity history'**
  String get jobHistory;

  /// No description provided for @jobTimeRemaining.
  ///
  /// In en, this message translates to:
  /// **'About {time} remaining'**
  String jobTimeRemaining(String time);

  /// No description provided for @jobHoursMinutes.
  ///
  /// In en, this message translates to:
  /// **'{hours} hr {minutes} min'**
  String jobHoursMinutes(int hours, int minutes);

  /// No description provided for @jobMinutes.
  ///
  /// In en, this message translates to:
  /// **'{minutes} min'**
  String jobMinutes(int minutes);

  /// No description provided for @restyleRefineUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Optional SDXL refinement is not installed on this PC. Basic Restyle can run without it.'**
  String get restyleRefineUnavailable;

  /// No description provided for @backupSaveCancelled.
  ///
  /// In en, this message translates to:
  /// **'Backup save cancelled.'**
  String get backupSaveCancelled;

  /// No description provided for @refaceReference.
  ///
  /// In en, this message translates to:
  /// **'Choose a photo of the person to replace'**
  String get refaceReference;

  /// No description provided for @refaceReferenceHint.
  ///
  /// In en, this message translates to:
  /// **'Select their face in a reference photo. Only matching people in the video will be replaced.'**
  String get refaceReferenceHint;

  /// No description provided for @refaceAllVideoFaces.
  ///
  /// In en, this message translates to:
  /// **'Replace all video faces instead'**
  String get refaceAllVideoFaces;

  /// No description provided for @refaceAllFaces.
  ///
  /// In en, this message translates to:
  /// **'Replace all faces'**
  String get refaceAllFaces;

  /// No description provided for @refaceTakes.
  ///
  /// In en, this message translates to:
  /// **'Takes {time} on your PC'**
  String refaceTakes(String time);

  /// No description provided for @refaceQualityProfile.
  ///
  /// In en, this message translates to:
  /// **'Quality or speed'**
  String get refaceQualityProfile;

  /// No description provided for @refaceFast.
  ///
  /// In en, this message translates to:
  /// **'Fast'**
  String get refaceFast;

  /// No description provided for @refaceFastSummary.
  ///
  /// In en, this message translates to:
  /// **'Quickest · skin a little soft'**
  String get refaceFastSummary;

  /// No description provided for @refaceFastDescription.
  ///
  /// In en, this message translates to:
  /// **'The face is swapped and blended in, but not sharpened afterwards, so it can look slightly softer than the rest of the picture. You get the result soonest. Good for long videos and for trying things out.'**
  String get refaceFastDescription;

  /// No description provided for @refaceBalanced.
  ///
  /// In en, this message translates to:
  /// **'Balanced'**
  String get refaceBalanced;

  /// No description provided for @refaceBalancedSummary.
  ///
  /// In en, this message translates to:
  /// **'Sharp and natural · recommended'**
  String get refaceBalancedSummary;

  /// No description provided for @refaceBalancedDescription.
  ///
  /// In en, this message translates to:
  /// **'Sharpens the swapped face to match the rest of the picture and blends its edges carefully around hair, glasses and hands. The best everyday choice: clearly sharper than Fast for a modest wait.'**
  String get refaceBalancedDescription;

  /// No description provided for @refaceDetail.
  ///
  /// In en, this message translates to:
  /// **'Most detail'**
  String get refaceDetail;

  /// No description provided for @refaceDetailSummary.
  ///
  /// In en, this message translates to:
  /// **'Sharpest on big faces · slowest'**
  String get refaceDetailSummary;

  /// No description provided for @refaceDetailDescription.
  ///
  /// In en, this message translates to:
  /// **'Sharpens at double the resolution. You only see the difference on large close-up faces (roughly a quarter of the picture or more); on smaller faces it looks like Balanced but takes much longer.'**
  String get refaceDetailDescription;

  /// No description provided for @refaceAutoSummary.
  ///
  /// In en, this message translates to:
  /// **'The PC picks what fits the quality you chose'**
  String get refaceAutoSummary;

  /// No description provided for @refaceAutoStartsWith.
  ///
  /// In en, this message translates to:
  /// **'Right now: {model}'**
  String refaceAutoStartsWith(String model);

  /// No description provided for @refaceAutoDescription.
  ///
  /// In en, this message translates to:
  /// **'Fast uses no sharpening, Balanced uses the natural sharpening and Most detail uses the extra-sharp one. If a model is missing on the PC, it uses the closest one that is installed.'**
  String get refaceAutoDescription;

  /// No description provided for @refaceOffSummary.
  ///
  /// In en, this message translates to:
  /// **'Fastest · face a little soft'**
  String get refaceOffSummary;

  /// No description provided for @refaceOffDescription.
  ///
  /// In en, this message translates to:
  /// **'The swapped face is blended in as it comes out, without a sharpening step. It finishes sooner, and the face can look slightly softer than the rest of the picture.'**
  String get refaceOffDescription;

  /// No description provided for @refaceGpen512Summary.
  ///
  /// In en, this message translates to:
  /// **'Sharp and natural · recommended'**
  String get refaceGpen512Summary;

  /// No description provided for @refaceGpen512Description.
  ///
  /// In en, this message translates to:
  /// **'Sharpens the face to match the picture and keeps the person recognisable. It was the sharpest and most faithful choice in our tests, for a small amount of extra time per face. (GPEN 512)'**
  String get refaceGpen512Description;

  /// No description provided for @refaceGpen1024Summary.
  ///
  /// In en, this message translates to:
  /// **'Extra sharp for big faces · slowest'**
  String get refaceGpen1024Summary;

  /// No description provided for @refaceGpen1024Description.
  ///
  /// In en, this message translates to:
  /// **'The same look at double the detail resolution. Only worth it for large close-up faces; for each face it takes about twice as long as the natural sharpening. (GPEN 1024)'**
  String get refaceGpen1024Description;

  /// No description provided for @refaceCodeformerSummary.
  ///
  /// In en, this message translates to:
  /// **'Rebuilds blurry faces · can change the look'**
  String get refaceCodeformerSummary;

  /// No description provided for @refaceCodeformerDescription.
  ///
  /// In en, this message translates to:
  /// **'Re-draws faces that are blurry or low quality. Because it rebuilds features it can make the person look less like themselves, so compare a preview first. A little slower than the natural sharpening. (CodeFormer, with a fidelity balance between rebuilt detail and the original)'**
  String get refaceCodeformerDescription;

  /// No description provided for @refaceGfpganSummary.
  ///
  /// In en, this message translates to:
  /// **'Smooth and clean · a little faster'**
  String get refaceGfpganSummary;

  /// No description provided for @refaceGfpganDescription.
  ///
  /// In en, this message translates to:
  /// **'Cleans and smooths the face and is quicker than the natural sharpening, with slightly less likeness in our tests. Try it when speed matters more than the last bit of resemblance. (GFPGAN 1.4)'**
  String get refaceGfpganDescription;

  /// No description provided for @refaceRestoreformerSummary.
  ///
  /// In en, this message translates to:
  /// **'Alternative finish · slower'**
  String get refaceRestoreformerSummary;

  /// No description provided for @refaceRestoreformerDescription.
  ///
  /// In en, this message translates to:
  /// **'Another way of sharpening. It takes longer than the natural sharpening; try it when the other finishes do not suit a particular face. (RestoreFormer++)'**
  String get refaceRestoreformerDescription;

  /// No description provided for @refaceOtherModelSummary.
  ///
  /// In en, this message translates to:
  /// **'Provided by your PC'**
  String get refaceOtherModelSummary;

  /// No description provided for @refaceOtherModelDescription.
  ///
  /// In en, this message translates to:
  /// **'This option is installed on the PC. Its speed and look are not known here, so render a short preview to see what it does.'**
  String get refaceOtherModelDescription;

  /// No description provided for @refaceRestorationIntro.
  ///
  /// In en, this message translates to:
  /// **'After the swap, the face can be sharpened so it matches the rest of the picture. Pick by the look and the waiting time; the model name in brackets is only for reference.'**
  String get refaceRestorationIntro;

  /// No description provided for @refaceSpeedNote.
  ///
  /// In en, this message translates to:
  /// **'Times are typical for your PC. Bigger photos, more faces or a busy PC take longer. A short preview shows the look before you commit to the full render.'**
  String get refaceSpeedNote;

  /// No description provided for @refacePhotosIdentity.
  ///
  /// In en, this message translates to:
  /// **'Source photos & videos'**
  String get refacePhotosIdentity;

  /// No description provided for @refaceTrainedIdentity.
  ///
  /// In en, this message translates to:
  /// **'Trained identity model'**
  String get refaceTrainedIdentity;

  /// No description provided for @refaceIdentityMethod.
  ///
  /// In en, this message translates to:
  /// **'Identity source'**
  String get refaceIdentityMethod;

  /// No description provided for @refaceUnifiedUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Unified Reface is unavailable. Update the PC server and check its face-swap model.'**
  String get refaceUnifiedUnavailable;

  /// No description provided for @refaceAllFacesHint.
  ///
  /// In en, this message translates to:
  /// **'Use the source identity for everyone in this photo or video, including people who appear later. No target face selection is needed.'**
  String get refaceAllFacesHint;

  /// No description provided for @refacePreview.
  ///
  /// In en, this message translates to:
  /// **'Render a preview'**
  String get refacePreview;

  /// No description provided for @refacePreviewHint.
  ///
  /// In en, this message translates to:
  /// **'Try these settings first. Video previews render up to 3 seconds; return here to adjust settings or start the full job.'**
  String get refacePreviewHint;

  /// No description provided for @refaceLegacyHint.
  ///
  /// In en, this message translates to:
  /// **'V2 processes every video frame and keeps the selected people matched by identity. It uses automatic OpenCV enhancement and occlusion protection.'**
  String get refaceLegacyHint;

  /// No description provided for @refaceDfmHint.
  ///
  /// In en, this message translates to:
  /// **'The trained model supplies face detail; restoration is not applied.'**
  String get refaceDfmHint;

  /// No description provided for @refaceIdentityBoost.
  ///
  /// In en, this message translates to:
  /// **'Likeness strength'**
  String get refaceIdentityBoost;

  /// No description provided for @refaceSwapped.
  ///
  /// In en, this message translates to:
  /// **'Successful face swaps'**
  String get refaceSwapped;

  /// No description provided for @refaceSkipped.
  ///
  /// In en, this message translates to:
  /// **'Skipped faces'**
  String get refaceSkipped;

  /// No description provided for @refaceFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed faces'**
  String get refaceFailed;

  /// No description provided for @chooseTargetMedia.
  ///
  /// In en, this message translates to:
  /// **'Choose photo or video'**
  String get chooseTargetMedia;

  /// No description provided for @refaceTrimHint.
  ///
  /// In en, this message translates to:
  /// **'Drag the two handles to choose your clip. The preview follows the handle you move.'**
  String get refaceTrimHint;

  /// No description provided for @refaceTrimStart.
  ///
  /// In en, this message translates to:
  /// **'Start'**
  String get refaceTrimStart;

  /// No description provided for @refaceTrimEnd.
  ///
  /// In en, this message translates to:
  /// **'End'**
  String get refaceTrimEnd;

  /// No description provided for @refaceTrimDuration.
  ///
  /// In en, this message translates to:
  /// **'Selected clip'**
  String get refaceTrimDuration;

  /// No description provided for @refaceTrimEarlier.
  ///
  /// In en, this message translates to:
  /// **'Move one second earlier'**
  String get refaceTrimEarlier;

  /// No description provided for @refaceTrimLater.
  ///
  /// In en, this message translates to:
  /// **'Move one second later'**
  String get refaceTrimLater;

  /// No description provided for @refaceTrimLoading.
  ///
  /// In en, this message translates to:
  /// **'Wait for the video preview to load, then choose your clip.'**
  String get refaceTrimLoading;

  /// No description provided for @refaceGallerySource.
  ///
  /// In en, this message translates to:
  /// **'Gallery'**
  String get refaceGallerySource;

  /// No description provided for @refaceGallerySourceHint.
  ///
  /// In en, this message translates to:
  /// **'Choose a gallery app on this device'**
  String get refaceGallerySourceHint;

  /// No description provided for @refaceFilesSource.
  ///
  /// In en, this message translates to:
  /// **'Files'**
  String get refaceFilesSource;

  /// No description provided for @refaceFilesSourceHint.
  ///
  /// In en, this message translates to:
  /// **'Browse device folders and downloads'**
  String get refaceFilesSourceHint;

  /// No description provided for @refaceTargetPeopleHint.
  ///
  /// In en, this message translates to:
  /// **'Choose the people in this clip whose faces you want to replace. Faces are found in sampled frames; adjust the clip and scan again if someone is missing.'**
  String get refaceTargetPeopleHint;

  /// No description provided for @refaceFindingFaces.
  ///
  /// In en, this message translates to:
  /// **'Finding faces in the selected clip…'**
  String get refaceFindingFaces;

  /// No description provided for @refaceDetectVideoFaces.
  ///
  /// In en, this message translates to:
  /// **'Find faces in this clip again'**
  String get refaceDetectVideoFaces;

  /// No description provided for @refaceAddSourceMedia.
  ///
  /// In en, this message translates to:
  /// **'Add source photos or videos'**
  String get refaceAddSourceMedia;

  /// No description provided for @refaceSourceMediaHint.
  ///
  /// In en, this message translates to:
  /// **'Choose photos and videos of the person whose face you want to use. If several people are found, select one person below. You can add more files.'**
  String get refaceSourceMediaHint;

  /// No description provided for @refaceSourceMedia.
  ///
  /// In en, this message translates to:
  /// **'Selected source media'**
  String get refaceSourceMedia;

  /// No description provided for @refaceClearSourceMedia.
  ///
  /// In en, this message translates to:
  /// **'Clear selected source media'**
  String get refaceClearSourceMedia;

  /// No description provided for @refaceSourceMediaCount.
  ///
  /// In en, this message translates to:
  /// **'{count} source files analysed'**
  String refaceSourceMediaCount(int count);

  /// No description provided for @refaceReadingVideo.
  ///
  /// In en, this message translates to:
  /// **'Reading video frames…'**
  String get refaceReadingVideo;

  /// No description provided for @refaceDetectShownFrame.
  ///
  /// In en, this message translates to:
  /// **'Find faces in the frame shown'**
  String get refaceDetectShownFrame;

  /// No description provided for @refaceFaceAppearances.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 appearance} other{{count} appearances}}'**
  String refaceFaceAppearances(int count);

  /// No description provided for @refaceVideoReadTimeout.
  ///
  /// In en, this message translates to:
  /// **'Reading this video took too long. Try a shorter clip or choose the video again.'**
  String get refaceVideoReadTimeout;

  /// No description provided for @refaceVideoPeopleFound.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 person found in this clip} other{{count} people found in this clip}}'**
  String refaceVideoPeopleFound(int count);

  /// No description provided for @homeIntro.
  ///
  /// In en, this message translates to:
  /// **'A little more organized.'**
  String get homeIntro;

  /// No description provided for @homeIntroHint.
  ///
  /// In en, this message translates to:
  /// **'Find your people. Make something new.'**
  String get homeIntroHint;

  /// No description provided for @homeOrganize.
  ///
  /// In en, this message translates to:
  /// **'Your library'**
  String get homeOrganize;

  /// No description provided for @homeCreate.
  ///
  /// In en, this message translates to:
  /// **'Make something yours'**
  String get homeCreate;

  /// No description provided for @homeActivity.
  ///
  /// In en, this message translates to:
  /// **'Pick up where you left off'**
  String get homeActivity;

  /// No description provided for @studioIntro.
  ///
  /// In en, this message translates to:
  /// **'What would you like to create?'**
  String get studioIntro;

  /// No description provided for @studioTools.
  ///
  /// In en, this message translates to:
  /// **'Choose a tool'**
  String get studioTools;

  /// No description provided for @studioSaved.
  ///
  /// In en, this message translates to:
  /// **'Your creations'**
  String get studioSaved;

  /// No description provided for @studioRefaceAction.
  ///
  /// In en, this message translates to:
  /// **'Replace a face'**
  String get studioRefaceAction;

  /// No description provided for @studioRestyleAction.
  ///
  /// In en, this message translates to:
  /// **'Try a new look'**
  String get studioRestyleAction;

  /// No description provided for @studioLoraAction.
  ///
  /// In en, this message translates to:
  /// **'Create a character'**
  String get studioLoraAction;

  /// No description provided for @studioRefaceDescription.
  ///
  /// In en, this message translates to:
  /// **'Choose a photo or clip, then the person to replace.'**
  String get studioRefaceDescription;

  /// No description provided for @studioRestyleDescription.
  ///
  /// In en, this message translates to:
  /// **'Describe a new look for a photo.'**
  String get studioRestyleDescription;

  /// No description provided for @studioLoraDescription.
  ///
  /// In en, this message translates to:
  /// **'Build a character from photos, train it, then create.'**
  String get studioLoraDescription;

  /// No description provided for @clearFilters.
  ///
  /// In en, this message translates to:
  /// **'Clear filters'**
  String get clearFilters;

  /// No description provided for @peopleNoMatches.
  ///
  /// In en, this message translates to:
  /// **'No people match your search'**
  String get peopleNoMatches;

  /// No description provided for @clearSearch.
  ///
  /// In en, this message translates to:
  /// **'Clear search'**
  String get clearSearch;

  /// No description provided for @jobsInProgress.
  ///
  /// In en, this message translates to:
  /// **'In progress'**
  String get jobsInProgress;

  /// No description provided for @workflowProgress.
  ///
  /// In en, this message translates to:
  /// **'Step {current} of {total}'**
  String workflowProgress(int current, int total);

  /// No description provided for @settingsLibrarySection.
  ///
  /// In en, this message translates to:
  /// **'Library & scanning'**
  String get settingsLibrarySection;

  /// No description provided for @settingsPrivacySection.
  ///
  /// In en, this message translates to:
  /// **'Privacy & storage'**
  String get settingsPrivacySection;

  /// No description provided for @settingsDeviceSection.
  ///
  /// In en, this message translates to:
  /// **'PC & background activity'**
  String get settingsDeviceSection;

  /// No description provided for @resultsNoMatches.
  ///
  /// In en, this message translates to:
  /// **'No results match these filters'**
  String get resultsNoMatches;

  /// No description provided for @storageSavedTitle.
  ///
  /// In en, this message translates to:
  /// **'Saved on your phone'**
  String get storageSavedTitle;

  /// No description provided for @storageCategories.
  ///
  /// In en, this message translates to:
  /// **'Storage by category'**
  String get storageCategories;

  /// No description provided for @storageManage.
  ///
  /// In en, this message translates to:
  /// **'Manage saved files'**
  String get storageManage;

  /// No description provided for @storageModels.
  ///
  /// In en, this message translates to:
  /// **'Character models'**
  String get storageModels;

  /// No description provided for @storageOther.
  ///
  /// In en, this message translates to:
  /// **'Other files'**
  String get storageOther;

  /// No description provided for @storageTemporary.
  ///
  /// In en, this message translates to:
  /// **'Temporary files'**
  String get storageTemporary;

  /// No description provided for @storageOriginalsHint.
  ///
  /// In en, this message translates to:
  /// **'Your original photos and videos stay in the device gallery.'**
  String get storageOriginalsHint;

  /// No description provided for @storageDatabase.
  ///
  /// In en, this message translates to:
  /// **'Library database'**
  String get storageDatabase;

  /// No description provided for @storageCache.
  ///
  /// In en, this message translates to:
  /// **'Cache and scratch files'**
  String get storageCache;

  /// No description provided for @storageLeftoversTitle.
  ///
  /// In en, this message translates to:
  /// **'Leftover files'**
  String get storageLeftoversTitle;

  /// No description provided for @storageLeftoversNone.
  ///
  /// In en, this message translates to:
  /// **'No leftover files found. Everything on this phone belongs to your library.'**
  String get storageLeftoversNone;

  /// No description provided for @storageLeftoversFound.
  ///
  /// In en, this message translates to:
  /// **'{size} of files no longer belong to anything in your library (old crops, finished downloads, scratch copies of videos).'**
  String storageLeftoversFound(String size);

  /// No description provided for @storageCleanLeftovers.
  ///
  /// In en, this message translates to:
  /// **'Clean up leftovers'**
  String get storageCleanLeftovers;

  /// No description provided for @storageLeftoversConfirm.
  ///
  /// In en, this message translates to:
  /// **'Delete only files that nothing in your library uses, plus old cache and scratch files? Your people, photos, results, datasets and trained models are not touched.'**
  String get storageLeftoversConfirm;

  /// No description provided for @storageLeftoversDone.
  ///
  /// In en, this message translates to:
  /// **'Freed {size}'**
  String storageLeftoversDone(String size);

  /// No description provided for @reviewIntro.
  ///
  /// In en, this message translates to:
  /// **'Open a photo to inspect the highlighted face or body, then decide who it belongs to.'**
  String get reviewIntro;

  /// No description provided for @compactVideosBanner.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 video still keeps a face for every frame.} other{{count} videos still keep a face for every frame.}} Combine each appearance into one review item and free the space of the repeated crops.'**
  String compactVideosBanner(int count);

  /// No description provided for @compactVideosAction.
  ///
  /// In en, this message translates to:
  /// **'Combine frames'**
  String get compactVideosAction;

  /// No description provided for @compactVideosRunning.
  ///
  /// In en, this message translates to:
  /// **'Combining video {done} of {total}…'**
  String compactVideosRunning(int done, int total);

  /// No description provided for @compactVideosDone.
  ///
  /// In en, this message translates to:
  /// **'Combined {videos} videos: {faces} repeated faces and {bodies} repeated bodies removed. Every frame is still recorded.'**
  String compactVideosDone(int videos, int faces, int bodies);

  /// No description provided for @permissionsHeadline.
  ///
  /// In en, this message translates to:
  /// **'Make it work for you'**
  String get permissionsHeadline;

  /// No description provided for @manualHeadline.
  ///
  /// In en, this message translates to:
  /// **'Connect by address'**
  String get manualHeadline;

  /// No description provided for @connectionHeadline.
  ///
  /// In en, this message translates to:
  /// **'Find your PC'**
  String get connectionHeadline;

  /// No description provided for @backgroundHeadline.
  ///
  /// In en, this message translates to:
  /// **'Keep your work moving'**
  String get backgroundHeadline;

  /// No description provided for @backupHeadline.
  ///
  /// In en, this message translates to:
  /// **'Keep your library safe'**
  String get backupHeadline;

  /// No description provided for @mergeHeadline.
  ///
  /// In en, this message translates to:
  /// **'The same person?'**
  String get mergeHeadline;

  /// No description provided for @mergeIntro.
  ///
  /// In en, this message translates to:
  /// **'Compare the faces, then choose which profile to keep.'**
  String get mergeIntro;

  /// No description provided for @datasetEditorIntro.
  ///
  /// In en, this message translates to:
  /// **'Choose the photos to train with'**
  String get datasetEditorIntro;

  /// No description provided for @datasetEditorHint.
  ///
  /// In en, this message translates to:
  /// **'Keep clear, varied views of the same person. Include at least 5 photos to start training.'**
  String get datasetEditorHint;

  /// No description provided for @loraTrainHeadline.
  ///
  /// In en, this message translates to:
  /// **'Train your character'**
  String get loraTrainHeadline;

  /// No description provided for @loraGenerateHeadline.
  ///
  /// In en, this message translates to:
  /// **'Create with your character'**
  String get loraGenerateHeadline;

  /// No description provided for @analyzeHeadline.
  ///
  /// In en, this message translates to:
  /// **'Who is in this photo?'**
  String get analyzeHeadline;

  /// No description provided for @loadFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'Could not load this screen'**
  String get loadFailedTitle;

  /// No description provided for @loadFailedBody.
  ///
  /// In en, this message translates to:
  /// **'Your saved data has not changed. Try loading this screen again.'**
  String get loadFailedBody;

  /// No description provided for @mediaPeopleHint.
  ///
  /// In en, this message translates to:
  /// **'Tap a face to see or change who it belongs to.'**
  String get mediaPeopleHint;

  /// No description provided for @jobProgressTitle.
  ///
  /// In en, this message translates to:
  /// **'Progress'**
  String get jobProgressTitle;

  /// No description provided for @jobDetailsAdvanced.
  ///
  /// In en, this message translates to:
  /// **'Processing details'**
  String get jobDetailsAdvanced;

  /// No description provided for @resultsBrowseHint.
  ///
  /// In en, this message translates to:
  /// **'Your creations, saved on this phone.'**
  String get resultsBrowseHint;

  /// No description provided for @selectFaces.
  ///
  /// In en, this message translates to:
  /// **'Select faces'**
  String get selectFaces;

  /// No description provided for @storageRemoveSaved.
  ///
  /// In en, this message translates to:
  /// **'Remove saved files'**
  String get storageRemoveSaved;

  /// No description provided for @resourcesTitle.
  ///
  /// In en, this message translates to:
  /// **'PC resources'**
  String get resourcesTitle;

  /// No description provided for @resourcesSubtitle.
  ///
  /// In en, this message translates to:
  /// **'RAM, GPU memory and storage on the PC doing your AI work.'**
  String get resourcesSubtitle;

  /// No description provided for @resourcesUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Could not read PC resources. Connect to the PC and make sure its server supports resource monitoring.'**
  String get resourcesUnavailable;

  /// No description provided for @resourcesUnknown.
  ///
  /// In en, this message translates to:
  /// **'Unavailable'**
  String get resourcesUnknown;

  /// No description provided for @resourcesAppRam.
  ///
  /// In en, this message translates to:
  /// **'Application RAM (all PC workers)'**
  String get resourcesAppRam;

  /// No description provided for @resourcesRamAvailable.
  ///
  /// In en, this message translates to:
  /// **'System RAM available'**
  String get resourcesRamAvailable;

  /// No description provided for @resourcesSystemRam.
  ///
  /// In en, this message translates to:
  /// **'System RAM usage'**
  String get resourcesSystemRam;

  /// No description provided for @resourcesGpuTotal.
  ///
  /// In en, this message translates to:
  /// **'Whole GPU VRAM used'**
  String get resourcesGpuTotal;

  /// No description provided for @resourcesAppVram.
  ///
  /// In en, this message translates to:
  /// **'Application compute VRAM'**
  String get resourcesAppVram;

  /// No description provided for @resourcesDiskAvailable.
  ///
  /// In en, this message translates to:
  /// **'PC workspace disk available'**
  String get resourcesDiskAvailable;

  /// No description provided for @resourcesScratch.
  ///
  /// In en, this message translates to:
  /// **'Server temporary files'**
  String get resourcesScratch;

  /// No description provided for @resourcesStoragePartial.
  ///
  /// In en, this message translates to:
  /// **'Folder size is still counting or partially unavailable.'**
  String get resourcesStoragePartial;

  /// No description provided for @resourcesProcessPartial.
  ///
  /// In en, this message translates to:
  /// **'Some application processes could not be measured.'**
  String get resourcesProcessPartial;

  /// No description provided for @resourcesWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for PC resources'**
  String get resourcesWaiting;

  /// No description provided for @resourcesScopeHint.
  ///
  /// In en, this message translates to:
  /// **'These readings describe the PC, not this phone. Shared RAM pages may be counted more than once. Whole GPU usage includes other apps; application VRAM may be unavailable with the PC driver. Updates every 5 seconds while this panel is visible.'**
  String get resourcesScopeHint;

  /// No description provided for @resourcesLimitsHint.
  ///
  /// In en, this message translates to:
  /// **'Set optional admission thresholds in PC Settings → PC resources & protection. They delay new compute work; they are not hard memory caps for running tasks.'**
  String get resourcesLimitsHint;

  /// No description provided for @resourcesUpdated.
  ///
  /// In en, this message translates to:
  /// **'Last sample'**
  String get resourcesUpdated;

  /// No description provided for @charactersTitle.
  ///
  /// In en, this message translates to:
  /// **'Cartoon & anime characters'**
  String get charactersTitle;

  /// No description provided for @charactersScan.
  ///
  /// In en, this message translates to:
  /// **'Scan illustrated characters'**
  String get charactersScan;

  /// No description provided for @charactersScanHint.
  ///
  /// In en, this message translates to:
  /// **'Mark anime or cartoon albums on Scan sources. Only those albums are scanned for characters; a clear real face there still goes to People.'**
  String get charactersScanHint;

  /// No description provided for @charactersAlbumToggle.
  ///
  /// In en, this message translates to:
  /// **'Anime / cartoon album'**
  String get charactersAlbumToggle;

  /// No description provided for @charactersAlbumsCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No anime or cartoon albums marked} =1{1 anime or cartoon album} other{{count} anime or cartoon albums}}'**
  String charactersAlbumsCount(int count);

  /// No description provided for @charactersEmpty.
  ///
  /// In en, this message translates to:
  /// **'No characters yet'**
  String get charactersEmpty;

  /// No description provided for @charactersEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Choose cartoon or anime albums in Scan sources and enable illustrated character scanning. Detection runs on the PC; your character library and appearance matching stay on this phone.'**
  String get charactersEmptyHint;

  /// No description provided for @charactersAccuracyHint.
  ///
  /// In en, this message translates to:
  /// **'Grouped by visual appearance. Different outfits, hidden bodies or similar designs can need correction. Open a group to name it or separate a mistaken match.'**
  String get charactersAccuracyHint;

  /// No description provided for @characterSeparate.
  ///
  /// In en, this message translates to:
  /// **'Separate this character'**
  String get characterSeparate;

  /// No description provided for @characterName.
  ///
  /// In en, this message translates to:
  /// **'Character name'**
  String get characterName;

  /// No description provided for @characterOpenSource.
  ///
  /// In en, this message translates to:
  /// **'Open source'**
  String get characterOpenSource;

  /// No description provided for @charactersTestPhoto.
  ///
  /// In en, this message translates to:
  /// **'Test a character photo'**
  String get charactersTestPhoto;

  /// No description provided for @charactersTestHint.
  ///
  /// In en, this message translates to:
  /// **'Test one illustration on the PC without saving it to your library. Bodies, hair, clothing and visual details are analysed; no human face is needed.'**
  String get charactersTestHint;

  /// No description provided for @characterFallback.
  ///
  /// In en, this message translates to:
  /// **'Character {id}'**
  String characterFallback(int id);

  /// No description provided for @characterSamples.
  ///
  /// In en, this message translates to:
  /// **'{count} appearances'**
  String characterSamples(int count);

  /// No description provided for @charactersFound.
  ///
  /// In en, this message translates to:
  /// **'{count} character appearances found'**
  String charactersFound(int count);

  /// No description provided for @repairMixedCharacters.
  ///
  /// In en, this message translates to:
  /// **'Repair mixed characters'**
  String get repairMixedCharacters;

  /// No description provided for @identityRescanTitle.
  ///
  /// In en, this message translates to:
  /// **'Re-scan and repair'**
  String get identityRescanTitle;

  /// No description provided for @identityRescanHint.
  ///
  /// In en, this message translates to:
  /// **'Recheck this identity\'s photos and videos on the PC, correct People / Characters classification and separate clearly different faces. The current cover and confirmed faces guide the grouping. Manual corrections and original files are kept. Uncertain matches appear in Review.'**
  String get identityRescanHint;

  /// No description provided for @identityRescanStart.
  ///
  /// In en, this message translates to:
  /// **'Add to re-scan queue'**
  String get identityRescanStart;

  /// No description provided for @identityRescanQueued.
  ///
  /// In en, this message translates to:
  /// **'Added to the re-scan queue. You can keep browsing and add more identities.'**
  String get identityRescanQueued;

  /// No description provided for @identityRescanWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting re-scans: {count}'**
  String identityRescanWaiting(int count);

  /// No description provided for @identityRescanQueueHint.
  ///
  /// In en, this message translates to:
  /// **'Identities are repaired one at a time after the current scan. You can keep adding more.'**
  String get identityRescanQueueHint;

  /// No description provided for @mergeRepeatedAppearancesHint.
  ///
  /// In en, this message translates to:
  /// **'These identities appear in the same photo or video frame. Collages, reflections and repeated boxes can show the same person more than once. You can still confirm this merge; all detections are kept.'**
  String get mergeRepeatedAppearancesHint;

  /// No description provided for @quickReviewTitle.
  ///
  /// In en, this message translates to:
  /// **'Quick review'**
  String get quickReviewTitle;

  /// No description provided for @quickReviewProgress.
  ///
  /// In en, this message translates to:
  /// **'{current} of {total}'**
  String quickReviewProgress(int current, int total);

  /// No description provided for @quickSeeAll.
  ///
  /// In en, this message translates to:
  /// **'See all'**
  String get quickSeeAll;

  /// No description provided for @quickYes.
  ///
  /// In en, this message translates to:
  /// **'Yes'**
  String get quickYes;

  /// No description provided for @quickNo.
  ///
  /// In en, this message translates to:
  /// **'No'**
  String get quickNo;

  /// No description provided for @quickNotSure.
  ///
  /// In en, this message translates to:
  /// **'Not sure'**
  String get quickNotSure;

  /// No description provided for @quickSwipeHint.
  ///
  /// In en, this message translates to:
  /// **'Swipe right for Yes, left for No'**
  String get quickSwipeHint;

  /// No description provided for @quickSamePerson.
  ///
  /// In en, this message translates to:
  /// **'Same person?'**
  String get quickSamePerson;

  /// No description provided for @quickWhoIsThis.
  ///
  /// In en, this message translates to:
  /// **'Who is this?'**
  String get quickWhoIsThis;

  /// No description provided for @quickWhoHint.
  ///
  /// In en, this message translates to:
  /// **'Type a new name or pick someone'**
  String get quickWhoHint;

  /// No description provided for @quickNewPersonHelper.
  ///
  /// In en, this message translates to:
  /// **'Saves a new person'**
  String get quickNewPersonHelper;

  /// No description provided for @quickAddToHelper.
  ///
  /// In en, this message translates to:
  /// **'Adds these faces to {name}'**
  String quickAddToHelper(String name);

  /// No description provided for @quickGroupFaces.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 photo of this face} other{{count} photos of this face}}'**
  String quickGroupFaces(int count);

  /// No description provided for @quickByClothes.
  ///
  /// In en, this message translates to:
  /// **'Recognised by clothes'**
  String get quickByClothes;

  /// No description provided for @quickByWeakFace.
  ///
  /// In en, this message translates to:
  /// **'Recognised by a small or blurry face'**
  String get quickByWeakFace;

  /// No description provided for @quickByBodyReid.
  ///
  /// In en, this message translates to:
  /// **'Body resembles this person in another file'**
  String get quickByBodyReid;

  /// No description provided for @findSimilarBodies.
  ///
  /// In en, this message translates to:
  /// **'Find similar bodies'**
  String get findSimilarBodies;

  /// No description provided for @assignBothBodies.
  ///
  /// In en, this message translates to:
  /// **'Assign both to one person'**
  String get assignBothBodies;

  /// No description provided for @bodyPairConflict.
  ///
  /// In en, this message translates to:
  /// **'These bodies have a conflicting identity or are no longer available. Check their assignments.'**
  String get bodyPairConflict;

  /// No description provided for @aiGeneratedLabel.
  ///
  /// In en, this message translates to:
  /// **'AI-generated'**
  String get aiGeneratedLabel;

  /// No description provided for @aiGeneratedMark.
  ///
  /// In en, this message translates to:
  /// **'Mark as AI-generated'**
  String get aiGeneratedMark;

  /// No description provided for @aiGeneratedUnmark.
  ///
  /// In en, this message translates to:
  /// **'Remove AI-generated label'**
  String get aiGeneratedUnmark;

  /// No description provided for @aiGeneratedMarkHelp.
  ///
  /// In en, this message translates to:
  /// **'This file stays in the gallery and its current People or Characters albums. Existing detections from it are cleared, and future scans skip it.'**
  String get aiGeneratedMarkHelp;

  /// No description provided for @aiGeneratedExcluded.
  ///
  /// In en, this message translates to:
  /// **'Marked as AI-generated and excluded from analysis.'**
  String get aiGeneratedExcluded;

  /// No description provided for @aiGeneratedQueued.
  ///
  /// In en, this message translates to:
  /// **'Label removed. The file is queued for the next scan.'**
  String get aiGeneratedQueued;

  /// No description provided for @aiGeneratedAlbums.
  ///
  /// In en, this message translates to:
  /// **'Add to a person or character album'**
  String get aiGeneratedAlbums;

  /// No description provided for @bodyComparisonHint.
  ///
  /// In en, this message translates to:
  /// **'Compare whole-person appearance across files. Similar clothing can also produce a close match.'**
  String get bodyComparisonHint;

  /// No description provided for @quickByEventOutfit.
  ///
  /// In en, this message translates to:
  /// **'Same outfit, same day'**
  String get quickByEventOutfit;

  /// No description provided for @quickSnoozed.
  ///
  /// In en, this message translates to:
  /// **'Saved for later. It comes back when new photos give more evidence.'**
  String get quickSnoozed;

  /// No description provided for @quickAutoSort.
  ///
  /// In en, this message translates to:
  /// **'Auto-sort'**
  String get quickAutoSort;

  /// No description provided for @quickLater.
  ///
  /// In en, this message translates to:
  /// **'Later'**
  String get quickLater;

  /// No description provided for @quickMoveTo.
  ///
  /// In en, this message translates to:
  /// **'Move {count} to {name}'**
  String quickMoveTo(String name, int count);

  /// No description provided for @quickMovedTo.
  ///
  /// In en, this message translates to:
  /// **'Moved {count} to {name}'**
  String quickMovedTo(String name, int count);

  /// No description provided for @quickSuggestionChanged.
  ///
  /// In en, this message translates to:
  /// **'The suggestion changed. Check the updated card.'**
  String get quickSuggestionChanged;

  /// No description provided for @quickNoConfidentMatches.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{One face is still unsorted.} other{{count} faces are still unsorted.}} Try auto-sort or open Unsorted to place them yourself.'**
  String quickNoConfidentMatches(int count);

  /// No description provided for @quickCheckPerson.
  ///
  /// In en, this message translates to:
  /// **'Are you sure these are {name}?'**
  String quickCheckPerson(String name);

  /// No description provided for @quickCheckPersonCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{One face looks different from their other photos} other{{count} faces look different from their other photos}}'**
  String quickCheckPersonCount(int count);

  /// No description provided for @quickKeepSelection.
  ///
  /// In en, this message translates to:
  /// **'Remove {removed}, keep {kept}'**
  String quickKeepSelection(int removed, int kept);

  /// No description provided for @quickKeepWith.
  ///
  /// In en, this message translates to:
  /// **'Keep with {name}'**
  String quickKeepWith(String name);

  /// No description provided for @quickAddTo.
  ///
  /// In en, this message translates to:
  /// **'Add to {name}'**
  String quickAddTo(String name);

  /// No description provided for @quickUnassign.
  ///
  /// In en, this message translates to:
  /// **'Send to Unsorted'**
  String get quickUnassign;

  /// No description provided for @quickOptionalName.
  ///
  /// In en, this message translates to:
  /// **'Optional · type a name or choose someone'**
  String get quickOptionalName;

  /// No description provided for @quickChooseName.
  ///
  /// In en, this message translates to:
  /// **'Choose the matching person from the list'**
  String get quickChooseName;

  /// No description provided for @quickAllDone.
  ///
  /// In en, this message translates to:
  /// **'All caught up'**
  String get quickAllDone;

  /// No description provided for @quickAllDoneBody.
  ///
  /// In en, this message translates to:
  /// **'New questions appear after the next scan or Sort now.'**
  String get quickAllDoneBody;

  /// No description provided for @quickAllDoneSnoozed.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 answer you weren\'t sure about is waiting until there is more evidence. See all to decide now.} other{{count} answers you weren\'t sure about are waiting until there is more evidence. See all to decide now.}}'**
  String quickAllDoneSnoozed(int count);

  /// No description provided for @likelihoodVeryLikely.
  ///
  /// In en, this message translates to:
  /// **'Very likely'**
  String get likelihoodVeryLikely;

  /// No description provided for @likelihoodLikely.
  ///
  /// In en, this message translates to:
  /// **'Likely'**
  String get likelihoodLikely;

  /// No description provided for @likelihoodMaybe.
  ///
  /// In en, this message translates to:
  /// **'Maybe'**
  String get likelihoodMaybe;

  /// No description provided for @reviewAdvancedTitle.
  ///
  /// In en, this message translates to:
  /// **'Advanced review details'**
  String get reviewAdvancedTitle;

  /// No description provided for @reviewAdvancedBody.
  ///
  /// In en, this message translates to:
  /// **'Show percentages and how bodies were linked, and open Review on all four lists instead of one question at a time'**
  String get reviewAdvancedBody;

  /// No description provided for @peopleReviewBanner.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Help improve your groups · 1 question} other{Help improve your groups · {count} questions}}'**
  String peopleReviewBanner(int count);

  /// No description provided for @peopleReviewBannerBody.
  ///
  /// In en, this message translates to:
  /// **'Quick yes / no answers, one photo at a time'**
  String get peopleReviewBannerBody;

  /// No description provided for @albumReviewBanner.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Review 1 photo} other{Review {count} photos}}'**
  String albumReviewBanner(int count);

  /// No description provided for @albumReviewBannerBody.
  ///
  /// In en, this message translates to:
  /// **'Photos that may also be {name}'**
  String albumReviewBannerBody(String name);

  /// No description provided for @albumReviewTitle.
  ///
  /// In en, this message translates to:
  /// **'Is this {name}?'**
  String albumReviewTitle(String name);

  /// No description provided for @albumReviewHelp.
  ///
  /// In en, this message translates to:
  /// **'Select photos to add to {name} or mark as someone else. Tap the magnifier to check the original.'**
  String albumReviewHelp(String name);

  /// No description provided for @albumReviewAdd.
  ///
  /// In en, this message translates to:
  /// **'Add selected'**
  String get albumReviewAdd;

  /// No description provided for @albumReviewReject.
  ///
  /// In en, this message translates to:
  /// **'Mark selected as someone else'**
  String get albumReviewReject;

  /// No description provided for @albumReviewSaved.
  ///
  /// In en, this message translates to:
  /// **'{add} added · {remove} marked as someone else'**
  String albumReviewSaved(int add, int remove);

  /// No description provided for @viewerUnknownPerson.
  ///
  /// In en, this message translates to:
  /// **'Unknown'**
  String get viewerUnknownPerson;

  /// No description provided for @viewerReassign.
  ///
  /// In en, this message translates to:
  /// **'Change who this is'**
  String get viewerReassign;

  /// No description provided for @exportTrainingTitle.
  ///
  /// In en, this message translates to:
  /// **'Export for training'**
  String get exportTrainingTitle;

  /// No description provided for @exportTrainingHelp.
  ///
  /// In en, this message translates to:
  /// **'Cuts full-resolution pictures of {name} from your original photos and videos (not the small previews) and zips them with a list of where each came from. Nothing is uploaded.'**
  String exportTrainingHelp(String name);

  /// No description provided for @exportTrainingFaces.
  ///
  /// In en, this message translates to:
  /// **'Faces (square)'**
  String get exportTrainingFaces;

  /// No description provided for @exportTrainingBodies.
  ///
  /// In en, this message translates to:
  /// **'Bodies'**
  String get exportTrainingBodies;

  /// No description provided for @exportTrainingFaceSize.
  ///
  /// In en, this message translates to:
  /// **'Face size'**
  String get exportTrainingFaceSize;

  /// No description provided for @exportTrainingBodySize.
  ///
  /// In en, this message translates to:
  /// **'Body long side'**
  String get exportTrainingBodySize;

  /// No description provided for @exportTrainingPerVideo.
  ///
  /// In en, this message translates to:
  /// **'Most pictures per video'**
  String get exportTrainingPerVideo;

  /// No description provided for @exportTrainingStart.
  ///
  /// In en, this message translates to:
  /// **'Start export'**
  String get exportTrainingStart;

  /// No description provided for @exportTrainingNeedKind.
  ///
  /// In en, this message translates to:
  /// **'Choose faces, bodies or both.'**
  String get exportTrainingNeedKind;

  /// No description provided for @exportTrainingPlanning.
  ///
  /// In en, this message translates to:
  /// **'Choosing the pictures…'**
  String get exportTrainingPlanning;

  /// No description provided for @exportTrainingRunning.
  ///
  /// In en, this message translates to:
  /// **'Cutting {done} of {total}'**
  String exportTrainingRunning(int done, int total);

  /// No description provided for @exportTrainingPacking.
  ///
  /// In en, this message translates to:
  /// **'Building the zip…'**
  String get exportTrainingPacking;

  /// No description provided for @exportTrainingStop.
  ///
  /// In en, this message translates to:
  /// **'Stop'**
  String get exportTrainingStop;

  /// No description provided for @exportTrainingStopped.
  ///
  /// In en, this message translates to:
  /// **'Stopped. Finished pictures are kept; start again to continue.'**
  String get exportTrainingStopped;

  /// No description provided for @exportTrainingDone.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 picture exported} other{{count} pictures exported}}'**
  String exportTrainingDone(int count);

  /// No description provided for @exportTrainingSkipped.
  ///
  /// In en, this message translates to:
  /// **'{small} too small · {missing} originals unavailable · {failed} failed'**
  String exportTrainingSkipped(int small, int missing, int failed);

  /// No description provided for @exportTrainingNothing.
  ///
  /// In en, this message translates to:
  /// **'No picture could be exported.'**
  String get exportTrainingNothing;

  /// No description provided for @exportTrainingFailed.
  ///
  /// In en, this message translates to:
  /// **'Export failed: {error}'**
  String exportTrainingFailed(String error);

  /// No description provided for @exportTrainingShare.
  ///
  /// In en, this message translates to:
  /// **'Share zip'**
  String get exportTrainingShare;

  /// No description provided for @exportTrainingNotification.
  ///
  /// In en, this message translates to:
  /// **'Exporting training pictures'**
  String get exportTrainingNotification;

  /// No description provided for @bodiesTitle.
  ///
  /// In en, this message translates to:
  /// **'Bodies'**
  String get bodiesTitle;

  /// No description provided for @bodiesTabAll.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get bodiesTabAll;

  /// No description provided for @bodiesTabPoses.
  ///
  /// In en, this message translates to:
  /// **'Poses'**
  String get bodiesTabPoses;

  /// No description provided for @bodiesTabOutfits.
  ///
  /// In en, this message translates to:
  /// **'Outfits'**
  String get bodiesTabOutfits;

  /// No description provided for @bodiesEmpty.
  ///
  /// In en, this message translates to:
  /// **'No bodies to show. Scan photos that show people first.'**
  String get bodiesEmpty;

  /// No description provided for @bodiesPreparing.
  ///
  /// In en, this message translates to:
  /// **'Preparing pose data…'**
  String get bodiesPreparing;

  /// No description provided for @bodiesSimilarTitle.
  ///
  /// In en, this message translates to:
  /// **'Similar poses'**
  String get bodiesSimilarTitle;

  /// No description provided for @bodiesClearFilter.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get bodiesClearFilter;

  /// No description provided for @bodiesNothingMatches.
  ///
  /// In en, this message translates to:
  /// **'Nothing matches this filter.'**
  String get bodiesNothingMatches;

  /// No description provided for @poseTagLying.
  ///
  /// In en, this message translates to:
  /// **'Lying'**
  String get poseTagLying;

  /// No description provided for @poseTagStanding.
  ///
  /// In en, this message translates to:
  /// **'Standing'**
  String get poseTagStanding;

  /// No description provided for @poseTagSitting.
  ///
  /// In en, this message translates to:
  /// **'Sitting'**
  String get poseTagSitting;

  /// No description provided for @poseTagArmsUp.
  ///
  /// In en, this message translates to:
  /// **'Both arms up'**
  String get poseTagArmsUp;

  /// No description provided for @poseTagOneArmUp.
  ///
  /// In en, this message translates to:
  /// **'One arm up'**
  String get poseTagOneArmUp;

  /// No description provided for @poseTagArmsSpread.
  ///
  /// In en, this message translates to:
  /// **'Arms spread'**
  String get poseTagArmsSpread;

  /// No description provided for @poseTagHandsOnHips.
  ///
  /// In en, this message translates to:
  /// **'Hands on hips'**
  String get poseTagHandsOnHips;

  /// No description provided for @poseTagFrontal.
  ///
  /// In en, this message translates to:
  /// **'Facing the camera'**
  String get poseTagFrontal;

  /// No description provided for @poseTagProfile.
  ///
  /// In en, this message translates to:
  /// **'Profile'**
  String get poseTagProfile;

  /// No description provided for @poseTagBack.
  ///
  /// In en, this message translates to:
  /// **'From behind'**
  String get poseTagBack;

  /// No description provided for @outfitColorWhite.
  ///
  /// In en, this message translates to:
  /// **'White'**
  String get outfitColorWhite;

  /// No description provided for @outfitColorLightGrey.
  ///
  /// In en, this message translates to:
  /// **'Light grey'**
  String get outfitColorLightGrey;

  /// No description provided for @outfitColorDarkGrey.
  ///
  /// In en, this message translates to:
  /// **'Dark grey'**
  String get outfitColorDarkGrey;

  /// No description provided for @outfitColorBlack.
  ///
  /// In en, this message translates to:
  /// **'Black'**
  String get outfitColorBlack;

  /// No description provided for @outfitColorRed.
  ///
  /// In en, this message translates to:
  /// **'Mostly red'**
  String get outfitColorRed;

  /// No description provided for @outfitColorOrange.
  ///
  /// In en, this message translates to:
  /// **'Mostly orange'**
  String get outfitColorOrange;

  /// No description provided for @outfitColorYellow.
  ///
  /// In en, this message translates to:
  /// **'Mostly yellow'**
  String get outfitColorYellow;

  /// No description provided for @outfitColorGreen.
  ///
  /// In en, this message translates to:
  /// **'Mostly green'**
  String get outfitColorGreen;

  /// No description provided for @outfitColorCyan.
  ///
  /// In en, this message translates to:
  /// **'Mostly cyan'**
  String get outfitColorCyan;

  /// No description provided for @outfitColorBlue.
  ///
  /// In en, this message translates to:
  /// **'Mostly blue'**
  String get outfitColorBlue;

  /// No description provided for @outfitColorPurple.
  ///
  /// In en, this message translates to:
  /// **'Mostly purple'**
  String get outfitColorPurple;

  /// No description provided for @outfitColorPink.
  ///
  /// In en, this message translates to:
  /// **'Mostly pink'**
  String get outfitColorPink;

  /// No description provided for @bodyActionSimilarPose.
  ///
  /// In en, this message translates to:
  /// **'Find similar pose'**
  String get bodyActionSimilarPose;

  /// No description provided for @bodyActionNamePose.
  ///
  /// In en, this message translates to:
  /// **'Name this pose'**
  String get bodyActionNamePose;

  /// No description provided for @bodyActionNameOutfit.
  ///
  /// In en, this message translates to:
  /// **'Name this outfit'**
  String get bodyActionNameOutfit;

  /// No description provided for @bodyActionOpenPhoto.
  ///
  /// In en, this message translates to:
  /// **'Open the photo'**
  String get bodyActionOpenPhoto;

  /// No description provided for @categoryNameHint.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get categoryNameHint;

  /// No description provided for @categoryNamePoseTitle.
  ///
  /// In en, this message translates to:
  /// **'Name this pose'**
  String get categoryNamePoseTitle;

  /// No description provided for @categoryNameOutfitTitle.
  ///
  /// In en, this message translates to:
  /// **'Name this outfit'**
  String get categoryNameOutfitTitle;

  /// No description provided for @categoryLowerOnly.
  ///
  /// In en, this message translates to:
  /// **'Match the lower half only'**
  String get categoryLowerOnly;

  /// No description provided for @categoryNoPose.
  ///
  /// In en, this message translates to:
  /// **'This pose cannot be measured: the hips or shoulders are not visible.'**
  String get categoryNoPose;

  /// No description provided for @categoryNoOutfit.
  ///
  /// In en, this message translates to:
  /// **'This body has no outfit colours to compare.'**
  String get categoryNoOutfit;

  /// No description provided for @categoryPreviewTitle.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 match} other{{count} matches}}'**
  String categoryPreviewTitle(int count);

  /// No description provided for @categoryPreviewHint.
  ///
  /// In en, this message translates to:
  /// **'Untick the ones that do not belong. They are never added again.'**
  String get categoryPreviewHint;

  /// No description provided for @categorySave.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get categorySave;

  /// No description provided for @categoryNone.
  ///
  /// In en, this message translates to:
  /// **'Nothing saved yet. Open a body and name its pose or outfit.'**
  String get categoryNone;

  /// No description provided for @categoryDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete this group'**
  String get categoryDelete;

  /// No description provided for @categoryRemoveBody.
  ///
  /// In en, this message translates to:
  /// **'Remove from this group'**
  String get categoryRemoveBody;

  /// No description provided for @categoryBodyCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 body} other{{count} bodies}}'**
  String categoryBodyCount(int count);

  /// No description provided for @bodyActionSimilarExposed.
  ///
  /// In en, this message translates to:
  /// **'Find similar photos of this body area'**
  String get bodyActionSimilarExposed;

  /// No description provided for @bodiesSimilarColoursTitle.
  ///
  /// In en, this message translates to:
  /// **'Similar colours'**
  String get bodiesSimilarColoursTitle;

  /// No description provided for @bodyActionSimilarColours.
  ///
  /// In en, this message translates to:
  /// **'Find similar colours'**
  String get bodyActionSimilarColours;

  /// No description provided for @bodyActionMarkTattoo.
  ///
  /// In en, this message translates to:
  /// **'Mark a tattoo'**
  String get bodyActionMarkTattoo;

  /// No description provided for @groupTagGroup.
  ///
  /// In en, this message translates to:
  /// **'Group photos'**
  String get groupTagGroup;

  /// No description provided for @groupTagLineup.
  ///
  /// In en, this message translates to:
  /// **'Side by side'**
  String get groupTagLineup;

  /// No description provided for @groupTagAllFacing.
  ///
  /// In en, this message translates to:
  /// **'Everyone facing the camera'**
  String get groupTagAllFacing;

  /// No description provided for @markTitle.
  ///
  /// In en, this message translates to:
  /// **'Mark a tattoo'**
  String get markTitle;

  /// No description provided for @markNeedsPerson.
  ///
  /// In en, this message translates to:
  /// **'Marking needs a body that belongs to a known person.'**
  String get markNeedsPerson;

  /// No description provided for @markNoSegment.
  ///
  /// In en, this message translates to:
  /// **'No limb or torso area of this body can be measured.'**
  String get markNoSegment;

  /// No description provided for @markPickSegment.
  ///
  /// In en, this message translates to:
  /// **'Where on the body?'**
  String get markPickSegment;

  /// No description provided for @markTapToPlace.
  ///
  /// In en, this message translates to:
  /// **'Tap the tattoo on the picture, then set its size.'**
  String get markTapToPlace;

  /// No description provided for @markSize.
  ///
  /// In en, this message translates to:
  /// **'Size'**
  String get markSize;

  /// No description provided for @markSave.
  ///
  /// In en, this message translates to:
  /// **'Save mark'**
  String get markSave;

  /// No description provided for @markSaved.
  ///
  /// In en, this message translates to:
  /// **'Tattoo saved. Search for it from the person\'s page.'**
  String get markSaved;

  /// No description provided for @markPatchFailed.
  ///
  /// In en, this message translates to:
  /// **'The original photo could not be read.'**
  String get markPatchFailed;

  /// No description provided for @marksTitle.
  ///
  /// In en, this message translates to:
  /// **'Tattoos'**
  String get marksTitle;

  /// No description provided for @marksNone.
  ///
  /// In en, this message translates to:
  /// **'No tattoos marked yet. Open a photo of this person, tap their body and choose Mark a tattoo.'**
  String get marksNone;

  /// No description provided for @marksSearch.
  ///
  /// In en, this message translates to:
  /// **'Search other photos'**
  String get marksSearch;

  /// No description provided for @marksSearching.
  ///
  /// In en, this message translates to:
  /// **'Searching…'**
  String get marksSearching;

  /// No description provided for @marksNoHits.
  ///
  /// In en, this message translates to:
  /// **'No matching photos found.'**
  String get marksNoHits;

  /// No description provided for @marksNoServer.
  ///
  /// In en, this message translates to:
  /// **'Connect to the PC to search.'**
  String get marksNoServer;

  /// No description provided for @marksYes.
  ///
  /// In en, this message translates to:
  /// **'It is them'**
  String get marksYes;

  /// No description provided for @marksNo.
  ///
  /// In en, this message translates to:
  /// **'Not them'**
  String get marksNo;

  /// No description provided for @marksStrong.
  ///
  /// In en, this message translates to:
  /// **'Strong match'**
  String get marksStrong;

  /// No description provided for @marksWeak.
  ///
  /// In en, this message translates to:
  /// **'Possible match'**
  String get marksWeak;

  /// No description provided for @marksDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete this mark'**
  String get marksDelete;

  /// No description provided for @quickByTattoo.
  ///
  /// In en, this message translates to:
  /// **'Matching tattoo'**
  String get quickByTattoo;

  /// No description provided for @markSegRUpperArm.
  ///
  /// In en, this message translates to:
  /// **'Right upper arm'**
  String get markSegRUpperArm;

  /// No description provided for @markSegLUpperArm.
  ///
  /// In en, this message translates to:
  /// **'Left upper arm'**
  String get markSegLUpperArm;

  /// No description provided for @markSegRForearm.
  ///
  /// In en, this message translates to:
  /// **'Right forearm'**
  String get markSegRForearm;

  /// No description provided for @markSegLForearm.
  ///
  /// In en, this message translates to:
  /// **'Left forearm'**
  String get markSegLForearm;

  /// No description provided for @markSegRThigh.
  ///
  /// In en, this message translates to:
  /// **'Right thigh'**
  String get markSegRThigh;

  /// No description provided for @markSegLThigh.
  ///
  /// In en, this message translates to:
  /// **'Left thigh'**
  String get markSegLThigh;

  /// No description provided for @markSegRLowerLeg.
  ///
  /// In en, this message translates to:
  /// **'Right lower leg'**
  String get markSegRLowerLeg;

  /// No description provided for @markSegLLowerLeg.
  ///
  /// In en, this message translates to:
  /// **'Left lower leg'**
  String get markSegLLowerLeg;

  /// No description provided for @markSegChest.
  ///
  /// In en, this message translates to:
  /// **'Chest'**
  String get markSegChest;

  /// No description provided for @markSegAbdomen.
  ///
  /// In en, this message translates to:
  /// **'Abdomen'**
  String get markSegAbdomen;

  /// No description provided for @markSegRibs.
  ///
  /// In en, this message translates to:
  /// **'Ribs'**
  String get markSegRibs;

  /// No description provided for @markSegUpperBack.
  ///
  /// In en, this message translates to:
  /// **'Upper back'**
  String get markSegUpperBack;

  /// No description provided for @markSegLowerBack.
  ///
  /// In en, this message translates to:
  /// **'Lower back'**
  String get markSegLowerBack;

  /// No description provided for @markSegHips.
  ///
  /// In en, this message translates to:
  /// **'Hips'**
  String get markSegHips;

  /// No description provided for @bodiesTabAreas.
  ///
  /// In en, this message translates to:
  /// **'Areas'**
  String get bodiesTabAreas;

  /// No description provided for @clustersToggle.
  ///
  /// In en, this message translates to:
  /// **'Group body areas (experimental)'**
  String get clustersToggle;

  /// No description provided for @clustersToggleNote.
  ///
  /// In en, this message translates to:
  /// **'Groups photos that show the same body area, so a whole group can be given to a person with one tap. Turn it on only after checking the groups are right.'**
  String get clustersToggleNote;

  /// No description provided for @clustersEmpty.
  ///
  /// In en, this message translates to:
  /// **'No groups yet. They appear once photos with exposed body areas have been scanned.'**
  String get clustersEmpty;

  /// No description provided for @clusterTitleChest.
  ///
  /// In en, this message translates to:
  /// **'Chest area · group {id}'**
  String clusterTitleChest(int id);

  /// No description provided for @clusterTitleButtocks.
  ///
  /// In en, this message translates to:
  /// **'Lower-body area · group {id}'**
  String clusterTitleButtocks(int id);

  /// No description provided for @clusterAssign.
  ///
  /// In en, this message translates to:
  /// **'Give this group to a person'**
  String get clusterAssign;

  /// No description provided for @clusterBelongsTo.
  ///
  /// In en, this message translates to:
  /// **'Belongs to {name}'**
  String clusterBelongsTo(String name);

  /// No description provided for @clusterLinked.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 photo linked} other{{count} photos linked}}'**
  String clusterLinked(int count);

  /// No description provided for @clusterBridgeTitle.
  ///
  /// In en, this message translates to:
  /// **'Photos show both groups'**
  String get clusterBridgeTitle;

  /// No description provided for @clusterBridgeAction.
  ///
  /// In en, this message translates to:
  /// **'Also give group {to} to the same person ({bridges} photos show both)'**
  String clusterBridgeAction(int to, int bridges);

  /// No description provided for @quickByCluster.
  ///
  /// In en, this message translates to:
  /// **'Same body area as photos of this person'**
  String get quickByCluster;

  /// No description provided for @outlineRetryTitle.
  ///
  /// In en, this message translates to:
  /// **'Retry missing outlines'**
  String get outlineRetryTitle;

  /// No description provided for @outlineRetryPending.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No photos waiting.} =1{1 photo waiting.} other{{count} photos waiting.}} Retry when PC memory is available; completed outlines are kept.'**
  String outlineRetryPending(int count);

  /// No description provided for @groupPoseTab.
  ///
  /// In en, this message translates to:
  /// **'Group poses'**
  String get groupPoseTab;

  /// No description provided for @groupPoseIntro.
  ///
  /// In en, this message translates to:
  /// **'Compare two to six people as one pose, including their positions and distance from each other. Name an action from a photo to find similar examples.'**
  String get groupPoseIntro;

  /// No description provided for @groupPoseName.
  ///
  /// In en, this message translates to:
  /// **'Name group pose / action'**
  String get groupPoseName;

  /// No description provided for @groupPoseNameHint.
  ///
  /// In en, this message translates to:
  /// **'e.g. Partner stretch'**
  String get groupPoseNameHint;

  /// No description provided for @groupPoseNamingNote.
  ///
  /// In en, this message translates to:
  /// **'Your name describes the action. Matching compares visible poses and spacing; it does not infer what people are doing.'**
  String get groupPoseNamingNote;

  /// No description provided for @groupPosePeople.
  ///
  /// In en, this message translates to:
  /// **'{count} people'**
  String groupPosePeople(int count);

  /// No description provided for @groupPoseCannotMeasure.
  ///
  /// In en, this message translates to:
  /// **'Use a photo with two to six detected people whose shoulders, hips and enough joints are visible. Overlapping or hidden bodies may need a clearer example.'**
  String get groupPoseCannotMeasure;

  /// No description provided for @groupPoseEmpty.
  ///
  /// In en, this message translates to:
  /// **'No photos with two to six detected people yet. Scan photos with people together first.'**
  String get groupPoseEmpty;

  /// No description provided for @groupPoseSaved.
  ///
  /// In en, this message translates to:
  /// **'Saved group poses / actions'**
  String get groupPoseSaved;

  /// No description provided for @groupPoseChooseExample.
  ///
  /// In en, this message translates to:
  /// **'Choose a photo with people together'**
  String get groupPoseChooseExample;

  /// No description provided for @groupPoseSimilar.
  ///
  /// In en, this message translates to:
  /// **'Find similar group pose'**
  String get groupPoseSimilar;

  /// No description provided for @groupPoseReference.
  ///
  /// In en, this message translates to:
  /// **'Reference example'**
  String get groupPoseReference;

  /// No description provided for @groupPoseResultsNote.
  ///
  /// In en, this message translates to:
  /// **'Ranked by the whole group’s pose and arrangement. Open photos to check the matches. Equipment filters include editable detection suggestions.'**
  String get groupPoseResultsNote;

  /// No description provided for @bodiesTabEquipment.
  ///
  /// In en, this message translates to:
  /// **'Equipment'**
  String get bodiesTabEquipment;

  /// No description provided for @bodiesSelectedExample.
  ///
  /// In en, this message translates to:
  /// **'Use this body as the example'**
  String get bodiesSelectedExample;

  /// No description provided for @bodiesLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not load these photos.'**
  String get bodiesLoadFailed;

  /// No description provided for @bodiesRetry.
  ///
  /// In en, this message translates to:
  /// **'Try again'**
  String get bodiesRetry;

  /// No description provided for @poseBrowseHint.
  ///
  /// In en, this message translates to:
  /// **'See each pose before choosing it. Select a pose to view matching bodies.'**
  String get poseBrowseHint;

  /// No description provided for @posePostureTitle.
  ///
  /// In en, this message translates to:
  /// **'Posture'**
  String get posePostureTitle;

  /// No description provided for @poseArmsTitle.
  ///
  /// In en, this message translates to:
  /// **'Arms'**
  String get poseArmsTitle;

  /// No description provided for @poseDirectionTitle.
  ///
  /// In en, this message translates to:
  /// **'Camera direction'**
  String get poseDirectionTitle;

  /// No description provided for @poseSavedTitle.
  ///
  /// In en, this message translates to:
  /// **'Your named poses'**
  String get poseSavedTitle;

  /// No description provided for @equipmentAreaChest.
  ///
  /// In en, this message translates to:
  /// **'Chest area'**
  String get equipmentAreaChest;

  /// No description provided for @equipmentAreaLower.
  ///
  /// In en, this message translates to:
  /// **'Lower-body area'**
  String get equipmentAreaLower;

  /// No description provided for @equipmentAreaChestSimilar.
  ///
  /// In en, this message translates to:
  /// **'Find similar chest areas'**
  String get equipmentAreaChestSimilar;

  /// No description provided for @equipmentAreaLowerSimilar.
  ///
  /// In en, this message translates to:
  /// **'Find similar lower-body areas'**
  String get equipmentAreaLowerSimilar;

  /// No description provided for @equipmentIntro.
  ///
  /// In en, this message translates to:
  /// **'Equipment detected near people is a suggestion. Check the label and who it belongs to; nearby objects may not actually be in use.'**
  String get equipmentIntro;

  /// No description provided for @equipmentDetectPending.
  ///
  /// In en, this message translates to:
  /// **'Analyze pending photos'**
  String get equipmentDetectPending;

  /// No description provided for @equipmentConnect.
  ///
  /// In en, this message translates to:
  /// **'Connect to a PC with equipment recognition available. Detection waits while a scan is running.'**
  String get equipmentConnect;

  /// No description provided for @equipmentEmpty.
  ///
  /// In en, this message translates to:
  /// **'No equipment to show yet. Analyze photos, or open a body and choose Equipment.'**
  String get equipmentEmpty;

  /// No description provided for @equipmentReviewHint.
  ///
  /// In en, this message translates to:
  /// **'Review equipment and the associated people'**
  String get equipmentReviewHint;

  /// No description provided for @equipmentDetectPhoto.
  ///
  /// In en, this message translates to:
  /// **'Detect equipment in this photo'**
  String get equipmentDetectPhoto;

  /// No description provided for @equipmentDetecting.
  ///
  /// In en, this message translates to:
  /// **'Recognizing equipment. The first photo may take a few minutes…'**
  String get equipmentDetecting;

  /// No description provided for @equipmentFailed.
  ///
  /// In en, this message translates to:
  /// **'Equipment recognition failed. Check the PC connection and try again.'**
  String get equipmentFailed;

  /// No description provided for @equipmentEdit.
  ///
  /// In en, this message translates to:
  /// **'Correct equipment'**
  String get equipmentEdit;

  /// No description provided for @equipmentReject.
  ///
  /// In en, this message translates to:
  /// **'Remove this detection'**
  String get equipmentReject;

  /// No description provided for @equipmentOwner.
  ///
  /// In en, this message translates to:
  /// **'Associated person'**
  String get equipmentOwner;

  /// No description provided for @equipmentShared.
  ///
  /// In en, this message translates to:
  /// **'Shared / not assigned'**
  String get equipmentShared;

  /// No description provided for @equipmentPerson.
  ///
  /// In en, this message translates to:
  /// **'Person {number}'**
  String equipmentPerson(int number);

  /// No description provided for @equipmentSuggested.
  ///
  /// In en, this message translates to:
  /// **'Suggested'**
  String get equipmentSuggested;

  /// No description provided for @equipmentConfirmed.
  ///
  /// In en, this message translates to:
  /// **'Confirmed'**
  String get equipmentConfirmed;

  /// No description provided for @equipmentAdd.
  ///
  /// In en, this message translates to:
  /// **'Add missed equipment'**
  String get equipmentAdd;

  /// No description provided for @identityGroupsTitle.
  ///
  /// In en, this message translates to:
  /// **'Groups'**
  String get identityGroupsTitle;

  /// No description provided for @identityGroupsIntro.
  ///
  /// In en, this message translates to:
  /// **'Keep people and characters in named groups, such as Family or One Piece. Groups organize your library without merging identities.'**
  String get identityGroupsIntro;

  /// No description provided for @identityGroupsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No groups yet'**
  String get identityGroupsEmpty;

  /// No description provided for @identityGroupCreate.
  ///
  /// In en, this message translates to:
  /// **'Create group'**
  String get identityGroupCreate;

  /// No description provided for @identityGroupNameHint.
  ///
  /// In en, this message translates to:
  /// **'e.g. One Piece'**
  String get identityGroupNameHint;

  /// No description provided for @identityGroupAssign.
  ///
  /// In en, this message translates to:
  /// **'Set group'**
  String get identityGroupAssign;

  /// No description provided for @identityGroupUngrouped.
  ///
  /// In en, this message translates to:
  /// **'No group'**
  String get identityGroupUngrouped;

  /// No description provided for @identityGroupAll.
  ///
  /// In en, this message translates to:
  /// **'All groups'**
  String get identityGroupAll;

  /// No description provided for @identityGroupDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete group (keep members)'**
  String get identityGroupDelete;

  /// No description provided for @identityGroupNameExists.
  ///
  /// In en, this message translates to:
  /// **'That group name is already used. Choose a different name.'**
  String get identityGroupNameExists;

  /// No description provided for @identityGroupNoMedia.
  ///
  /// In en, this message translates to:
  /// **'No photos or videos in this group yet.'**
  String get identityGroupNoMedia;

  /// No description provided for @identityGroupMembers.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 member} other{{count} members}}'**
  String identityGroupMembers(int count);

  /// No description provided for @organizeTitle.
  ///
  /// In en, this message translates to:
  /// **'Move and rename originals'**
  String get organizeTitle;

  /// No description provided for @organizeIntro.
  ///
  /// In en, this message translates to:
  /// **'Review the original photos and videos before moving them on this phone. Android will ask for permission. A running scan pauses during the move. Existing destination files are kept.'**
  String get organizeIntro;

  /// No description provided for @organizeNaming.
  ///
  /// In en, this message translates to:
  /// **'Named people use group/person folders in Your Gallery, with separate image and video numbers. People without a saved name keep their current location.'**
  String get organizeNaming;

  /// No description provided for @organizeApply.
  ///
  /// In en, this message translates to:
  /// **'Move selected originals'**
  String get organizeApply;

  /// No description provided for @organizeWorking.
  ///
  /// In en, this message translates to:
  /// **'Moving originals…'**
  String get organizeWorking;

  /// No description provided for @organizeResume.
  ///
  /// In en, this message translates to:
  /// **'Review interrupted move'**
  String get organizeResume;

  /// No description provided for @organizeLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not prepare the move. Allow gallery access and use Android 10 or newer, then try again.'**
  String get organizeLoadFailed;

  /// No description provided for @organizeInterrupted.
  ///
  /// In en, this message translates to:
  /// **'The move was interrupted. Refresh, then review the interrupted move to check which files still need moving.'**
  String get organizeInterrupted;

  /// No description provided for @organizeNoFiles.
  ///
  /// In en, this message translates to:
  /// **'No original photos or videos are linked to the selected named people.'**
  String get organizeNoFiles;

  /// No description provided for @organizeSharedHint.
  ///
  /// In en, this message translates to:
  /// **'Some files show several selected identities. Choose one destination owner for each shared file.'**
  String get organizeSharedHint;

  /// No description provided for @organizeChooseOwner.
  ///
  /// In en, this message translates to:
  /// **'Whose folder should contain this file?'**
  String get organizeChooseOwner;

  /// No description provided for @organizeSelectNone.
  ///
  /// In en, this message translates to:
  /// **'Select none'**
  String get organizeSelectNone;

  /// No description provided for @organizeSelection.
  ///
  /// In en, this message translates to:
  /// **'{images} photos · {videos} videos selected'**
  String organizeSelection(int images, int videos);

  /// No description provided for @organizeResult.
  ///
  /// In en, this message translates to:
  /// **'{moved, plural, =1{1 file organized} other{{moved} files organized}} · {remaining, plural, =1{1 file not moved} other{{remaining} files not moved}}'**
  String organizeResult(int moved, int remaining);

  /// No description provided for @organizeStatus.
  ///
  /// In en, this message translates to:
  /// **'{status, select, ready{Ready to move} already{Already organized} choose_owner{Choose one destination owner} missing{Original is unavailable} stale_scan{File changed since detection. Scan it again first.} stale{File changed after this preview. Refresh to review it.} stale_owner{The owner or folder changed. Refresh the preview.} conflict{A file with this name already exists. Nothing will be replaced.} pending{An earlier move needs review first.} moved{Moved} cancelled{Cancelled — original kept} denied{Android did not grant permission} uncertain{Check interrupted move to confirm the current location} unsupported{This file cannot be moved here} other{Could not move this file}}'**
  String organizeStatus(String status);

  /// No description provided for @organizeCancelPending.
  ///
  /// In en, this message translates to:
  /// **'Cancel remaining queued moves'**
  String get organizeCancelPending;

  /// No description provided for @masterOwner.
  ///
  /// In en, this message translates to:
  /// **'Master'**
  String get masterOwner;

  /// No description provided for @setAsMasterOwner.
  ///
  /// In en, this message translates to:
  /// **'Set as primary file owner'**
  String get setAsMasterOwner;

  /// No description provided for @setAsMasterOwnerSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Physical media file will be stored in this person\'s folder'**
  String get setAsMasterOwnerSubtitle;

  /// No description provided for @autoSyncOrganizedFolders.
  ///
  /// In en, this message translates to:
  /// **'Auto-sync organized folders'**
  String get autoSyncOrganizedFolders;

  /// No description provided for @autoSyncOrganizedFoldersHint.
  ///
  /// In en, this message translates to:
  /// **'Move originals into named people’s folders when their names, groups or assignments change.'**
  String get autoSyncOrganizedFoldersHint;

  /// No description provided for @folderCleanupTitle.
  ///
  /// In en, this message translates to:
  /// **'Clean up empty folders'**
  String get folderCleanupTitle;

  /// No description provided for @folderCleanupHint.
  ///
  /// In en, this message translates to:
  /// **'Remove empty folders inside Your Gallery, including old numbered person folders.'**
  String get folderCleanupHint;

  /// No description provided for @folderCleanupNeedsAccess.
  ///
  /// In en, this message translates to:
  /// **'Allow All files access above to clean up folders in Your Gallery.'**
  String get folderCleanupNeedsAccess;

  /// No description provided for @folderCleanupFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not clean up folders. Try again when file organization is idle.'**
  String get folderCleanupFailed;

  /// No description provided for @folderCleanupResult.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No empty folders found} =1{Removed 1 empty folder} other{Removed {count} empty folders}}'**
  String folderCleanupResult(int count);

  /// No description provided for @moveWithoutAskingTitle.
  ///
  /// In en, this message translates to:
  /// **'Move photos without asking'**
  String get moveWithoutAskingTitle;

  /// No description provided for @moveWithoutAskingOn.
  ///
  /// In en, this message translates to:
  /// **'Allowed. People\'s folders are in “Your Gallery” on the phone\'s storage (outside DCIM), each photo keeps its .json file beside it, and photos move after a scan with no prompts, also in the background.'**
  String get moveWithoutAskingOn;

  /// No description provided for @moveWithoutAskingOff.
  ///
  /// In en, this message translates to:
  /// **'Not allowed yet. Without it Android asks before every batch of moves, the .json files cannot be saved and photos are not moved automatically. Tap, then switch on “Allow access to manage all files” for this app, once.'**
  String get moveWithoutAskingOff;

  /// No description provided for @saveSidecarMetadata.
  ///
  /// In en, this message translates to:
  /// **'Save sidecar metadata (.json)'**
  String get saveSidecarMetadata;

  /// No description provided for @saveSidecarMetadataHint.
  ///
  /// In en, this message translates to:
  /// **'Save portable AI metadata alongside media for zero-rescan restoration'**
  String get saveSidecarMetadataHint;

  /// No description provided for @discoveryCompareHint.
  ///
  /// In en, this message translates to:
  /// **'Compare the reference and result. Pinch either image to inspect the details.'**
  String get discoveryCompareHint;

  /// No description provided for @discoveryCandidate.
  ///
  /// In en, this message translates to:
  /// **'Result'**
  String get discoveryCandidate;

  /// No description provided for @discoverySkeleton.
  ///
  /// In en, this message translates to:
  /// **'Skeleton'**
  String get discoverySkeleton;

  /// No description provided for @discoveryAreaGuide.
  ///
  /// In en, this message translates to:
  /// **'Area guide'**
  String get discoveryAreaGuide;

  /// No description provided for @discoverySimilarity.
  ///
  /// In en, this message translates to:
  /// **'{percent}% visual similarity'**
  String discoverySimilarity(int percent);

  /// No description provided for @discoveryCoverage.
  ///
  /// In en, this message translates to:
  /// **'{percent}% shared keypoint coverage'**
  String discoveryCoverage(int percent);

  /// No description provided for @discoveryPosePrecision.
  ///
  /// In en, this message translates to:
  /// **'Matches compare visible joints and individual limbs. A similarity score is not an identity confidence.'**
  String get discoveryPosePrecision;

  /// No description provided for @discoveryAreaPrecision.
  ///
  /// In en, this message translates to:
  /// **'These are visual area matches, not proof of identity. The highlight is an approximate guide.'**
  String get discoveryAreaPrecision;

  /// No description provided for @discoveryInspect.
  ///
  /// In en, this message translates to:
  /// **'Inspect result'**
  String get discoveryInspect;

  /// No description provided for @discoveryPoseIntro.
  ///
  /// In en, this message translates to:
  /// **'Compare postures, arms and direction.'**
  String get discoveryPoseIntro;

  /// No description provided for @discoveryOutfitIntro.
  ///
  /// In en, this message translates to:
  /// **'Find similar clothing from your saved examples. Colours do not identify a person.'**
  String get discoveryOutfitIntro;

  /// No description provided for @discoverySearchSaved.
  ///
  /// In en, this message translates to:
  /// **'Search saved examples'**
  String get discoverySearchSaved;

  /// No description provided for @discoverySearchEquipment.
  ///
  /// In en, this message translates to:
  /// **'Search equipment'**
  String get discoverySearchEquipment;

  /// No description provided for @discoverySearchAreas.
  ///
  /// In en, this message translates to:
  /// **'Search areas or people'**
  String get discoverySearchAreas;

  /// No description provided for @discoveryAreaIntro.
  ///
  /// In en, this message translates to:
  /// **'Review similar visible regions, compare examples and organise them by person.'**
  String get discoveryAreaIntro;

  /// No description provided for @discoveryMatches.
  ///
  /// In en, this message translates to:
  /// **'{count} results'**
  String discoveryMatches(int count);

  /// No description provided for @discoveryAllIntro.
  ///
  /// In en, this message translates to:
  /// **'Choose a body to inspect its pose, find similar examples or save an outfit.'**
  String get discoveryAllIntro;

  /// No description provided for @discoveryNoSearch.
  ///
  /// In en, this message translates to:
  /// **'No saved examples match your search.'**
  String get discoveryNoSearch;

  /// No description provided for @discoveryAreaAll.
  ///
  /// In en, this message translates to:
  /// **'All regions'**
  String get discoveryAreaAll;

  /// No description provided for @discoveryBrowse.
  ///
  /// In en, this message translates to:
  /// **'Browse'**
  String get discoveryBrowse;

  /// No description provided for @discoveryColours.
  ///
  /// In en, this message translates to:
  /// **'Colours'**
  String get discoveryColours;

  /// No description provided for @discoveryCompare.
  ///
  /// In en, this message translates to:
  /// **'Compare'**
  String get discoveryCompare;

  /// No description provided for @discoveryAreaMembers.
  ///
  /// In en, this message translates to:
  /// **'Review all examples'**
  String get discoveryAreaMembers;

  /// No description provided for @discoveryRemoveMatch.
  ///
  /// In en, this message translates to:
  /// **'Remove from this group'**
  String get discoveryRemoveMatch;

  /// No description provided for @discoveryAreaRemoveHint.
  ///
  /// In en, this message translates to:
  /// **'This example will stay out of area groups after rebuilding.'**
  String get discoveryAreaRemoveHint;

  /// No description provided for @discoveryAreaRebuild.
  ///
  /// In en, this message translates to:
  /// **'Refresh area groups'**
  String get discoveryAreaRebuild;

  /// No description provided for @discoveryBent.
  ///
  /// In en, this message translates to:
  /// **'Bent'**
  String get discoveryBent;

  /// No description provided for @reviewDeferred.
  ///
  /// In en, this message translates to:
  /// **'{count} suggestions remain in detailed review, including uncertain or postponed items.'**
  String reviewDeferred(int count);

  /// No description provided for @reviewSessionDone.
  ///
  /// In en, this message translates to:
  /// **'Review session complete'**
  String get reviewSessionDone;

  /// No description provided for @reviewSessionRemaining.
  ///
  /// In en, this message translates to:
  /// **'{count} grouped decisions remain. You can continue whenever you like.'**
  String reviewSessionRemaining(int count);

  /// No description provided for @reviewNextSession.
  ///
  /// In en, this message translates to:
  /// **'Review next 20'**
  String get reviewNextSession;

  /// No description provided for @reviewBatchQuestion.
  ///
  /// In en, this message translates to:
  /// **'Do these {count} appearances belong to {name}?'**
  String reviewBatchQuestion(String name, int count);

  /// No description provided for @notThisBody.
  ///
  /// In en, this message translates to:
  /// **'Not this body'**
  String get notThisBody;

  /// No description provided for @linkedByFaceAndBody.
  ///
  /// In en, this message translates to:
  /// **'Linked by face & body'**
  String get linkedByFaceAndBody;

  /// No description provided for @linkedByFaceOnly.
  ///
  /// In en, this message translates to:
  /// **'Linked by face only'**
  String get linkedByFaceOnly;

  /// No description provided for @linkedByBodyOnly.
  ///
  /// In en, this message translates to:
  /// **'Linked by body only'**
  String get linkedByBodyOnly;

  /// No description provided for @reassignToOtherPerson.
  ///
  /// In en, this message translates to:
  /// **'Another person...'**
  String get reassignToOtherPerson;

  /// No description provided for @setAsPersonCover.
  ///
  /// In en, this message translates to:
  /// **'Set as cover photo'**
  String get setAsPersonCover;

  /// No description provided for @viewFullMedia.
  ///
  /// In en, this message translates to:
  /// **'View full photo'**
  String get viewFullMedia;

  /// No description provided for @reassignedToPerson.
  ///
  /// In en, this message translates to:
  /// **'Moved to {name}'**
  String reassignedToPerson(String name);

  /// No description provided for @peopleFocusMain.
  ///
  /// In en, this message translates to:
  /// **'Focus: Main'**
  String get peopleFocusMain;

  /// No description provided for @peopleMinorHidden.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Background & minor (1 hidden)} other{Background & minor ({count} hidden)}}'**
  String peopleMinorHidden(int count);

  /// No description provided for @peopleMinorShown.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Background & minor (1 shown)} other{Background & minor ({count} shown)}}'**
  String peopleMinorShown(int count);

  /// No description provided for @smartCollectTitle.
  ///
  /// In en, this message translates to:
  /// **'Smart Collect'**
  String get smartCollectTitle;

  /// No description provided for @smartCollectSearchingFaces.
  ///
  /// In en, this message translates to:
  /// **'Searching your library for matching faces and related groups…'**
  String get smartCollectSearchingFaces;

  /// No description provided for @smartCollectSearchingBodies.
  ///
  /// In en, this message translates to:
  /// **'Looking for body matches using saved fingerprints…'**
  String get smartCollectSearchingBodies;

  /// No description provided for @smartCollectRefreshingFaces.
  ///
  /// In en, this message translates to:
  /// **'Refreshing face suggestions…'**
  String get smartCollectRefreshingFaces;

  /// No description provided for @smartCollectRefreshFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not refresh face suggestions.'**
  String get smartCollectRefreshFailed;

  /// No description provided for @smartCollectEmpty.
  ///
  /// In en, this message translates to:
  /// **'No matching faces found'**
  String get smartCollectEmpty;

  /// No description provided for @smartCollectEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'Scan more photos or confirm existing faces to improve discovery.'**
  String get smartCollectEmptyBody;

  /// No description provided for @smartCollectAlmostCertain.
  ///
  /// In en, this message translates to:
  /// **'Almost certain ({count})'**
  String smartCollectAlmostCertain(int count);

  /// No description provided for @smartCollectLikely.
  ///
  /// In en, this message translates to:
  /// **'Likely ({count})'**
  String smartCollectLikely(int count);

  /// No description provided for @smartCollectToughAngles.
  ///
  /// In en, this message translates to:
  /// **'Tough angles ({count})'**
  String smartCollectToughAngles(int count);

  /// No description provided for @smartCollectConfirmAdd.
  ///
  /// In en, this message translates to:
  /// **'Confirm & Add {count}'**
  String smartCollectConfirmAdd(int count);

  /// No description provided for @smartCollectRejectSelected.
  ///
  /// In en, this message translates to:
  /// **'Reject {count}'**
  String smartCollectRejectSelected(int count);

  /// No description provided for @smartCollectRejectUnchecked.
  ///
  /// In en, this message translates to:
  /// **'Reject unchecked in Almost certain'**
  String get smartCollectRejectUnchecked;

  /// No description provided for @smartCollectAddedSummary.
  ///
  /// In en, this message translates to:
  /// **'{added, plural, =1{Added 1 face} other{Added {added} faces}} · {strong} new strong matches'**
  String smartCollectAddedSummary(int added, int strong);

  /// No description provided for @smartCollectMoveToFolder.
  ///
  /// In en, this message translates to:
  /// **'Move to Folder'**
  String get smartCollectMoveToFolder;

  /// No description provided for @mergeRadarTitle.
  ///
  /// In en, this message translates to:
  /// **'Merge Radar'**
  String get mergeRadarTitle;

  /// No description provided for @mergeRadarSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Unnamed clusters that look like this person'**
  String get mergeRadarSubtitle;

  /// No description provided for @mergeRadarSaving.
  ///
  /// In en, this message translates to:
  /// **'Saving merge…'**
  String get mergeRadarSaving;

  /// No description provided for @mergeRadarFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save the remaining merges. Try again.'**
  String get mergeRadarFailed;

  /// No description provided for @mergeRadarUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The selected clusters are no longer available.'**
  String get mergeRadarUnavailable;

  /// No description provided for @mergeRadarButton.
  ///
  /// In en, this message translates to:
  /// **'Merge selected ({count})'**
  String mergeRadarButton(int count);

  /// No description provided for @mergeRadarMerged.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Merged 1 cluster} other{Merged {count} clusters}}'**
  String mergeRadarMerged(int count);

  /// No description provided for @mergeRadarPickPhotos.
  ///
  /// In en, this message translates to:
  /// **'Pick photos'**
  String get mergeRadarPickPhotos;

  /// No description provided for @mergeRadarPickTitle.
  ///
  /// In en, this message translates to:
  /// **'Pick photos from {name}'**
  String mergeRadarPickTitle(String name);

  /// No description provided for @mergeRadarPickSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Select only the photos that belong to this person. Ranked most similar first.'**
  String get mergeRadarPickSubtitle;

  /// No description provided for @mergeRadarSelectMatching.
  ///
  /// In en, this message translates to:
  /// **'Select matching ({count})'**
  String mergeRadarSelectMatching(int count);

  /// No description provided for @mergeRadarMoveSelected.
  ///
  /// In en, this message translates to:
  /// **'Add {count} selected'**
  String mergeRadarMoveSelected(int count);

  /// No description provided for @mergeRadarMoved.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Moved 1 face} other{Moved {count} faces}}'**
  String mergeRadarMoved(int count);

  /// No description provided for @mergeRadarNoFaces.
  ///
  /// In en, this message translates to:
  /// **'No photos left in this cluster.'**
  String get mergeRadarNoFaces;

  /// No description provided for @collectInspectPhoto.
  ///
  /// In en, this message translates to:
  /// **'Inspect photo'**
  String get collectInspectPhoto;

  /// No description provided for @collectClearSelection.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get collectClearSelection;

  /// No description provided for @puritySplitTitle.
  ///
  /// In en, this message translates to:
  /// **'Clean Mix-ups'**
  String get puritySplitTitle;

  /// No description provided for @purityCoreTitle.
  ///
  /// In en, this message translates to:
  /// **'Core Identity'**
  String get purityCoreTitle;

  /// No description provided for @purityCoreStats.
  ///
  /// In en, this message translates to:
  /// **'{faces} faces · {confirmed} confirmed'**
  String purityCoreStats(int faces, int confirmed);

  /// No description provided for @purityCleanTitle.
  ///
  /// In en, this message translates to:
  /// **'No mix-ups detected'**
  String get purityCleanTitle;

  /// No description provided for @purityCleanBody.
  ///
  /// In en, this message translates to:
  /// **'Every visible face on this identity fits together cleanly.'**
  String get purityCleanBody;

  /// No description provided for @purityMixupGroup.
  ///
  /// In en, this message translates to:
  /// **'Possible mix-up group'**
  String get purityMixupGroup;

  /// No description provided for @purityGroupStats.
  ///
  /// In en, this message translates to:
  /// **'{count} faces · {percent}% match to core'**
  String purityGroupStats(int count, int percent);

  /// No description provided for @puritySplitToNew.
  ///
  /// In en, this message translates to:
  /// **'Split to new person'**
  String get puritySplitToNew;

  /// No description provided for @purityNotThisPerson.
  ///
  /// In en, this message translates to:
  /// **'Not this person'**
  String get purityNotThisPerson;

  /// No description provided for @purityKeep.
  ///
  /// In en, this message translates to:
  /// **'Keep'**
  String get purityKeep;

  /// No description provided for @purityCleanAll.
  ///
  /// In en, this message translates to:
  /// **'Clean all mix-ups'**
  String get purityCleanAll;

  /// No description provided for @purityOutliersTitle.
  ///
  /// In en, this message translates to:
  /// **'Isolated outliers ({count})'**
  String purityOutliersTitle(int count);

  /// No description provided for @purityOutliersHint.
  ///
  /// In en, this message translates to:
  /// **'Single faces that do not resemble the core identity.'**
  String get purityOutliersHint;

  /// No description provided for @sharedFolderPolicyTitle.
  ///
  /// In en, this message translates to:
  /// **'Shared-photo folder rule'**
  String get sharedFolderPolicyTitle;

  /// No description provided for @sharedFolderPolicyHint.
  ///
  /// In en, this message translates to:
  /// **'How photos and videos with multiple named people are placed into folders.'**
  String get sharedFolderPolicyHint;

  /// No description provided for @sharedFolderPolicySmartShared.
  ///
  /// In en, this message translates to:
  /// **'Smart shared folders'**
  String get sharedFolderPolicySmartShared;

  /// No description provided for @sharedFolderPolicySmartSharedDesc.
  ///
  /// In en, this message translates to:
  /// **'Recurring pairs ({count}+ files) get Shared/A & B/; other group photos go to Shared/Group Photos/.'**
  String sharedFolderPolicySmartSharedDesc(int count);

  /// No description provided for @sharedFolderPolicySingleShared.
  ///
  /// In en, this message translates to:
  /// **'Single Shared folder'**
  String get sharedFolderPolicySingleShared;

  /// No description provided for @sharedFolderPolicySingleSharedDesc.
  ///
  /// In en, this message translates to:
  /// **'Move all multi-person photos into one Shared/ folder.'**
  String get sharedFolderPolicySingleSharedDesc;

  /// No description provided for @sharedFolderPolicyPrimaryOwner.
  ///
  /// In en, this message translates to:
  /// **'Primary person\'s folder'**
  String get sharedFolderPolicyPrimaryOwner;

  /// No description provided for @sharedFolderPolicyPrimaryOwnerDesc.
  ///
  /// In en, this message translates to:
  /// **'Place shared photos in the main person\'s solo folder.'**
  String get sharedFolderPolicyPrimaryOwnerDesc;

  /// No description provided for @sharedFolderPolicyAskManually.
  ///
  /// In en, this message translates to:
  /// **'Ask for each photo'**
  String get sharedFolderPolicyAskManually;

  /// No description provided for @sharedFolderPolicyAskManuallyDesc.
  ///
  /// In en, this message translates to:
  /// **'Wait until you pick one owner on the Organize screen.'**
  String get sharedFolderPolicyAskManuallyDesc;

  /// No description provided for @keepOriginalFilenamesTitle.
  ///
  /// In en, this message translates to:
  /// **'Keep original filenames'**
  String get keepOriginalFilenamesTitle;

  /// No description provided for @keepOriginalFilenamesHint.
  ///
  /// In en, this message translates to:
  /// **'Keep the camera or original file name instead of renaming with person sequence numbers.'**
  String get keepOriginalFilenamesHint;

  /// No description provided for @organizePolicyLabel.
  ///
  /// In en, this message translates to:
  /// **'Shared photos'**
  String get organizePolicyLabel;

  /// No description provided for @organizePolicyShortSmart.
  ///
  /// In en, this message translates to:
  /// **'Smart Shared'**
  String get organizePolicyShortSmart;

  /// No description provided for @organizePolicyShortSingle.
  ///
  /// In en, this message translates to:
  /// **'Single Shared'**
  String get organizePolicyShortSingle;

  /// No description provided for @organizePolicyShortPrimary.
  ///
  /// In en, this message translates to:
  /// **'Primary Owner'**
  String get organizePolicyShortPrimary;

  /// No description provided for @organizePolicyShortAsk.
  ///
  /// In en, this message translates to:
  /// **'Ask'**
  String get organizePolicyShortAsk;

  /// No description provided for @organizeSummaryReady.
  ///
  /// In en, this message translates to:
  /// **'{count} ready'**
  String organizeSummaryReady(int count);

  /// No description provided for @organizeSummaryAlready.
  ///
  /// In en, this message translates to:
  /// **'{count} already'**
  String organizeSummaryAlready(int count);

  /// No description provided for @organizeSummaryChoose.
  ///
  /// In en, this message translates to:
  /// **'{count} choose'**
  String organizeSummaryChoose(int count);

  /// No description provided for @organizeSummarySkipped.
  ///
  /// In en, this message translates to:
  /// **'{count} skipped'**
  String organizeSummarySkipped(int count);

  /// No description provided for @organizeDestinationsCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No destinations} =1{1 destination folder} other{{count} destination folders}}'**
  String organizeDestinationsCount(int count);

  /// No description provided for @organizeClearFolderFilter.
  ///
  /// In en, this message translates to:
  /// **'All folders'**
  String get organizeClearFolderFilter;

  /// No description provided for @organizeFilterAll.
  ///
  /// In en, this message translates to:
  /// **'All ({count})'**
  String organizeFilterAll(int count);

  /// No description provided for @organizeFilterReady.
  ///
  /// In en, this message translates to:
  /// **'Ready ({count})'**
  String organizeFilterReady(int count);

  /// No description provided for @organizeFilterChoose.
  ///
  /// In en, this message translates to:
  /// **'Choose ({count})'**
  String organizeFilterChoose(int count);

  /// No description provided for @organizeFilterAlready.
  ///
  /// In en, this message translates to:
  /// **'Already ({count})'**
  String organizeFilterAlready(int count);

  /// No description provided for @organizeFilteredEmpty.
  ///
  /// In en, this message translates to:
  /// **'No files match the current filter.'**
  String get organizeFilteredEmpty;

  /// No description provided for @organizeSharedFolderDestination.
  ///
  /// In en, this message translates to:
  /// **'Shared folder'**
  String get organizeSharedFolderDestination;

  /// No description provided for @glintUpgradeTitle.
  ///
  /// In en, this message translates to:
  /// **'Upgrade face accuracy (GlintR100)'**
  String get glintUpgradeTitle;

  /// No description provided for @glintUpgradeProgress.
  ///
  /// In en, this message translates to:
  /// **'{upgraded} / {total} upgraded'**
  String glintUpgradeProgress(int upgraded, int total);

  /// No description provided for @glintUpgradeAllDone.
  ///
  /// In en, this message translates to:
  /// **'All {total} faces upgraded'**
  String glintUpgradeAllDone(int total);

  /// No description provided for @glintUpgradeNoFaces.
  ///
  /// In en, this message translates to:
  /// **'No faces to upgrade yet'**
  String get glintUpgradeNoFaces;

  /// No description provided for @glintUpgradeBadgeReady.
  ///
  /// In en, this message translates to:
  /// **'GlintR100 ready'**
  String get glintUpgradeBadgeReady;

  /// No description provided for @glintUpgradeNeedsPc.
  ///
  /// In en, this message translates to:
  /// **'Pair and connect your PC to upgrade'**
  String get glintUpgradeNeedsPc;

  /// No description provided for @glintUpgradeModelMissing.
  ///
  /// In en, this message translates to:
  /// **'GlintR100 model is not installed on your PC'**
  String get glintUpgradeModelMissing;

  /// No description provided for @glintUpgradeStart.
  ///
  /// In en, this message translates to:
  /// **'Start'**
  String get glintUpgradeStart;

  /// No description provided for @jobTypeRefacePhotoLora.
  ///
  /// In en, this message translates to:
  /// **'Reface · Photo LoRA'**
  String get jobTypeRefacePhotoLora;

  /// No description provided for @jobTypeBuildDfmFaceset.
  ///
  /// In en, this message translates to:
  /// **'Build DFM faceset'**
  String get jobTypeBuildDfmFaceset;

  /// No description provided for @jobTypeTrainDfm.
  ///
  /// In en, this message translates to:
  /// **'Train video model (.dfm)'**
  String get jobTypeTrainDfm;

  /// No description provided for @curationModeFullCharacter.
  ///
  /// In en, this message translates to:
  /// **'Full character'**
  String get curationModeFullCharacter;

  /// No description provided for @curationModeFaceOnly.
  ///
  /// In en, this message translates to:
  /// **'Face Reface LoRA'**
  String get curationModeFaceOnly;

  /// No description provided for @dfmTrainTitle.
  ///
  /// In en, this message translates to:
  /// **'Train Video Model (.dfm)'**
  String get dfmTrainTitle;

  /// No description provided for @dfmTrainHint.
  ///
  /// In en, this message translates to:
  /// **'Curate sharp gallery faces and train a reusable DeepFaceLab model for video Reface.'**
  String get dfmTrainHint;

  /// No description provided for @dfmPickPerson.
  ///
  /// In en, this message translates to:
  /// **'Choose person'**
  String get dfmPickPerson;

  /// No description provided for @dfmSharpFacesCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =0{No sharp faces found} =1{1 sharp face available} other{{count} sharp faces available}}'**
  String dfmSharpFacesCount(int count);

  /// No description provided for @dfmGlintPurityReady.
  ///
  /// In en, this message translates to:
  /// **'Enhanced face matching active ({count} faces)'**
  String dfmGlintPurityReady(int count);

  /// No description provided for @dfmArcFacePurity.
  ///
  /// In en, this message translates to:
  /// **'Standard face matching active'**
  String get dfmArcFacePurity;

  /// No description provided for @dfmArchitectureLabel.
  ///
  /// In en, this message translates to:
  /// **'Training architecture'**
  String get dfmArchitectureLabel;

  /// No description provided for @dfmArchAmp.
  ///
  /// In en, this message translates to:
  /// **'Universal (AMP)'**
  String get dfmArchAmp;

  /// No description provided for @dfmArchAmpDesc.
  ///
  /// In en, this message translates to:
  /// **'Train once, swap onto any target video.'**
  String get dfmArchAmpDesc;

  /// No description provided for @dfmArchSaehd.
  ///
  /// In en, this message translates to:
  /// **'Target-Specific (SAEHD)'**
  String get dfmArchSaehd;

  /// No description provided for @dfmArchSaehdDesc.
  ///
  /// In en, this message translates to:
  /// **'Tailored to one target video for maximum cinema likeness.'**
  String get dfmArchSaehdDesc;

  /// No description provided for @dfmPickTargetVideo.
  ///
  /// In en, this message translates to:
  /// **'Choose target video'**
  String get dfmPickTargetVideo;

  /// No description provided for @dfmResolutionLabel.
  ///
  /// In en, this message translates to:
  /// **'Resolution'**
  String get dfmResolutionLabel;

  /// No description provided for @dfmIterationsLabel.
  ///
  /// In en, this message translates to:
  /// **'Iterations'**
  String get dfmIterationsLabel;

  /// No description provided for @dfmModelNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Model name'**
  String get dfmModelNameLabel;

  /// No description provided for @dfmBuildFaceset.
  ///
  /// In en, this message translates to:
  /// **'Build faceset from gallery'**
  String get dfmBuildFaceset;

  /// No description provided for @dfmStartTraining.
  ///
  /// In en, this message translates to:
  /// **'Start .dfm training'**
  String get dfmStartTraining;

  /// No description provided for @dfmSavedFacesets.
  ///
  /// In en, this message translates to:
  /// **'Saved facesets'**
  String get dfmSavedFacesets;

  /// No description provided for @dfmSavedModels.
  ///
  /// In en, this message translates to:
  /// **'Saved .dfm models'**
  String get dfmSavedModels;

  /// No description provided for @dfmNoFacesets.
  ///
  /// In en, this message translates to:
  /// **'No facesets built for this person yet.'**
  String get dfmNoFacesets;

  /// No description provided for @dfmNoModels.
  ///
  /// In en, this message translates to:
  /// **'No trained .dfm models for this person yet.'**
  String get dfmNoModels;

  /// No description provided for @dfmUseInReface.
  ///
  /// In en, this message translates to:
  /// **'Use in Reface'**
  String get dfmUseInReface;

  /// No description provided for @dfmTrainUnavailable.
  ///
  /// In en, this message translates to:
  /// **'DeepFaceLab training is unavailable on this PC.'**
  String get dfmTrainUnavailable;

  /// No description provided for @dfmTrainVideoModelAction.
  ///
  /// In en, this message translates to:
  /// **'Train Video Model (.dfm)'**
  String get dfmTrainVideoModelAction;

  /// No description provided for @refacePhotoLoraMode.
  ///
  /// In en, this message translates to:
  /// **'Photorealistic (Face LoRA)'**
  String get refacePhotoLoraMode;

  /// No description provided for @refaceFastSwapMode.
  ///
  /// In en, this message translates to:
  /// **'Instant (Fast Swapper)'**
  String get refaceFastSwapMode;

  /// No description provided for @refaceDfmMode.
  ///
  /// In en, this message translates to:
  /// **'Trained Video Model (.dfm)'**
  String get refaceDfmMode;

  /// No description provided for @refaceChooseLora.
  ///
  /// In en, this message translates to:
  /// **'Trained Face LoRA'**
  String get refaceChooseLora;

  /// No description provided for @refaceLoraStrength.
  ///
  /// In en, this message translates to:
  /// **'Likeness / Strength'**
  String get refaceLoraStrength;

  /// No description provided for @refaceLoraWeight.
  ///
  /// In en, this message translates to:
  /// **'LoRA weight'**
  String get refaceLoraWeight;

  /// No description provided for @refaceLoraHybridSwap.
  ///
  /// In en, this message translates to:
  /// **'Anchor expression with quick swap'**
  String get refaceLoraHybridSwap;

  /// No description provided for @refaceLoraHybridSwapHint.
  ///
  /// In en, this message translates to:
  /// **'Preserves exact target gaze and expression before diffusion.'**
  String get refaceLoraHybridSwapHint;

  /// No description provided for @refaceTrainFaceLoraCta.
  ///
  /// In en, this message translates to:
  /// **'Train Face LoRA (~20 min)'**
  String get refaceTrainFaceLoraCta;

  /// No description provided for @refaceTrainFaceLoraHint.
  ///
  /// In en, this message translates to:
  /// **'For photorealistic lighting and natural face shape on photos, train a Face LoRA once.'**
  String get refaceTrainFaceLoraHint;

  /// No description provided for @refaceTrainDfmCta.
  ///
  /// In en, this message translates to:
  /// **'Train Video Model (.dfm)'**
  String get refaceTrainDfmCta;

  /// No description provided for @refaceTrainDfmHint.
  ///
  /// In en, this message translates to:
  /// **'Best video quality: train a .dfm model once for this person.'**
  String get refaceTrainDfmHint;

  /// No description provided for @refaceColorMatching.
  ///
  /// In en, this message translates to:
  /// **'Color matching'**
  String get refaceColorMatching;

  /// No description provided for @refaceColorMkl.
  ///
  /// In en, this message translates to:
  /// **'MKL Natural'**
  String get refaceColorMkl;

  /// No description provided for @refaceColorRct.
  ///
  /// In en, this message translates to:
  /// **'RCT Fast'**
  String get refaceColorRct;

  /// No description provided for @refaceColorNone.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get refaceColorNone;

  /// No description provided for @refacePhoneDfmPrefix.
  ///
  /// In en, this message translates to:
  /// **'Phone model'**
  String get refacePhoneDfmPrefix;

  /// No description provided for @refacePcDfmPrefix.
  ///
  /// In en, this message translates to:
  /// **'PC model'**
  String get refacePcDfmPrefix;

  /// No description provided for @controlCenter.
  ///
  /// In en, this message translates to:
  /// **'Control Center'**
  String get controlCenter;

  /// No description provided for @controlPcReady.
  ///
  /// In en, this message translates to:
  /// **'Ready'**
  String get controlPcReady;

  /// No description provided for @controlPcBusy.
  ///
  /// In en, this message translates to:
  /// **'Busy'**
  String get controlPcBusy;

  /// No description provided for @controlPcOffline.
  ///
  /// In en, this message translates to:
  /// **'Offline'**
  String get controlPcOffline;

  /// No description provided for @controlPcChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking connection'**
  String get controlPcChecking;

  /// No description provided for @controlActiveWork.
  ///
  /// In en, this message translates to:
  /// **'Active work'**
  String get controlActiveWork;

  /// No description provided for @controlNoActiveWork.
  ///
  /// In en, this message translates to:
  /// **'No active work'**
  String get controlNoActiveWork;

  /// No description provided for @controlHistory.
  ///
  /// In en, this message translates to:
  /// **'View history and failed items'**
  String get controlHistory;

  /// No description provided for @navSearch.
  ///
  /// In en, this message translates to:
  /// **'Search'**
  String get navSearch;

  /// No description provided for @searchLibraryHint.
  ///
  /// In en, this message translates to:
  /// **'People, outfits, or actions'**
  String get searchLibraryHint;

  /// No description provided for @searchEmpty.
  ///
  /// In en, this message translates to:
  /// **'Scan your library to discover collections'**
  String get searchEmpty;

  /// No description provided for @searchNoResults.
  ///
  /// In en, this message translates to:
  /// **'No matching people or collections'**
  String get searchNoResults;

  /// No description provided for @searchMovement.
  ///
  /// In en, this message translates to:
  /// **'Poses & movement'**
  String get searchMovement;

  /// No description provided for @searchPoses.
  ///
  /// In en, this message translates to:
  /// **'Poses'**
  String get searchPoses;

  /// No description provided for @searchGroupPoses.
  ///
  /// In en, this message translates to:
  /// **'Group poses'**
  String get searchGroupPoses;

  /// No description provided for @searchOutfits.
  ///
  /// In en, this message translates to:
  /// **'Outfits & colors'**
  String get searchOutfits;

  /// No description provided for @searchRegions.
  ///
  /// In en, this message translates to:
  /// **'Regions, marks & objects'**
  String get searchRegions;

  /// No description provided for @searchAreas.
  ///
  /// In en, this message translates to:
  /// **'Body areas'**
  String get searchAreas;

  /// No description provided for @searchMarks.
  ///
  /// In en, this message translates to:
  /// **'Tattoos & marks'**
  String get searchMarks;

  /// No description provided for @searchEquipment.
  ///
  /// In en, this message translates to:
  /// **'Equipment'**
  String get searchEquipment;

  /// No description provided for @searchActions.
  ///
  /// In en, this message translates to:
  /// **'Actions'**
  String get searchActions;

  /// No description provided for @searchAllBodies.
  ///
  /// In en, this message translates to:
  /// **'All bodies ({count})'**
  String searchAllBodies(int count);

  /// No description provided for @libraryAlbums.
  ///
  /// In en, this message translates to:
  /// **'Albums'**
  String get libraryAlbums;

  /// No description provided for @libraryUnanalyzedItems.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 unanalyzed item} other{{count} unanalyzed items}}'**
  String libraryUnanalyzedItems(int count);

  /// No description provided for @mediaDrawAnimeFace.
  ///
  /// In en, this message translates to:
  /// **'Draw anime face box'**
  String get mediaDrawAnimeFace;

  /// No description provided for @mediaOpenSystemPlayer.
  ///
  /// In en, this message translates to:
  /// **'Open in system player'**
  String get mediaOpenSystemPlayer;

  /// No description provided for @inspectorPeopleHere.
  ///
  /// In en, this message translates to:
  /// **'People in this file'**
  String get inspectorPeopleHere;

  /// No description provided for @inspectorLinksMarks.
  ///
  /// In en, this message translates to:
  /// **'Links & marks'**
  String get inspectorLinksMarks;

  /// No description provided for @inspectorCreateAi.
  ///
  /// In en, this message translates to:
  /// **'Create with AI'**
  String get inspectorCreateAi;

  /// No description provided for @inspectorFileDetails.
  ///
  /// In en, this message translates to:
  /// **'File details'**
  String get inspectorFileDetails;

  /// No description provided for @dfmAnyVideo.
  ///
  /// In en, this message translates to:
  /// **'Reusable across videos'**
  String get dfmAnyVideo;

  /// No description provided for @dfmOneVideo.
  ///
  /// In en, this message translates to:
  /// **'Tailored to one video'**
  String get dfmOneVideo;

  /// No description provided for @dfmActiveVideoTraining.
  ///
  /// In en, this message translates to:
  /// **'Active video training'**
  String get dfmActiveVideoTraining;

  /// No description provided for @inspectorDetections.
  ///
  /// In en, this message translates to:
  /// **'People & detections'**
  String get inspectorDetections;

  /// No description provided for @peopleAllIdentities.
  ///
  /// In en, this message translates to:
  /// **'All people and characters'**
  String get peopleAllIdentities;

  /// No description provided for @peopleGroupsSegment.
  ///
  /// In en, this message translates to:
  /// **'Groups'**
  String get peopleGroupsSegment;

  /// No description provided for @peopleReviewCount.
  ///
  /// In en, this message translates to:
  /// **'Review ({count})'**
  String peopleReviewCount(int count);

  /// No description provided for @profileMediaCount.
  ///
  /// In en, this message translates to:
  /// **'{photos, plural, =1{1 photo} other{{photos} photos}} · {videos, plural, =1{1 video} other{{videos} videos}}'**
  String profileMediaCount(int photos, int videos);

  /// No description provided for @peopleBackgroundCount.
  ///
  /// In en, this message translates to:
  /// **'Other & background ({count})'**
  String peopleBackgroundCount(int count);

  /// No description provided for @settingsPcEngine.
  ///
  /// In en, this message translates to:
  /// **'PC & AI engine'**
  String get settingsPcEngine;

  /// No description provided for @settingsActivity.
  ///
  /// In en, this message translates to:
  /// **'Activity'**
  String get settingsActivity;

  /// No description provided for @settingsActivityHint.
  ///
  /// In en, this message translates to:
  /// **'Scans and background tasks'**
  String get settingsActivityHint;

  /// No description provided for @settingsScanAlbums.
  ///
  /// In en, this message translates to:
  /// **'Scanning & albums'**
  String get settingsScanAlbums;

  /// No description provided for @scanPreferencesTitle.
  ///
  /// In en, this message translates to:
  /// **'Scan preferences'**
  String get scanPreferencesTitle;

  /// No description provided for @settingsSmartFolders.
  ///
  /// In en, this message translates to:
  /// **'Smart folders'**
  String get settingsSmartFolders;

  /// No description provided for @settingsFolderSyncOn.
  ///
  /// In en, this message translates to:
  /// **'Automatic folder sync on'**
  String get settingsFolderSyncOn;

  /// No description provided for @settingsFolderSyncOff.
  ///
  /// In en, this message translates to:
  /// **'Automatic folder sync off'**
  String get settingsFolderSyncOff;

  /// No description provided for @settingsPrivacyBackup.
  ///
  /// In en, this message translates to:
  /// **'Privacy, storage & backup'**
  String get settingsPrivacyBackup;

  /// No description provided for @settingsMaintenance.
  ///
  /// In en, this message translates to:
  /// **'Maintenance & diagnostics'**
  String get settingsMaintenance;

  /// No description provided for @settingsMaintenanceHint.
  ///
  /// In en, this message translates to:
  /// **'Repair detections and clean up the library'**
  String get settingsMaintenanceHint;

  /// No description provided for @settingsLicenses.
  ///
  /// In en, this message translates to:
  /// **'Licenses'**
  String get settingsLicenses;

  /// No description provided for @settingsAiAccuracy.
  ///
  /// In en, this message translates to:
  /// **'AI accuracy upgrades'**
  String get settingsAiAccuracy;

  /// No description provided for @settingsFaceAccuracy.
  ///
  /// In en, this message translates to:
  /// **'Face accuracy boost'**
  String get settingsFaceAccuracy;

  /// No description provided for @settingsBodyAccuracy.
  ///
  /// In en, this message translates to:
  /// **'Body matching boost'**
  String get settingsBodyAccuracy;

  /// No description provided for @settingsFaceAccuracyUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Your PC does not have the face upgrade installed.'**
  String get settingsFaceAccuracyUnavailable;

  /// No description provided for @settingsBodyAccuracyUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Your PC does not have the body upgrade installed.'**
  String get settingsBodyAccuracyUnavailable;

  /// No description provided for @studioTrainModel.
  ///
  /// In en, this message translates to:
  /// **'Train model'**
  String get studioTrainModel;

  /// No description provided for @studioTrainFaceHint.
  ///
  /// In en, this message translates to:
  /// **'Use face photos to build a model for face swaps.'**
  String get studioTrainFaceHint;

  /// No description provided for @studioTrainBodyHint.
  ///
  /// In en, this message translates to:
  /// **'Use full-body examples to generate new images.'**
  String get studioTrainBodyHint;

  /// No description provided for @studioTrainVideoHint.
  ///
  /// In en, this message translates to:
  /// **'Prepare a reusable model for video face swaps.'**
  String get studioTrainVideoHint;

  /// No description provided for @studioBrowseDatasets.
  ///
  /// In en, this message translates to:
  /// **'Browse existing datasets'**
  String get studioBrowseDatasets;

  /// No description provided for @studioDatasetHint.
  ///
  /// In en, this message translates to:
  /// **'Review examples or continue training.'**
  String get studioDatasetHint;

  /// No description provided for @studioSwapHint.
  ///
  /// In en, this message translates to:
  /// **'Swap faces in photos or videos'**
  String get studioSwapHint;

  /// No description provided for @studioPhotoEdit.
  ///
  /// In en, this message translates to:
  /// **'AI Photo Edit'**
  String get studioPhotoEdit;

  /// No description provided for @studioPhotoEditHint.
  ///
  /// In en, this message translates to:
  /// **'Remove, replace, or restyle'**
  String get studioPhotoEditHint;

  /// No description provided for @studioGenerateImages.
  ///
  /// In en, this message translates to:
  /// **'Generate'**
  String get studioGenerateImages;

  /// No description provided for @studioGenerateHint.
  ///
  /// In en, this message translates to:
  /// **'Create images with a trained model'**
  String get studioGenerateHint;

  /// No description provided for @studioTrainHint.
  ///
  /// In en, this message translates to:
  /// **'Build a photo or video model'**
  String get studioTrainHint;

  /// No description provided for @studioRestyle.
  ///
  /// In en, this message translates to:
  /// **'Restyle'**
  String get studioRestyle;

  /// No description provided for @studioYourCreations.
  ///
  /// In en, this message translates to:
  /// **'Your creations'**
  String get studioYourCreations;

  /// No description provided for @studioCreationsResults.
  ///
  /// In en, this message translates to:
  /// **'Results'**
  String get studioCreationsResults;

  /// No description provided for @studioCreationsModels.
  ///
  /// In en, this message translates to:
  /// **'Models'**
  String get studioCreationsModels;

  /// No description provided for @studioCreationsDatasets.
  ///
  /// In en, this message translates to:
  /// **'Datasets'**
  String get studioCreationsDatasets;

  /// No description provided for @studioNoModels.
  ///
  /// In en, this message translates to:
  /// **'No trained models yet'**
  String get studioNoModels;

  /// No description provided for @studioPhotoModel.
  ///
  /// In en, this message translates to:
  /// **'Photo and generation'**
  String get studioPhotoModel;

  /// No description provided for @photoEditChoosePhoto.
  ///
  /// In en, this message translates to:
  /// **'Choose a photo'**
  String get photoEditChoosePhoto;

  /// No description provided for @photoEditRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get photoEditRemove;

  /// No description provided for @photoEditReplace.
  ///
  /// In en, this message translates to:
  /// **'Replace'**
  String get photoEditReplace;

  /// No description provided for @refaceSourceStep.
  ///
  /// In en, this message translates to:
  /// **'Source face'**
  String get refaceSourceStep;

  /// No description provided for @refaceRenderStep.
  ///
  /// In en, this message translates to:
  /// **'Quality & render'**
  String get refaceRenderStep;

  /// No description provided for @refaceStartSwap.
  ///
  /// In en, this message translates to:
  /// **'Start Face Swap'**
  String get refaceStartSwap;

  /// No description provided for @refacePreviewThreeSeconds.
  ///
  /// In en, this message translates to:
  /// **'Preview (3s)'**
  String get refacePreviewThreeSeconds;

  /// No description provided for @refaceProSettings.
  ///
  /// In en, this message translates to:
  /// **'Pro Settings'**
  String get refaceProSettings;

  /// No description provided for @refaceSmartAuto.
  ///
  /// In en, this message translates to:
  /// **'Smart Auto · {method}'**
  String refaceSmartAuto(String method);

  /// No description provided for @refaceChangeIdentity.
  ///
  /// In en, this message translates to:
  /// **'Change'**
  String get refaceChangeIdentity;

  /// No description provided for @refaceAutomaticIdentity.
  ///
  /// In en, this message translates to:
  /// **'Smart Auto'**
  String get refaceAutomaticIdentity;

  /// No description provided for @profileMedia.
  ///
  /// In en, this message translates to:
  /// **'Media'**
  String get profileMedia;

  /// No description provided for @profileIdentityModels.
  ///
  /// In en, this message translates to:
  /// **'Identity & models'**
  String get profileIdentityModels;

  /// No description provided for @profileIdentityTools.
  ///
  /// In en, this message translates to:
  /// **'Identity tools'**
  String get profileIdentityTools;

  /// No description provided for @profileAiModels.
  ///
  /// In en, this message translates to:
  /// **'AI models'**
  String get profileAiModels;

  /// No description provided for @profileSmartFolder.
  ///
  /// In en, this message translates to:
  /// **'Smart folder'**
  String get profileSmartFolder;

  /// No description provided for @profileSavedIdentities.
  ///
  /// In en, this message translates to:
  /// **'Saved identities'**
  String get profileSavedIdentities;

  /// No description provided for @profileActivities.
  ///
  /// In en, this message translates to:
  /// **'Activities in media'**
  String get profileActivities;

  /// No description provided for @profileCollectMore.
  ///
  /// In en, this message translates to:
  /// **'Collect more'**
  String get profileCollectMore;

  /// No description provided for @profileCreateAi.
  ///
  /// In en, this message translates to:
  /// **'Create AI'**
  String get profileCreateAi;

  /// No description provided for @profileMore.
  ///
  /// In en, this message translates to:
  /// **'More'**
  String get profileMore;

  /// No description provided for @profileSwap.
  ///
  /// In en, this message translates to:
  /// **'Face Swap'**
  String get profileSwap;

  /// No description provided for @profileTrainFace.
  ///
  /// In en, this message translates to:
  /// **'Train face model'**
  String get profileTrainFace;

  /// No description provided for @profileTrainBody.
  ///
  /// In en, this message translates to:
  /// **'Train full-body model'**
  String get profileTrainBody;

  /// No description provided for @profileVideoModel.
  ///
  /// In en, this message translates to:
  /// **'Video model'**
  String get profileVideoModel;

  /// No description provided for @activityScanningCount.
  ///
  /// In en, this message translates to:
  /// **'Scanning {done} / {total}'**
  String activityScanningCount(int done, int total);

  /// No description provided for @activityUpgradingFaces.
  ///
  /// In en, this message translates to:
  /// **'Upgrading faces'**
  String get activityUpgradingFaces;

  /// No description provided for @activityUpgradingBodies.
  ///
  /// In en, this message translates to:
  /// **'Upgrading bodies'**
  String get activityUpgradingBodies;

  /// No description provided for @activityUpgradingPositions.
  ///
  /// In en, this message translates to:
  /// **'Analyzing positions'**
  String get activityUpgradingPositions;

  /// No description provided for @magicOrganizeTitle.
  ///
  /// In en, this message translates to:
  /// **'Magic Organize'**
  String get magicOrganizeTitle;

  /// No description provided for @magicOrganizeHint.
  ///
  /// In en, this message translates to:
  /// **'Hide crowd background faces, focus Review on main people, and rebuild groups with dual-model precision.'**
  String get magicOrganizeHint;

  /// No description provided for @magicOrganizeRunningTitle.
  ///
  /// In en, this message translates to:
  /// **'Organizing your library…'**
  String get magicOrganizeRunningTitle;

  /// No description provided for @magicOrganizeStepPrepare.
  ///
  /// In en, this message translates to:
  /// **'Checking what’s in Review…'**
  String get magicOrganizeStepPrepare;

  /// No description provided for @magicOrganizeStepClean.
  ///
  /// In en, this message translates to:
  /// **'Hiding tiny and crowd background faces…'**
  String get magicOrganizeStepClean;

  /// No description provided for @magicOrganizeStepFocus.
  ///
  /// In en, this message translates to:
  /// **'Focusing Review on main people…'**
  String get magicOrganizeStepFocus;

  /// No description provided for @magicOrganizeStepOrganize.
  ///
  /// In en, this message translates to:
  /// **'Grouping faces, linking bodies, and auditing…'**
  String get magicOrganizeStepOrganize;

  /// No description provided for @magicOrganizeStepWait.
  ///
  /// In en, this message translates to:
  /// **'Waiting for current library work to finish…'**
  String get magicOrganizeStepWait;

  /// No description provided for @magicOrganizeStepPrepareGroups.
  ///
  /// In en, this message translates to:
  /// **'Preparing saved face groups for matching…'**
  String get magicOrganizeStepPrepareGroups;

  /// No description provided for @magicOrganizeStepGroupFaces.
  ///
  /// In en, this message translates to:
  /// **'Grouping similar faces with the PC…'**
  String get magicOrganizeStepGroupFaces;

  /// No description provided for @magicOrganizeStepLinkBodies.
  ///
  /// In en, this message translates to:
  /// **'Matching body detections to people…'**
  String get magicOrganizeStepLinkBodies;

  /// No description provided for @magicOrganizeStepUpdateReview.
  ///
  /// In en, this message translates to:
  /// **'Checking matches and updating Review…'**
  String get magicOrganizeStepUpdateReview;

  /// No description provided for @magicOrganizeStepFinish.
  ///
  /// In en, this message translates to:
  /// **'Summarizing changes…'**
  String get magicOrganizeStepFinish;

  /// No description provided for @magicOrganizeStepCounter.
  ///
  /// In en, this message translates to:
  /// **'Step {step} of {total}'**
  String magicOrganizeStepCounter(int step, int total);

  /// No description provided for @magicOrganizeNeedsPc.
  ///
  /// In en, this message translates to:
  /// **'Connect to the PC to finish Magic Organize. Local cleanup and Focus mode were still applied.'**
  String get magicOrganizeNeedsPc;

  /// No description provided for @magicOrganizeFailed.
  ///
  /// In en, this message translates to:
  /// **'Magic Organize could not finish.'**
  String get magicOrganizeFailed;

  /// No description provided for @magicOrganizeSummaryReview.
  ///
  /// In en, this message translates to:
  /// **'Magic Organize: Review {before} → {after}'**
  String magicOrganizeSummaryReview(int before, int after);

  /// No description provided for @magicOrganizeSummaryDetails.
  ///
  /// In en, this message translates to:
  /// **'{assigned} grouped · {merged} merged · {bodies} bodies · {hidden} hidden'**
  String magicOrganizeSummaryDetails(
    int assigned,
    int merged,
    int bodies,
    int hidden,
  );

  /// No description provided for @magicOrganizeAlreadyClean.
  ///
  /// In en, this message translates to:
  /// **'Library is already cleanly organized ({review} in Review).'**
  String magicOrganizeAlreadyClean(int review);

  /// No description provided for @magicOrganizeAfterGlintCta.
  ///
  /// In en, this message translates to:
  /// **'Magic Organize now'**
  String get magicOrganizeAfterGlintCta;

  /// No description provided for @cascadeLearnedTitle.
  ///
  /// In en, this message translates to:
  /// **'Auto-learned from your decisions'**
  String get cascadeLearnedTitle;

  /// No description provided for @cascadeLearnedReviewReduced.
  ///
  /// In en, this message translates to:
  /// **'Review −{count}'**
  String cascadeLearnedReviewReduced(int count);

  /// No description provided for @cascadeLearnedFaces.
  ///
  /// In en, this message translates to:
  /// **'+{count} faces'**
  String cascadeLearnedFaces(int count);

  /// No description provided for @cascadeLearnedMerged.
  ///
  /// In en, this message translates to:
  /// **'{count} merged'**
  String cascadeLearnedMerged(int count);

  /// No description provided for @cascadeLearnedBodies.
  ///
  /// In en, this message translates to:
  /// **'+{count} bodies'**
  String cascadeLearnedBodies(int count);

  /// No description provided for @smartCollectTabFaces.
  ///
  /// In en, this message translates to:
  /// **'Faces ({count})'**
  String smartCollectTabFaces(int count);

  /// No description provided for @smartCollectBodiesTab.
  ///
  /// In en, this message translates to:
  /// **'Bodies & Exposed'**
  String get smartCollectBodiesTab;

  /// No description provided for @smartCollectTabBodies.
  ///
  /// In en, this message translates to:
  /// **'Bodies & Exposed ({count})'**
  String smartCollectTabBodies(int count);

  /// No description provided for @smartCollectBodiesSession.
  ///
  /// In en, this message translates to:
  /// **'Same session ({count})'**
  String smartCollectBodiesSession(int count);

  /// No description provided for @smartCollectBodiesStrong.
  ///
  /// In en, this message translates to:
  /// **'Strong match ({count})'**
  String smartCollectBodiesStrong(int count);

  /// No description provided for @smartCollectBodiesPossible.
  ///
  /// In en, this message translates to:
  /// **'Possible ({count})'**
  String smartCollectBodiesPossible(int count);

  /// No description provided for @smartCollectConfirmBodies.
  ///
  /// In en, this message translates to:
  /// **'Confirm & Link ({count})'**
  String smartCollectConfirmBodies(int count);

  /// No description provided for @smartCollectBodiesAddedSummary.
  ///
  /// In en, this message translates to:
  /// **'Linked {linked} bodies · {remaining} same-session left'**
  String smartCollectBodiesAddedSummary(int linked, int remaining);

  /// No description provided for @smartCollectBodiesEmpty.
  ///
  /// In en, this message translates to:
  /// **'No matching faceless bodies here'**
  String get smartCollectBodiesEmpty;

  /// No description provided for @smartCollectBodiesEmptyBody.
  ///
  /// In en, this message translates to:
  /// **'All matching faceless or exposed bodies for this band are already linked or reviewed.'**
  String get smartCollectBodiesEmptyBody;

  /// No description provided for @smartCollectBodiesNoFingerprintBody.
  ///
  /// In en, this message translates to:
  /// **'Run Body & Exposed Fingerprint upgrade in Settings and confirm a few photos with visible bodies to match faceless and bare-skin shots.'**
  String get smartCollectBodiesNoFingerprintBody;

  /// No description provided for @bodyReasonVideo.
  ///
  /// In en, this message translates to:
  /// **'Video'**
  String get bodyReasonVideo;

  /// No description provided for @bodyReasonSession.
  ///
  /// In en, this message translates to:
  /// **'Session'**
  String get bodyReasonSession;

  /// No description provided for @bodyReasonChest.
  ///
  /// In en, this message translates to:
  /// **'Chest'**
  String get bodyReasonChest;

  /// No description provided for @bodyReasonLower.
  ///
  /// In en, this message translates to:
  /// **'Lower'**
  String get bodyReasonLower;

  /// No description provided for @bodyReasonOsnet.
  ///
  /// In en, this message translates to:
  /// **'Body'**
  String get bodyReasonOsnet;

  /// No description provided for @bodyReasonSkin.
  ///
  /// In en, this message translates to:
  /// **'Skin'**
  String get bodyReasonSkin;

  /// No description provided for @bodyReasonMoles.
  ///
  /// In en, this message translates to:
  /// **'Moles'**
  String get bodyReasonMoles;

  /// No description provided for @bodyUpgradeTitle.
  ///
  /// In en, this message translates to:
  /// **'Upgrade body & exposed fingerprints (DINOv2)'**
  String get bodyUpgradeTitle;

  /// No description provided for @bodyUpgradeBadgeReady.
  ///
  /// In en, this message translates to:
  /// **'DINOv2 ready'**
  String get bodyUpgradeBadgeReady;

  /// No description provided for @bodyUpgradeNoPhotos.
  ///
  /// In en, this message translates to:
  /// **'No scanned photos to upgrade yet.'**
  String get bodyUpgradeNoPhotos;

  /// No description provided for @bodyUpgradeAllDone.
  ///
  /// In en, this message translates to:
  /// **'All {total} photos have body & exposed fingerprints.'**
  String bodyUpgradeAllDone(int total);

  /// No description provided for @bodyUpgradeProgress.
  ///
  /// In en, this message translates to:
  /// **'{upgraded} of {total} photos upgraded (includes close-ups)'**
  String bodyUpgradeProgress(int upgraded, int total);

  /// No description provided for @bodyUpgradeNeedsPc.
  ///
  /// In en, this message translates to:
  /// **'Connect to your PC to extract body & exposed-region fingerprints.'**
  String get bodyUpgradeNeedsPc;

  /// No description provided for @bodyUpgradeModelMissing.
  ///
  /// In en, this message translates to:
  /// **'NudeNet or DINOv2 model is not installed on the PC.'**
  String get bodyUpgradeModelMissing;

  /// No description provided for @bodyUpgradeStart.
  ///
  /// In en, this message translates to:
  /// **'Upgrade bodies'**
  String get bodyUpgradeStart;

  /// No description provided for @upgradeSkippedHint.
  ///
  /// In en, this message translates to:
  /// **'{count} skipped (original file missing or unreadable)'**
  String upgradeSkippedHint(int count);

  /// No description provided for @upgradeRetrySkipped.
  ///
  /// In en, this message translates to:
  /// **'Retry skipped'**
  String get upgradeRetrySkipped;

  /// No description provided for @poseTagStandingStraight.
  ///
  /// In en, this message translates to:
  /// **'Standing straight'**
  String get poseTagStandingStraight;

  /// No description provided for @poseTagStandingWide.
  ///
  /// In en, this message translates to:
  /// **'Wide stance'**
  String get poseTagStandingWide;

  /// No description provided for @poseTagStandingLeaning.
  ///
  /// In en, this message translates to:
  /// **'Leaning stance'**
  String get poseTagStandingLeaning;

  /// No description provided for @poseTagStandingStride.
  ///
  /// In en, this message translates to:
  /// **'Stride / walking'**
  String get poseTagStandingStride;

  /// No description provided for @poseTagStandingOneLeg.
  ///
  /// In en, this message translates to:
  /// **'One leg raised'**
  String get poseTagStandingOneLeg;

  /// No description provided for @poseTagSittingUpright.
  ///
  /// In en, this message translates to:
  /// **'Sitting upright'**
  String get poseTagSittingUpright;

  /// No description provided for @poseTagSittingReclined.
  ///
  /// In en, this message translates to:
  /// **'Reclined sitting'**
  String get poseTagSittingReclined;

  /// No description provided for @poseTagSittingForward.
  ///
  /// In en, this message translates to:
  /// **'Leaning forward'**
  String get poseTagSittingForward;

  /// No description provided for @poseTagSittingLegsApart.
  ///
  /// In en, this message translates to:
  /// **'Sitting legs apart'**
  String get poseTagSittingLegsApart;

  /// No description provided for @poseTagSittingLegsCrossed.
  ///
  /// In en, this message translates to:
  /// **'Legs crossed'**
  String get poseTagSittingLegsCrossed;

  /// No description provided for @poseTagSittingFloor.
  ///
  /// In en, this message translates to:
  /// **'Sitting on floor'**
  String get poseTagSittingFloor;

  /// No description provided for @poseTagLyingSupine.
  ///
  /// In en, this message translates to:
  /// **'On back'**
  String get poseTagLyingSupine;

  /// No description provided for @poseTagLyingProne.
  ///
  /// In en, this message translates to:
  /// **'On stomach'**
  String get poseTagLyingProne;

  /// No description provided for @poseTagLyingSide.
  ///
  /// In en, this message translates to:
  /// **'On side'**
  String get poseTagLyingSide;

  /// No description provided for @poseTagLyingPropped.
  ///
  /// In en, this message translates to:
  /// **'Propped up'**
  String get poseTagLyingPropped;

  /// No description provided for @poseTagLyingLegsBent.
  ///
  /// In en, this message translates to:
  /// **'Lying legs bent'**
  String get poseTagLyingLegsBent;

  /// No description provided for @poseTagLyingLegsUp.
  ///
  /// In en, this message translates to:
  /// **'Legs raised'**
  String get poseTagLyingLegsUp;

  /// No description provided for @poseTagLyingLegsSpread.
  ///
  /// In en, this message translates to:
  /// **'Lying legs apart'**
  String get poseTagLyingLegsSpread;

  /// No description provided for @poseTagBentForward.
  ///
  /// In en, this message translates to:
  /// **'Bent forward'**
  String get poseTagBentForward;

  /// No description provided for @poseTagBentDeep.
  ///
  /// In en, this message translates to:
  /// **'Deep bend'**
  String get poseTagBentDeep;

  /// No description provided for @poseTagSquatting.
  ///
  /// In en, this message translates to:
  /// **'Squatting'**
  String get poseTagSquatting;

  /// No description provided for @poseTagKneeling.
  ///
  /// In en, this message translates to:
  /// **'Kneeling'**
  String get poseTagKneeling;

  /// No description provided for @poseTagAllFours.
  ///
  /// In en, this message translates to:
  /// **'All fours'**
  String get poseTagAllFours;

  /// No description provided for @poseTagArchedBack.
  ///
  /// In en, this message translates to:
  /// **'Arched back'**
  String get poseTagArchedBack;

  /// No description provided for @poseTagThreeQuarter.
  ///
  /// In en, this message translates to:
  /// **'Three-quarter'**
  String get poseTagThreeQuarter;

  /// No description provided for @poseTagProfileLeft.
  ///
  /// In en, this message translates to:
  /// **'Profile left'**
  String get poseTagProfileLeft;

  /// No description provided for @poseTagProfileRight.
  ///
  /// In en, this message translates to:
  /// **'Profile right'**
  String get poseTagProfileRight;

  /// No description provided for @poseTagOverShoulder.
  ///
  /// In en, this message translates to:
  /// **'Over shoulder'**
  String get poseTagOverShoulder;

  /// No description provided for @poseTagUpsideDown.
  ///
  /// In en, this message translates to:
  /// **'Upside down'**
  String get poseTagUpsideDown;

  /// No description provided for @poseTagLegsTogether.
  ///
  /// In en, this message translates to:
  /// **'Legs together'**
  String get poseTagLegsTogether;

  /// No description provided for @poseTagLegsApart.
  ///
  /// In en, this message translates to:
  /// **'Legs apart'**
  String get poseTagLegsApart;

  /// No description provided for @poseTagLegsCrossed.
  ///
  /// In en, this message translates to:
  /// **'Legs crossed'**
  String get poseTagLegsCrossed;

  /// No description provided for @poseTagKneesBent.
  ///
  /// In en, this message translates to:
  /// **'Knees bent'**
  String get poseTagKneesBent;

  /// No description provided for @poseTagOneKneeUp.
  ///
  /// In en, this message translates to:
  /// **'One knee up'**
  String get poseTagOneKneeUp;

  /// No description provided for @poseTagSplitsStraddle.
  ///
  /// In en, this message translates to:
  /// **'Splits / straddle'**
  String get poseTagSplitsStraddle;

  /// No description provided for @poseTagLegRaised.
  ///
  /// In en, this message translates to:
  /// **'Leg raised'**
  String get poseTagLegRaised;

  /// No description provided for @poseTagHandsBehindHead.
  ///
  /// In en, this message translates to:
  /// **'Hands behind head'**
  String get poseTagHandsBehindHead;

  /// No description provided for @poseTagArmsCrossed.
  ///
  /// In en, this message translates to:
  /// **'Arms crossed'**
  String get poseTagArmsCrossed;

  /// No description provided for @poseTagHandToFace.
  ///
  /// In en, this message translates to:
  /// **'Hand to face'**
  String get poseTagHandToFace;

  /// No description provided for @poseTagHandsTogether.
  ///
  /// In en, this message translates to:
  /// **'Hands together'**
  String get poseTagHandsTogether;

  /// No description provided for @poseTagArmsDown.
  ///
  /// In en, this message translates to:
  /// **'Arms down'**
  String get poseTagArmsDown;

  /// No description provided for @poseTagHandsOnThighs.
  ///
  /// In en, this message translates to:
  /// **'Hands on thighs'**
  String get poseTagHandsOnThighs;

  /// No description provided for @poseTagArmsSupporting.
  ///
  /// In en, this message translates to:
  /// **'Arms supporting'**
  String get poseTagArmsSupporting;

  /// No description provided for @poseTagExtentFull.
  ///
  /// In en, this message translates to:
  /// **'Full body'**
  String get poseTagExtentFull;

  /// No description provided for @poseTagExtentKnee.
  ///
  /// In en, this message translates to:
  /// **'Knee-up'**
  String get poseTagExtentKnee;

  /// No description provided for @poseTagExtentUpper.
  ///
  /// In en, this message translates to:
  /// **'Upper body'**
  String get poseTagExtentUpper;

  /// No description provided for @poseTagExtentCloseup.
  ///
  /// In en, this message translates to:
  /// **'Close-up'**
  String get poseTagExtentCloseup;

  /// No description provided for @groupTagDuo.
  ///
  /// In en, this message translates to:
  /// **'Duo'**
  String get groupTagDuo;

  /// No description provided for @groupTagCloseContact.
  ///
  /// In en, this message translates to:
  /// **'Close contact'**
  String get groupTagCloseContact;

  /// No description provided for @groupTagSideBySideSitting.
  ///
  /// In en, this message translates to:
  /// **'Sitting together'**
  String get groupTagSideBySideSitting;

  /// No description provided for @groupTagMixedHeights.
  ///
  /// In en, this message translates to:
  /// **'Mixed heights'**
  String get groupTagMixedHeights;

  /// No description provided for @groupTagFacingEachOther.
  ///
  /// In en, this message translates to:
  /// **'Facing each other'**
  String get groupTagFacingEachOther;

  /// No description provided for @groupTagOneBehindOther.
  ///
  /// In en, this message translates to:
  /// **'One behind other'**
  String get groupTagOneBehindOther;

  /// No description provided for @poseAiOnBed.
  ///
  /// In en, this message translates to:
  /// **'On bed'**
  String get poseAiOnBed;

  /// No description provided for @poseAiOnCouch.
  ///
  /// In en, this message translates to:
  /// **'On couch'**
  String get poseAiOnCouch;

  /// No description provided for @poseAiOnChair.
  ///
  /// In en, this message translates to:
  /// **'On chair'**
  String get poseAiOnChair;

  /// No description provided for @poseAiOnFloor.
  ///
  /// In en, this message translates to:
  /// **'On floor'**
  String get poseAiOnFloor;

  /// No description provided for @poseAiAgainstWall.
  ///
  /// In en, this message translates to:
  /// **'Against wall'**
  String get poseAiAgainstWall;

  /// No description provided for @poseAiInWater.
  ///
  /// In en, this message translates to:
  /// **'In water'**
  String get poseAiInWater;

  /// No description provided for @poseAiMirrorSelfie.
  ///
  /// In en, this message translates to:
  /// **'Mirror selfie'**
  String get poseAiMirrorSelfie;

  /// No description provided for @poseAiOutdoors.
  ///
  /// In en, this message translates to:
  /// **'Outdoors'**
  String get poseAiOutdoors;

  /// No description provided for @poseAiKneeling.
  ///
  /// In en, this message translates to:
  /// **'AI: Kneeling'**
  String get poseAiKneeling;

  /// No description provided for @poseAiAllFours.
  ///
  /// In en, this message translates to:
  /// **'AI: All fours'**
  String get poseAiAllFours;

  /// No description provided for @poseAiSquatting.
  ///
  /// In en, this message translates to:
  /// **'AI: Squatting'**
  String get poseAiSquatting;

  /// No description provided for @poseAiLyingBack.
  ///
  /// In en, this message translates to:
  /// **'AI: On back'**
  String get poseAiLyingBack;

  /// No description provided for @poseAiLyingStomach.
  ///
  /// In en, this message translates to:
  /// **'AI: On stomach'**
  String get poseAiLyingStomach;

  /// No description provided for @poseAiLyingSide.
  ///
  /// In en, this message translates to:
  /// **'AI: On side'**
  String get poseAiLyingSide;

  /// No description provided for @poseAiBendingOver.
  ///
  /// In en, this message translates to:
  /// **'AI: Bending over'**
  String get poseAiBendingOver;

  /// No description provided for @poseAiSittingFloor.
  ///
  /// In en, this message translates to:
  /// **'AI: On floor'**
  String get poseAiSittingFloor;

  /// No description provided for @poseAiStraddling.
  ///
  /// In en, this message translates to:
  /// **'AI: Straddling'**
  String get poseAiStraddling;

  /// No description provided for @poseAiStretching.
  ///
  /// In en, this message translates to:
  /// **'AI: Stretching'**
  String get poseAiStretching;

  /// No description provided for @poseAiEmbracing.
  ///
  /// In en, this message translates to:
  /// **'AI: Embracing'**
  String get poseAiEmbracing;

  /// No description provided for @poseAiLookingBack.
  ///
  /// In en, this message translates to:
  /// **'AI: Looking back'**
  String get poseAiLookingBack;

  /// No description provided for @poseFamilyStanding.
  ///
  /// In en, this message translates to:
  /// **'Standing'**
  String get poseFamilyStanding;

  /// No description provided for @poseFamilySitting.
  ///
  /// In en, this message translates to:
  /// **'Sitting'**
  String get poseFamilySitting;

  /// No description provided for @poseFamilyLying.
  ///
  /// In en, this message translates to:
  /// **'Lying'**
  String get poseFamilyLying;

  /// No description provided for @poseFamilyLowBending.
  ///
  /// In en, this message translates to:
  /// **'Low & Bending'**
  String get poseFamilyLowBending;

  /// No description provided for @poseFamilyOther.
  ///
  /// In en, this message translates to:
  /// **'Other / Unclassified'**
  String get poseFamilyOther;

  /// No description provided for @poseFamilyUpperOnly.
  ///
  /// In en, this message translates to:
  /// **'Upper Body Only'**
  String get poseFamilyUpperOnly;

  /// No description provided for @poseDimensionPosture.
  ///
  /// In en, this message translates to:
  /// **'Posture'**
  String get poseDimensionPosture;

  /// No description provided for @poseDimensionOrientation.
  ///
  /// In en, this message translates to:
  /// **'Orientation'**
  String get poseDimensionOrientation;

  /// No description provided for @poseDimensionLegs.
  ///
  /// In en, this message translates to:
  /// **'Legs'**
  String get poseDimensionLegs;

  /// No description provided for @poseDimensionArms.
  ///
  /// In en, this message translates to:
  /// **'Arms'**
  String get poseDimensionArms;

  /// No description provided for @poseDimensionFraming.
  ///
  /// In en, this message translates to:
  /// **'Framing'**
  String get poseDimensionFraming;

  /// No description provided for @poseDimensionAiContext.
  ///
  /// In en, this message translates to:
  /// **'AI Context'**
  String get poseDimensionAiContext;

  /// No description provided for @poseDimensionAiPosture.
  ///
  /// In en, this message translates to:
  /// **'AI Posture'**
  String get poseDimensionAiPosture;

  /// No description provided for @poseClusterUnnamedTitle.
  ///
  /// In en, this message translates to:
  /// **'Unnamed Pose #{index}'**
  String poseClusterUnnamedTitle(int index);

  /// No description provided for @poseAutoGroupsTitle.
  ///
  /// In en, this message translates to:
  /// **'Auto-discovered groups'**
  String get poseAutoGroupsTitle;

  /// No description provided for @poseSeeAllUnnamed.
  ///
  /// In en, this message translates to:
  /// **'See all unnamed ({count})'**
  String poseSeeAllUnnamed(int count);

  /// No description provided for @poseUnnamedTitle.
  ///
  /// In en, this message translates to:
  /// **'Unnamed Auto-Poses'**
  String get poseUnnamedTitle;

  /// No description provided for @poseNameThisPose.
  ///
  /// In en, this message translates to:
  /// **'Name this pose'**
  String get poseNameThisPose;

  /// No description provided for @poseHideGroup.
  ///
  /// In en, this message translates to:
  /// **'Hide group'**
  String get poseHideGroup;

  /// No description provided for @poseMergeGroup.
  ///
  /// In en, this message translates to:
  /// **'Merge into…'**
  String get poseMergeGroup;

  /// No description provided for @poseRefreshGroups.
  ///
  /// In en, this message translates to:
  /// **'Refresh auto-groups'**
  String get poseRefreshGroups;

  /// No description provided for @poseFiltersCount.
  ///
  /// In en, this message translates to:
  /// **'Filters ({count})'**
  String poseFiltersCount(int count);

  /// No description provided for @poseClearFilters.
  ///
  /// In en, this message translates to:
  /// **'Clear filters'**
  String get poseClearFilters;

  /// No description provided for @poseShowingOf.
  ///
  /// In en, this message translates to:
  /// **'Showing {shown} of {total} bodies'**
  String poseShowingOf(int shown, int total);

  /// No description provided for @poseSearchHint.
  ///
  /// In en, this message translates to:
  /// **'Search poses or descriptions…'**
  String get poseSearchHint;

  /// No description provided for @poseNamedPromoted.
  ///
  /// In en, this message translates to:
  /// **'Saved as “{name}”'**
  String poseNamedPromoted(String name);

  /// No description provided for @poseGroupHidden.
  ///
  /// In en, this message translates to:
  /// **'Group hidden'**
  String get poseGroupHidden;

  /// No description provided for @poseSubPositionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Sub-positions'**
  String get poseSubPositionsTitle;

  /// No description provided for @poseNoClusters.
  ///
  /// In en, this message translates to:
  /// **'No unnamed sub-groups here yet.'**
  String get poseNoClusters;

  /// No description provided for @poseSemanticsUpgradeTitle.
  ///
  /// In en, this message translates to:
  /// **'Detailed position AI upgrade (Florence-2)'**
  String get poseSemanticsUpgradeTitle;

  /// No description provided for @poseSemanticsUpgradeBadgeReady.
  ///
  /// In en, this message translates to:
  /// **'Florence-2 ready'**
  String get poseSemanticsUpgradeBadgeReady;

  /// No description provided for @poseSemanticsUpgradeNoBodies.
  ///
  /// In en, this message translates to:
  /// **'No scanned bodies to analyze yet.'**
  String get poseSemanticsUpgradeNoBodies;

  /// No description provided for @poseSemanticsUpgradeAllDone.
  ///
  /// In en, this message translates to:
  /// **'All {total} bodies have AI position tags & summaries.'**
  String poseSemanticsUpgradeAllDone(int total);

  /// No description provided for @poseSemanticsUpgradeProgress.
  ///
  /// In en, this message translates to:
  /// **'{done} of {total} bodies analyzed'**
  String poseSemanticsUpgradeProgress(int done, int total);

  /// No description provided for @poseSemanticsUpgradeNeedsPc.
  ///
  /// In en, this message translates to:
  /// **'Connect to your PC to analyze detailed positions & surfaces.'**
  String get poseSemanticsUpgradeNeedsPc;

  /// No description provided for @poseSemanticsUpgradeModelMissing.
  ///
  /// In en, this message translates to:
  /// **'Florence-2 pose model is not installed on the PC.'**
  String get poseSemanticsUpgradeModelMissing;

  /// No description provided for @poseSemanticsUpgradeStart.
  ///
  /// In en, this message translates to:
  /// **'Upgrade positions'**
  String get poseSemanticsUpgradeStart;

  /// No description provided for @poseSemanticsBrowseCta.
  ///
  /// In en, this message translates to:
  /// **'Browse Detailed Positions'**
  String get poseSemanticsBrowseCta;

  /// No description provided for @queueAdd.
  ///
  /// In en, this message translates to:
  /// **'Add to queue'**
  String get queueAdd;

  /// No description provided for @queuePositionChip.
  ///
  /// In en, this message translates to:
  /// **'Queued (#{position})'**
  String queuePositionChip(int position);

  /// No description provided for @queueUpNext.
  ///
  /// In en, this message translates to:
  /// **'Up next ({count})'**
  String queueUpNext(int count);

  /// No description provided for @queueRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get queueRemove;

  /// No description provided for @queueMoveUp.
  ///
  /// In en, this message translates to:
  /// **'Move up'**
  String get queueMoveUp;

  /// No description provided for @queueClear.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get queueClear;

  /// No description provided for @queueResume.
  ///
  /// In en, this message translates to:
  /// **'Resume queue'**
  String get queueResume;

  /// No description provided for @queueAddedSnack.
  ///
  /// In en, this message translates to:
  /// **'Added to queue (#{position})'**
  String queueAddedSnack(int position);

  /// No description provided for @queueAlreadyQueuedSnack.
  ///
  /// In en, this message translates to:
  /// **'Already in queue (#{position})'**
  String queueAlreadyQueuedSnack(int position);

  /// No description provided for @queueScan.
  ///
  /// In en, this message translates to:
  /// **'Queue scan'**
  String get queueScan;

  /// No description provided for @queueMagicOrganize.
  ///
  /// In en, this message translates to:
  /// **'Queue Magic Organize'**
  String get queueMagicOrganize;

  /// No description provided for @queueWaitingForPc.
  ///
  /// In en, this message translates to:
  /// **'Waiting for PC…'**
  String get queueWaitingForPc;

  /// No description provided for @queueTaskScan.
  ///
  /// In en, this message translates to:
  /// **'Scan photos'**
  String get queueTaskScan;

  /// No description provided for @queueTaskFaceUpgrade.
  ///
  /// In en, this message translates to:
  /// **'Upgrade face accuracy'**
  String get queueTaskFaceUpgrade;

  /// No description provided for @queueTaskBodyUpgrade.
  ///
  /// In en, this message translates to:
  /// **'Upgrade body fingerprints'**
  String get queueTaskBodyUpgrade;

  /// No description provided for @queueTaskPoseSemantics.
  ///
  /// In en, this message translates to:
  /// **'Analyze body positions'**
  String get queueTaskPoseSemantics;

  /// No description provided for @queueTaskMagicOrganize.
  ///
  /// In en, this message translates to:
  /// **'Magic Organize'**
  String get queueTaskMagicOrganize;

  /// No description provided for @externalBackupEntry.
  ///
  /// In en, this message translates to:
  /// **'Back up all media to PC or external drive'**
  String get externalBackupEntry;

  /// No description provided for @externalBackupTitle.
  ///
  /// In en, this message translates to:
  /// **'External drive backup'**
  String get externalBackupTitle;

  /// No description provided for @externalBackupPreparing.
  ///
  /// In en, this message translates to:
  /// **'Preparing media'**
  String get externalBackupPreparing;

  /// No description provided for @externalBackupOffline.
  ///
  /// In en, this message translates to:
  /// **'Connect to your paired PC to start or resume a backup.'**
  String get externalBackupOffline;

  /// No description provided for @externalBackupWrongPc.
  ///
  /// In en, this message translates to:
  /// **'Connect to the PC used for this backup to resume it.'**
  String get externalBackupWrongPc;

  /// No description provided for @externalBackupDestination.
  ///
  /// In en, this message translates to:
  /// **'PC destination'**
  String get externalBackupDestination;

  /// No description provided for @externalBackupRefresh.
  ///
  /// In en, this message translates to:
  /// **'Refresh drives'**
  String get externalBackupRefresh;

  /// No description provided for @externalBackupNoDrives.
  ///
  /// In en, this message translates to:
  /// **'No available drives on the PC.'**
  String get externalBackupNoDrives;

  /// No description provided for @externalBackupRoot.
  ///
  /// In en, this message translates to:
  /// **'Backup folder name'**
  String get externalBackupRoot;

  /// No description provided for @externalBackupInvalidRoot.
  ///
  /// In en, this message translates to:
  /// **'Enter a valid Windows folder name.'**
  String get externalBackupInvalidRoot;

  /// No description provided for @externalBackupDatabase.
  ///
  /// In en, this message translates to:
  /// **'Also save library database (.agbackup)'**
  String get externalBackupDatabase;

  /// No description provided for @externalBackupDatabaseDetail.
  ///
  /// In en, this message translates to:
  /// **'Saves an unencrypted archive of the library database and crops.'**
  String get externalBackupDatabaseDetail;

  /// No description provided for @externalBackupSystem.
  ///
  /// In en, this message translates to:
  /// **'System drive'**
  String get externalBackupSystem;

  /// No description provided for @externalBackupExisting.
  ///
  /// In en, this message translates to:
  /// **'Existing backup'**
  String get externalBackupExisting;

  /// No description provided for @externalBackupFat32.
  ///
  /// In en, this message translates to:
  /// **'FAT32 files must be smaller than 4 GiB.'**
  String get externalBackupFat32;

  /// No description provided for @externalBackupStart.
  ///
  /// In en, this message translates to:
  /// **'Start backup'**
  String get externalBackupStart;

  /// No description provided for @externalBackupPause.
  ///
  /// In en, this message translates to:
  /// **'Pause backup'**
  String get externalBackupPause;

  /// No description provided for @externalBackupResume.
  ///
  /// In en, this message translates to:
  /// **'Resume backup'**
  String get externalBackupResume;

  /// No description provided for @externalBackupRunning.
  ///
  /// In en, this message translates to:
  /// **'Backup in progress'**
  String get externalBackupRunning;

  /// No description provided for @externalBackupPaused.
  ///
  /// In en, this message translates to:
  /// **'Backup paused'**
  String get externalBackupPaused;

  /// No description provided for @externalBackupFinished.
  ///
  /// In en, this message translates to:
  /// **'Backup finished'**
  String get externalBackupFinished;

  /// No description provided for @externalBackupFinishedErrors.
  ///
  /// In en, this message translates to:
  /// **'Backup finished with issues'**
  String get externalBackupFinishedErrors;

  /// No description provided for @externalBackupProgress.
  ///
  /// In en, this message translates to:
  /// **'{processed} of {total} files processed'**
  String externalBackupProgress(int processed, int total);

  /// No description provided for @externalBackupSpace.
  ///
  /// In en, this message translates to:
  /// **'{free} free of {total}'**
  String externalBackupSpace(String free, String total);

  /// No description provided for @externalBackupBytes.
  ///
  /// In en, this message translates to:
  /// **'{bytes} transferred'**
  String externalBackupBytes(String bytes);

  /// No description provided for @externalBackupSpeed.
  ///
  /// In en, this message translates to:
  /// **'{speed}/s'**
  String externalBackupSpeed(String speed);

  /// No description provided for @externalBackupVerified.
  ///
  /// In en, this message translates to:
  /// **'Backed up'**
  String get externalBackupVerified;

  /// No description provided for @externalBackupSkipped.
  ///
  /// In en, this message translates to:
  /// **'Already on drive'**
  String get externalBackupSkipped;

  /// No description provided for @externalBackupRelocated.
  ///
  /// In en, this message translates to:
  /// **'Moved on drive'**
  String get externalBackupRelocated;

  /// No description provided for @externalBackupFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed'**
  String get externalBackupFailed;

  /// No description provided for @externalBackupUnreadable.
  ///
  /// In en, this message translates to:
  /// **'Unreadable'**
  String get externalBackupUnreadable;

  /// No description provided for @externalBackupRetry.
  ///
  /// In en, this message translates to:
  /// **'Retry failed ({count})'**
  String externalBackupRetry(int count);

  /// No description provided for @externalBackupNoDetails.
  ///
  /// In en, this message translates to:
  /// **'No items in this category.'**
  String get externalBackupNoDetails;

  /// No description provided for @fingerprintTitle.
  ///
  /// In en, this message translates to:
  /// **'Verify & Fingerprint'**
  String get fingerprintTitle;

  /// No description provided for @fingerprintEntrySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Deep rescan face, body & pose, review, then collect remaining media'**
  String get fingerprintEntrySubtitle;

  /// No description provided for @fingerprintActiveSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Fingerprint active · {faces} faces · {bodies} bodies · {poses} poses'**
  String fingerprintActiveSubtitle(int faces, int bodies, int poses);

  /// No description provided for @fingerprintStatsLine.
  ///
  /// In en, this message translates to:
  /// **'{faces} faces · {bodies} bodies · {poses} poses'**
  String fingerprintStatsLine(int faces, int bodies, int poses);

  /// No description provided for @fingerprintStatusActive.
  ///
  /// In en, this message translates to:
  /// **'Fingerprint active'**
  String get fingerprintStatusActive;

  /// No description provided for @fingerprintStatusNotBuilt.
  ///
  /// In en, this message translates to:
  /// **'Not verified yet'**
  String get fingerprintStatusNotBuilt;

  /// No description provided for @fingerprintStepRescanTitle.
  ///
  /// In en, this message translates to:
  /// **'Deep precision rescan'**
  String get fingerprintStepRescanTitle;

  /// No description provided for @fingerprintStepRescanSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Re-scans photos at 4096 px for face, body, exposed regions, and pose keypoints.'**
  String get fingerprintStepRescanSubtitle;

  /// No description provided for @fingerprintDetailedVideosLabel.
  ///
  /// In en, this message translates to:
  /// **'Detailed video scan (dense frames)'**
  String get fingerprintDetailedVideosLabel;

  /// No description provided for @fingerprintDetailedVideosHint.
  ///
  /// In en, this message translates to:
  /// **'{total} videos ({quick} currently quick-scanned)'**
  String fingerprintDetailedVideosHint(int total, int quick);

  /// No description provided for @fingerprintRescanPhotosProgress.
  ///
  /// In en, this message translates to:
  /// **'Scanning photo {done} of {total}…'**
  String fingerprintRescanPhotosProgress(int done, int total);

  /// No description provided for @fingerprintRescanPosesStage.
  ///
  /// In en, this message translates to:
  /// **'Updating body poses…'**
  String get fingerprintRescanPosesStage;

  /// No description provided for @fingerprintRunRescanButton.
  ///
  /// In en, this message translates to:
  /// **'Deep rescan face, body & pose'**
  String get fingerprintRunRescanButton;

  /// No description provided for @fingerprintRescanCancelled.
  ///
  /// In en, this message translates to:
  /// **'Deep rescan stopped early.'**
  String get fingerprintRescanCancelled;

  /// No description provided for @fingerprintRescanDoneSummary.
  ///
  /// In en, this message translates to:
  /// **'Rescanned {done}/{total} photos · updated {poses} poses'**
  String fingerprintRescanDoneSummary(int done, int total, int poses);

  /// No description provided for @fingerprintStepReviewTitle.
  ///
  /// In en, this message translates to:
  /// **'Review results'**
  String get fingerprintStepReviewTitle;

  /// No description provided for @fingerprintReviewAllClean.
  ///
  /// In en, this message translates to:
  /// **'Faces, bodies, and poses look clean.'**
  String get fingerprintReviewAllClean;

  /// No description provided for @fingerprintReviewIssuesCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 item to check before confirming} other{{count} items to check before confirming}}'**
  String fingerprintReviewIssuesCount(int count);

  /// No description provided for @fingerprintTabFaces.
  ///
  /// In en, this message translates to:
  /// **'Faces'**
  String get fingerprintTabFaces;

  /// No description provided for @fingerprintTabBodies.
  ///
  /// In en, this message translates to:
  /// **'Bodies'**
  String get fingerprintTabBodies;

  /// No description provided for @fingerprintTabPoses.
  ///
  /// In en, this message translates to:
  /// **'Poses'**
  String get fingerprintTabPoses;

  /// No description provided for @fingerprintFacesSummary.
  ///
  /// In en, this message translates to:
  /// **'{confirmed} of {total} faces confirmed'**
  String fingerprintFacesSummary(int confirmed, int total);

  /// No description provided for @fingerprintFacesClean.
  ///
  /// In en, this message translates to:
  /// **'No face mix-ups or outliers found.'**
  String get fingerprintFacesClean;

  /// No description provided for @fingerprintOpenPurityButton.
  ///
  /// In en, this message translates to:
  /// **'Open full Clean Mix-ups'**
  String get fingerprintOpenPurityButton;

  /// No description provided for @fingerprintBodiesSummary.
  ///
  /// In en, this message translates to:
  /// **'{confirmed} of {total} bodies confirmed as anchors'**
  String fingerprintBodiesSummary(int confirmed, int total);

  /// No description provided for @fingerprintBodiesClean.
  ///
  /// In en, this message translates to:
  /// **'All bodies look consistent with this identity.'**
  String get fingerprintBodiesClean;

  /// No description provided for @fingerprintBodySkinMismatch.
  ///
  /// In en, this message translates to:
  /// **'Skin tone differs from anchors'**
  String get fingerprintBodySkinMismatch;

  /// No description provided for @fingerprintBodyDerivedLink.
  ///
  /// In en, this message translates to:
  /// **'Auto-linked body ({method})'**
  String fingerprintBodyDerivedLink(String method);

  /// No description provided for @fingerprintPosesSummary.
  ///
  /// In en, this message translates to:
  /// **'{withPoses} of {total} bodies have pose keypoints ({missing} missing)'**
  String fingerprintPosesSummary(int withPoses, int total, int missing);

  /// No description provided for @fingerprintNoPosesYet.
  ///
  /// In en, this message translates to:
  /// **'No pose tags yet. Run Deep Rescan to extract keypoints.'**
  String get fingerprintNoPosesYet;

  /// No description provided for @fingerprintStepConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Confirm & build fingerprint'**
  String get fingerprintStepConfirmTitle;

  /// No description provided for @fingerprintStepConfirmSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Confirms all current faces and bodies as verified ground truth and builds the identity fingerprint.'**
  String get fingerprintStepConfirmSubtitle;

  /// No description provided for @fingerprintChipFaces.
  ///
  /// In en, this message translates to:
  /// **'{count} faces'**
  String fingerprintChipFaces(int count);

  /// No description provided for @fingerprintChipBodies.
  ///
  /// In en, this message translates to:
  /// **'{count} bodies'**
  String fingerprintChipBodies(int count);

  /// No description provided for @fingerprintChipPoses.
  ///
  /// In en, this message translates to:
  /// **'{count} poses'**
  String fingerprintChipPoses(int count);

  /// No description provided for @fingerprintConfirmBuildButton.
  ///
  /// In en, this message translates to:
  /// **'Confirm all & build fingerprint'**
  String get fingerprintConfirmBuildButton;

  /// No description provided for @fingerprintRebuildButton.
  ///
  /// In en, this message translates to:
  /// **'Refresh verified fingerprint'**
  String get fingerprintRebuildButton;

  /// No description provided for @fingerprintBuiltSnackbar.
  ///
  /// In en, this message translates to:
  /// **'Verified fingerprint saved!'**
  String get fingerprintBuiltSnackbar;

  /// No description provided for @fingerprintStepSweepTitle.
  ///
  /// In en, this message translates to:
  /// **'Collect remaining photos & videos'**
  String get fingerprintStepSweepTitle;

  /// No description provided for @fingerprintStepSweepSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Auto-adds Almost Certain face & body matches across the library; shows remaining candidates for review.'**
  String get fingerprintStepSweepSubtitle;

  /// No description provided for @fingerprintSweepButton.
  ///
  /// In en, this message translates to:
  /// **'Sweep library with fingerprint'**
  String get fingerprintSweepButton;

  /// No description provided for @fingerprintSweepNeedsConfirmHint.
  ///
  /// In en, this message translates to:
  /// **'Confirm & build the fingerprint in Step 3 first.'**
  String get fingerprintSweepNeedsConfirmHint;

  /// No description provided for @fingerprintSweepAutoAdded.
  ///
  /// In en, this message translates to:
  /// **'Auto-added {faces} faces & {bodies} bodies'**
  String fingerprintSweepAutoAdded(int faces, int bodies);

  /// No description provided for @fingerprintSweepRemainingSummary.
  ///
  /// In en, this message translates to:
  /// **'Waiting for review: {faces} faces · {bodies} bodies · {clusters} clusters'**
  String fingerprintSweepRemainingSummary(int faces, int bodies, int clusters);

  /// No description provided for @fingerprintReviewRemainingButton.
  ///
  /// In en, this message translates to:
  /// **'Review remaining matches'**
  String get fingerprintReviewRemainingButton;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
