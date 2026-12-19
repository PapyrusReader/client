import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus_reader/papyrus_reader.dart';
import 'package:papyrus_reader/src/engine/epub/epub_progress_index.dart';

void main() {
  test(
    'a cover and a long chapter receive content weights, not equal shares',
    () {
      final index = EpubProgressIndex([2, 998]);
      expect(index.progress(0, offset: 0), 0);
      expect(index.progress(1, offset: 0), .002);
      expect(index.progress(1, offset: 498), .5);
      expect(index.position(.5), (chapter: 1, offset: 498));
      expect(index.position(0), (chapter: 0, offset: 0));
      expect(index.position(1), (chapter: 1, offset: 998));
    },
  );

  test('a known page count advances exactly at the boundary', () {
    expect(ReaderPageMap.estimate(.289999, 100), 29);
    expect(ReaderPageMap.estimate(.29, 100), 30);
    expect(ReaderPageMap.estimate(1, 100), 100);
  });

  test('publisher pages span chapters and outweigh metadata', () {
    final index = EpubProgressIndex(
      [100, 400],
      pageCount: 30,
      pages: [
        [0, 1],
        [200, 2],
      ],
    );

    expect(index.estimated, isFalse);
    expect(index.pageCount, 2);
    expect(index.pageProgress(0, .5), .125);
    expect(index.pageProgress(0, 1), index.pageProgress(1, 0));
    expect(index.pageProgress(1, .25), .5);
    expect(index.pageProgress(1, 1), 1);
  });

  test('out-of-order page lists fall back to metadata or text length', () {
    final index = EpubProgressIndex(
      [100, 400],
      pageCount: 30,
      pages: [
        [0, 1],
        [200, 1],
      ],
    );

    expect(index.estimated, isTrue);
    expect(index.pageCount, 30);
    expect(index.pageProgress(0, 1), .2);
    final text = EpubProgressIndex([1500, 1501]);
    expect(text.pageCount, 3);
    expect(text.estimated, isTrue);
    expect(text.pageProgress(0, 1), 1 / 3);
    expect(text.pageProgress(1, 1500 / 1501), 2 / 3);
    expect(text.pageProgress(1, 1), 1);
  });

  test(
    'a short last page keeps its full credit in stable text coordinates',
    () {
      final text = EpubProgressIndex([1000, 600]);
      final known = EpubProgressIndex([1000, 600], pageCount: 100);
      final ranges = text.coverage(1, 0, 1).toList();
      final whole = known.coverage(1, 0, 1).single;

      expect(ranges.first.start, whole.start);
      expect(ranges.last.end, whole.end);
      expect(ranges.first.end, ranges.last.start);
      expect(
        (ranges.first.end - ranges.first.start) * ranges.first.pagesPerUnit,
        closeTo(500 / 1500, 1e-9),
      );
      expect(
        (ranges.last.end - ranges.last.start) * ranges.last.pagesPerUnit,
        1,
      );
    },
  );

  test('empty spine items remain addressable without division by zero', () {
    final index = EpubProgressIndex([0, 0]);
    expect(index.progress(0), 0);
    expect(index.progress(1), .5);
    expect(index.position(1), (chapter: 1, offset: 0));
  });
}
