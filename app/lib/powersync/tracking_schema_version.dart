import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:papyrus/auth/papyrus_api_config.dart';

const currentTrackingSchemaVersion = 2;

typedef TrackingCapability = ({int version, bool statisticsReset, bool archivedGoalDeletion, bool compactActivity});

bool requiresCompactActivity(Map<String, dynamic> activity) {
  final coverage = activity['coverage'];
  return coverage is List && coverage.any((extent) => extent is Map && extent.containsKey('credit_offsets_us'));
}

extension TrackingUploadSupport on TrackingCapability {
  bool allows(String table, {required bool deleting, required bool archived}) {
    if (table == 'statistics_resets') return statisticsReset;
    if (version != currentTrackingSchemaVersion) return false;
    if (!deleting) return true;
    return switch (table) {
      'goal_periods' => archivedGoalDeletion,
      'reading_goals' when archived => archivedGoalDeletion,
      _ => true,
    };
  }
}

Future<TrackingCapability> fetchTrackingCapability(PapyrusApiConfig config) async {
  final response = await http.get(config.endpoint('/sync/settings')).timeout(const Duration(seconds: 5));

  if (response.statusCode >= 500 || const {408, 429}.contains(response.statusCode)) {
    throw http.ClientException('Tracking settings unavailable (${response.statusCode})');
  }

  if (response.statusCode != 200) {
    return (version: 0, statisticsReset: false, archivedGoalDeletion: false, compactActivity: false);
  }

  final settings = jsonDecode(response.body) as Map;
  return (
    version: settings['tracking_schema_version'] as int? ?? 0,
    statisticsReset: settings['supports_statistics_reset'] == true,
    compactActivity: settings['supports_compact_activity'] == true,
    archivedGoalDeletion: settings['supports_archived_goal_deletion'] == true,
  );
}
