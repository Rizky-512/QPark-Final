import 'package:flutter/material.dart';
import '../../data/remote_repository.dart';
import '../common.dart';
import '../remote_common.dart';
import '../widgets/qr_scanner_page.dart';

/// Cashier mode for minimarket / small retail staff:
/// Scan customer's ticket QR (`QPK.<session_id>`) or enter plate during shopping checkout,
/// then mark parking as paid alongside groceries OR validated free parking.
class CashierCheckoutSection extends StatefulWidget {
  const CashierCheckoutSection({super.key, required this.args});
  final RemoteArgs args;

  @override
  State<CashierCheckoutSection> createState() => _CashierCheckoutSectionState();
}

class _CashierCheckoutSectionState extends State<CashierCheckoutSection> {
  final qrInput = TextEditingController();
  final noteInput = TextEditingController();
  bool busy = false;
  Json? inspectedSession;
  int dueAmount = 0;
  bool alreadyPaid = false;

  @override
  void dispose() {
    qrInput.dispose();
    noteInput.dispose();
    super.dispose();
  }

  Future<void> _scanCamera() async {
    final value = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => QrScannerPage(
          title: 'Pindai QR Tiket Pelanggan',
          accepts: (v) =>
              v.startsWith('QPK.') ||
              v.startsWith('QPP.') ||
              v.startsWith('QP-'),
        ),
      ),
    );
    if (value != null && mounted) {
      qrInput.text = value;
      await _inspect(value);
    }
  }

  Future<void> _inspect(String raw) async {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || busy) return;
    setState(() {
      busy = true;
      inspectedSession = null;
      dueAmount = 0;
      alreadyPaid = false;
    });
    try {
      final r = await widget.args.service.cashierInspect(trimmed);
      if (!mounted) return;
      setState(() {
        inspectedSession = r['session'] as Json?;
        dueAmount = (r['due_amount'] as num?)?.toInt() ?? 0;
        alreadyPaid = r['already_paid'] == true;
      });
    } catch (e) {
      if (mounted) remoteError(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _settle(String mode) async {
    final s = inspectedSession;
    if (s == null || busy) return;
    final isFree = mode == 'CASHIER_FREE';
    if (!await confirm(
      context,
      title: isFree
          ? 'Validasi Gratis Parkir?'
          : 'Tandai Lunas via Kasir (${money(dueAmount)})?',
      body: isFree
          ? 'Tiket ${s['plate']} akan langsung berubah menjadi PARKIR RESMI · LUNAS (Rp0 · Validasi Belanja).'
          : 'Tagihan parkir ${money(dueAmount)} untuk ${s['plate']} dibayar bersama belanjaan di kasir.',
      action: isFree ? 'Ya, Gratis Parkir' : 'Konfirmasi Lunas',
    )) {
      return;
    }
    if (!mounted) return;
    setState(() => busy = true);
    try {
      final r = await widget.args.service.cashierSettle(
        sessionId: s['id'] as String,
        mode: mode,
        note: noteInput.text,
      );
      if (!mounted) return;
      setState(() {
        inspectedSession = r['session'] as Json?;
        dueAmount = 0;
        alreadyPaid = true;
        noteInput.clear();
      });
      showMessage(
        context,
        isFree
            ? 'Parkir gratis tervalidasi! Layar HP pelanggan kini menampilkan PARKIR RESMI · LUNAS.'
            : 'Pembayaran parkir di kasir berhasil! Layar HP pelanggan kini PARKIR RESMI · LUNAS.',
      );
    } catch (e) {
      if (mounted) remoteError(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.args.service;
    final primary = Theme.of(context).colorScheme.primary;
    final s = inspectedSession;
    final activeSessions = service.sessions
        .where((x) => x['state'] == 'IN_AREA')
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageHeading(
          'Kasir Tenant · Validasi Mall & Restoran',
          'Scan QR tiket pelanggan saat transaksi di tenant/restoran untuk melunasi parkir atau validasi Gratis Parkir.',
        ),
        SurfaceCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FilledButton.icon(
                key: const Key('cashier-scan-camera'),
                onPressed: busy || !service.online ? null : _scanCamera,
                icon: const Icon(Icons.qr_code_scanner_rounded),
                label: const Text('Pindai QR Tiket Pelanggan'),
              ),
              const SizedBox(height: 16),
              TextField(
                key: const Key('cashier-qr-input'),
                controller: qrInput,
                enabled: !busy,
                decoration: const InputDecoration(
                  labelText: 'Atau ketik Kode QR (QPK...) / Nomor Polisi',
                  hintText: 'QPK.QP-... atau AB 1234 XY',
                ),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                key: const Key('cashier-inspect-btn'),
                onPressed: busy || !service.online
                    ? null
                    : () => _inspect(qrInput.text),
                icon: busy ? const ActionProgress() : const Icon(Icons.search),
                label: Text(busy ? 'Mencari tiket…' : 'Periksa Tiket Parkir'),
              ),
              if (activeSessions.isNotEmpty) ...[
                const SizedBox(height: 14),
                const Text(
                  'Kendaraan parkir aktif di lokasi ini:',
                  style: TextStyle(color: AppColors.muted, fontSize: 12),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: activeSessions
                      .take(8)
                      .map(
                        (item) => ActionChip(
                          avatar: Icon(
                            item['vehicle_type'] == 'MOTOR'
                                ? Icons.two_wheeler_rounded
                                : Icons.directions_car_rounded,
                            size: 16,
                            color: primary,
                          ),
                          label: Text(item['plate'] as String? ?? ''),
                          onPressed: busy
                              ? null
                              : () {
                                  final code = 'QPK.${item['id']}';
                                  qrInput.text = code;
                                  _inspect(code);
                                },
                        ),
                      )
                      .toList(),
                ),
              ],
            ],
          ),
        ),
        if (s != null) ...[
          const SizedBox(height: 20),
          SurfaceCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SessionSummary(s),
                const SizedBox(height: 16),
                if (alreadyPaid)
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: primary.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.verified_rounded, color: primary),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Tiket ini sudah LUNAS. Pelanggan dapat langsung pulang dengan bukti PARKIR RESMI · LUNAS.',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: primary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                else ...[
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: primary.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Tagihan Parkir Saat Ini',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        Text(
                          money(dueAmount),
                          style: Theme.of(context).textTheme.titleLarge
                              ?.copyWith(
                                fontWeight: FontWeight.w900,
                                color: primary,
                              ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const Key('cashier-note-input'),
                    controller: noteInput,
                    enabled: !busy,
                    decoration: const InputDecoration(
                      labelText: 'Catatan kasir (opsional)',
                      hintText: 'Contoh: Belanja > Rp50.000 / Struk #102',
                    ),
                  ),
                  const SizedBox(height: 14),
                  FilledButton.icon(
                    key: const Key('cashier-settle-paid'),
                    onPressed: busy || !service.online
                        ? null
                        : () => _settle('CASHIER_PAID'),
                    icon: const Icon(Icons.point_of_sale_rounded),
                    label: Text(
                      'Bayar Bareng Belanjaan (${money(dueAmount)})',
                    ),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.tonalIcon(
                    key: const Key('cashier-settle-free'),
                    onPressed: busy || !service.online
                        ? null
                        : () => _settle('CASHIER_FREE'),
                    icon: const Icon(Icons.card_giftcard_rounded),
                    label: const Text('Gratis Parkir (Validasi Belanja)'),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }
}
