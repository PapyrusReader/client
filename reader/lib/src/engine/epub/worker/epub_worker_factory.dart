import 'epub_worker.dart';
import 'epub_worker_native.dart'
    if (dart.library.js_interop) 'epub_worker_web.dart'
    as platform;

Future<EpubWorker> createEpubWorker() => platform.createWorker();
