import 'package:flutter_test/flutter_test.dart';
import 'package:mudhakkarati/services/backup_service.dart';
import 'package:sqflite_sqlcipher/sqflite.dart' show DatabaseExecutor;

/// قاعدة وهمية بسيطة: جدول notes بعمودين نصيين + عمود رقمي.
class _FakeDb implements DatabaseExecutor {
  final rows = <Map<String, Object?>>[];

  @override
  Future<List<Map<String, Object?>>> rawQuery(String sql,
      [List<Object?>? args]) async {
    if (sql.contains('sqlite_master')) return [{'name': 'notes'}];
    if (sql.startsWith('PRAGMA')) {
      return [
        {'name': 'id', 'type': 'INTEGER'},
        {'name': 'image_path', 'type': 'TEXT'},
        {'name': 'attachments', 'type': 'TEXT'},
      ];
    }
    final col = RegExp(r'SELECT "(\w+)"').firstMatch(sql)!.group(1)!;
    return [
      for (final r in rows)
        if ((r[col] as String?)?.contains('/attachments/') ?? false)
          {'v': r[col]}
    ];
  }

  @override
  Future<int> rawUpdate(String sql, [List<Object?>? args]) async {
    final col = RegExp(r'UPDATE "\w+" SET "(\w+)"').firstMatch(sql)!.group(1)!;
    final old = args![0] as String, neu = args[1] as String;
    var n = 0;
    for (final r in rows) {
      final v = r[col] as String?;
      if (v != null && v.contains(old)) {
        r[col] = v.replaceAll(old, neu);
        n++;
      }
    }
    return n;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  test('relinks absolute attachment paths to the new app folder', () async {
    const oldBase = '/data/user/0/com.alaoufi.notes/app_flutter/attachments';
    const newBase =
        '/data/user/0/com.alaoufi.notes.personal/app_flutter/attachments';
    final db = _FakeDb()
      ..rows.addAll([
        {'id': 1, 'image_path': '$oldBase/a.jpg', 'attachments': null},
        {
          'id': 2,
          'image_path': null,
          'attachments': '[{"path":"$oldBase/b.pdf"},{"path":"$oldBase/c.png"}]'
        },
        {'id': 3, 'image_path': 'plain text', 'attachments': null},
      ]);

    final n = await BackupService.relinkAttachmentPaths(db, newBase);

    expect(n, 2);
    expect(db.rows[0]['image_path'], '$newBase/a.jpg');
    expect(db.rows[1]['attachments'],
        '[{"path":"$newBase/b.pdf"},{"path":"$newBase/c.png"}]');
    expect(db.rows[2]['image_path'], 'plain text');
  });

  test('no change when paths already point to the current folder', () async {
    const base = '/data/user/0/com.alaoufi.notes/app_flutter/attachments';
    final db = _FakeDb()
      ..rows.add({'id': 1, 'image_path': '$base/a.jpg', 'attachments': null});
    expect(await BackupService.relinkAttachmentPaths(db, base), 0);
    expect(db.rows[0]['image_path'], '$base/a.jpg');
  });
}
