import 'package:flutter_test/flutter_test.dart';
import 'package:qpark/domain/plate_ocr_parser.dart';

void main() {
  test('extracts standard Indonesian plates and ignores tax expiry line', () {
    expect(extractIndonesianPlate('AB 1234 XY\n08 · 29'), 'AB 1234 XY');
    expect(extractIndonesianPlate('B 900 EV\n11.28'), 'B 900 EV');
    expect(extractIndonesianPlate('DK9988ABC\n05-30'), 'DK 9988 ABC');
    expect(extractIndonesianPlate('KORLANTAS POLRI\nD 45 A\n01.27'), 'D 45 A');
  });

  test('corrects common OCR digit confusion inside numeric middle group', () {
    expect(extractIndonesianPlate('AB 1O2S XY\n08.28'), 'AB 1025 XY');
    expect(extractIndonesianPlate('B I234 ABC'), 'B 1234 ABC');
  });

  test('returns null on empty or non-plate text', () {
    expect(extractIndonesianPlate(''), isNull);
    expect(extractIndonesianPlate('08.29'), isNull);
    expect(extractIndonesianPlate('PARKIR RESMI QPARK'), isNull);
  });
}
