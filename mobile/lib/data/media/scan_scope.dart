enum ScanMediaType { all, photos, videos }

enum VideoDurationLimit {
  any(0),
  five(5),
  ten(10),
  fifteen(15),
  thirty(30);

  const VideoDurationLimit(this.minutes);
  final int minutes;
  int get milliseconds => Duration(minutes: minutes).inMilliseconds;

  bool includes(int? durationMs) =>
      this == any ||
      (durationMs != null && durationMs > 0 && durationMs < milliseconds);
}

class ScanMediaScope {
  const ScanMediaScope({
    this.type = ScanMediaType.all,
    this.limit = VideoDurationLimit.any,
  });

  final ScanMediaType type;
  final VideoDurationLimit limit;

  bool get includesPhotos => type != ScanMediaType.videos;
  bool get includesVideos => type != ScanMediaType.photos;
  bool get filtersMedia =>
      type != ScanMediaType.all || limit != VideoDurationLimit.any;

  bool includes(String kind, int? durationMs) => switch (kind) {
    'photo' => includesPhotos,
    'video' => includesVideos && limit.includes(durationMs),
    _ => false,
  };
}
