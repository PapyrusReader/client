import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

Future<void> withLibraryViewLock(String key, Future<void> Function() write) async {
  final locks = web.window.navigator.getProperty<web.LockManager?>('locks'.toJS);
  if (locks == null) {
    return write();
  }

  // Keep the original Dart error and stack when the browser releases the lock.
  (Object, StackTrace)? failure;
  Future<void> run() async {
    try {
      await write();
    } catch (error, stack) {
      failure = (error, stack);
    }
  }

  await locks.request(key, ((web.Lock _) => run().toJS).toJS).toDart;
  if (failure case (final error, final stack)?) {
    Error.throwWithStackTrace(error, stack);
  }
}
