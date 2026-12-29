import 'package:intl/intl.dart';

String formatAdminBytes(int? bytes) {
  if (bytes == null) {
    return '—';
  }

  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
  var size = bytes.toDouble();
  var unit = 0;

  while (size >= 1024 && unit < units.length - 1) {
    size /= 1024;
    unit++;
  }

  return '${NumberFormat('0.##').format(size)} ${units[unit]}';
}
