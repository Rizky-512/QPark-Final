import 'dart:io' show Platform;
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import '../domain/plate_ocr_parser.dart';
import 'plate_ocr.dart';

Future<PlateOcrResult> recognizePlateFromImagePathImpl(String path) async {
  if (!Platform.isAndroid && !Platform.isIOS) {
    return const PlateOcrResult(supported: false);
  }
  final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
  try {
    final input = InputImage.fromFilePath(path);
    final recognized = await recognizer.processImage(input);
    final raw = recognized.text.trim();
    final extracted = extractIndonesianPlate(raw);
    return PlateOcrResult(plate: extracted, rawText: raw, supported: true);
  } finally {
    await recognizer.close();
  }
}
