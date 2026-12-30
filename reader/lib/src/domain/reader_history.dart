/// Transient jump history for one open document.
abstract interface class ReaderHistory {
  bool get canReturn;
  bool get canGoForward;
  Future<void> returnToPrevious();
  Future<void> goForward();
}
