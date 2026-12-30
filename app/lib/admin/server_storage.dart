import 'package:papyrus/admin/format_bytes.dart';

typedef MediaVolume = ({int totalBytes, int usedBytes, int availableBytes});
typedef BookFileGroup = ({String label, int count, int sizeBytes});

class ServerStorage {
  const ServerStorage({required this.volume, required this.byFormat, required this.bySize});

  final MediaVolume? volume;
  final List<BookFileGroup> byFormat;
  final List<BookFileGroup> bySize;

  int get bookCount => byFormat.fold(0, (total, group) => total + group.count);
  int get bookBytes => byFormat.fold(0, (total, group) => total + group.sizeBytes);

  factory ServerStorage.fromJson(Map<String, dynamic> json) {
    final volume = json['volume'] as Map<String, dynamic>?;

    return ServerStorage(
      volume: volume == null
          ? null
          : (
              totalBytes: volume['total_bytes'] as int,
              usedBytes: volume['used_bytes'] as int,
              availableBytes: volume['available_bytes'] as int,
            ),
      byFormat: [
        for (final group in (json['by_format'] as List).cast<Map<String, dynamic>>())
          _group(group, (group['extension'] as String).toUpperCase()),
      ],
      bySize: [
        for (final group in (json['by_size'] as List).cast<Map<String, dynamic>>())
          _group(group, _rangeLabel(group['min_bytes'] as int, group['max_bytes'] as int?)),
      ],
    );
  }

  static BookFileGroup _group(Map<String, dynamic> json, String label) =>
      (label: label, count: json['count'] as int, sizeBytes: json['size_bytes'] as int);

  static String _rangeLabel(int lower, int? upper) {
    if (upper == null) {
      return '${formatAdminBytes(lower)} and up';
    }

    if (lower == 0) {
      return 'Under ${formatAdminBytes(upper)}';
    }

    const mib = 1024 * 1024;

    if (lower % mib == 0 && upper % mib == 0) {
      return '${lower ~/ mib} to under ${upper ~/ mib} MiB';
    }

    return '${formatAdminBytes(lower)} to under ${formatAdminBytes(upper)}';
  }
}
