import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:papyrus_reader/src/engine/epub/worker/epub_processor.dart';
import 'package:web/web.dart' as web;

@JS('self')
external web.DedicatedWorkerGlobalScope get scope;

void main() {
  final processor = EpubProcessor();
  Future<void> queue = Future<void>.value();

  scope.onmessage = ((web.MessageEvent event) {
    queue = queue.then((_) => _handle(processor, event)).catchError((Object _) {
      // Even the fallback reply can fail if the receiving port has closed.
    });
  }).toJS;
}

Future<void> _handle(EpubProcessor processor, web.MessageEvent event) async {
  int? id;

  try {
    final request = event.data.dartify();

    if (request case {'id': final int requestId} when requestId > 0) {
      id = requestId;
      _send(await processEpubMessage(processor, _request(request, id)));
    }
  } catch (_) {
    if (id != null) {
      _send({
        'id': id,
        'error': 'invalidDocument',
        'message': 'The reader could not process this request.',
      });
    }
  }
}

Map<String, Object?> _request(Map request, int id) {
  final argument = request['bytes'] ?? request['argument'];
  final command = request['command'];

  if (command is! String ||
      (command == 'chapter' ? argument is! int : argument is! Uint8List)) {
    throw const FormatException();
  }

  return {'id': id, 'command': command, 'argument': argument};
}

void _send(Map<String, Object?> response) {
  final result = response['result'];

  if (result is Map && result['bytes'] is Uint8List) {
    final bytes = result['bytes'] as Uint8List;

    scope.postMessage(
      {
        'id': response['id'],
        'result': {'bytes': bytes.toJS},
      }.jsify(),
      [bytes.buffer.toJS].toJS,
    );
  } else {
    scope.postMessage(jsonEncode(response).toJS);
  }
}
