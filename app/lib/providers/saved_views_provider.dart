import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:papyrus/data/library_view_store.dart';
import 'package:papyrus/models/collection_grid_size.dart';
import 'package:papyrus/models/library_view.dart';
import 'package:papyrus/providers/collection_grid_density.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:papyrus/providers/preferences_provider.dart';

/// Named views and the current layout for one collection within a library profile.
abstract class SavedViewsProvider<T extends CollectionView> extends ChangeNotifier implements CollectionViewControls {
  SavedViewsProvider({
    required CollectionGridSection section,
    required CollectionViewStore<T>? store,
    PreferencesProvider? preferences,
    CollectionViewControls? parentLayout,
    LibraryViewMode initialMode = LibraryViewMode.grid,
  }) : _viewStore = store,
       _delegate = store == null && preferences == null ? parentLayout : null,
       _initialLayout = (
         mode: parentLayout?.viewMode ?? initialMode,
         coverWidth:
             parentLayout?.gridDensity.width ?? preferences?.gridItemWidth(section) ?? CollectionGridSize.defaultWidth,
       ) {
    _viewMode = _initialLayout.mode;
    gridDensity =
        _delegate?.gridDensity ??
        CollectionGridDensity(section: section, preferences: store == null ? preferences : null);

    if (_delegate == null) {
      gridDensity.width = _initialLayout.coverWidth;
      gridDensity.addListener(viewChanged);
    }
  }

  final CollectionViewStore<T>? _viewStore;
  final CollectionViewControls? _delegate;
  final LibraryLayout _initialLayout;
  late LibraryViewMode _viewMode;
  String? _viewScope;
  String? _activeViewName;
  LibraryLayout? _layoutBeforeView;
  Map<String, T> _savedViews = {};
  bool _restoringView = false;
  int _revision = 0;

  String? get viewScope => _viewScope;
  String? get activeViewName => _activeViewName;
  Iterable<String> get savedViewNames => _savedViews.keys;

  @override
  late final CollectionGridDensity gridDensity;
  @override
  final gridAvailableWidth = ValueNotifier(0.0);

  @override
  LibraryViewMode get viewMode => _delegate?.viewMode ?? _viewMode;

  LibraryLayout get _currentLayout => (mode: viewMode, coverWidth: gridDensity.width);

  @protected
  T captureView();

  @protected
  void applyViewControls(T? view);

  @protected
  void resetTransientState();

  void setViewScope(String? scope) {
    if (_viewScope == scope) {
      return;
    }

    _revision++;
    _viewScope = scope;
    resetTransientState();
    _restoreSession(scope == null ? null : _viewStore?.read(scope));
    notifyListeners();
  }

  void _restoreSession(LibraryViewSession<T>? session) {
    _savedViews = session?.saved ?? {};
    _activeViewName = session?.activeName;
    _restoreView(session?.current);
    // Older active sessions only recorded the layout they opened with.
    _layoutBeforeView = _activeViewName == null ? null : session?.layoutBeforeView ?? _currentLayout;
  }

  void _restoreView(T? view) {
    applyViewControls(view);
    _restoreLayout(view == null ? _initialLayout : (mode: view.mode, coverWidth: view.coverWidth));
  }

  @protected
  void resetView() {
    applyViewControls(null);

    if (_layoutBeforeView case final layout?) {
      _restoreLayout(layout);
    }

    _detachView();
    viewChanged();
  }

  void _restoreLayout(LibraryLayout layout) {
    _viewMode = layout.mode;
    _restoringView = true;
    gridDensity.width = layout.coverWidth;
    _restoringView = false;
  }

  void _detachView() {
    _activeViewName = null;
    _layoutBeforeView = null;
  }

  @protected
  void viewChanged() {
    if (_restoringView) {
      return;
    }

    unawaited(
      _saveCurrentView().catchError((Object error, StackTrace stack) {
        FlutterError.reportError(
          FlutterErrorDetails(exception: error, stack: stack, library: 'Collection view preferences'),
        );
      }),
    );
  }

  Future<void> _persistView({MapEntry<String, T>? saved, MapEntry<String, T>? previous}) async {
    _revision++;
    final scope = _viewScope;

    if (scope != null) {
      await _viewStore?.write(
        scope,
        current: _savedViews[_activeViewName] ?? captureView(),
        activeName: _activeViewName,
        layoutBeforeView: _layoutBeforeView,
        saved: saved,
        previous: previous,
      );
    }
  }

  bool nameAvailable(String name, {String? except}) =>
      name.trim().isNotEmpty &&
      !_savedViews.keys.any((key) => key != except && key.toLowerCase() == name.trim().toLowerCase());

  Future<void> saveView(String name) {
    name = name.trim();

    if (!nameAvailable(name) || _viewScope == null) {
      throw StateError('Choose an available view name.');
    }

    _layoutBeforeView ??= _currentLayout;
    _activeViewName = name;
    return _saveCurrentView();
  }

  Future<void> _saveCurrentView() {
    final name = _activeViewName;

    if (name == null) {
      final write = _persistView();
      notifyListeners();
      return write;
    }

    final oldView = _savedViews[name];
    final view = captureView();
    _savedViews[name] = view;

    return _saveAndNotify(
      saved: MapEntry(name, view),
      previous: oldView == null ? null : MapEntry(name, oldView),
    );
  }

  Future<void> selectView(String name) {
    final view = _savedViews[name]!;
    _layoutBeforeView ??= _currentLayout;
    _restoreView(view);
    _activeViewName = name;
    return _saveAndNotify();
  }

  Future<void> renameView(String name, String newName) {
    newName = newName.trim();

    if (!nameAvailable(newName, except: name)) {
      throw StateError('Choose an available view name.');
    }

    final view = _savedViews.remove(name)!;
    _savedViews[newName] = view;

    if (_activeViewName == name) {
      _activeViewName = newName;
    }

    return _saveAndNotify(saved: MapEntry(newName, view), previous: MapEntry(name, view));
  }

  Future<void> deleteView(String name) {
    final view = _savedViews.remove(name)!;

    if (_activeViewName == name) {
      _detachView();
    }

    return _saveAndNotify(previous: MapEntry(name, view));
  }

  Future<void> _saveAndNotify({MapEntry<String, T>? saved, MapEntry<String, T>? previous}) async {
    final scope = _viewScope!;
    final write = _persistView(saved: saved, previous: previous);
    final revision = _revision;
    notifyListeners();

    try {
      await write;
    } catch (_) {
      if (_revision == revision) {
        _restoreSession(_viewStore?.read(scope));
        notifyListeners();
      }

      rethrow;
    }
  }

  @override
  void setViewMode(LibraryViewMode mode) {
    if (_delegate case final delegate?) {
      delegate.setViewMode(mode);
      return;
    }

    if (_viewMode == mode) {
      return;
    }

    _viewMode = mode;
    viewChanged();
  }

  @override
  void dispose() {
    _revision++;
    _viewScope = null;
    gridAvailableWidth.dispose();

    if (_delegate == null) {
      gridDensity.dispose();
    }

    super.dispose();
  }
}
