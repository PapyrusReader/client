/// Test fixtures for hosts that exercise reader behavior under a fake clock.
library;

import 'src/domain/reader_exception.dart';
import 'src/domain/reader_page_map.dart';
import 'src/engine/epub/epub_progress_index.dart';
import 'src/engine/epub/worker/epub_processor.dart';
import 'src/engine/epub/worker/epub_worker.dart';

/// Uses the reader's pagination algorithm without opening a document.
ReaderPageMap testEpubPageMap(List<int> chapterLengths, {int? pageCount}) =>
    EpubProgressIndex(chapterLengths, pageCount: pageCount);

/// Processes EPUB commands in the test isolate under the widget test clock.
final class InProcessEpubWorker implements EpubWorker {
  final EpubProcessor _processor = EpubProcessor();
  bool disposed = false;

  @override
  Future<Map<String, Object?>> request(String command, Object? argument) async {
    final response = await processEpubMessage(_processor, {
      'id': 1,
      'command': command,
      'argument': argument,
    });

    if (response['error'] != null) {
      throw ReaderException(
        response['error'] == 'unsupportedFixedLayout'
            ? ReaderErrorCode.unsupportedFixedLayout
            : ReaderErrorCode.invalidDocument,
        response['message'] as String,
      );
    }

    return Map<String, Object?>.from(response['result'] as Map);
  }

  @override
  void dispose() {
    disposed = true;
  }
}
