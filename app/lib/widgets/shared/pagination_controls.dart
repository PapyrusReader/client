import 'package:flutter/material.dart';

class PaginationControls extends StatelessWidget {
  const PaginationControls({
    super.key,
    required this.page,
    required this.pageCount,
    required this.onPrevious,
    required this.onNext,
    this.previousLabel = 'Previous page',
    this.nextLabel = 'Next page',
  });

  /// For lists navigated by zero-based index.
  factory PaginationControls.indexed({
    Key? key,
    required int page,
    required int pageCount,
    required ValueChanged<int> onChanged,
    String previousLabel = 'Previous page',
    String nextLabel = 'Next page',
  }) => PaginationControls(
    key: key,
    page: page + 1,
    pageCount: pageCount,
    onPrevious: page > 0 ? () => onChanged(page - 1) : null,
    onNext: page + 1 < pageCount ? () => onChanged(page + 1) : null,
    previousLabel: previousLabel,
    nextLabel: nextLabel,
  );

  final String previousLabel;
  final String nextLabel;
  final int? page;
  final int? pageCount;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      IconButton(tooltip: previousLabel, icon: const Icon(Icons.chevron_left), onPressed: onPrevious),
      if (page != null) Flexible(child: Text(pageCount == null ? 'Page $page' : 'Page $page of $pageCount')),
      IconButton(tooltip: nextLabel, icon: const Icon(Icons.chevron_right), onPressed: onNext),
    ],
  );
}
