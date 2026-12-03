import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:qr_flutter/qr_flutter.dart';
import '../common.dart';
import 'pdf_export.dart';

/// Standard QR payload printed on a location's official QPark standee/poster.
String locationQrPayload(String locationId) => 'QPARK-LOC:$locationId';

String _safePdfFilename(String locationName, String locationId) {
  final slug = locationName
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-|-$'), '');
  final part = slug.isEmpty ? locationId.toLowerCase() : slug;
  return 'Poster-QPark-$part.pdf';
}

/// Generates a print-ready A4 PDF poster with a crisp vector QR code
/// and the location name + address prominently displayed below the QR.
Future<Uint8List> buildLocationQrPosterPdf({
  required String locationId,
  required String locationName,
  required String address,
  int? motorRate,
  int? carRate,
}) async {
  final doc = pw.Document(
    title: 'Poster QR Parkir Resmi - $locationName',
    author: 'QPark',
  );
  final qrData = locationQrPayload(locationId);
  final primary = PdfColor.fromInt(0xFF0F766E);
  final dark = PdfColor.fromInt(0xFF0F172A);
  final muted = PdfColor.fromInt(0xFF475569);
  final softBg = PdfColor.fromInt(0xFFF0FDFA);
  final border = PdfColor.fromInt(0xFFCBD5E1);

  final rateParts = <String>[
    if (motorRate != null && motorRate > 0)
      'Motor ${money(motorRate)}/jam',
    if (carRate != null && carRate > 0) 'Mobil ${money(carRate)}/jam',
  ];

  doc.addPage(
    pw.Page(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(36),
      build: (context) => pw.Container(
        decoration: pw.BoxDecoration(
          color: PdfColors.white,
          borderRadius: pw.BorderRadius.circular(18),
          border: pw.Border.all(color: primary, width: 2.5),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            // Top branded header banner
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(
                horizontal: 28,
                vertical: 26,
              ),
              decoration: pw.BoxDecoration(
                color: primary,
                borderRadius: const pw.BorderRadius.only(
                  topLeft: pw.Radius.circular(15),
                  topRight: pw.Radius.circular(15),
                ),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.center,
                children: [
                  pw.Text(
                    'QPARK',
                    style: pw.TextStyle(
                      color: PdfColors.white,
                      fontSize: 32,
                      fontWeight: pw.FontWeight.bold,
                      letterSpacing: 3,
                    ),
                  ),
                  pw.SizedBox(height: 6),
                  pw.Text(
                    'PARKIR RESMI NON-TUNAI',
                    style: pw.TextStyle(
                      color: PdfColors.white,
                      fontSize: 15,
                      fontWeight: pw.FontWeight.bold,
                      letterSpacing: 1.4,
                    ),
                  ),
                  pw.SizedBox(height: 6),
                  pw.Text(
                    'Scan QR ini saat parkir - bayar di aplikasi atau sekalian di kasir toko',
                    textAlign: pw.TextAlign.center,
                    style: const pw.TextStyle(
                      color: PdfColors.white,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
            ),

            // Center QR code + Location details below
            pw.Expanded(
              child: pw.Padding(
                padding: const pw.EdgeInsets.symmetric(
                  horizontal: 32,
                  vertical: 28,
                ),
                child: pw.Column(
                  mainAxisAlignment: pw.MainAxisAlignment.center,
                  children: [
                    pw.Container(
                      padding: const pw.EdgeInsets.all(20),
                      decoration: pw.BoxDecoration(
                        color: PdfColors.white,
                        borderRadius: pw.BorderRadius.circular(16),
                        border: pw.Border.all(color: border, width: 1.5),
                      ),
                      child: pw.BarcodeWidget(
                        barcode: pw.Barcode.qrCode(
                          errorCorrectLevel: pw.BarcodeQRCorrectionLevel.high,
                        ),
                        data: qrData,
                        width: 240,
                        height: 240,
                        color: dark,
                      ),
                    ),
                    pw.SizedBox(height: 22),
                    pw.Text(
                      'LOKASI PARKIR RESMI',
                      style: pw.TextStyle(
                        color: primary,
                        fontSize: 11,
                        fontWeight: pw.FontWeight.bold,
                        letterSpacing: 1.5,
                      ),
                    ),
                    pw.SizedBox(height: 6),
                    pw.Text(
                      locationName,
                      textAlign: pw.TextAlign.center,
                      style: pw.TextStyle(
                        color: dark,
                        fontSize: 24,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                    if (address.trim().isNotEmpty) ...[
                      pw.SizedBox(height: 6),
                      pw.Text(
                        address.trim(),
                        textAlign: pw.TextAlign.center,
                        style: pw.TextStyle(color: muted, fontSize: 13.5),
                      ),
                    ],
                    if (rateParts.isNotEmpty) ...[
                      pw.SizedBox(height: 14),
                      pw.Container(
                        padding: const pw.EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 8,
                        ),
                        decoration: pw.BoxDecoration(
                          color: softBg,
                          borderRadius: pw.BorderRadius.circular(999),
                          border: pw.Border.all(color: primary, width: 0.8),
                        ),
                        child: pw.Text(
                          'Tarif Resmi: ${rateParts.join('  |  ')}',
                          style: pw.TextStyle(
                            color: primary,
                            fontSize: 12,
                            fontWeight: pw.FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                    pw.SizedBox(height: 10),
                    pw.Text(
                      'Kode Lokasi: $qrData',
                      style: pw.TextStyle(color: muted, fontSize: 10.5),
                    ),
                  ],
                ),
              ),
            ),

            // Footer 3-step guide
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(
                horizontal: 24,
                vertical: 18,
              ),
              decoration: pw.BoxDecoration(
                color: softBg,
                borderRadius: const pw.BorderRadius.only(
                  bottomLeft: pw.Radius.circular(15),
                  bottomRight: pw.Radius.circular(15),
                ),
              ),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
                children: [
                  _pdfStep('1', 'Scan QR saat parkir', primary, dark),
                  _pdfStep('2', 'Belanja seperti biasa', primary, dark),
                  _pdfStep('3', 'Bayar di HP / Kasir', primary, dark),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );

  return doc.save();
}

pw.Widget _pdfStep(
  String number,
  String label,
  PdfColor primary,
  PdfColor dark,
) => pw.Column(
  children: [
    pw.Container(
      width: 24,
      height: 24,
      alignment: pw.Alignment.center,
      decoration: pw.BoxDecoration(color: primary, shape: pw.BoxShape.circle),
      child: pw.Text(
        number,
        style: pw.TextStyle(
          color: PdfColors.white,
          fontSize: 12,
          fontWeight: pw.FontWeight.bold,
        ),
      ),
    ),
    pw.SizedBox(height: 5),
    pw.Text(
      label,
      style: pw.TextStyle(
        color: dark,
        fontSize: 10.5,
        fontWeight: pw.FontWeight.bold,
      ),
    ),
  ],
);

/// Pengelola card displaying the location's official check-in QR poster
/// with instant PDF download / share support.
class LocationQrPosterCard extends StatefulWidget {
  const LocationQrPosterCard({
    super.key,
    required this.locationId,
    required this.locationName,
    required this.address,
    this.motorRate,
    this.carRate,
  });

  final String locationId;
  final String locationName;
  final String address;
  final int? motorRate;
  final int? carRate;

  @override
  State<LocationQrPosterCard> createState() => _LocationQrPosterCardState();
}

class _LocationQrPosterCardState extends State<LocationQrPosterCard> {
  bool exporting = false;

  Future<void> _downloadPdf() async {
    if (exporting) return;
    setState(() => exporting = true);
    try {
      final bytes = await buildLocationQrPosterPdf(
        locationId: widget.locationId,
        locationName: widget.locationName,
        address: widget.address,
        motorRate: widget.motorRate,
        carRate: widget.carRate,
      );
      if (!mounted) return;
      final filename = _safePdfFilename(widget.locationName, widget.locationId);
      await exportPdfBytes(
        context: context,
        bytes: bytes,
        filename: filename,
        subject: 'Poster QR Parkir Resmi - ${widget.locationName}',
      );
      if (mounted) {
        showMessage(context, 'Poster PDF "$filename" siap disimpan/dicetak.');
      }
    } catch (e) {
      if (mounted) {
        showMessage(context, 'Gagal membuat PDF: $e', error: true);
      }
    } finally {
      if (mounted) setState(() => exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final qrData = locationQrPayload(widget.locationId);

    return SurfaceCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Poster QR Parkir Lokasi',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 6),
          const Text(
            'Cetak dan tempel QR ini di area parkir toko/minimarket. Pelanggan cukup scan dari tombol QR QPark untuk check-in atau langsung bayar.',
            style: TextStyle(color: AppColors.muted, fontSize: 13),
          ),
          const SizedBox(height: 16),
          Center(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 320),
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: primary, width: 2),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: primary,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Text(
                      'PARKIR RESMI · QPARK',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  QrImageView(
                    data: qrData,
                    size: 190,
                    backgroundColor: Colors.white,
                    semanticsLabel: 'QR Check-in Lokasi ${widget.locationName}',
                  ),
                  const SizedBox(height: 10),
                  Text(
                    widget.locationName,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Color(0xFF0F172A),
                      fontWeight: FontWeight.w800,
                      fontSize: 16,
                    ),
                  ),
                  if (widget.address.trim().isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      widget.address.trim(),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Color(0xFF475569),
                        fontSize: 12,
                      ),
                    ),
                  ],
                  const SizedBox(height: 6),
                  Text(
                    qrData,
                    style: const TextStyle(
                      color: Color(0xFF64748B),
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.center,
            children: [
              FilledButton.icon(
                key: const Key('download-location-qr-pdf'),
                onPressed: exporting ? null : _downloadPdf,
                icon: exporting
                    ? const ActionProgress()
                    : const Icon(Icons.picture_as_pdf_rounded),
                label: Text(
                  exporting ? 'Menyiapkan PDF…' : 'Download Poster PDF',
                ),
              ),
              OutlinedButton.icon(
                key: const Key('copy-location-qr-code'),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: qrData));
                  if (context.mounted) {
                    showMessage(context, 'Kode QR lokasi "$qrData" disalin.');
                  }
                },
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text('Salin Kode QR'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
