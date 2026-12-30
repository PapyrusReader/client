import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:papyrus/models/collection_grid_size.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:papyrus/reader/reading_defaults.dart';
import 'package:papyrus_reader/papyrus_reader.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Provider for user preferences persisted via SharedPreferences.
///
/// Manages theme, reading defaults, library display, notification toggles,
/// storage & sync configuration, privacy, and accessibility settings.
/// All changes are written through to disk immediately.
class PreferencesProvider extends ChangeNotifier {
  final SharedPreferences _prefs;

  PreferencesProvider(this._prefs);

  // -- Keys -----------------------------------------------------------------

  // Theme
  static const _keyThemeMode = 'theme_mode';
  static const _keyPageAlignment = 'page_alignment';

  // Reading
  static const _keyDefaultFont = 'default_font';
  static const _keyDefaultFontSize = 'default_font_size';
  static const _keyLineSpacing = 'line_spacing';
  static const _keyTextAlignment = 'text_alignment';
  static const _keyMargins = 'margins';
  static const _keyReadingMode = 'reading_mode';
  static const _keyPageTurnAnimation = 'page_turn_animation';
  static const _keyDefaultHighlightColor = 'default_highlight_color';

  // Library
  static const _keyDefaultViewMode = 'default_view_mode';
  static const _keyBooksGridItemWidth = 'library_grid_item_width';
  static const _keyCatalogsGridItemWidth = 'catalogs_grid_item_width';
  static const _keyShelvesViewMode = 'shelves_view_mode';
  static const _keyShelvesGridItemWidth = 'shelves_grid_item_width';
  static const _keyDefaultSortOrder = 'default_sort_order';
  static const _keyMetadataSource = 'metadata_source';
  static const _keyAnnotationExportFormat = 'annotation_export_format';

  // Notifications
  static const _keyGoalReminders = 'goal_reminders';
  static const _keyStreakAlerts = 'streak_alerts';
  static const _keySyncStatusNotifications = 'sync_status_notifications';

  // Storage
  static const _keyStorageBackend = 'storage_backend';
  static const _keySyncEnabled = 'sync_enabled';
  static const _keyServerUrl = 'server_url';
  static const _keyServerType = 'server_type';
  static const _keySyncInterval = 'sync_interval';
  static const _keyConflictResolution = 'conflict_resolution';
  static const _keyAcquisitionEnabled = 'acquisition_enabled';

  // Privacy
  static const _keyAnalyticsOptIn = 'analytics_opt_in';

  // Accessibility
  static const _keyReduceAnimations = 'reduce_animations';
  static const _keyDyslexiaFont = 'dyslexia_font';
  static const _keyInterfaceTextEnlargement = 'interface_text_enlargement';
  static const _keyIncreaseContrast = 'increase_contrast';
  static const _keyBoldInterfaceText = 'bold_interface_text';

  static const interfaceTextEnlargements = [1.0, 1.15, 1.3, 1.5, 2.0];

  // -- Theme ----------------------------------------------------------------

  /// Current theme mode preference: 'light', 'dark', 'eink', or 'system'.
  String get themeModePref => _prefs.getString(_keyThemeMode) ?? 'system';

  /// Whether the e-ink theme is selected.
  bool get isEinkMode => themeModePref == 'eink';

  /// Resolved [ThemeMode] for use in MaterialApp.
  ThemeMode get themeMode {
    switch (themeModePref) {
      case 'light':
      case 'eink':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
      default:
        return ThemeMode.system;
    }
  }

  set themeModePref(String value) {
    _prefs.setString(_keyThemeMode, value);
    notifyListeners();
  }

  /// Alignment of pages with constrained content widths.
  String get pageAlignment => _prefs.get(_keyPageAlignment) == 'center' ? 'center' : 'left';

  set pageAlignment(String value) {
    final alignment = value == 'center' ? 'center' : 'left';

    if (pageAlignment == alignment) {
      return;
    }

    _prefs.setString(_keyPageAlignment, alignment);
    notifyListeners();
  }

  // -- Reading --------------------------------------------------------------

