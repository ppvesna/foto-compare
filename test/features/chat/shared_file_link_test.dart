import 'package:flutter_test/flutter_test.dart';
import 'package:photo_compare/features/chat/chat.dart';

void main() {
  test('shared author files accept provider HTTPS links only', () {
    expect(
        SharedFileLink.tryParse('https://drive.google.com/file/d/example/view')
            ?.uri
            .host,
        'drive.google.com');
    expect(
        SharedFileLink.tryParse('https://tenant.example/file?signature=abc')
            ?.uri
            .host,
        'tenant.example');
    for (final value in [
      'javascript:alert(1)',
      'file:///secret',
      'http://example.com',
      'https://user:pass@example.com/file',
      'https://',
      'https://example.com\nextra'
    ]) {
      expect(SharedFileLink.tryParse(value), isNull, reason: value);
    }
  });
}
