/// Extracts an Indonesian vehicle license plate (e.g. `AB 1234 XY`, `B 900 EV`)
/// from raw on-device OCR text, ignoring tax expiry lines (`08.29`, `11·28`) and noise.
String? extractIndonesianPlate(String rawText) {
  if (rawText.trim().isEmpty) return null;

  final lines = rawText
      .split(RegExp(r'[\r\n]+'))
      .map((l) => l.trim().toUpperCase())
      .where((l) => l.isNotEmpty)
      .where((l) => !RegExp(r'^\d{2}\s*[.\-·:•/]\s*\d{2}$').hasMatch(l))
      .toList();

  // Try line-by-line first (most accurate: plate number is usually on its own top line),
  // then try joining consecutive lines (in case OCR split prefix & suffix).
  final candidates = <String>[
    ...lines,
    for (var i = 0; i + 1 < lines.length; i++) '${lines[i]} ${lines[i + 1]}',
    lines.join(' '),
  ];

  // Pass 1: Strict 3-part Indonesian plate: 1-2 letters, 1-4 digits, 1-3 letters
  final strict = RegExp(r'\b([A-Z]{1,2})\s*[-·.]?\s*(\d{1,4})\s*[-·.]?\s*([A-Z]{1,3})\b');
  for (final cand in candidates) {
    final cleaned = cand.replaceAll(RegExp(r'[^A-Z0-9\s]'), ' ');
    final match = strict.firstMatch(cleaned);
    if (match != null) {
      final prefix = match.group(1)!;
      final number = match.group(2)!;
      final suffix = match.group(3)!;
      if (_validRegionPrefix(prefix)) {
        return '$prefix $number $suffix';
      }
    }
  }

  // Pass 2: Tolerant OCR correction inside the middle number group (O->0, I/L->1, S->5, B->8)
  final tolerant = RegExp(
    r'\b([A-Z]{1,2})\s+([0-9OILSBDZ]{1,4})\s+([A-Z]{1,3})\b',
  );
  for (final cand in candidates) {
    final cleaned = cand.replaceAll(RegExp(r'[^A-Z0-9\s]'), ' ');
    final match = tolerant.firstMatch(cleaned);
    if (match != null) {
      final prefix = match.group(1)!;
      final rawNum = match.group(2)!;
      final suffix = match.group(3)!;
      final fixedNum = _fixOcrDigits(rawNum);
      if (_validRegionPrefix(prefix) && RegExp(r'^\d{1,4}$').hasMatch(fixedNum)) {
        return '$prefix $fixedNum $suffix';
      }
    }
  }

  // Pass 3: Fallback any 3-part match even without known region list (for custom test plates)
  for (final cand in candidates) {
    final cleaned = cand.replaceAll(RegExp(r'[^A-Z0-9\s]'), ' ');
    final match = strict.firstMatch(cleaned);
    if (match != null) {
      return '${match.group(1)!} ${match.group(2)!} ${match.group(3)!}';
    }
  }

  return null;
}

String _fixOcrDigits(String input) => input
    .replaceAll('O', '0')
    .replaceAll('D', '0')
    .replaceAll('I', '1')
    .replaceAll('L', '1')
    .replaceAll('S', '5')
    .replaceAll('B', '8')
    .replaceAll('Z', '2');

const Set<String> _indonesianPrefixes = {
  'A', 'B', 'D', 'E', 'F', 'G', 'H', 'K', 'L', 'M', 'N', 'P', 'R', 'S', 'T', 'W', 'Z',
  'AA', 'AB', 'AD', 'AE', 'AG', 'BA', 'BB', 'BD', 'BE', 'BG', 'BH', 'BK', 'BL', 'BM',
  'BN', 'BP', 'CC', 'CD', 'DA', 'DB', 'DC', 'DD', 'DE', 'DG', 'DH', 'DK', 'DL', 'DM',
  'DN', 'DP', 'DR', 'DT', 'DW', 'EA', 'EB', 'ED', 'KB', 'KH', 'KT', 'KU', 'PA', 'PB',
  'RI',
};

bool _validRegionPrefix(String prefix) => _indonesianPrefixes.contains(prefix);
