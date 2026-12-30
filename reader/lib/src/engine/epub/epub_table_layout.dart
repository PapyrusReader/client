part of 'epub_rich_layout.dart';

typedef EpubTableCell = ({
  double left,
  double width,
  bool header,
  EpubRichPage page,
});

/// A row usually occupies one band. An unusually tall cell can continue on
/// another page in source order without a nested vertical scroll view.
final class EpubTableBand {
  EpubTableBand(this.width, this.padding);
  final double width;
  final double padding;
  final cells = <EpubTableCell>[];
  double height = 0;

  void add(EpubTableCell cell) {
    cells.add(cell);
    final content = cell.page.fragments.fold<double>(
      0,
      (total, f) => total + f.height + (f.bottom ?? 0),
    );
    height = math.max(height, content + padding * 2);
  }

  EpubPageFragment fragment(EpubContentBlock block, int start, int end) =>
      EpubPageFragment(block, start, end, height, bottom: 0, band: this);
}

List<double> _columnEdges(List widths, double width, double em) {
  final declared = widths.whereType<num>().fold<double>(0, (sum, n) => sum + n);
  final unspecified = widths.where((w) => w == null).length;
  final share = unspecified == 0
      ? 0.0
      : (declared < 100 ? (100 - declared) / unspecified : 100 / widths.length);
  final total = declared + share * unspecified;
  final edges = <double>[0];
  final minimum = math.min(width, em * 7);
  final available = math.max(0.0, width - minimum * widths.length);
  // Respect percentage widths when they fit and reserve readable space
  // for every column when the viewport is narrow.
  final fractions = [
    for (final value in widths) ((value as num?) ?? share) / total,
  ];
  final extra = fractions.fold<double>(
    0,
    (sum, part) => sum + math.max(0, width * part - minimum),
  );
  for (final part in fractions) {
    final weight = extra == 0 ? 0 : math.max(0, width * part - minimum) / extra;
    edges.add(edges.last + minimum + available * weight);
  }
  return edges;
}

Stream<EpubPageFragment> _layoutRow(
  EpubContentBlock row,
  Size size,
  ReaderPreferences preferences,
  TextScaler scaler,
  TextDirection direction,
  bool Function() cancelled,
  Future<void> Function()? yieldWork,
) async* {
  final em = scaler.scale(preferences.fontSize);
  final padding = math.min(em * .35, size.shortestSide * .1);
  final edges = _columnEdges(row.formatting['widths'] as List, size.width, em);
  var band = EpubTableBand(edges.last, padding);
  var start = 0;
  for (final cell in (row.formatting['cells'] as List).cast<Map>()) {
    if (cancelled()) return;
    final column = cell['column'] as int;
    final left = edges[column];
    final width = edges[column + (cell['span'] as int)] - left;
    final content = [
      for (final block in cell['blocks'] as List)
        EpubContentBlock(
          Map<String, Object?>.from(block as Map),
          families: row.families,
        ),
    ];
    var continuation = false;
    await for (final page in paginateEpub(
      content,
      contentSize: Size(width - padding * 2, size.height - padding * 2),
      preferences: preferences,
      textScaler: scaler,
      direction: direction,
      cancelled: cancelled,
      yieldWork: yieldWork,
    )) {
      if (continuation) {
        final split = page.offset - row.offset;
        yield band.fragment(row, start, split);
        start = split;
        band = EpubTableBand(edges.last, padding);
      }
      band.add((
        left: left,
        width: width,
        header: cell['header'] == true,
        page: page,
      ));
      continuation = true;
    }
  }
  yield band.fragment(row, start, row.length);
}

const _tableOffsetLimit = 64;

void _rememberColumn(
  Map<(int, int), double> offsets,
  (int, int) key,
  double pixels,
) {
  offsets.remove(key);

  if (offsets.length == _tableOffsetLimit) {
    offsets.remove(offsets.keys.first);
  }

  offsets[key] = pixels;
}

