import 'package:powersync/powersync.dart';
import 'package:sqlite_async/sqlite_async.dart';

// SQLite integer division truncates toward zero for dates before 1970.
String activityDaySql(String time) => '(($time)/86400000000 - (($time)%86400000000 < 0))';

// SQLite's fractional datetime conversion rounds to milliseconds. Keep the
// fractional digits separate so midnight and reset boundaries stay exact.
String activityMicros(String field) =>
    """
  (CAST(strftime('%s', substr($field,1,19) ||
    CASE WHEN substr($field,-6,1) IN ('+', '-') THEN substr($field,-6) ELSE 'Z' END) AS INTEGER) * 1000000
    + CASE WHEN substr($field,20,1) = '.' THEN
      CAST(round(CAST('0.' || substr($field,21,6) AS REAL) * 1000000) AS INTEGER) ELSE 0 END)
""";

/// SQLite projections are disposable. No derived column is uploaded or backed up.
/// PowerSync writes the backing tables directly during download, bypassing view
/// triggers. Keep knowledge of the SDK's backing tables confined to this adapter.
class ActivityIndex {
  ActivityIndex(this.database);

  final PowerSyncDatabase database;
  Future<void>? _installed;
  Future<void>? _ready;
  late String _table;
  int? _cursor;

  Future<void> install() => _installed ??= _install();

  Future<void> prepare() => _ready ??= _backfill();

  static Future<void> clear(SqliteWriteContext tx) async {
    if (await tx.getOptional("SELECT 1 FROM sqlite_master WHERE name='activity_calendar'") == null) return;
    await tx.execute('DELETE FROM activity_days');
    await tx.execute('DELETE FROM activity_dirty');
    await tx.execute('DELETE FROM activity_index');
    await tx.execute('UPDATE activity_calendar SET zone=NULL,cutoff=NULL,revision=revision+1,generation=generation+1');
  }

  static const _stage = 'ps_data_local__tracking_staging';
  static const _fields = r"""
    json_extract(payload,'$.book_id') book, json_extract(payload,'$.start_time') t0,
    json_extract(payload,'$.end_time') t1, coalesce(json_extract(payload,'$.kind'),'reading') kind,
    coalesce(json_extract(payload,'$.source'),'manual') source, json_extract(payload,'$.session_id') session,
    json_extract(payload,'$.correction_of') original, json_extract(payload,'$.device_type') device
  """;

  static String _project(String from, bool staged) {
    final select = staged
        ? r"""
      SELECT json_extract(data,'$.row_id') id,id staged,json_extract(data,'$.payload') payload,
             json_extract(data,'$.deleted') deleted
      FROM (SELECT * FROM """ +
              from +
              r""")
      WHERE json_extract(data,'$.table_name') IN ('reading_activities','reader_draft')
    """
        : "SELECT id, NULL staged, json_extract(data,'\$.payload') payload,0 deleted FROM $from";
    return """
      SELECT id, staged IS NOT NULL, staged, deleted, book, ${activityMicros('t0')}, ${activityMicros('t1')},
             kind, source, session, original, device
      FROM (SELECT id, staged, deleted, $_fields FROM ($select))
    """;
  }

  Future<void> _install() async {
    final source = await database.get(
      "SELECT name FROM sqlite_master WHERE type='table' AND name IN ('ps_data__reading_activities','ps_data_local__reading_activities')",
    );
    final table = _table = source['name'] as String;
    _cursor = await database.writeTransaction<int?>((tx) async {
      final installed = await tx.get(
        "SELECT count(*) n FROM sqlite_master WHERE type='trigger' AND name LIKE 'papyrus_activity_v1_%'",
      );

      if (installed['n'] == 6) {
        final view = await tx.getOptional("SELECT sql FROM sqlite_master WHERE name='effective_activity'");
        if (view != null) return (await tx.get('SELECT cursor FROM activity_calendar'))['cursor'] as int?;
      }

      await _createIndex(tx, table);
      await tx.execute('DROP TABLE IF EXISTS activity_dirty');
      await tx.execute('CREATE TABLE activity_dirty(day INTEGER PRIMARY KEY, last INTEGER, revision INTEGER)');
      await tx.execute('DROP TABLE IF EXISTS activity_days');
      await tx.execute(
        'CREATE TABLE activity_days(day INTEGER PRIMARY KEY, stop INTEGER, micros INTEGER, pages REAL, completions TEXT, groups_json TEXT)',
      );
      await tx.execute('DROP TABLE IF EXISTS activity_calendar');
      await tx.execute(
        'CREATE TABLE activity_calendar(id INTEGER PRIMARY KEY, zone TEXT, cutoff INTEGER, revision INTEGER, cursor INTEGER,generation INTEGER)',
      );
      await tx.execute('INSERT INTO activity_calendar VALUES(1,NULL,NULL,0,NULL,0)');
      await tx.execute("INSERT INTO activity_index SELECT * FROM (${_project(_stage, true)})");
      await _watch(tx, table, false);
      await _watch(tx, _stage, true);
      final existing = await tx.getOptional('SELECT 1 FROM $table LIMIT 1') != null;
      await tx.execute("""
        CREATE VIEW effective_activity AS
          SELECT *, CASE WHEN layer=0 THEN (SELECT payload FROM reading_activities a WHERE a.id=i.id)
            ELSE (SELECT payload FROM tracking_staging s WHERE s.id=i.staged) END payload
          FROM activity_index i
          WHERE deleted=0 AND (layer=1 OR id NOT IN (SELECT id FROM activity_index WHERE layer=1))
      """);
      if (existing) await tx.execute('UPDATE activity_calendar SET cursor=0');
      return existing ? 0 : null;
    });
  }

