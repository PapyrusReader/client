/// Index a library snapshot on first use, preserving membership and preview order.
/// All lookups derive from the same rows, including after a profile change.
class BookRelations<T> {
  BookRelations({required this.bookId, required this.groupId});

  final String Function(T) bookId;
  final String Function(T) groupId;
  final _rows = <T>[];
  Map<String, List<String>>? _byGroup;
  Map<String, List<String>>? _byBook;

  List<T> get rows => List.unmodifiable(_rows);

  List<String> booksIn(String id) => (_byGroup ??= _index(groupId, bookId))[id] ?? const [];
  List<String> groupsFor(String id) => (_byBook ??= _index(bookId, groupId))[id] ?? const [];

  Map<String, List<String>> _index(String Function(T) key, String Function(T) value) {
    final result = <String, List<String>>{};

    for (final row in _rows) {
      (result[key(row)] ??= []).add(value(row));
    }

    return result;
  }

  void replace(Iterable<T> rows) {
    _rows
      ..clear()
      ..addAll(rows);

    _byGroup = null;
    _byBook = null;
  }

  void removeWhere(bool Function(T) test) {
    _rows.removeWhere(test);
    _byGroup = null;
    _byBook = null;
  }

  void upsert(T row) {
    final book = bookId(row);
    final group = groupId(row);

    if (groupsFor(book).contains(group)) {
      removeWhere((other) => bookId(other) == book && groupId(other) == group);
    }

    _rows.add(row);

    if (_byGroup case final index?) {
      (index[group] ??= []).add(book);
    }

    if (_byBook case final index?) {
      (index[book] ??= []).add(group);
    }
  }
}
