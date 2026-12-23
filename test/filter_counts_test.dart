import 'package:flutter_test/flutter_test.dart';
import 'package:mudhakkarati/data/repositories/note_repository.dart';

void main() {
  test('تعريف الظاهرة واحد لكل العدّادات والقائمة', () {
    const c = NoteRepository.visibleCondition;
    expect(c, contains('is_deleted = 0'));
    expect(c, contains('is_archived = 0'));
    expect(c, contains('is_locked = 0'));
    expect(c, contains("'password'"));
    expect(c, contains("'treatment'"));
  });
}
