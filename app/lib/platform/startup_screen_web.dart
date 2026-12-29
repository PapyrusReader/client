import 'package:web/web.dart' as web;

int _loadingScreens = 0;

/// Keep the original logo and animation across consecutive loading routes.
void Function()? retainStartupScreen() {
  final startup = web.document.getElementById('papyrus-startup');
  if (startup == null) return null;

  startup.setAttribute('data-retained', '');
  _loadingScreens++;

  return () {
    _loadingScreens--;
    if (_loadingScreens == 0) startup.remove();
  };
}
