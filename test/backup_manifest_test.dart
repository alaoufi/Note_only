import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mudhakkarati/services/backup_manifest.dart';

void main() {
  final manifest = BackupManifest(
    createdAt: DateTime(2026, 12, 23, 0, 30),
    notes: 120,
    categories: 8,
    tags: 15,
    attachments: 40,
    kind: 'pre-restore',
  );

  test('الوسم يُقرأ من الترويسة حتى لو تغيّر اسم الملف', () {
    final encrypted = Uint8List.fromList([1, 2, 3, 4, 5]);
    final wrapped = wrapWithManifest(encrypted, manifest);
    final read = readManifestHeader(wrapped);
    expect(read, isNotNull);
    expect(read!.createdAt, manifest.createdAt);
    expect(read.notes, 120);
    expect(read.categories, 8);
    expect(read.tags, 15);
    expect(read.attachments, 40);
    expect(read.kindLabel, 'قبل الاستعادة');
    expect(stripManifestHeader(wrapped), encrypted);
  });

  test('النسخة القديمة بلا ترويسة تبقى كما هي', () {
    final old = Uint8List.fromList(utf8.encode('MDK3-old-bytes'));
    expect(readManifestHeader(old), isNull);
    expect(stripManifestHeader(old), old);
  });
}
