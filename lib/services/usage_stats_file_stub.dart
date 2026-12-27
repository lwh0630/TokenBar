/// Web: no persistent file; usage stats are kept in memory for the session.
class UsageStatsFile {
  UsageStatsFile._(this._data);

  Map<String, Object?>? _data;

  static Future<UsageStatsFile> open() async => UsageStatsFile._(null);

  /// Same shape as the io version (tests use it only on VM platforms).
  static Future<UsageStatsFile> at(String path) async => UsageStatsFile._(null);

  Future<Map<String, Object?>?> read() async => _data;

  Future<void> write(Map<String, Object?> data) async {
    _data = data;
  }
}
