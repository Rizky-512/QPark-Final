import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../../data/remote_repository.dart';
import '../../logic/remote_service.dart';
import '../common.dart';
import '../remote_common.dart';
import '../widgets/location_qr_poster.dart';

/// Smart QR screen launched from the center mobile FAB.
/// Handles BOTH:
/// 1. Location Check-in Poster QR (`QPARK-LOC:<id>`) -> Self Check-in or Check-in & Instant Pay
/// 2. Parking Invoice QR (`QPP.SIMULASI.<id>` or `QPP.<id>`) -> Pay with Dompet QPark
class QrPayPage extends StatefulWidget {
  const QrPayPage({
    super.key,
    required this.service,
    required this.onOpenWallet,
    required this.onOpenActivity,
  });
  final RemoteService service;
  final VoidCallback onOpenWallet;
  final VoidCallback onOpenActivity;

  @override
  State<QrPayPage> createState() => _QrPayPageState();
}

class _QrPayPageState extends State<QrPayPage> {
  final manualQr = TextEditingController();
  final quickPlate = TextEditingController();
  bool busy = false;
  bool scannerActive = true;
  bool torch = false;
  String? lastScanned;

  // Mode 1: Invoice QR Pay state
  Json? inspectedInvoice;
  Json? inspectedSession;
  int? inspectedBalance;
  List<Json> inspectedPromos = [];
  String? selectedPromoId;

  // Mode 2: Location Self Check-in state
  Json? scannedLocation;
  String? selectedPlate;
  String quickVehicleType = 'MOTOR';
  String? checkinPromoId;

  String? error;
  MobileScannerController? controller;

  @override
  void initState() {
    super.initState();
    controller = MobileScannerController();
    selectedPlate = widget.service.selected ??
        (widget.service.plates.isNotEmpty ? widget.service.plates.first : null);
  }

  @override
  void dispose() {
    controller?.dispose();
    manualQr.dispose();
    quickPlate.dispose();
    super.dispose();
  }

  Json? _findLocation(String raw) {
    final trimmed = raw.trim();
    final locId = trimmed.toUpperCase().startsWith('QPARK-LOC:')
        ? trimmed.substring('QPARK-LOC:'.length).trim()
        : trimmed;
    for (final loc in widget.service.locations) {
      if ((loc['id'] as String?)?.toLowerCase() == locId.toLowerCase()) {
        return loc;
      }
    }
    if (trimmed.toUpperCase().startsWith('QPARK-LOC:') && locId.isNotEmpty) {
      return {
        'id': locId,
        'name': 'Lokasi $locId',
        'address': '',
        'rates': {'MOBIL': 5000, 'MOTOR': 2000},
      };
    }
    return null;
  }

