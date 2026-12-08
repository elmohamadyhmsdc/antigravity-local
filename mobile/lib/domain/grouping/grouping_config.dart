/// How many member faces per person the phone sends to POST /v1/grouping/plan, best quality first.
///
/// The PC's own gallery uses 300 (`person_linking.build_person_models`). Only face -> person matching
/// is affected by the cap (the "3 most similar members" half of the score; the prototype always uses
/// every face and the PC reads just the first 50 members for duplicate-person scoring), and the
/// payload is roughly `people x cap x 2 KB`. `eval_member_cap.py` measures 300/200/150/100/75/50 on a
/// curated library against the PC's own numbers and prints the smallest cap that keeps accuracy:
/// Use that evaluation to tune the default. The request budget can reduce it for large libraries.
const groupingMemberCap = 100;

/// A request carries `people x members x 2.7 KB` of base64 (float32 does not compress): the PC refuses
/// more than 128 MB on the wire. In a library with hundreds of people the per-person cap is lowered so the
/// whole request stays near this many member vectors (~36k = ~100 MB of JSON, ~75 MB gzipped).
const groupingMemberBudget = 36000;

/// ...but never below this: the match score needs a few members per person.
const groupingMinMemberCap = 3;

/// With `AGGP` binary float16 transport (1 KB/vector vs 2.7 KB base64 float32), the request fits
/// ~4x more member embeddings safely under the server cap, preserving multi-angle diversity.
const groupingMemberBudgetBinary = 150000;
const groupingMinMemberCapBinary = 12;

/// The per-person member cap for [people] people: [cap], or less when the request would be too big.
int effectiveMemberCap(
  int people, {
  int cap = groupingMemberCap,
  bool binaryF16 = false,
}) {
  final budget = binaryF16 ? groupingMemberBudgetBinary : groupingMemberBudget;
  final minCap = binaryF16 ? groupingMinMemberCapBinary : groupingMinMemberCap;
  if (people <= 0 || people * cap <= budget) return cap;
  final fit = budget ~/ people;
  return fit < minCap ? minCap : fit;
}

/// Faces smaller than this (px, as the PC measured them) are not grouped, matched or used to build a
/// person: too little identity, and in a crowd they are mostly strangers. New scans never store them
/// (`face_quality.MIN_FACE_PX`); this also keeps the ones stored before that out of the maths.
const groupingMinFacePx = 40.0;
const groupingMinCharacterFacePx = 32.0;

/// The Review screen shows at most this many suggested faces per person (review_state's default).
const groupingMaxSuggestionsPerPerson = 60;

/// Stages of the three rounds (see openapi.yaml, POST /v1/grouping/plan). Round 1 also asks which
/// provisional people (made by grouping, never named or locked) clearly are someone else (`people`).
const round1Stages = ['match', 'cluster', 'people'];
const round2Stages = ['bodies'];
const round3Stages = ['match', 'cluster', 'duplicates', 'bodies'];

/// Maximum iterative Round-1 convergence passes in a full/repair/rebuild run.
/// Each pass strengthens person models with newly assigned faces and merged provisional groups
/// until no further automatic assignments, groups, or merges occur.
const groupingMaxConvergencePasses = 4;

/// A scan asks the PC to group after this many new faces / photos (and always when it ends).
const groupEveryNewFaces = 400;
const groupEveryPhotos = 500;

/// Real people are grouped with thresholds the PC derives from the library itself (`auto`): faces seen
/// together in one photo, and people marked different, show how alike different people look here. There
/// is no setting for it any more: nobody can know whether their gallery "needs" strict or loose.
const personStrictness = 'auto';

/// Drawn characters are grouped with their own thresholds (CCIP embeddings, not ArcFace). The
/// server maps this name to `person_linking.STRICTNESS['character']`.
const characterStrictness = 'character';