  ReaderPreferences readerPreferences(ReaderFormat format, ColorScheme colors) {
    final group = ReadingGroup.forFormat(format);
    final saved = _readReaderMap(group.storageKey);

    if (saved.containsKey('pageTurnAnimation')) {
      return group.resolve(saved, colors);
    }

    // Earlier versions shared mode between books and comics, and animation across all formats.
    final migrated = group.resolve({
      ...saved,
      'pageTurnAnimation': _prefs.get(_keyPageTurnAnimation),
      if (group != ReadingGroup.pdfs) 'readingMode': _prefs.get(_keyReadingMode),
      if (group == ReadingGroup.books) ...{
        'font': saved['font'] ?? _prefs.get(_keyDefaultFont),
        'fontSize': _prefs.get(_keyDefaultFontSize),
        'lineHeight': switch (_prefs.get(_keyLineSpacing)) {
          'compact' => 1.25,
          'relaxed' => 1.75,
          _ => 1.5,
        },
        'margin': switch (_prefs.get(_keyMargins)) {
          'small' => 16,
          'large' => 40,
          _ => 24,
        },
      },
    }, colors);

    _prefs.setString(group.storageKey, jsonEncode(group.encode(migrated)));
    return migrated;
  }

  void saveReaderPreferences(ReaderFormat format, ReaderPreferences preferences) {
    final group = ReadingGroup.forFormat(format);
    final encoded = jsonEncode(group.encode(preferences));

    if (_prefs.get(group.storageKey) == encoded) {
      return;
    }

    _prefs.setString(group.storageKey, encoded);
    notifyListeners();
  }

  /// Text alignment: 'left' or 'justify'.
  String get textAlignment => _prefs.getString(_keyTextAlignment) ?? 'left';

  set textAlignment(String value) {
    _prefs.setString(_keyTextAlignment, value);
    notifyListeners();
  }

  /// Highlight color: 'yellow', 'green', 'blue', 'pink', or 'orange'.
  String get defaultHighlightColor => _prefs.getString(_keyDefaultHighlightColor) ?? 'yellow';

  set defaultHighlightColor(String value) {
    _prefs.setString(_keyDefaultHighlightColor, value);
    notifyListeners();
  }

  Map<String, Object?> pdfView(String scope, String bookId) => _readReaderMap(_pdfViewKey(scope, bookId));

  Future<void> savePdfView(String scope, String bookId, Map<String, Object?> value) async {
    await _prefs.setString(_pdfViewKey(scope, bookId), jsonEncode(value));
  }

  String _pdfViewKey(String scope, String bookId) => 'pdf_view:${jsonEncode([scope, bookId])}';

  Map<String, Object?> _readReaderMap(String key) {
    final value = _prefs.get(key);

    if (value is! String) {
      return const {};
    }

    try {
      final decoded = jsonDecode(value);
      return decoded is Map<String, Object?> ? decoded : const {};
    } on FormatException {
      return const {};
    }
  }

  // -- Library --------------------------------------------------------------

  String _gridItemWidthKey(CollectionGridSection section) => switch (section) {
    CollectionGridSection.books => _keyBooksGridItemWidth,
    CollectionGridSection.catalogs => _keyCatalogsGridItemWidth,
    CollectionGridSection.shelves => _keyShelvesGridItemWidth,
  };

  double gridItemWidth(CollectionGridSection section) =>
      CollectionGridSize.normalize(_prefs.getDouble(_gridItemWidthKey(section)) ?? CollectionGridSize.defaultWidth);

  void setGridItemWidth(CollectionGridSection section, double value) {
    final normalized = CollectionGridSize.normalize(value);

    if (gridItemWidth(section) == normalized) {
      return;
    }

    _prefs.setDouble(_gridItemWidthKey(section), normalized);
    notifyListeners();
  }

  LibraryViewMode get shelvesViewMode =>
      _prefs.getString(_keyShelvesViewMode) == LibraryViewMode.list.name ? LibraryViewMode.list : LibraryViewMode.grid;

  set shelvesViewMode(LibraryViewMode mode) {
    if (shelvesViewMode == mode) {
      return;
    }

    _prefs.setString(_keyShelvesViewMode, mode.name);
    notifyListeners();
  }

  /// Library view mode: 'grid', 'list', or 'compact'.
  String get defaultViewMode => _prefs.getString(_keyDefaultViewMode) ?? 'grid';

  set defaultViewMode(String value) {
    _prefs.setString(_keyDefaultViewMode, value);
    notifyListeners();
  }

  /// Sort order: 'title', 'author', 'date_added', 'last_read', or 'rating'.
  String get defaultSortOrder => _prefs.getString(_keyDefaultSortOrder) ?? 'date_added';

  set defaultSortOrder(String value) {
    _prefs.setString(_keyDefaultSortOrder, value);
    notifyListeners();
  }

  /// Metadata source: 'Open Library' or 'Google Books'.
  String get metadataSource => _prefs.getString(_keyMetadataSource) ?? 'Open Library';

