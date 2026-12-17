import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

Future<File> dictionaryFile(String filename) async =>
    File(path.join((await getApplicationSupportDirectory()).path, filename));

Future<bool> installed(String filename) async => (await dictionaryFile(filename)).exists();

Future<void> remove(String filename) async {
  final file = await dictionaryFile(filename);

  if (await file.exists()) {
    await file.delete();
  }
}
