import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:papyrus/auth/papyrus_api_config.dart';

const currentTrackingSchemaVersion = 2;

typedef TrackingCapability = ({int version, bool statisticsReset});

Future<TrackingCapability> fetchTrackingCapability(PapyrusApiConfig config) async {
  final response = await http.get(config.endpoint('/sync/settings')).timeout(const Duration(seconds: 5));

  if (response.statusCode != 200) {
    return (version: 0, statisticsReset: false);
  }

  final settings = jsonDecode(response.body) as Map;
  return (
    version: settings['tracking_schema_version'] as int? ?? 0,
    statisticsReset: settings['supports_statistics_reset'] == true,
  );
}
