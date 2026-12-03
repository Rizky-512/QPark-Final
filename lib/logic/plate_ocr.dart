import 'plate_ocr_io.dart' if (dart.library.js_interop) 'plate_ocr_web.dart'
    as impl;

class PlateOcrResult {
  const PlateOcrResult({
    this.plate,
    this.rawText = '',
    this.supported = true,
  });

  final String? plate;
  final String rawText;
  final bool supported;
}

/// Runs on-device OCR (Google ML Kit on Android/iOS) to extract an Indonesian license plate.
Future<PlateOcrResult> recognizePlateFromImagePath(String path) =>
    impl.recognizePlateFromImagePathImpl(path);
