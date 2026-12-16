import 'package:flutter/material.dart';

import '../domain/reader_preferences.dart';
import '../domain/reader_types.dart';
import '../engine/epub/epub_rich_layout.dart';
import '../engine/pdf/pdf_facade.dart' show applyPdfBrightness;

/// Renders a sample at the target viewport size without opening a document.
final class ReaderPagePreview extends StatelessWidget {
  const ReaderPagePreview({
    super.key,
    required this.format,
    required this.preferences,
    required this.size,
  });

  final ReaderFormat format;
  final ReaderPreferences preferences;
  final Size size;

  static final _sample = [
    _paragraph('The morning ferry', heading: true),
    _paragraph(
      'At first light the harbour was still. From the end of the pier, Mara could just make out the blue hills beyond the water.',
    ),
    _paragraph('She opened her notebook.'),
    _paragraph('Look for the house with the green door.', italic: true),
    _paragraph(
      'A bell sounded across the bay. The tide had turned, and the little ferry was coming home.',
    ),
    _paragraph(
      'By the time the boat reached the quay, a crowd had gathered behind her. There were baskets of apples and bunches of flowers wrapped in brown paper.',
    ),
    _paragraph(
      'The captain took her ticket, smiled, and pointed to a seat by the window.',
    ),
    _paragraph(
      'Out on the water the wind was warm. A flight of gulls crossed the sky and disappeared into the morning sun.',
    ),
    _paragraph(
      'Across the aisle an old man was unwrapping a sandwich. He broke off a corner of the bread and held it up to the glass. A gull kept pace with them for a moment, then banked away.',
    ),
    _paragraph('“First time on the island?” he asked.'),
    _paragraph(
      'Mara shook her head. She had made this crossing every summer as a child. She remembered the ships painted on the cabin walls and the smell of hot milk from the little café below deck.',
    ),
    _paragraph(
      'But there was one thing she could no longer picture. When she closed her eyes and tried to see the house, all she could remember was the sound of the piano.',
    ),
    _paragraph(
      'The first few notes came easily. She tapped them out on the windowsill, trying to find the rest of the tune.',
    ),
  ];

  static final _island = [
    _paragraph('The island', heading: true),
    _paragraph(
      'At the landing, a boy in a red cap was waiting for the mail. He caught the heavy bag in both arms and carried it up the steps to a bicycle leaning against the rail.',
    ),
    _paragraph(
      'Mara followed the path along the harbour. The bakery was still there, and the shop that sold fishing line and painted wooden boats. Beyond the shops, a narrow lane led up the hill.',
    ),
    _paragraph('Every door on the lane was green.'),
    _paragraph(
      'She sat on a low stone wall and took out her notebook. There was no number in the letter, no name for the house. She turned the page over in case she had missed something.',
    ),
    _paragraph(
      'Somewhere above her a window slid open. A chair scraped across a floor, and then she heard the unmistakable sound of someone practising scales.',
    ),
    _paragraph(
      'Mara waited. The scales stopped halfway up the keyboard. In the silence she heard a woman laugh.',
    ),
    _paragraph('One more time, from the beginning.', italic: true),
    _paragraph(
      'The notes she had tapped out on the ferry came floating down the hill. This time she could hear the whole tune.',
    ),
    _paragraph(
      'She put away the letter, picked up her bag and walked up the lane, past the first green door and the second, to the little house with the open window.',
    ),
  ];

  static EpubContentBlock _paragraph(
    String text, {
    bool heading = false,
    bool italic = false,
  }) => EpubContentBlock({
    'kind': heading ? 'h2' : 'p',
    'offset': 0,
    'length': text.length,
    'runs': [
      {'text': text, 'italic': italic},
    ],
  });

  @override
  Widget build(BuildContext context) => SizedBox.fromSize(
    size: contentSize,
    child: format.isReflowable
        ? ColoredBox(color: preferences.backgroundColor, child: _text(context))
        : _fixedPages(),
  );

