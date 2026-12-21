/// Calendar dates in the school's WIB timezone (UTC+7).
/// The UTC date value represents a calendar day, not a scan instant.
abstract final class SchoolClock {
  static DateTime date([DateTime? instant]) {
    final wib = (instant ?? DateTime.now()).toUtc().add(
      const Duration(hours: 7),
    );
    return DateTime.utc(wib.year, wib.month, wib.day);
  }

  static String key(DateTime day) =>
      '${day.year.toString().padLeft(4, '0')}-'
      '${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';

  static DateTime asWib(DateTime instant) =>
      instant.toUtc().add(const Duration(hours: 7));
}
