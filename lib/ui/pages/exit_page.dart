import 'dart:async';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../../data/remote_repository.dart';
import '../../domain/operational_status.dart';
import '../../logic/plate_ocr.dart';
import '../common.dart';
import '../remote_common.dart';
import 'cashier_checkout_section.dart';

enum _ExitTab { plate, cashier }

class ExitPage extends StatefulWidget {
  const ExitPage({
    super.key,
    required this.args,
    this.sessionId,
    this.requestId = 0,
    this.active = true,
  });
  final RemoteArgs args;
  final String? sessionId;
  final int requestId;
  final bool active;
  @override
  State<ExitPage> createState() => _ExitPageState();
}

class _ExitPageState extends State<ExitPage>
    with AutomaticKeepAliveClientMixin {
  final plateInput = TextEditingController();
  bool busy = false;
  bool scanningOcr = false;
  bool autoExitOnOcr = true;
  String? ocrStatus;
  bool ocrSuccess = false;
  String? checkedPlate;
  String? completingId;
  String? lastExitedPlate;
  String? cashierSessionId;
  _ExitTab tab = _ExitTab.plate;
  Timer? ticker;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    cashierSessionId = widget.sessionId;
    if (widget.sessionId != null) tab = _ExitTab.cashier;
    ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.active && widget.args.service.foreground) {
        setState(() {});
      }
    });
  }

  @override
  void didUpdateWidget(covariant ExitPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.requestId != oldWidget.requestId) {
      cashierSessionId = widget.sessionId;
      tab = _ExitTab.cashier;
    }
  }

  @override
  void dispose() {
    plateInput.dispose();
    ticker?.cancel();
    super.dispose();
  }

  String _norm(String raw) => raw.toUpperCase().replaceAll(RegExp(r'\s+'), '');

  Json? _findSessionByPlate(String rawPlate) {
    final target = _norm(rawPlate);
    if (target.isEmpty) return null;
    for (final s in widget.args.service.sessions) {
      if (_norm(s['plate'] as String? ?? '') == target) return s;
    }
    return null;
  }

  bool _isPayLater(Json s) {
    final invoices = (s['invoices'] as List? ?? const []).cast<Json>();
    return invoices.any(
      (i) => i['state'] == 'PAID' && i['payment_method'] == 'BAYAR_NANTI',
    );
  }

  Future<void> _scanPlateExit(ImageSource kind) async {
    if (busy || scanningOcr) return;
    try {
      final image = await ImagePicker().pickImage(
        source: kind,
        maxWidth: 1600,
        imageQuality: 90,
      );
      if (image == null || !mounted) return;
      setState(() {
        scanningOcr = true;
        ocrStatus = 'Membaca plat nomor keluar (OCR on-device)…';
        ocrSuccess = false;
      });
      final ocr = await recognizePlateFromImagePath(image.path);
      if (!mounted) return;
      if (!ocr.supported) {
        setState(() {
          scanningOcr = false;
          ocrSuccess = false;
          ocrStatus =
              'OCR otomatis aktif di perangkat Android/iOS. Ketik atau pilih plat di bawah untuk simulasi keluar.';
        });
        return;
      }
      if (ocr.plate != null) {
        plateInput.text = ocr.plate!;
        setState(() {
          scanningOcr = false;
          ocrSuccess = true;
          checkedPlate = ocr.plate!;
          ocrStatus = 'Plat keluar terbaca otomatis: ${ocr.plate!}.';
        });
        // True Free-Flow simulation: if already PAID or BAYAR NANTI and Auto-Exit is ON, complete immediately!
        if (autoExitOnOcr) {
          final found = _findSessionByPlate(ocr.plate!);
          if (found != null) {
            final st = operationalStatus(found, widget.args.service.serverNow);
            if (st == OperationalStatus.paid ||
                st == OperationalStatus.authorized) {
              await _completeFreeFlowExit(found);
            }
          }
        }
      } else {
        setState(() {
          scanningOcr = false;
          ocrSuccess = false;
          ocrStatus = ocr.rawText.isEmpty
              ? 'Plat tidak terbaca jelas. Foto ulang lebih dekat atau ketik nopol.'
              : 'Format plat belum dikenali ("${ocr.rawText.replaceAll('\n', ' ')}"). Ketik/koreksi nopol di bawah.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          scanningOcr = false;
          ocrStatus = null;
        });
        showMessage(
          context,
          'Gambar belum dapat dibuka. Izinkan akses kamera atau pilih dari galeri.',
          error: true,
        );
      }
    }
  }

  Future<void> _flagUnpaidEscape(Json s) async {
    final sid = s['id'] as String;
    final plate = s['plate'] as String? ?? '';
    if (completingId != null || busy) return;
    if (!await confirm(
      context,
      title: 'Catat $plate keluar belum bayar & blokir nopol?',
      body:
          'Gunakan bila kendaraan nekat keluar tanpa membayar di jalur tanpa palang. Slot akan dilepas (+1), insiden tercatat di audit, dan nopol $plate otomatis DIBLOKIR di seluruh gerbang masuk QPark sampai tagihan dilunasi.',
      action: 'Catat & Blokir Nopol',
    )) {
      return;
    }
    if (!mounted) return;
    setState(() {
      completingId = sid;
      busy = true;
    });
    try {
      await widget.args.service.flagUnpaidExit(sid);
      if (mounted) {
        setState(() {
          lastExitedPlate = '$plate (DIBLOKIR · belum bayar)';
          if (_norm(checkedPlate ?? '') == _norm(plate)) {
            checkedPlate = null;
            plateInput.clear();
          }
        });
        showMessage(
          context,
          'Insiden dicatat: slot +1 dan nopol $plate otomatis DIBLOKIR pada kunjungan berikutnya.',
          error: true,
        );
      }
    } catch (e) {
      if (mounted) remoteError(context, e);
    } finally {
      if (mounted) {
        setState(() {
          completingId = null;
          busy = false;
        });
      }
    }
  }

  Future<void> _completeFreeFlowExit(Json s) async {
    final sid = s['id'] as String;
    final plate = s['plate'] as String? ?? '';
    if (completingId != null || busy) return;
    setState(() {
      completingId = sid;
      busy = true;
    });
    try {
      await widget.args.service.quickCompleteSession(sid);
      if (mounted) {
        setState(() {
          lastExitedPlate = plate;
          if (_norm(checkedPlate ?? '') == _norm(plate)) {
            checkedPlate = null;
            plateInput.clear();
          }
        });
        showMessage(
          context,
          'Kendaraan $plate terdeteksi keluar (tanpa palang). Kapasitas slot otomatis +1.',
        );
      }
    } catch (e) {
      if (mounted) remoteError(context, e);
    } finally {
      if (mounted) {
        setState(() {
          completingId = null;
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final service = widget.args.service;
    final matched = checkedPlate == null
        ? null
        : _findSessionByPlate(checkedPlate!);
    final readyToExit = service.sessions.where((s) {
      final st = operationalStatus(s, service.serverNow);
      return st == OperationalStatus.paid || st == OperationalStatus.authorized;
    }).toList();

    final plateContent = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageHeading(
          'Tracking plat keluar (100% Free-Flow)',
          'Pintu keluar bebas transaksi tunai & bebas palang. Foto plat dengan OCR (simulasi kamera ANPR) agar kendaraan Lunas / Bayar Nanti otomatis keluar & slot +1.',
        ),
        if (lastExitedPlate != null) ...[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.successBackground,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: AppColors.primary.withValues(alpha: 0.35),
              ),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.check_circle_rounded,
                  color: AppColors.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Kendaraan $lastExitedPlate terdeteksi keluar · Slot parkir otomatis +1.',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
        SurfaceCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Kamera Tracking Plat Keluar (OCR · Simulasi Mesin)',
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 6),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Auto-Lepas Slot saat OCR Foto (Lunas / Bayar Nanti)',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Begitu plat terbaca kamera & status sudah lunas, langsung keluar tanpa klik tambahan.',
                  style: TextStyle(fontSize: 12),
                ),
                value: autoExitOnOcr,
                onChanged: busy
                    ? null
                    : (v) => setState(() => autoExitOnOcr = v),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  FilledButton.icon(
                    key: const Key('exit-ocr-camera'),
                    onPressed: busy || scanningOcr || !service.online
                        ? null
                        : () => _scanPlateExit(ImageSource.camera),
                    icon: scanningOcr
                        ? const ActionProgress()
                        : const Icon(Icons.camera_alt_rounded),
                    label: Text(
                      scanningOcr
                          ? 'Membaca plat…'
                          : 'Foto Plat Keluar (OCR)',
                    ),
                  ),
                  OutlinedButton.icon(
                    key: const Key('exit-ocr-gallery'),
                    onPressed: busy || scanningOcr || !service.online
                        ? null
                        : () => _scanPlateExit(ImageSource.gallery),
                    icon: const Icon(Icons.photo_library_outlined),
                    label: const Text('Foto dari Galeri'),
                  ),
                ],
              ),
              if (ocrStatus != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: ocrSuccess
                        ? AppColors.successBackground
                        : AppColors.background,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    ocrStatus!,
                    style: TextStyle(
                      fontWeight: ocrSuccess ? FontWeight.w700 : null,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              TextField(
                key: const Key('exit-plate-input'),
                controller: plateInput,
                enabled: !busy,
                textCapitalization: TextCapitalization.characters,
                onChanged: (_) => setState(() {}),
                onSubmitted: (v) => setState(() => checkedPlate = v.trim()),
                decoration: const InputDecoration(
                  labelText: 'Nopol kendaraan keluar (OCR / simulasi)',
                  hintText: 'Contoh: AB 1234 XY',
                  prefixIcon: Icon(Icons.directions_car_outlined),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                key: const Key('exit-plate-check'),
                onPressed:
                    busy || !service.online || _norm(plateInput.text).isEmpty
                    ? null
                    : () => setState(() => checkedPlate = plateInput.text.trim()),
                icon: const Icon(Icons.radar_rounded),
                label: const Text('Periksa status keluar nopol'),
              ),
            ],
          ),
        ),
        if (checkedPlate != null && checkedPlate!.isNotEmpty) ...[
          const SizedBox(height: 16),
          SurfaceCard(
            child: matched == null
                ? EmptyState(
                    title: 'Nopol ${_norm(checkedPlate!)} tidak sedang aktif',
                    description:
                        'Kendaraan belum tercatat masuk atau sudah berstatus keluar di lokasi ini.',
                  )
                : Builder(
                    builder: (context) {
                      final st = operationalStatus(matched, service.serverNow);
                      final canExit =
                          st == OperationalStatus.paid ||
                          st == OperationalStatus.authorized;
                      final payLater = _isPayLater(matched);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: canExit
                                  ? AppColors.successBackground
                                  : Colors.amber.shade50,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  canExit
                                      ? Icons.verified_rounded
                                      : Icons.warning_amber_rounded,
                                  color: canExit
                                      ? AppColors.primary
                                      : Colors.amber.shade800,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    canExit
                                        ? (payLater
                                              ? 'BAYAR NANTI AKTIF · SIAP KELUAR (FREE-FLOW)'
                                              : 'LUNAS · SIAP KELUAR (FREE-FLOW)')
                                        : 'BELUM LUNAS · Pembayaran tunai dilakukan di Kasir / Loket Dalam Gedung (bukan di pintu keluar).',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          SessionSummary(matched),
                          const SizedBox(height: 14),
                          if (canExit)
                            FilledButton.icon(
                              key: const Key('exit-plate-complete'),
                              onPressed: busy || !service.online
                                  ? null
                                  : () => _completeFreeFlowExit(matched),
                              icon: completingId == matched['id']
                                  ? const ActionProgress()
                                  : const Icon(Icons.check_circle_outline),
                              label: const Text(
                                'Simulasi Terdeteksi Keluar · Slot +1',
                              ),
                            )
                          else
                            Wrap(
                              spacing: 10,
                              runSpacing: 10,
                              children: [
                                FilledButton.icon(
                                  onPressed: () => setState(() {
                                    cashierSessionId = matched['id'] as String?;
                                    tab = _ExitTab.cashier;
                                  }),
                                  icon: const Icon(Icons.point_of_sale_rounded),
                                  label: const Text(
                                    'Arahkan ke Kasir & Loket Dalam Gedung',
                                  ),
                                ),
                                OutlinedButton.icon(
                                  key: const Key('exit-flag-unpaid'),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: AppColors.danger,
                                    side: const BorderSide(
                                      color: AppColors.danger,
                                    ),
                                  ),
                                  onPressed: busy || !service.online
                                      ? null
                                      : () => _flagUnpaidEscape(matched),
                                  icon: const Icon(Icons.block_rounded),
                                  label: const Text(
                                    'Catat Keluar Belum Bayar & Blokir Nopol',
                                  ),
                                ),
                              ],
                            ),
                        ],
                      );
                    },
                  ),
          ),
        ],
        const SizedBox(height: 20),
        SurfaceCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Kendaraan Siap Keluar (Lunas / Bayar Nanti)',
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 6),
              const Text(
                'Klik simulasi untuk menandai kendaraan sudah melintas keluar tanpa palang agar kapasitas slot otomatis +1.',
                style: TextStyle(color: AppColors.muted, fontSize: 13),
              ),
              const SizedBox(height: 14),
              if (readyToExit.isEmpty)
                const EmptyState(
                  title: 'Belum ada kendaraan siap keluar',
                  description:
                      'Kendaraan yang sudah lunas via Dompet, Kasir/Loket Dalam Gedung, atau Bayar Nanti otomatis muncul di sini.',
                )
              else
                ...readyToExit.map((s) {
                  final payLater = _isPayLater(s);
                  final sid = s['id'] as String;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: AppColors.background,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            spacing: 10,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                s['plate'] as String,
                                style: Theme.of(context).textTheme.titleMedium
                                    ?.copyWith(fontWeight: FontWeight.w800),
                              ),
                              StatusPill(
                                payLater ? 'Bayar Nanti' : 'Lunas',
                                pending: false,
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${s['vehicle_type'] == 'MOTOR' ? 'Motor' : 'Mobil'} · Masuk ${wib(s['entered_at'])}',
                            style: const TextStyle(
                              color: AppColors.muted,
                              fontSize: 13,
                            ),
                          ),
                          const SizedBox(height: 10),
                          FilledButton.icon(
                            key: Key('sim-exit-$sid'),
                            onPressed: busy || !service.online
                                ? null
                                : () => _completeFreeFlowExit(s),
                            icon: completingId == sid
                                ? const ActionProgress()
                                : const Icon(Icons.directions_car_rounded),
                            label: const Text(
                              'Simulasi Keluar (Tanpa Palang · Slot +1)',
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }),
            ],
          ),
        ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<_ExitTab>(
          segments: const [
            ButtonSegment(
              value: _ExitTab.plate,
              label: Text('Tracking plat'),
              icon: Icon(Icons.camera_alt_rounded),
            ),
            ButtonSegment(
              value: _ExitTab.cashier,
              label: Text('Kasir & Loket'),
              icon: Icon(Icons.point_of_sale_rounded),
            ),
          ],
          selected: {tab},
          onSelectionChanged: (v) => setState(() => tab = v.first),
        ),
        const SizedBox(height: 24),
        Offstage(offstage: tab != _ExitTab.plate, child: plateContent),
        Offstage(
          offstage: tab != _ExitTab.cashier,
          child: CashierCheckoutSection(
            key: ValueKey('cashier-${widget.requestId}-${cashierSessionId ?? ''}'),
            args: widget.args,
            initialSessionId: cashierSessionId,
          ),
        ),
      ],
    );
  }
}