/// A cell anchor precedes the normalized separator inserted before its text.
/// The first cell ending after the anchor therefore owns the destination.
void revealEpubTableColumn(
  EpubRichPage page,
  EpubReaderLocator locator,
  Map<(int, int), double> offsets,
) {
  final offset = locator.textOffset;

  if (offset == null) {
    return;
  }

  for (final fragment in page.fragments) {
    final band = fragment.band;

    if (band == null ||
        offset < fragment.offset ||
        offset >= fragment.block.offset + fragment.end) {
      continue;
    }

    final key = (locator.spineIndex, fragment.block.formatting['table'] as int);

    if (offsets.containsKey(key)) {
      return;
    }

    for (final cell in band.cells) {
      final last = cell.page.fragments.lastOrNull;

      if (last != null && offset < last.block.offset + last.end) {
        _rememberColumn(offsets, key, cell.left);
        return;
      }
    }
  }
}

/// Keep all rows of a visible table in one horizontal viewport.
List<Widget> buildEpubPageChildren(
  EpubRichPage page,
  ReaderPreferences preferences, {
  required ({int spine, Map<(int, int), double> offsets}) tableVisit,
  required Widget Function(EpubPageFragment) render,
}) {
  final children = <Widget>[];
  final fragments = page.fragments;
  var index = 0;
  while (index < fragments.length) {
    final first = fragments[index];
    if (first.band == null) {
      children.add(render(first));
      index++;
      continue;
    }
    final id = first.block.formatting['table'] as int;
    final rows = <Widget>[];
    while (index < fragments.length &&
        fragments[index].block.formatting['table'] == id) {
      final band = fragments[index++].band!;
      rows.add(_tableRow(band, preferences, render));
    }

    children.add(
      _tableViewport(first.band!.width, rows, (
        tableVisit.spine,
        id,
      ), tableVisit.offsets),
    );
  }
  return children;
}

Widget _tableViewport(
  double width,
  List<Widget> rows,
  (int, int) tableId,
  Map<(int, int), double> offsets,
) {
  final table = SizedBox(
    width: width,
    child: Column(mainAxisSize: MainAxisSize.min, children: rows),
  );
  return LayoutBuilder(
    builder: (context, constraints) => width <= constraints.maxWidth + .01
        ? table
        : EpubWideTable(
            key: ValueKey((offsets, tableId)),
            initialOffset: (offsets[tableId] ?? 0).clamp(
              0.0,
              width - constraints.maxWidth,
            ),
            onScroll: (pixels) => _rememberColumn(offsets, tableId, pixels),
            child: table,
          ),
  );
}

Widget _tableRow(
  EpubTableBand band,
  ReaderPreferences preferences,
  Widget Function(EpubPageFragment) render,
) {
  final ink = preferences.foregroundColor;
  return SizedBox(
    width: band.width,
    height: band.height,
    child: Stack(
      children: [
        for (final cell in band.cells)
          PositionedDirectional(
            start: cell.left,
            width: cell.width,
            top: 0,
            bottom: 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: cell.header ? ink.withValues(alpha: .08) : null,
                border: Border(
                  bottom: BorderSide(
                    color: ink.withValues(alpha: .22),
                    width: .7,
                  ),
                ),
              ),
              child: Padding(
                padding: EdgeInsets.all(band.padding),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: cell.page.fragments.map(render).toList(),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

/// Marks a horizontal scrolling region so the outer page-turn gestures
/// leave both touch drags and trackpad input to the table.
class EpubWideTable extends StatefulWidget {
  const EpubWideTable({
    required this.initialOffset,
    required this.onScroll,
    required this.child,
    super.key,
  });

  final double initialOffset;
  final ValueChanged<double> onScroll;
  final Widget child;

  @override
  State<EpubWideTable> createState() => _EpubWideTableState();
}

class _EpubWideTableState extends State<EpubWideTable> {
  late final _controller = ScrollController(
    initialScrollOffset: widget.initialOffset,
    keepScrollOffset: false,
  )..addListener(_scrolled);

  void _scrolled() => widget.onScroll(_controller.offset);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    controller: _controller,
    scrollDirection: Axis.horizontal,
    child: widget.child,
  );
}