  Widget _text(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final layout = preferences.textLayout(size, scaler);
    final pages = Future.wait([
      for (final chapter in [_sample, if (layout.columns == 2) _island])
        paginateEpub(
          chapter,
          preferences: preferences,
          contentSize: layout.contentSize,
          textScaler: scaler,
          direction: Directionality.of(context),
          cancelled: () => false,
        ).first,
    ]);

    return Align(
      alignment: Alignment.topCenter,
      child: SizedBox(
        width: layout.width,
        child: FutureBuilder<List<EpubRichPage>>(
          future: pages,
          builder: (context, snapshot) => Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final page in snapshot.data ?? const <EpubRichPage>[])
                Expanded(
                  child: ClipRect(
                    child: OverflowBox(
                      alignment: Alignment.topCenter,
                      maxHeight: double.infinity,
                      child: Padding(
                        padding: preferences.pageMargins,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final fragment in page.fragments)
                              Padding(
                                padding: EdgeInsets.only(
                                  bottom: fragment.spacing(preferences),
                                ),
                                child: Text.rich(
                                  fragment.block.span(
                                    preferences,
                                    start: fragment.start,
                                    end: fragment.end,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  static const _page = Size(540, 720);
  static const _gutter = 8.0;

  bool get _facing => preferences.facingPages(format, size.width);
  bool get _stacked =>
      !_facing && preferences.layoutMode == ReaderLayoutMode.scroll;

  /// Size of the first page or spread, without the simulated device's gutters.
  Size get spreadSize => format.isReflowable
      ? size
      : Size(_facing ? _page.width * 2 + _gutter : _page.width, _page.height);

  /// The second page in a continuous preview can be panned into view.
  Size get contentSize => !format.isReflowable && _stacked
      ? Size(_page.width, _page.height * 2 + _gutter)
      : spreadSize;

  Widget _fixedPages() => Flex(
    direction: _stacked ? Axis.vertical : Axis.horizontal,
    spacing: _gutter,
    children: [
      for (var index = 0; index < (_stacked || _facing ? 2 : 1); index++)
        SizedBox.fromSize(
          key: ValueKey(('preview-page', index)),
          size: _page,
          child: format == ReaderFormat.pdf
              ? Container(
                  color: preferences.backgroundColor,
                  padding: const EdgeInsets.all(_gutter),
                  child: applyPdfBrightness(
                    preferences.brightness,
                    _GuidePage(
                      crossing: index == 0,
                      highlightLinks: preferences.highlightLinks,
                    ),
                  ),
                )
              : Image.asset(
                  index == 0
                      ? 'assets/preview/ferry.webp'
                      : 'assets/preview/harbour.webp',
                  package: 'papyrus_reader',
                  fit: BoxFit.cover,
                  semanticLabel: index == 0
                      ? 'Mara spots a lighthouse from the ferry.'
                      : 'A cat leads Mara to a green door.',
                ),
        ),
    ],
  );
}

/// A fixed typeset page. Its text scales with the sheet, as it does in a PDF.
class _GuidePage extends StatelessWidget {
  const _GuidePage({required this.crossing, required this.highlightLinks});

  final bool crossing;
  final bool highlightLinks;

  static const _ink = Color(0xff102e44);
  static const _teal = Color(0xff116b70);
  static const _rule = Color(0xffb7cccd);

  @override
  Widget build(BuildContext context) {
    final rows = crossing
        ? const [
            ['West Quay', '07:15', '10:30', '14:00'],
            ['Gull Rock', '07:40', '10:55', '14:25'],
            ['Island Pier', '08:05', '11:20', '14:50'],
          ]
        : const [
            ['Island Pier', '0 km', '0 min'],
            ['North Cove', '1.2 km', '20 min'],
            ['The light', '3.5 km', '55 min'],
          ];

    return Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery.withNoTextScaling(
        child: DefaultTextStyle(
          style: const TextStyle(
            inherit: false,
            fontSize: 16,
            height: 1.4,
            color: _ink,
          ),
          child: ColoredBox(
            color: Colors.white,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('COASTAL FIELD GUIDE', style: _label),
                      Text(crossing ? 'BY WATER' : 'ON FOOT', style: _label),
                    ],
                  ),
                  const SizedBox(height: 9),
                  const ColoredBox(color: _teal, child: SizedBox(height: 2)),
                  const SizedBox(height: 14),
                  FittedBox(
                    alignment: Alignment.centerLeft,
                    fit: BoxFit.scaleDown,
                    child: Text(
                      crossing ? 'Island crossings' : 'The lighthouse walk',
                      style: const TextStyle(
                        fontFamily: 'Literata',
                        fontSize: 41,
                        height: 1.3,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Image.asset(
                    crossing
                        ? 'assets/preview/crossing.webp'
                        : 'assets/preview/headland.webp',
                    package: 'papyrus_reader',
                    width: 468,
                    height: 156,
                    fit: BoxFit.cover,
                    excludeFromSemantics: true,
                  ),
                  const SizedBox(height: 18),
                  Text(
                    crossing
                        ? 'Take the first boat from West Quay to see the sun rise over Gull Rock. As the ferry turns into the sound, look to port for the white tower above the pines.'
                        : 'From the pier, follow the lane past the green door and turn uphill at the old bakery. The path follows the cliff edge to the light, with views across the sound.',
                  ),
                  const Spacer(),
                  Text(
                    crossing ? 'Ferry departures' : 'Along the trail',
                    style: const TextStyle(
                      fontFamily: 'Literata',
                      fontSize: 23,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 10),
                  _line(
                    crossing
                        ? ['Landing', 'Morning', 'Midday', 'Afternoon']
                        : ['Waypoint', 'Distance', 'Time'],
                    header: true,
                  ),
                  for (final row in rows) _line(row),
                  const Spacer(),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        crossing ? 'Full ferry schedule' : 'Walking map',
                        style: TextStyle(
                          color: const Color(0xff125c99),
                          decoration: TextDecoration.underline,
                          backgroundColor: highlightLinks
                              ? Colors.blue.withAlpha(50)
                              : null,
                        ),
                      ),
                      Text(crossing ? '01' : '02', style: _label),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  static const _label = TextStyle(
    color: _teal,
    fontSize: 13,
    fontWeight: FontWeight.bold,
    letterSpacing: 1.6,
  );

  Widget _line(List<String> cells, {bool header = false}) => Container(
    height: 38,
    padding: const EdgeInsets.symmetric(horizontal: 10),
    decoration: BoxDecoration(
      color: header ? _teal : null,
      border: const Border(bottom: BorderSide(color: _rule)),
    ),
    child: Row(
      children: [
        for (var i = 0; i < cells.length; i++)
          Expanded(
            flex: i == 0 ? 3 : 2,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: i == 0 ? Alignment.centerLeft : Alignment.centerRight,
              child: Text(
                cells[i],
                style: TextStyle(
                  color: header ? Colors.white : _ink,
                  fontSize: 15,
                  fontWeight: header ? FontWeight.bold : FontWeight.normal,
                ),
              ),
            ),
          ),
      ],
    ),
  );
}
