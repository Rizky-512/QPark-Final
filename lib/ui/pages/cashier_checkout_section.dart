import 'package:flutter/material.dart';
import '../../data/remote_repository.dart';
import '../common.dart';
import '../remote_common.dart';
import '../widgets/qr_scanner_page.dart';
import '../widgets/receipt_button.dart';

/// Unified Pay-Before-Drive counter for indoor mall/restaurant cashiers & lobby cash desks:
/// Customers pay cash or validate shopping promos INSIDE the building BEFORE walking to their vehicle,
/// so the exit gate stays 100% Free-Flow (OCR plate tracking, zero cash congestion at exit).
class CashierCheckoutSection extends StatefulWidget {
  const CashierCheckoutSection({
    super.key,
    required this.args,
    this.initialSessionId,
  });
  final RemoteArgs args;
  final String? initialSessionId;

  @override
  State<CashierCheckoutSection> createState() => _CashierCheckoutSectionState();
}

class _CashierCheckoutSectionState extends State<CashierCheckoutSection> {
  final qrInput = TextEditingController();
  final noteInput = TextEditingController();
  final cashInput = TextEditingController();
  bool busy = false;
  Json? inspectedSession;
  int dueAmount = 0;
  bool alreadyPaid = false;

  @override
  void initState() {
    super.initState();
    final initId = widget.initialSessionId;
    if (initId != null && initId.isNotEmpty) {
      final code = 'QPK.$initId';
      qrInput.text = code;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _inspect(code);
      });
    }
  }

  @override
  void didUpdateWidget(covariant CashierCheckoutSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialSessionId != oldWidget.initialSessionId &&
        widget.initialSessionId != null &&
        widget.initialSessionId!.isNotEmpty) {
      final code = 'QPK.${widget.initialSessionId}';
      qrInput.text = code;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _inspect(code);
      });
    }
  }

  @override
  void dispose() {
    qrInput.dispose();
    noteInput.dispose();
    cashInput.dispose();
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
      cashInput.clear();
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
    final cashGiven = int.tryParse(cashInput.text.trim());
    if (!isFree && cashInput.text.trim().isNotEmpty && (cashGiven == null || cashGiven < dueAmount)) {
      showMessage(
        context,
        'Uang tunai diterima harus minimal sebesar tagihan (${money(dueAmount)}).',
        error: true,
      );
      return;
    }
    final changeNote = (!isFree && cashGiven != null && cashGiven >= dueAmount)
        ? ' Uang tunai ${money(cashGiven)}, kembalian ${money(cashGiven - dueAmount)}.'
        : '';
    if (!await confirm(
      context,
      title: isFree
          ? 'Validasi Gratis Parkir?'
          : 'Tandai Lunas di Kasir / Loket (${money(dueAmount)})?',
      body: isFree
          ? 'Tiket ${s['plate']} langsung berubah menjadi PARKIR RESMI · LUNAS (Rp0 · Validasi Belanja). Pengendara tinggal melintas keluar di jalur Free-Flow.'
          : 'Tagihan parkir ${money(dueAmount)} untuk ${s['plate']} dilunasi di dalam gedung.$changeNote Pengendara siap keluar tanpa berhenti di pintu keluar.',
      action: isFree ? 'Ya, Gratis Parkir' : 'Konfirmasi Lunas',
    )) {
      return;
    }
    if (!mounted) return;
    setState(() => busy = true);
    try {
      final combinedNote = [
        if (noteInput.text.trim().isNotEmpty) noteInput.text.trim(),
        if (!isFree && cashGiven != null) 'Tunai loket ${money(cashGiven)}',
      ].join(' · ');
      final r = await widget.args.service.cashierSettle(
        sessionId: s['id'] as String,
        mode: mode,
        note: combinedNote.isEmpty ? null : combinedNote,
      );
      if (!mounted) return;
      setState(() {
        inspectedSession = r['session'] as Json?;
        dueAmount = 0;
        alreadyPaid = true;
        noteInput.clear();
        cashInput.clear();
      });
      showMessage(
        context,
        isFree
            ? 'Gratis parkir tervalidasi! Tiket kini LUNAS · Siap keluar Free-Flow tanpa berhenti.'
            : 'Lunas di Kasir / Loket! Pengendara kini siap keluar lewat jalur Free-Flow tanpa antre.',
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
    final cashGiven = int.tryParse(cashInput.text.trim());

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageHeading(
          'Kasir Tenant & Loket Tunai (Dalam Gedung)',
          'Pay-Before-Drive: Terima pembayaran tunai di loket lobi atau validasi belanja di kasir restoran SEBELUM pengendara ke kendaraan, agar pintu keluar 100% bebas macet.',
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
                textCapitalization: TextCapitalization.characters,
                onSubmitted: _inspect,
                decoration: const InputDecoration(
                  labelText: 'Atau ketik Nomor Polisi / Kode QR (QPK...)',
                  hintText: 'AB 1234 XY atau QPK.QP-...',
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
                  'Pilih cepat kendaraan parkir aktif di lokasi ini:',
                  style: TextStyle(color: AppColors.muted, fontSize: 12),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: activeSessions
                      .take(10)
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
                const SizedBox(height: 12),
                ReceiptButton(session: s),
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
                            'Tiket sudah LUNAS di dalam gedung. Pengendara tinggal menuju kendaraan dan keluar lewat jalur Free-Flow (OCR) tanpa berhenti.',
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
                    key: const Key('cashier-cash-input'),
                    controller: cashInput,
                    enabled: !busy,
                    keyboardType: TextInputType.number,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      labelText: 'Uang tunai diterima di loket (opsional, Rp)',
                      hintText: 'Contoh: 10000',
                      prefixIcon: Icon(Icons.payments_outlined),
                    ),
                  ),
                  if (cashInput.text.trim().isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Kembalian: ${cashGiven != null && cashGiven >= dueAmount ? money(cashGiven - dueAmount) : 'Uang kurang'}',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: cashGiven != null && cashGiven >= dueAmount
                            ? primary
                            : AppColors.danger,
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    key: const Key('cashier-note-input'),
                    controller: noteInput,
                    enabled: !busy,
                    decoration: const InputDecoration(
                      labelText: 'Catatan kasir / loket (opsional)',
                      hintText: 'Contoh: Tunai Lobi / Struk Resto #102',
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
                      'Lunas Tunai / Kasir (${money(dueAmount)}) · Siap Keluar',
                    ),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.tonalIcon(
                    key: const Key('cashier-settle-free'),
                    onPressed: busy || !service.online
                        ? null
                        : () => _settle('CASHIER_FREE'),
                    icon: const Icon(Icons.card_giftcard_rounded),
                    label: const Text('Gratis Parkir (Validasi Belanja · Rp0)'),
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
