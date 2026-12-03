import 'package:intl/intl.dart';
import '../data/remote_repository.dart';

class ParkingReceipt {
  ParkingReceipt.fromSession(Json session) : text = _create(session);
  final String text;
  static bool available(Json session) =>
      (session['invoices'] as List? ?? []).any((i) => i['state'] == 'PAID');

  static String money(num value) => NumberFormat.currency(
    locale: 'id_ID',
    symbol: 'Rp',
    decimalDigits: 0,
  ).format(value);

  static String time(dynamic seconds) {
    if (seconds is! num) return 'Belum tercatat';
    final t = DateTime.fromMillisecondsSinceEpoch(
      (seconds * 1000).round(),
      isUtc: true,
    ).add(const Duration(hours: 7));
    return '${DateFormat('dd/MM/yyyy HH:mm:ss').format(t)} WIB';
  }

  static String durationLabel(Json session) {
    final entered = session['entered_at'];
    final exited = session['exited_at'];
    num? secs = session['duration_seconds'] as num?;
    if (entered is num && exited is num) {
      secs = (exited - entered).clamp(0, 1e9);
    }
    if (secs == null) return '-';
    final totalMin = (secs / 60).floor();
    final h = totalMin ~/ 60;
    final m = totalMin % 60;
    if (h > 0) return '$h jam $m menit';
    return '${m < 1 ? 1 : m} menit';
  }

  static String methodLabel(String? method) => switch (method) {
    'QR_SIMULASI' => 'QR SIMULASI',
    'MANUAL' => 'Manual (dicatat petugas)',
    'EWALLET' => 'Dompet QPark',
    'KASIR' => 'Kasir Toko (Bareng Belanjaan)',
    'GRATIS_KASIR' => 'Gratis Parkir (Validasi Kasir/Promo)',
    'BAYAR_NANTI' => 'Bayar Nanti (Tagihan Aplikasi)',
    _ => 'Tidak tercatat',
  };

  static String _create(Json session) {
    final paid = (session['invoices'] as List? ?? [])
        .cast<Json>()
        .where((i) => i['state'] == 'PAID')
        .toList();
    if (paid.isEmpty) throw StateError('Belum ada pembayaran terkonfirmasi.');
    final simulated = paid.any((i) => i['payment_method'] == 'QR_SIMULASI');
    final total = paid.fold<num>(
      0,
      (sum, invoice) => sum + (invoice['amount'] as num),
    );
    final locName = (session['location_name'] as String?)?.trim();
    final locAddr = (session['location_address'] as String?)?.trim();
    return [
      'QPARK - BUKTI TRANSAKSI RESMI',
      if (simulated) 'SIMULASI - pembayaran QR tidak memindahkan uang nyata',
      'Tiket: ${session['id']}',
      if (locName != null && locName.isNotEmpty) 'Lokasi: $locName',
      if (locAddr != null && locAddr.isNotEmpty) 'Alamat: $locAddr',
      'Nopol: ${session['plate']}',
      'Kendaraan: ${session['vehicle_type'] == 'MOTOR' ? 'Motor' : 'Mobil'}',
      'Masuk: ${time(session['entered_at'])}',
      'Keluar: ${session['exited_at'] == null ? 'Belum keluar' : time(session['exited_at'])}',
      'Durasi: ${durationLabel(session)}',
      'Tarif sesi: ${money(session['hourly_rate'] as num? ?? 0)}/jam',
      'Aturan: minimum 1 jam, jam penuh dibulatkan ke bawah.',
      '',
      for (final invoice in paid) ...[
        'Transaksi/tagihan: ${invoice['id']}',
        '${invoice['kind'] == 'PENALTY' ? 'Tambahan keterlambatan' : 'Parkir'}: ${invoice['hours'] ?? 1} jam | ${money(invoice['amount'] as num)}',
        'Metode: ${methodLabel(invoice['payment_method'] as String?)}',
        'Dibayar: ${time(invoice['paid_at'])}',
        if (invoice['received'] is num)
          'Diterima: ${money(invoice['received'] as num)} | Kembalian: ${money(invoice['change_amount'] as num? ?? 0)}',
        '',
      ],
      'TOTAL TERCATAT: ${money(total)}',
      'Bukti ini hanya memuat pembayaran yang sudah terkonfirmasi pada server.',
    ].join('\n');
  }
}