  set metadataSource(String value) {
    _prefs.setString(_keyMetadataSource, value);
    notifyListeners();
  }

  /// Annotation export format: 'Markdown', 'PDF', 'TXT', or 'HTML'.
  String get annotationExportFormat => _prefs.getString(_keyAnnotationExportFormat) ?? 'Markdown';

  set annotationExportFormat(String value) {
    _prefs.setString(_keyAnnotationExportFormat, value);
    notifyListeners();
  }

  // -- Notifications --------------------------------------------------------

  bool get goalReminders => _prefs.getBool(_keyGoalReminders) ?? true;

  set goalReminders(bool value) {
    _prefs.setBool(_keyGoalReminders, value);
    notifyListeners();
  }

  bool get streakAlerts => _prefs.getBool(_keyStreakAlerts) ?? true;

  set streakAlerts(bool value) {
    _prefs.setBool(_keyStreakAlerts, value);
    notifyListeners();
  }

  bool get syncStatusNotifications => _prefs.getBool(_keySyncStatusNotifications) ?? false;

  set syncStatusNotifications(bool value) {
    _prefs.setBool(_keySyncStatusNotifications, value);
    notifyListeners();
  }

  // -- Storage -------------------------------------------------------

  String get storageBackend => _prefs.getString(_keyStorageBackend) ?? 'Local';

  set storageBackend(String value) {
    _prefs.setString(_keyStorageBackend, value);
    notifyListeners();
  }

  bool get syncEnabled => _prefs.getBool(_keySyncEnabled) ?? false;

  set syncEnabled(bool value) {
    _prefs.setBool(_keySyncEnabled, value);
    notifyListeners();
  }

  String get serverUrl => _prefs.getString(_keyServerUrl) ?? '';

  set serverUrl(String value) {
    _prefs.setString(_keyServerUrl, value);
    notifyListeners();
  }

  /// Server type: 'official' or 'self-hosted'.
  String get serverType => _prefs.getString(_keyServerType) ?? 'official';

  set serverType(String value) {
    _prefs.setString(_keyServerType, value);
    notifyListeners();
  }

  /// Sync interval: 'realtime', '1min', '5min', or 'manual'.
  String get syncInterval => _prefs.getString(_keySyncInterval) ?? '5min';

  set syncInterval(String value) {
    _prefs.setString(_keySyncInterval, value);
    notifyListeners();
  }

  /// Conflict resolution: 'server', 'client', or 'ask'.
  String get conflictResolution => _prefs.getString(_keyConflictResolution) ?? 'server';

  set conflictResolution(String value) {
    _prefs.setString(_keyConflictResolution, value);
    notifyListeners();
  }

  bool get acquisitionEnabled => _prefs.getBool(_keyAcquisitionEnabled) ?? false;

  set acquisitionEnabled(bool value) {
    _prefs.setBool(_keyAcquisitionEnabled, value);
    notifyListeners();
  }

  // -- Privacy --------------------------------------------------------------

  bool get analyticsOptIn => _prefs.getBool(_keyAnalyticsOptIn) ?? false;

  set analyticsOptIn(bool value) {
    _prefs.setBool(_keyAnalyticsOptIn, value);
    notifyListeners();
  }

  // -- Accessibility --------------------------------------------------------

  double get interfaceTextEnlargement {
    final value = _prefs.get(_keyInterfaceTextEnlargement);
    return value is double && interfaceTextEnlargements.contains(value) ? value : 1.0;
  }

  set interfaceTextEnlargement(double value) {
    _prefs.setDouble(_keyInterfaceTextEnlargement, interfaceTextEnlargements.contains(value) ? value : 1.0);
    notifyListeners();
  }

  bool get increaseContrast => _prefs.getBool(_keyIncreaseContrast) ?? false;

  set increaseContrast(bool value) {
    _prefs.setBool(_keyIncreaseContrast, value);
    notifyListeners();
  }

  bool get boldInterfaceText => _prefs.getBool(_keyBoldInterfaceText) ?? false;

  set boldInterfaceText(bool value) {
    _prefs.setBool(_keyBoldInterfaceText, value);
    notifyListeners();
  }

  bool get reduceAnimations => _prefs.getBool(_keyReduceAnimations) ?? false;

  set reduceAnimations(bool value) {
    _prefs.setBool(_keyReduceAnimations, value);
    notifyListeners();
  }

  bool get dyslexiaFont => _prefs.getBool(_keyDyslexiaFont) ?? false;

  set dyslexiaFont(bool value) {
    _prefs.setBool(_keyDyslexiaFont, value);
    notifyListeners();
  }
}
