import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';
import '../../data/remote_repository.dart';
import '../../domain/parking_receipt.dart';
import '../common.dart';
import 'pdf_export.dart';

/// Builds a clean, reimbursement-ready PDF receipt showing location,
/// entry-to-exit time window, duration, plate, and confirmed payment details.
Future<Uint8List> buildParkingReceiptPdf(Json session) async {
  final paid = (session['invoices'] as List? ?? [])
      .cast<Json>()
      .where((i) => i['state'] == 'PAID')
      .toList();
  final total = paid.fold<num>(0, (s, i) => s + (i['amount'] as num));
  final locName = (session['location_name'] as String?)?.trim() ?? 'QPark';
  final locAddr = (session['location_address'] as String?)?.trim() ?? '';
  final plate = '${session['plate'] ?? '-'}';
  final vehicle = session['vehicle_type'] == 'MOTOR' ? 'Motor' : 'Mobil';
  final primary = PdfColor.fromInt(0xFF0F766E);
  final dark = PdfColor.fromInt(0xFF0F172A);
  final muted = PdfColor.fromInt(0xFF475569);
  final border = PdfColor.fromInt(0xFFCBD5E1);

  pw.Widget row(String label, String value, {bool bold = false}) => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(vertical: 4),
    child: pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Expanded(
          flex: 4,
          child: pw.Text(
            label,
            style: pw.TextStyle(color: muted, fontSize: 11),
          ),
        ),
        pw.Expanded(
          flex: 6,
          child: pw.Text(
            value,
            textAlign: pw.TextAlign.right,
            style: pw.TextStyle(
              color: dark,
              fontSize: 11,
              fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
            ),
          ),
        ),
      ],
    ),
  );

  final doc = pw.Document(
    title: 'Bukti Transaksi Parkir QPark - $plate',
    author: 'QPark',
  );
  doc.addPage(
    pw.Page(
      pageFormat: PdfPageFormat.a5,
      margin: const pw.EdgeInsets.all(24),
      build: (_) => pw.Container(
        padding: const pw.EdgeInsets.all(20),
        decoration: pw.BoxDecoration(
          borderRadius: pw.BorderRadius.circular(12),
          border: pw.Border.all(color: border, width: 1.2),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Container(
              padding: const pw.EdgeInsets.all(14),
              decoration: pw.BoxDecoration(
                color: primary,
                borderRadius: pw.BorderRadius.circular(8),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    'QPARK - BUKTI TRANSAKSI RESMI',
                    style: pw.TextStyle(
                      color: PdfColors.white,
                      fontSize: 14,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.SizedBox(height: 3),
                  pw.Text(
                    'Ref: ${session['id']}',
                    style: const pw.TextStyle(
                      color: PdfColors.white,
                      fontSize: 9.5,
                    ),
                  ),
                ],
              ),
            ),
            pw.SizedBox(height: 14),
            row('Tempat Parkir', locName, bold: true),
            if (locAddr.isNotEmpty) row('Alamat', locAddr),
            row('Nomor Polisi', '$plate ($vehicle)', bold: true),
            pw.Divider(color: border),
            row('Jam Masuk', ParkingReceipt.time(session['entered_at'])),
            row(
              'Jam Keluar',
              session['exited_at'] == null
                  ? 'Masih di area / baru bayar'
                  : ParkingReceipt.time(session['exited_at']),
            ),
            row('Total Durasi', ParkingReceipt.durationLabel(session), bold: true),
            pw.Divider(color: border),
            for (final inv in paid) ...[
              row(
                inv['kind'] == 'PENALTY' ? 'Tambahan' : 'Biaya Parkir',
                ParkingReceipt.money(inv['amount'] as num),
              ),
              row(
                'Metode Bayar',
                ParkingReceipt.methodLabel(inv['payment_method'] as String?),
              ),
              row('Waktu Bayar', ParkingReceipt.time(inv['paid_at'])),
            ],
            pw.Divider(color: primary, thickness: 1.2),
            row('TOTAL DIBAYAR', ParkingReceipt.money(total), bold: true),
            pw.Spacer(),
            pw.Text(
              'Dokumen digital resmi diterbitkan otomatis oleh server QPark untuk arsip & reimburse.',
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(color: muted, fontSize: 9),
            ),
          ],
        ),
      ),
    ),
  );
  return doc.save();
}

