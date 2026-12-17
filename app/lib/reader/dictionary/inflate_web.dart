import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

Future<Uint8List> inflateBlock(Uint8List bytes, {bool index = false}) async {
  final stream = web.Response(bytes.toJS).body!;
  final decoder = web.DecompressionStream('deflate');
  final output = stream.pipeThrough(web.ReadableWritablePair(readable: decoder.readable, writable: decoder.writable));
  return (await web.Response(output).arrayBuffer().toDart).toDart.asUint8List();
}
