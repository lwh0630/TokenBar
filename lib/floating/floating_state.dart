import 'dart:convert';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:tokenbar_core/tokenbar_core.dart';

import '../app/design/background.dart';
import '../state/settings.dart';

/// Everything the floating widget window needs to render itself.
///
/// The floating window runs in its own Flutter engine and has no access to the
/// app's storage, so the main engine serialises this snapshot of the app state
/// and pushes it over the [floatingChannelName] window channel.
class FloatingPayload {
  const FloatingPayload({
    required this.snapshots,
    this.language = AppLanguage.system,
    this.themeMode = ThemeMode.system,
    this.background = BackgroundStyle.aurora,
    this.backgroundDim = 0.45,
    this.updatedAt,
    this.place = '',
  });

  /// Accounts in the same order as the tray panel.
  final List<UsageSnapshot> snapshots;
  final AppLanguage language;
  final ThemeMode themeMode;
  final BackgroundStyle background;
  final double backgroundDim;

  /// When the main window last refreshed its data (null before the first refresh).
  final DateTime? updatedAt;

  /// Persisted resting place (see `FloatingPlace.encode`); empty = default.
  final String place;

  String encode() => jsonEncode({
    'snapshots': [for (final s in snapshots) s.toJson()],
    'language': language.name,
    'themeMode': themeMode.name,
    'background': background.name,
    'backgroundDim': backgroundDim,
    if (updatedAt != null) 'updatedAt': updatedAt!.toUtc().toIso8601String(),
    'place': place,
  });

  /// Decodes [encode]; null when the text is empty or malformed.
  static FloatingPayload? tryDecode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final json = (jsonDecode(raw) as Map).cast<String, Object?>();
      final snapshots = ((json['snapshots'] as List?) ?? const [])
          .map((e) => UsageSnapshot.fromJson((e as Map).cast<String, Object?>()))
          .toList();
      return FloatingPayload(
        snapshots: snapshots,
        language: AppLanguage.values.firstWhere(
          (l) => l.name == json['language'],
          orElse: () => AppLanguage.system,
        ),
        themeMode: ThemeMode.values.firstWhere(
          (m) => m.name == json['themeMode'],
          orElse: () => ThemeMode.system,
        ),
        background: BackgroundStyle.values.firstWhere(
          (b) => b.name == json['background'],
          orElse: () => BackgroundStyle.aurora,
        ),
        backgroundDim: (json['backgroundDim'] as num?)?.toDouble().clamp(0.0, 0.85) ?? 0.45,
        updatedAt: json['updatedAt'] is String
            ? DateTime.tryParse(json['updatedAt'] as String)
            : null,
        place: json['place'] is String ? json['place'] as String : '',
      );
    } catch (_) {
      return null;
    }
  }
}
