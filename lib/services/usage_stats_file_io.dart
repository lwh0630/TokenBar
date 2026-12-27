import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// `<app support>/usage-stats.json`: compact per-poll usage counter readings,
/// one JSON object holding the entries and the frozen 累计 totals.
class UsageStatsFile {
  UsageStatsFile._(this._file);

  final File _file;

  static Future<UsageStatsFile> open() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return UsageStatsFile._(File('${dir.path}${Platform.pathSeparator}usage-stats.json'));
  }

  /// Store at an explicit path (tests).
  static Future<UsageStatsFile> at(String path) async =>
      UsageStatsFile._(File(path));

  Future<Map<String, Object?>?> read() async {
    if (!await _file.exists()) return null;
    try {
      return jsonDecode(await _file.readAsString()) as Map<String, Object?>;
    } catch (_) {
      return null;
    }
  }

  /// Atomic rewrite: write a temp file, then rename over the target.
  Future<void> write(Map<String, Object?> data) async {
    final tmp = File('${_file.path}.tmp');
    await tmp.writeAsString(jsonEncode(data), flush: true);
    await tmp.rename(_file.path);
  }
}
