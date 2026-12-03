import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'pdf_export_io.dart' if (dart.library.js_interop) 'pdf_export_web.dart'
    as impl;

/// Saves/downloads (Web) or shares/prints (Android/Desktop) a generated PDF file.
Future<void> exportPdfBytes({
  required BuildContext context,
  required Uint8List bytes,
  required String filename,
  required String subject,
}) => impl.exportPdfBytesImpl(
  context: context,
  bytes: bytes,
  filename: filename,
  subject: subject,
);
