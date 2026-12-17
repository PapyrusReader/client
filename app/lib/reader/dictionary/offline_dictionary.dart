import 'dart:async';

typedef Meaning = ({String part, String definition, String? example});

abstract interface class OfflineDictionary {
  FutureOr<List<Meaning>> lookup(String word);
}