class ReceiptButton extends StatelessWidget {
  const ReceiptButton({super.key, required this.session});
  final Json session;
  @override
  Widget build(BuildContext context) {
    if (!ParkingReceipt.available(session)) return const SizedBox.shrink();
    return OutlinedButton.icon(
      icon: const Icon(Icons.receipt_long_outlined),
      label: const Text('Lihat bukti transaksi'),
      onPressed: () {
        final receipt = ParkingReceipt.fromSession(session);
        showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            scrollable: true,
            title: const Text('Bukti transaksi resmi'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (session['location_name'] != null) ...[
                  Text(
                    session['location_name'] as String,
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 15,
                    ),
                  ),
                  if ((session['location_address'] as String?)?.isNotEmpty ==
                      true)
                    Text(
                      session['location_address'] as String,
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 12,
                      ),
                    ),
                  const Divider(height: 18),
                ],
                SelectableText(receipt.text),
              ],
            ),
            actions: [
              Builder(
                builder: (btnContext) => OutlinedButton.icon(
                  key: const Key('receipt-download-pdf'),
                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                  label: const Text('PDF'),
                  onPressed: () async {
                    try {
                      final bytes = await buildParkingReceiptPdf(session);
                      if (!btnContext.mounted) return;
                      final plate = '${session['plate'] ?? 'QPark'}'
                          .replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
                      final fname = 'Bukti-QPark-$plate.pdf';
                      await exportPdfBytes(
                        context: btnContext,
                        bytes: bytes,
                        filename: fname,
                        subject: 'Bukti Transaksi Parkir QPark ${session['id']}',
                      );
                      if (btnContext.mounted) {
                        showMessage(btnContext, 'Bukti PDF "$fname" siap.');
                      }
                    } catch (e) {
                      if (btnContext.mounted) {
                        showMessage(
                          btnContext,
                          'Gagal membuat PDF bukti transaksi: $e',
                          error: true,
                        );
                      }
                    }
                  },
                ),
              ),
              TextButton(
                onPressed: () async {
                  try {
                    await Clipboard.setData(ClipboardData(text: receipt.text));
                    if (context.mounted) {
                      showMessage(context, 'Bukti transaksi disalin.');
                    }
                  } catch (_) {
                    if (context.mounted) {
                      showMessage(
                        context,
                        'Tidak dapat menyalin otomatis. Pilih teks bukti untuk menyalin manual.',
                        error: true,
                      );
                    }
                  }
                },
                child: const Text('Salin teks'),
              ),
              Builder(
                builder: (context) => FilledButton.icon(
                  icon: const Icon(Icons.share_outlined),
                  label: const Text('Bagikan'),
                  onPressed: () async {
                    try {
                      final box = context.findRenderObject() as RenderBox?;
                      final result = await SharePlus.instance.share(
                        ShareParams(
                          text: receipt.text,
                          subject: 'Bukti transaksi QPark ${session['id']}',
                          sharePositionOrigin: box == null
                              ? null
                              : box.localToGlobal(Offset.zero) & box.size,
                          mailToFallbackEnabled: false,
                        ),
                      );
                      if (result.status == ShareResultStatus.unavailable &&
                          context.mounted) {
                        showMessage(
                          context,
                          'Status berbagi tidak tersedia. Jika bukti belum terbagi, gunakan Salin teks.',
                        );
                      }
                    } catch (_) {
                      if (context.mounted) {
                        showMessage(
                          context,
                          'Berbagi belum tersedia di perangkat ini. Gunakan Salin teks.',
                          error: true,
                        );
                      }
                    }
                  },
                ),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Tutup'),
              ),
            ],
          ),
        );
      },
    );
  }
}