  Future<void> inspect(String qr) async {
    final trimmed = qr.trim();
    if (trimmed.isEmpty || busy) return;

    // 1. Check if it's a Location Check-in Poster QR (`QPARK-LOC:<id>`)
    final loc = _findLocation(trimmed);
    if (loc != null &&
        (trimmed.toUpperCase().startsWith('QPARK-LOC:') ||
            !trimmed.toUpperCase().startsWith('QPP.'))) {
      setState(() {
        error = null;
        lastScanned = trimmed;
        inspectedInvoice = null;
        inspectedSession = null;
        scannedLocation = loc;
        checkinPromoId = null;
        selectedPlate ??= widget.service.selected ??
            (widget.service.plates.isNotEmpty
                ? widget.service.plates.first
                : null);
        scannerActive = false;
      });
      return;
    }

    // 2. Otherwise inspect as a Payment Invoice QR (`QPP.*`)
    setState(() {
      busy = true;
      error = null;
      lastScanned = trimmed;
      scannedLocation = null;
    });
    try {
      final r = await widget.service.inspectPaymentQr(trimmed);
      if (!mounted) return;
      setState(() {
        inspectedInvoice = r['invoice'] as Json?;
        inspectedSession = r['session'] as Json?;
        inspectedBalance = (r['balance'] as num?)?.toInt();
        inspectedPromos = ((r['promos'] as List?) ?? const []).cast<Json>();
        selectedPromoId = null;
        scannerActive = false;
      });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> submitSelfCheckIn({
    required bool payNow,
    String payMethod = 'EWALLET',
  }) async {
    final loc = scannedLocation;
    if (loc == null || busy) return;
    final hasSaved = widget.service.plates.isNotEmpty;
    final plateValue = hasSaved
        ? (selectedPlate ?? widget.service.plates.first)
        : quickPlate.text.trim().toUpperCase();
    if (plateValue.isEmpty) {
      setState(() => error = 'Masukkan nomor polisi kendaraan Anda terlebih dahulu.');
      return;
    }
    final vType = hasSaved
        ? (widget.service.vehicleTypes[plateValue] ?? 'MOTOR')
        : quickVehicleType;

    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (!hasSaved) {
        await widget.service.savePlate(plateValue, vehicleType: vType);
      } else if (widget.service.selected != plateValue) {
        await widget.service.selectPlate(plateValue);
      }
      final locId = loc['id'] as String;
      await widget.service.selfCheckIn(
        locationQrOrId: locationQrPayload(locId),
        plate: plateValue,
        vehicleType: vType,
        payNow: payNow,
        payMethod: payMethod,
        promoId: payNow ? checkinPromoId : null,
      );
      if (!mounted) return;
      showMessage(
        context,
        payNow
            ? 'Check-in & pembayaran berhasil! Bukti PARKIR RESMI · LUNAS sudah aktif.'
            : 'Check-in berhasil di ${loc['name']}! Tunjukkan QR Tiket di Aktivitas ke kasir atau bayar di aplikasi.',
      );
      Navigator.pop(context);
      widget.onOpenActivity();
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> confirmPay() async {
    final inv = inspectedInvoice;
    if (inv == null || busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.service.payWithWallet(
        invoiceId: inv['id'] as String,
        promoId: selectedPromoId,
      );
      if (!mounted) return;
      showMessage(
        context,
        'Pembayaran Dompet QPark berhasil! QR keluar sudah aktif di Aktivitas.',
      );
      Navigator.pop(context);
      widget.onOpenActivity();
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void _resetScanner() {
    setState(() {
      inspectedInvoice = null;
      inspectedSession = null;
      scannedLocation = null;
      lastScanned = null;
      error = null;
      scannerActive = true;
    });
  }

  Widget _buildLocationCheckInCard(BuildContext context, Json loc) {
    final primary = Theme.of(context).colorScheme.primary;
    final service = widget.service;
    final locId = loc['id'] as String;
    final locName = loc['name'] as String? ?? 'Lokasi QPark';
    final locAddress = (loc['address'] as String?) ?? '';
    final hasSaved = service.plates.isNotEmpty;
    final activePlate = hasSaved
        ? (service.plates.contains(selectedPlate)
            ? selectedPlate!
            : service.plates.first)
        : null;
    final vType = activePlate != null
        ? (service.vehicleTypes[activePlate] ?? 'MOTOR')
        : quickVehicleType;
    final rates = loc['rates'] as Map?;
    final baseRate = vType == 'MOTOR'
        ? ((rates?['MOTOR'] as num?)?.toInt() ?? 2000)
        : ((rates?['MOBIL'] as num?)?.toInt() ?? 5000);
    final locPromos = service.promos
        .where((p) => p['location_id'] == locId)
        .toList();
    final chosenPromo = locPromos
        .where((p) => p['id'] == checkinPromoId)
        .firstOrNull;
    int discount = 0;
    if (chosenPromo != null) {
      final val = (chosenPromo['discount_value'] as num?)?.toInt() ?? 0;
      discount = chosenPromo['discount_type'] == 'PERCENT'
          ? (baseRate * val) ~/ 100
          : val;
      discount = discount.clamp(0, baseRate);
    }
    final payable = (baseRate - discount).clamp(0, baseRate);
    final balance = service.walletBalance;
    final enoughWallet = balance >= payable;

    return SurfaceCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: primary.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.storefront_rounded, color: primary, size: 36),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'Check-in Parkir Resmi',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text(
            locName,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 16,
              color: primary,
            ),
          ),
          if (locAddress.isNotEmpty)
            Text(
              locAddress,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.muted, fontSize: 12),
            ),
          const SizedBox(height: 16),
          if (hasSaved)
            DropdownButtonFormField<String>(
              key: ValueKey('checkin-plate-$activePlate'),
              initialValue: activePlate,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Pilih kendaraan'),
              items: service.plates
                  .map(
                    (p) => DropdownMenuItem(
                      value: p,
                      child: Text(
                        '$p · ${service.vehicleTypes[p] == 'MOTOR' ? 'Motor' : 'Mobil'}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  )
                  .toList(),
              onChanged: busy
                  ? null
                  : (v) => setState(() => selectedPlate = v),
            )
          else ...[
            TextField(
              key: const Key('checkin-quick-plate'),
              controller: quickPlate,
              enabled: !busy,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(
                labelText: 'Nomor polisi kendaraan',
                hintText: 'AB 1234 XY',
              ),
            ),
            const SizedBox(height: 10),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: 'MOTOR',
                  label: Text('Motor'),
                  icon: Icon(Icons.two_wheeler_rounded),
                ),
                ButtonSegment(
                  value: 'MOBIL',
                  label: Text('Mobil'),
                  icon: Icon(Icons.directions_car_rounded),
                ),
              ],
              selected: {quickVehicleType},
              onSelectionChanged: busy
                  ? null
                  : (s) => setState(() => quickVehicleType = s.first),
            ),
          ],
          const SizedBox(height: 12),
          _row(
            'Tarif (${vType == 'MOTOR' ? 'Motor' : 'Mobil'})',
            '${money(baseRate)} / jam',
          ),
          if (locPromos.isNotEmpty) ...[
            const SizedBox(height: 6),
            DropdownButtonFormField<String?>(
              key: ValueKey('checkin-promo-$checkinPromoId'),
              initialValue: checkinPromoId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Promo Bayar Instan (Opsional)',
              ),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('Tanpa promo'),
                ),
                ...locPromos.map(
                  (p) => DropdownMenuItem<String?>(
                    value: p['id'] as String,
                    child: Text(
                      '${p['title']} (${p['discount_type'] == 'PERCENT' ? '${p['discount_value']}%' : money((p['discount_value'] as num).toInt())})',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
              onChanged: busy
                  ? null
                  : (v) => setState(() => checkinPromoId = v),
            ),
            const SizedBox(height: 6),
          ],
          if (discount > 0)
            _row('Potongan Promo', '-${money(discount)}', valueColor: primary),
          _row(
            'Saldo Dompet QPark',
            money(balance),
            valueColor: enoughWallet ? primary : AppColors.danger,
            bold: true,
          ),
          const Divider(height: 22),
          FilledButton.icon(
            key: const Key('checkin-pay-now'),
            onPressed: busy
                ? null
                : () => submitSelfCheckIn(
                    payNow: true,
                    payMethod: enoughWallet ? 'EWALLET' : 'QR_SIMULASI',
                  ),
            icon: busy
                ? const ActionProgress()
                : const Icon(Icons.bolt_rounded),
            label: Text(
              busy
                  ? 'Memproses…'
                  : enoughWallet
                  ? 'Check-in & Bayar Sekarang (${money(payable)})'
                  : 'Check-in & Bayar QRIS Simulasi (${money(payable)})',
            ),
          ),
          const SizedBox(height: 10),
          FilledButton.tonalIcon(
            key: const Key('checkin-pay-later'),
            onPressed: busy ? null : () => submitSelfCheckIn(payNow: false),
            icon: const Icon(Icons.point_of_sale_rounded),
            label: const Text('Check-in (Bayar di Kasir / Nanti)'),
          ),
          const SizedBox(height: 8),
          Text(
            'Pilih "Bayar di Kasir / Nanti" jika Anda akan belanja di toko dan ingin bayar parkir sekalian di kasir atau klaim gratis parkir.',
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.muted, fontSize: 12),
          ),
          const SizedBox(height: 6),
          TextButton(
            onPressed: busy ? null : _resetScanner,
            child: const Text('Scan QR Lain'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final inv = inspectedInvoice;
    final sess = inspectedSession;
    final loc = scannedLocation;
    final balance = inspectedBalance ?? widget.service.walletBalance;
    final rawAmount = (inv?['amount'] as num?)?.toInt() ?? 0;
    final chosenPromo = inspectedPromos
        .where((p) => p['id'] == selectedPromoId)
        .firstOrNull;
    int discount = 0;
    if (chosenPromo != null) {
      final val = (chosenPromo['discount_value'] as num?)?.toInt() ?? 0;
      discount = chosenPromo['discount_type'] == 'PERCENT'
          ? (rawAmount * val) ~/ 100
          : val;
      discount = discount.clamp(0, rawAmount);
    }
    final amount = (rawAmount - discount).clamp(0, rawAmount);
    final enough = balance >= amount;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Scan QR Parkir & Bayar'),
        actions: [
          if (scannerActive)
            IconButton(
              tooltip: 'Lampu kilat',
              icon: Icon(torch ? Icons.flash_on : Icons.flash_off),
              onPressed: () {
                controller?.toggleTorch();
                setState(() => torch = !torch);
              },
            ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (loc != null)
                    _buildLocationCheckInCard(context, loc)
                  else if (inv == null) ...[
                    Container(
                      height: 270,
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        color: Colors.black,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: primary, width: 2),
                      ),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          MobileScanner(
                            controller: controller,
                            onDetect: (capture) {
                              if (busy || !scannerActive) return;
                              for (final barcode in capture.barcodes) {
                                final value = barcode.rawValue;
                                if (value != null &&
                                    value.isNotEmpty &&
                                    value != lastScanned) {
                                  inspect(value);
                                  break;
                                }
                              }
                            },
                            errorBuilder: (context, err) => const Center(
                              child: Padding(
                                padding: EdgeInsets.all(20),
                                child: Text(
                                  'Kamera tidak tersedia di perangkat/browser ini.\nPilih lokasi atau masukkan kode QR di bawah.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: Colors.white),
                                ),
                              ),
                            ),
                          ),
                          IgnorePointer(
                            child: Center(
                              child: Container(
                                width: 190,
                                height: 190,
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: Colors.white70,
                                    width: 2,
                                  ),
                                  borderRadius: BorderRadius.circular(16),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Arahkan kamera ke Poster QR Lokasi toko untuk Check-in / Bayar Instan, atau ke QR Tagihan parkir.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppColors.muted, fontSize: 13),
                    ),
                    if (widget.service.locations.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      SurfaceCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text(
                              'Simulasi Scan Poster QR Lokasi',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 6),
                            const Text(
                              'Ketuk lokasi di bawah untuk simulasi scan papan QR parkir toko.',
                              style: TextStyle(
                                color: AppColors.muted,
                                fontSize: 12,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: widget.service.locations
                                  .take(6)
                                  .map(
                                    (l) => ActionChip(
                                      key: Key('quick-loc-${l['id']}'),
                                      avatar: Icon(
                                        Icons.qr_code_2_rounded,
                                        size: 16,
                                        color: primary,
                                      ),
                                      label: Text(
                                        l['name'] as String? ?? 'Lokasi',
                                      ),
                                      onPressed: busy
                                          ? null
                                          : () => inspect(
                                              locationQrPayload(
                                                l['id'] as String,
                                              ),
                                            ),
                                    ),
                                  )
                                  .toList(),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    SurfaceCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text(
                            'Input kode QR manual (bantuan web / demo)',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            key: const Key('qr-pay-input'),
                            controller: manualQr,
                            enabled: !busy,
                            decoration: const InputDecoration(
                              labelText: 'Kode QR Lokasi atau Tagihan',
                              hintText: 'QPARK-LOC:LOC-5 atau QPP.SIMULASI.INV-...',
                            ),
                          ),
                          const SizedBox(height: 12),
                          FilledButton.icon(
                            key: const Key('qr-pay-check'),
                            onPressed: busy
                                ? null
                                : () => inspect(manualQr.text),
                            icon: busy
                                ? const ActionProgress()
                                : const Icon(Icons.search),
                            label: Text(
                              busy ? 'Memeriksa kode…' : 'Periksa QR',
                            ),
                          ),
                        ],
                      ),
                    ),
                  ] else ...[
                    SurfaceCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Center(
                            child: Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: primary.withValues(alpha: 0.12),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.receipt_long_rounded,
                                color: primary,
                                size: 36,
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            'Konfirmasi Bayar Parkir',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                          const SizedBox(height: 16),
                          _row(
                            'Lokasi',
                            sess?['location_name'] as String? ?? 'QPark',
                          ),
                          _row('No. Plat', sess?['plate'] as String? ?? '—'),
                          _row(
                            'Jenis Kendaraan',
                            sess?['vehicle_type'] == 'MOTOR'
                                ? 'Motor'
                                : 'Mobil',
                          ),
                          _row('Waktu Masuk', wib(sess?['entered_at'])),
                          _row('Tagihan Awal', money(rawAmount)),
                          if (inspectedPromos.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            DropdownButtonFormField<String?>(
                              key: ValueKey('qr-promo-$selectedPromoId'),
                              initialValue: selectedPromoId,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Gunakan Promo Aktif (Opsional)',
                              ),
                              items: [
                                const DropdownMenuItem<String?>(
                                  value: null,
                                  child: Text('Tanpa promo'),
                                ),
                                ...inspectedPromos.map(
                                  (p) => DropdownMenuItem<String?>(
                                    value: p['id'] as String,
                                    child: Text(
                                      '${p['title']} (${p['discount_type'] == 'PERCENT' ? '${p['discount_value']}%' : money((p['discount_value'] as num).toInt())})',
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                              ],
                              onChanged: busy
                                  ? null
                                  : (v) => setState(() => selectedPromoId = v),
                            ),
                            const SizedBox(height: 6),
                          ],
                          if (discount > 0)
                            _row(
                              'Potongan Promo',
                              '-${money(discount)}',
                              valueColor: primary,
                            ),
                          _row('Total Bayar', money(amount), bold: true),
                          const Divider(height: 24),
                          _row(
                            'Saldo Dompet QPark',
                            money(balance),
                            valueColor: enough ? primary : AppColors.danger,
                            bold: true,
                          ),
                          if (!enough) ...[
                            const SizedBox(height: 12),
                            Text(
                              'Saldo tidak cukup. Kurang ${money(amount - balance)}.',
                              style: const TextStyle(color: AppColors.danger),
                            ),
                            const SizedBox(height: 12),
                            FilledButton.icon(
                              onPressed: () {
                                Navigator.pop(context);
                                widget.onOpenWallet();
                              },
                              icon: const Icon(
                                Icons.account_balance_wallet_outlined,
                              ),
                              label: const Text('Top Up Dompet QPark'),
                            ),
                          ] else ...[
                            const SizedBox(height: 16),
                            FilledButton.icon(
                              key: const Key('qr-pay-confirm'),
                              onPressed: busy ? null : confirmPay,
                              icon: busy
                                  ? const ActionProgress()
                                  : const Icon(Icons.check_circle_outline),
                              label: Text(
                                busy
                                    ? 'Memproses pembayaran…'
                                    : 'Bayar ${money(amount)} pakai Dompet QPark',
                              ),
                            ),
                          ],
                          const SizedBox(height: 8),
                          TextButton(
                            onPressed: busy ? null : _resetScanner,
                            child: const Text('Scan QR Lain'),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (error != null) ...[
                    const SizedBox(height: 14),
                    SurfaceCard(
                      child: Text(
                        error!,
                        style: const TextStyle(color: AppColors.danger),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _row(
    String label,
    String value, {
    bool bold = false,
    Color? valueColor,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      children: [
        Expanded(
          child: Text(label, style: const TextStyle(color: AppColors.muted)),
        ),
        const SizedBox(width: 12),
        Text(
          value,
          textAlign: TextAlign.right,
          style: TextStyle(
            fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
            color: valueColor ?? Theme.of(context).colorScheme.onSurface,
          ),
        ),
      ],
    ),
  );
}
