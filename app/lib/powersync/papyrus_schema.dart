import 'package:powersync/powersync.dart';

const _bookColumns = [
  Column.text('owner_user_id'),
  Column.text('title'),
  Column.text('subtitle'),
  Column.text('author'),
  Column.text('co_authors'),
  Column.text('isbn'),
  Column.text('isbn13'),
  Column.text('publisher'),
  Column.text('language'),
  Column.integer('page_count'),
  Column.text('description'),
  Column.text('cover_image_url'),
  Column.text('file_media_id'),
  Column.text('cover_media_id'),
  Column.text('reading_status'),
  Column.integer('current_page'),
  Column.real('current_position'),
  Column.text('current_cfi'),
  Column.integer('is_favorite'),
  Column.integer('rating'),
  Column.text('custom_metadata'),
  Column.text('added_at'),
  Column.text('updated_at'),
  Column.text('publication_date'),
  Column.text('file_format'),
  Column.integer('file_size'),
  Column.text('file_hash'),
  Column.integer('is_physical'),
  Column.text('physical_location'),
  Column.text('lent_to'),
  Column.text('lent_at'),
  Column.text('series_id'),
  Column.text('series_name'),
  Column.real('series_number'),
  Column.text('started_at'),
  Column.text('completed_at'),
  Column.text('last_read_at'),
];

const _removedBookColumns = [
  Column.text('completed_at'),
  Column.text('title'),
  Column.text('author'),
  Column.text('co_authors'),
  Column.text('cover_image_url'),
  Column.text('cover_media_id'),
  Column.text('custom_metadata'),
  Column.text('file_format'),
  Column.integer('is_physical'),
];

const _bookIndexes = [
  Index('books_added_at', [IndexedColumn('added_at')]),
  Index('books_title', [IndexedColumn('title')]),
];

const _shelvesColumns = [
  Column.text('owner_user_id'),
  Column.text('name'),
  Column.text('description'),
  Column.text('color_hex'),
  Column.integer('icon_code_point'),
  Column.text('icon_font_family'),
  Column.text('icon_font_package'),
  Column.integer('icon_match_text_direction'),
  Column.text('parent_shelf_id'),
  Column.integer('is_smart'),
  Column.text('smart_query'),
  Column.integer('sort_order'),
  Column.text('created_at'),
  Column.text('updated_at'),
];

const _tagsColumns = [
  Column.text('owner_user_id'),
  Column.text('name'),
  Column.text('color_hex'),
  Column.text('description'),
  Column.text('created_at'),
];

const _notesColumns = [
  Column.text('owner_user_id'),
  Column.text('book_id'),
  Column.text('title'),
  Column.text('content'),
  Column.text('location'),
  Column.text('tags'),
  Column.integer('is_pinned'),
  Column.text('created_at'),
  Column.text('updated_at'),
];

const _annotationsColumns = [
  Column.text('owner_user_id'),
  Column.text('book_id'),
  Column.text('selected_text'),
  Column.text('color'),
  Column.text('location'),
  Column.text('note'),
  Column.text('created_at'),
  Column.text('updated_at'),
];

const _bookmarkColumns = [
  Column.text('reader_locator'),
  Column.text('owner_user_id'),
  Column.text('book_id'),
  Column.real('position'),
  Column.integer('page_number'),
  Column.text('chapter_title'),
  Column.text('note'),
  Column.text('color_hex'),
  Column.text('created_at'),
  Column.text('updated_at'),
];

const _bookmarkIndexes = [
  Index('bookmarks_book_id', [IndexedColumn('book_id')]),
];

const _bookShelvesColumns = [
  Column.text('owner_user_id'),
  Column.text('book_id'),
  Column.text('shelf_id'),
  Column.text('added_at'),
  Column.integer('sort_order'),
];

const _bookTagsColumns = [
  Column.text('owner_user_id'),
  Column.text('book_id'),
  Column.text('tag_id'),
  Column.text('created_at'),
];

const _trackingColumns = [
  Column.text('owner_user_id'),
  Column.text('payload'),
  Column.text('created_at'),
  Column.text('updated_at'),
];
const _stagingColumns = [
  Column.text('table_name'),
  Column.text('row_id'),
  Column.text('payload'),
  Column.integer('deleted'),
];
const _timerColumns = [
  ..._trackingColumns,
  Column.text('status'),
  Column.text('base_version'),
];
const papyrusAccountSchema = Schema([
  Table.localOnly('activity_capabilities', [Column.integer('compact')]),
  Table.localOnly('account_restore', [Column.text('attempt'), Column.text('previous_rows'), Column.text('downloads')]),
  Table('reading_timers', _timerColumns),
  Table('reading_goals', _trackingColumns, trackPreviousValues: TrackPreviousValuesOptions(columnFilter: ['payload'])),
  // Requeue a deferred delete after the original local row has already gone.
  Table.insertOnly('goal_deletions', [Column.text('target_table')]),
  Table('reading_activities', _trackingColumns),
  Table('removed_books', _removedBookColumns),
  Table.localOnly('local_removed_books', [..._removedBookColumns, Column.text('last_read_at')]),
  Table('statistics_resets', _trackingColumns),
  Table('goal_periods', _trackingColumns),
  Table.localOnly('tracking_staging', _stagingColumns),
  Table.localOnly('reading_timer', [Column.text('payload')]),
  Table('books', _bookColumns, indexes: _bookIndexes),
  Table('shelves', _shelvesColumns),
  Table('tags', _tagsColumns),
  Table('notes', _notesColumns),
  Table('annotations', _annotationsColumns),
  Table('bookmarks', _bookmarkColumns, indexes: _bookmarkIndexes),
  Table('book_shelves', _bookShelvesColumns),
  Table('book_tags', _bookTagsColumns),
]);

const papyrusGuestSchema = Schema([
  Table.localOnly('reading_timers', _timerColumns),
  Table.localOnly('reading_goals', _trackingColumns),
  Table.localOnly('reading_activities', _trackingColumns),
  Table.localOnly('removed_books', [..._removedBookColumns, Column.text('last_read_at')]),
  Table.localOnly('statistics_resets', _trackingColumns),
  Table.localOnly('goal_periods', _trackingColumns),
  Table.localOnly('tracking_staging', _stagingColumns),
  Table.localOnly('reading_timer', [Column.text('payload')]),
  Table.localOnly('books', _bookColumns, indexes: _bookIndexes),
  Table.localOnly('shelves', _shelvesColumns),
  Table.localOnly('tags', _tagsColumns),
  Table.localOnly('notes', _notesColumns),
  Table.localOnly('annotations', _annotationsColumns),
  Table.localOnly('bookmarks', _bookmarkColumns, indexes: _bookmarkIndexes),
  Table.localOnly('book_shelves', _bookShelvesColumns),
  Table.localOnly('book_tags', _bookTagsColumns),
]);
