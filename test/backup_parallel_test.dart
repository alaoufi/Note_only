import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mudhakkarati/services/backup_manifest.dart';
import 'package:mudhakkarati/services/backup_service.dart';

void main() {
  test('الموازية ملف واحد ثابت الاسم يُكتب فوق نفسه بلا تراكم', () async {
    expect(BackupService.parallelFileName, 'parallel.mdkbak');
    final dir = await Directory.systemTemp.createTemp('parallel_test');
    addTearDown(() => dir.delete(recursive: true));
    for (var i = 0; i < 5; i++) {
      final tmp = File('${dir.path}/${BackupService.parallelFileName}.tmp');
      await tmp.writeAsString('حفظ $i');
      await tmp.rename('${dir.path}/${BackupService.parallelFileName}');
    }
    final files = dir.listSync().whereType<File>().toList();
    expect(files.length, 1);
    expect(await files.single.readAsString(), 'حفظ 4');
  });

  test('وسم الموازية يظهر بنوعها وتاريخها وأعدادها', () {
    final m = BackupManifest(
      createdAt: DateTime(2026, 12, 24, 12, 49),
      notes: 826,
      categories: 16,
      tags: 2,
      attachments: 63,
      kind: 'parallel',
    );
    expect(m.kindLabel, contains('موازية'));
    final back = BackupManifest.fromJson(m.toJson());
    expect(back?.kind, 'parallel');
    expect(back?.notes, 826);
    expect(back?.createdAt, m.createdAt);
  });
}
