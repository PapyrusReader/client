import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:papyrus/models/collection_grid_size.dart';
import 'package:papyrus/providers/collection_grid_density.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/opds/opds_browser.dart';
import 'package:papyrus/opds/opds_catalog_store.dart';
import 'package:papyrus/opds/opds_http_client.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/opds/opds_library.dart';
import 'package:papyrus/opds/opds_resource_cache.dart';

class OpdsCatalogs extends ChangeNotifier {
  OpdsCatalogs(this.store, {this.library, this.cache, PreferencesProvider? preferences})
    : gridDensity = CollectionGridDensity(section: CollectionGridSection.catalogs, preferences: preferences);

  final CollectionGridDensity gridDensity;
  final OpdsCatalogStore store;
  final OpdsLibrary? library;
  final OpdsResourceCache? cache;
  String? _scope;
  String? get scope => _scope;
  int revision = 0;
  List<OpdsCatalog> catalogs = const [];
  // Catalog configuration changes reset active downloads. View changes must stay separate.
  final _viewModes = ValueNotifier<Map<OpdsCatalog, LibraryViewMode>>(const {});
  late final Listenable viewChanges = Listenable.merge([_viewModes, gridDensity]);
  final _searchable = <OpdsCatalog>{};

  bool supportsSearch(OpdsCatalog catalog) => _searchable.contains(catalog);

  void rememberRoot(OpdsCatalog catalog, OpdsFeed feed) {
    if (feed.searchLink == null) {
      _searchable.remove(catalog);
    } else {
      _searchable.add(catalog);
    }
  }

  String? error;
  bool _disposed = false;

  OpdsCatalog? find(String id) {
    for (final catalog in catalogs) {
      if (catalog.id == id) {
        return catalog;
      }
    }

    return null;
  }

  void setScope(String? scope) {
    if (_scope == scope) {
      return;
    }

    _scope = scope;
    library?.setScope(scope);
    cache?.setScope(scope);
    reload();
  }

  void reload() {
    revision++;
    _searchable.clear();
    error = null;

    try {
      catalogs = _scope == null ? const [] : List.unmodifiable(store.available(_scope!));
    } catch (failure) {
      catalogs = const [];
      error = opdsErrorMessage(failure);
    }

    _viewModes.value = {for (final catalog in catalogs) catalog: ?store.viewMode(_activeScope, catalog.id)};

    if (!_disposed) {
      notifyListeners();
    }
  }

  String get _activeScope {
    final scope = _scope;

    if (scope == null) {
      throw const OpdsException('Wait for the library account to finish loading.');
    }

    return scope;
  }

  Future<OpdsCredentials?> credentials(String id) async {
    final scope = _activeScope;
    final catalog = find(id);
    final currentRevision = revision;

    if (catalog == null) {
      throw const OpdsCancelled();
    }

    if (catalog is BuiltInCatalog) {
      return null;
    }

    final credentials = await store.credentials(scope, id, expectedOrigin: catalog.uri.origin);

    if (_scope != scope || revision != currentRevision || _disposed) {
      throw const OpdsCancelled();
    }

    return credentials;
  }

  Future<void> save(OpdsCatalog catalog, {OpdsCredentials? credentials, bool clearCredentials = false}) async {
    final scope = _activeScope;
    final previous = find(catalog.id);

    await store.save(scope, catalog, credentials: credentials, clearCredentials: clearCredentials);

    if (previous != null && (previous.uri != catalog.uri || credentials != null || clearCredentials)) {
      await cache?.invalidateCatalog(previous, scope: scope);
      await library?.forgetCatalog(previous.id, scope: scope);
    }

    if (_scope == scope && !_disposed) {
      reload();
    }
  }

  Future<void> remove(String id) async {
    final scope = _scope;

    if (scope == null) {
      return;
    }

    final catalog = find(id);

    await store.remove(scope, id);

    if (catalog != null) {
      await cache?.invalidateCatalog(catalog, scope: scope);
      await library?.forgetCatalog(id, scope: scope);
    }

    if (_scope == scope && !_disposed) {
      reload();
    }
  }

  Future<void> clearScope(String scope) async {
    await cache?.clearScope(scope);
    await library?.clearScope(scope);
    await store.clearScope(scope);

    if (_scope == scope && !_disposed) {
      reload();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _viewModes.dispose();
    gridDensity.dispose();
    super.dispose();
  }
}

/// A feed chooses its initial layout from its covers until the user picks a
/// mode for the catalog. Column width is shared across catalogs only.
class CatalogViewControls implements CollectionViewControls {
  CatalogViewControls(this.catalogs, this.catalog, this.feed, this.gridAvailableWidth) : _revision = catalogs.revision;

  final int _revision;
  final OpdsCatalogs catalogs;
  final OpdsCatalog catalog;
  final OpdsFeed feed;

  @override
  final ValueNotifier<double> gridAvailableWidth;

  @override
  CollectionGridDensity get gridDensity => catalogs.gridDensity;

  @override
  LibraryViewMode get viewMode =>
      catalogs._viewModes.value[catalog] ?? (feed.hasCovers ? LibraryViewMode.grid : LibraryViewMode.list);

  @override
  void setViewMode(LibraryViewMode mode) {
    if (catalogs.revision != _revision || catalogs._disposed) {
      return;
    }

    final modes = catalogs._viewModes;
    unawaited(catalogs.store.setViewMode(catalogs._activeScope, catalog.id, mode));
    modes.value = {...modes.value, catalog: mode};
  }

  @override
  void addListener(VoidCallback listener) => catalogs.viewChanges.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => catalogs.viewChanges.removeListener(listener);
}
