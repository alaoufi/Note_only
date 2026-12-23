import 'package:flutter_test/flutter_test.dart';
import 'package:mudhakkarati/data/models/note.dart';
import 'package:mudhakkarati/data/models/note_attachment.dart';
import 'package:mudhakkarati/data/repositories/note_repository.dart';

Note _n({
  String title = '',
  String content = '',
  List<String> tags = const [],
  List<NoteAttachment> attachments = const [],
  String? pdfPath,
}) =>
    Note(
      title: title,
      content: content,
      tags: tags,
      attachments: attachments,
      pdfPath: pdfPath,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );

void main() {
  group('البحث الشامل', () {
    test('يطابق العنوان والنص', () {
      expect(NoteRepository.noteMatchesSearch(_n(title: 'أحمد'), 'احمد'), isTrue);
      expect(
          NoteRepository.noteMatchesSearch(_n(content: 'الكتاب'), 'كتاب'),
          isTrue);
    });
    test('يطابق الوسوم', () {
      expect(
          NoteRepository.noteMatchesSearch(_n(tags: ['سفر']), 'سفر'), isTrue);
    });
    test('يطابق اسم المرفق ومساره', () {
      final n = _n(attachments: const [
        NoteAttachment(path: '/x/1.pdf', kind: 'pdf', name: 'عقد الإيجار.pdf'),
      ]);
      expect(NoteRepository.noteMatchesSearch(n, 'الايجار'), isTrue);
      expect(
          NoteRepository.noteMatchesSearch(_n(pdfPath: '/x/report.pdf'), 'report'),
          isTrue);
    });
    test('لا مطابقة عند غياب الكلمة، والفارغ يطابق الكل', () {
      expect(NoteRepository.noteMatchesSearch(_n(title: 'بيت'), 'سيارة'),
          isFalse);
      expect(NoteRepository.noteMatchesSearch(_n(), ''), isTrue);
    });
  });
}
