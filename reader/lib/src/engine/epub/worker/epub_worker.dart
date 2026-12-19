import 'dart:typed_data';

abstract interface class EpubWorker {
  Future<Map<String, Object?>> request(String command, Object? argument);
  void dispose();
}

extension EpubWorkerCommands on EpubWorker {
  Future<Map<String, Object?>> open(Uint8List bytes) => request('open', bytes);
  Future<Map<String, Object?>> chapter(int index) => request('chapter', index);
}