  static Future<void> _createIndex(SqliteWriteContext tx, String table) async {
    for (final name in [table, _stage]) {
      for (final event in ['insert', 'delete', 'update']) {
        await tx.execute('DROP TRIGGER IF EXISTS papyrus_activity_v1_${name}_$event');
      }
    }

    await tx.execute('DROP VIEW IF EXISTS effective_activity');
    await tx.execute('DROP TABLE IF EXISTS activity_index');
    await tx.execute("""
        CREATE TABLE activity_index(
          id TEXT,layer INTEGER,staged TEXT,deleted INTEGER,book TEXT,t0 INTEGER,t1 INTEGER,
          kind TEXT,source TEXT,session TEXT,original TEXT,device TEXT,PRIMARY KEY(id,layer)
        )""");
    const indexes = {
      't1,t0': '',
      'book,t1': '',
      'original': 'WHERE original IS NOT NULL',
      'kind,t1': "WHERE kind IN ('completion','reversal')",
      'layer,staged': 'WHERE layer=1',
    };
    for (final MapEntry(key: key, value: partial) in indexes.entries) {
      await tx.execute("CREATE INDEX activity_${key.split(',').first} ON activity_index($key) $partial");
    }
    await tx.execute('CREATE INDEX activity_duration ON activity_index(t1-t0)');
  }

  Future<void> _backfill() async {
    await install();
    // Checkpoint each batch in the same transaction. The live triggers already
    // cover new writes, so interrupted upgrades resume without losing edits.
    while (_cursor != null) {
      _cursor = await database.writeTransaction<int?>((tx) async {
        final rows = await tx.get(
          "SELECT max(rowid) last FROM (SELECT rowid FROM $_table WHERE rowid > ? ORDER BY rowid LIMIT 2000)",
          [_cursor],
        );
        final last = rows['last'] as int?;
        if (last != null) {
          await tx.execute(
            "INSERT OR IGNORE INTO activity_index SELECT * FROM (${_project('$_table WHERE rowid > ? AND rowid <= ?', false)})",
            [_cursor, last],
          );
        }
        await tx.execute('UPDATE activity_calendar SET cursor=?', [last]);
        return last;
      });
    }
  }

  static Future<void> _watch(SqliteWriteContext tx, String table, bool staged) async {
    final oldKey = staged ? 'layer=1 AND staged=OLD.id' : 'layer=0 AND id=OLD.id';
    final newKey = staged ? 'layer=1 AND staged=NEW.id' : 'layer=0 AND id=NEW.id';
    for (final event in ['insert', 'delete', 'update']) {
      await tx.execute("""
        CREATE TRIGGER papyrus_activity_v1_${table}_$event AFTER $event ON $table BEGIN
          ${event != 'insert' ? _invalidate(oldKey) : ''}
          ${event != 'insert' ? 'DELETE FROM activity_index WHERE $oldKey;' : ''}
          ${event != 'delete' ? 'INSERT OR REPLACE INTO activity_index SELECT * FROM (${_project('$table WHERE id=NEW.id', staged)});' : ''}
          ${event != 'delete' ? _invalidate(newKey) : ''}
        END""");
    }
  }

  static String _invalidate(String key) =>
      """
    UPDATE activity_calendar SET revision = revision + 1;
    INSERT OR REPLACE INTO activity_dirty(day,last,revision)
      SELECT ${activityDaySql('t0')},
        max(${activityDaySql('t1')},coalesce((SELECT last FROM activity_dirty WHERE day=${activityDaySql('t0')}),${activityDaySql('t1')})),
        (SELECT revision FROM activity_calendar)
      FROM activity_index WHERE t0 IS NOT NULL AND t1 IS NOT NULL AND
        (($key) OR id IN (SELECT original FROM activity_index WHERE $key AND original IS NOT NULL));
  """;
}
