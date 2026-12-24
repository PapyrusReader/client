import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'cover_storage_bucket.dart';

/// Reuse decoded covers across nearby tile sizes and keep every variant evictable.
enum CoverDecodeSize {
  small(96),
  medium(192),
  large(320),
  extraLarge(512),
  highDensity(768),
  maximumThumbnail(1024),
  original(null);

  const CoverDecodeSize(this.width);

  final int? width;

  static CoverDecodeSize thumbnail(double physicalWidth) {
    return values.firstWhere(
      (size) => size.width != null && physicalWidth <= size.width!,
      orElse: () => maximumThumbnail,
    );
  }
}

@immutable
class LocalCoverImageKey {
  const LocalCoverImageKey({
    required this.scopeKey,
    required this.bucket,
    required this.fileId,
    this.size = CoverDecodeSize.original,
    this.fallbackMediaId,
  });

  final String scopeKey;
  final CoverStorageBucket bucket;
  final String fileId;
  final CoverDecodeSize size;
  final String? fallbackMediaId;

  @override
  bool operator ==(Object other) {
    return other is LocalCoverImageKey &&
        other.scopeKey == scopeKey &&
        other.bucket == bucket &&
        other.fileId == fileId &&
        other.size == size &&
        other.fallbackMediaId == fallbackMediaId;
  }

  @override
  int get hashCode => Object.hash(scopeKey, bucket, fileId, size, fallbackMediaId);

  @override
  String toString() {
    return 'LocalCoverImageKey('
        'scopeKey: $scopeKey, bucket: $bucket, fileId: $fileId, size: $size, fallbackMediaId: $fallbackMediaId)';
  }
}

class LocalCoverImageProvider extends ImageProvider<LocalCoverImageKey> {
  LocalCoverImageProvider({
    required String scopeKey,
    required CoverStorageBucket bucket,
    required String fileId,
    required this.loadBytes,
    CoverDecodeSize size = CoverDecodeSize.original,
    String? fallbackMediaId,
  }) : key = LocalCoverImageKey(
         scopeKey: scopeKey,
         bucket: bucket,
         fileId: fileId,
         size: size,
         fallbackMediaId: fallbackMediaId,
       );

  final LocalCoverImageKey key;
  final Future<Uint8List?> Function() loadBytes;

  LocalCoverImageProvider withSize(CoverDecodeSize size) {
    if (key.size == size) {
      return this;
    }

    return LocalCoverImageProvider(
      scopeKey: key.scopeKey,
      bucket: key.bucket,
      fileId: key.fileId,
      fallbackMediaId: key.fallbackMediaId,
      loadBytes: loadBytes,
      size: size,
    );
  }

  @override
  Future<LocalCoverImageKey> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<LocalCoverImageKey>(key);
  }

  @override
  ImageStreamCompleter loadImage(LocalCoverImageKey key, ImageDecoderCallback decode) {
    if (key.fallbackMediaId != null) {
      return _PendingCoverStream(key, _load(decode));
    }

    return MultiFrameImageStreamCompleter(codec: _load(decode), scale: 1, debugLabel: key.toString());
  }

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final bytes = await loadBytes();

    if (bytes == null || bytes.isEmpty) {
      throw StateError('Local cover file was not found');
    }

    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final width = key.size.width;

    if (width == null) {
      return decode(buffer);
    }

    return decode(
      buffer,
      getTargetSize: (sourceWidth, sourceHeight) => ui.TargetImageSize(
        width: sourceWidth > width ? width : sourceWidth,
      ),
    );
  }

  static bool evictKey({required String scopeKey, required CoverStorageBucket bucket, required String fileId}) {
    final cache = PaintingBinding.instance.imageCache;
    var evicted = false;

    if (bucket == CoverStorageBucket.pending) {
      for (final key in _PendingCoverStream.variants(scopeKey, fileId)) {
        evicted = cache.evict(key, includeLive: true) || evicted;
      }
    }

    for (final size in CoverDecodeSize.values) {
      final key = LocalCoverImageKey(scopeKey: scopeKey, bucket: bucket, fileId: fileId, size: size);
      evicted = cache.evict(key, includeLive: true) || evicted;
    }

    return evicted;
  }
}

/// A pending file takes priority over a synced cover. Track only the keys
/// Flutter still holds so editing that file can evict every fallback version.
class _PendingCoverStream extends MultiFrameImageStreamCompleter {
  _PendingCoverStream(this.key, Future<ui.Codec> codec) : super(codec: codec, scale: 1, debugLabel: key.toString()) {
    _references.update(key, (count) => count + 1, ifAbsent: () => 1);
  }

  final LocalCoverImageKey key;
  static final _references = <LocalCoverImageKey, int>{};

  static List<LocalCoverImageKey> variants(String scopeKey, String bookId) =>
      _references.keys.where((key) => key.scopeKey == scopeKey && key.fileId == bookId).toList();

  @override
  void onDisposed() {
    // An evicted stream can remain on screen while a replacement is decoded.
    if (_references.update(key, (count) => count - 1) == 0) {
      _references.remove(key);
    }

    super.onDisposed();
  }
}
