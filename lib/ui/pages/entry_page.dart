import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../../logic/plate_ocr.dart';
import '../common.dart';
import '../remote_common.dart';

class EntryPage extends StatefulWidget {
  const EntryPage({super.key, required this.args});
  final RemoteArgs args;
  @override
  State<EntryPage> createState() => _EntryPageState();
}

class _EntryPageState extends State<EntryPage>
    with AutomaticKeepAliveClientMixin {
  final plate = TextEditingController();
  Uint8List? photo;
  String source = 'camera';
  String? vehicleType;
  String? registeredType, resolvedPlate, lookupError;
  bool blockedByOverdue = false;
  int overdueAmount = 0;
  String? ocrStatus;
  bool ocrSuccess = false;
  bool scanningOcr = false;
  bool lookingUp = false;
  Timer? lookupTimer;
  int lookupEpoch = 0;

  String get normalizedPlate =>
      plate.text.toUpperCase().replaceAll(RegExp(r'\s+'), '');

  void changedPlate(String _) {
    lookupTimer?.cancel();
    final epoch = ++lookupEpoch;
    setState(() {
      verified = false;
      registeredType = null;
      vehicleType = null;
      resolvedPlate = null;
      lookupError = null;
      blockedByOverdue = false;
      overdueAmount = 0;
      lookingUp = normalizedPlate.isNotEmpty;
    });
    if (normalizedPlate.isEmpty) return;
    lookupTimer = Timer(
      const Duration(milliseconds: 350),
      () => lookupType(epoch),
    );
  }

  Future<void> lookupType(int epoch) async {
    final value = normalizedPlate;
    final token = widget.args.service.token;
    try {
      final r = await widget.args.service.repository.request(
        'GET',
        '/api/officer/vehicle-type?plate=${Uri.encodeComponent(value)}',
        token: token,
      );
      if (!mounted ||
          epoch != lookupEpoch ||
          token != widget.args.service.token) {
        return;
      }
      setState(() {
        registeredType = r['vehicle_type'] as String?;
        blockedByOverdue = r['blocked'] == true;
        overdueAmount = (r['overdue_postpaid_amount'] as num?)?.toInt() ?? 0;
        resolvedPlate = value;
        lookingUp = false;
      });
    } catch (_) {
      if (!mounted || epoch != lookupEpoch) return;
      setState(() {
        lookingUp = false;
        lookupError = 'Kategori belum dapat diperiksa. Coba lagi.';
      });
    }
  }

  bool readable = false, verified = false, busy = false, manual = true;

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    lookupTimer?.cancel();
    lookupEpoch++;
    plate.dispose();
    super.dispose();
  }

  Future<void> pickAndReadPlate(ImageSource kind) async {
    if (busy || scanningOcr) return;
    try {
      final image = await ImagePicker().pickImage(
        source: kind,
        maxWidth: 1600,
        imageQuality: 90,
      );
      if (image == null) return;
      final bytes = await image.readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      frame.image.dispose();
      codec.dispose();
      if (!mounted) return;
      setState(() {
        photo = bytes;
        manual = false;
        source = kind == ImageSource.camera ? 'camera' : 'test_photo';
        readable = false;
        verified = false;
        scanningOcr = true;
        ocrStatus = 'Membaca plat nomor dari gambar (on-device)…';
        ocrSuccess = false;
      });

      final ocr = await recognizePlateFromImagePath(image.path);
      if (!mounted) return;

      if (!ocr.supported) {
        setState(() {
          scanningOcr = false;
          readable = true;
          ocrSuccess = false;
          ocrStatus =
              'OCR otomatis aktif di perangkat Android/iOS. Ketik atau koreksi nopol di bawah.';
        });
        return;
      }

      if (ocr.plate != null) {
        plate.text = ocr.plate!;
        setState(() {
          scanningOcr = false;
          readable = true;
          ocrSuccess = true;
          ocrStatus =
              'Plat terbaca otomatis: ${ocr.plate!}. Cocokkan dengan fisik kendaraan lalu terima.';
        });
        changedPlate(ocr.plate!);
      } else {
        setState(() {
          scanningOcr = false;
          readable = true;
          ocrSuccess = false;
          ocrStatus = ocr.rawText.isEmpty
              ? 'Plat tidak terbaca jelas. Foto ulang lebih dekat atau ketik manual.'
              : 'Format plat belum dikenali (teks: "${ocr.rawText.replaceAll('\n', ' ')}"). Silakan ketik/koreksi manual.';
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
          'Gambar belum dapat dibuka. Izinkan akses kamera atau pilih foto dari galeri.',
          error: true,
        );
      }
    }
  }

  Future<void> save() async {
    if (busy ||
        (registeredType ?? vehicleType) == null ||
        resolvedPlate != normalizedPlate ||
        lookingUp ||
        (!manual && (photo == null || !readable)) ||
        !verified) {
      return;
    }
    setState(() => busy = true);
    try {
      final r = await widget.args.service.post('/api/officer/entry', {
        'plate': plate.text,
        'vehicle_type': registeredType ?? vehicleType,
        'verified': verified,
        'image_readable': manual ? false : readable,
        'image_source': manual ? 'manual' : source,
      }, idempotent: true);
      if (!mounted) return;
      final autoLinked = r['auto_linked'] == true;
      setState(() {
        photo = null;
        manual = true;
        readable = false;
        verified = false;
        ocrStatus = null;
        ocrSuccess = false;
        plate.clear();
        registeredType = null;
        resolvedPlate = null;
        blockedByOverdue = false;
        overdueAmount = 0;
        lookupEpoch++;
      });
      showMessage(
        context,
        autoLinked
            ? 'Kendaraan diterima · Auto-Tiket ${r['session']['plate']} langsung muncul di HP pemilik.'
            : 'Kendaraan diterima. Tiket ${r['session']['plate']} sudah tercatat.',
      );
    } catch (e) {
      if (mounted) remoteError(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final s = widget.args.service;
    final primary = Theme.of(context).colorScheme.primary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageHeading(
          'Kendaraan masuk',
          'Foto plat nomor untuk baca otomatis (on-device, tanpa API AI) atau ketik nopol. Tiket otomatis muncul di akun pemilik.',
        ),
        CapacityCard(s),
        const SizedBox(height: 24),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: SurfaceCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    FilledButton.icon(
                      key: const Key('entry-ocr-camera'),
                      onPressed: busy || scanningOcr
                          ? null
                          : () => pickAndReadPlate(ImageSource.camera),
                      icon: scanningOcr
                          ? const ActionProgress()
                          : const Icon(Icons.camera_alt_rounded),
                      label: Text(
                        scanningOcr
                            ? 'Membaca plat…'
                            : 'Foto Plat Nomor (Baca Otomatis)',
                      ),
                    ),
                    OutlinedButton.icon(
                      key: const Key('entry-ocr-gallery'),
                      onPressed: busy || scanningOcr
                          ? null
                          : () => pickAndReadPlate(ImageSource.gallery),
                      icon: const Icon(Icons.photo_library_outlined),
                      label: const Text('Pilih Foto Galeri'),
                    ),
                  ],
                ),
                if (photo != null) ...[
                  const SizedBox(height: 14),
                  Stack(
                    children: [
                      Container(
                        height: 190,
                        width: double.infinity,
                        clipBehavior: Clip.antiAlias,
                        decoration: BoxDecoration(
                          color: primary.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: ocrSuccess
                                ? primary
                                : Theme.of(context).dividerColor,
                          ),
                        ),
                        child: Image.memory(
                          photo!,
                          fit: BoxFit.contain,
                          errorBuilder: (_, _, _) => const Center(
                            child: Text('Gambar tidak dapat dibaca. Pilih ulang.'),
                          ),
                        ),
                      ),
                      Positioned(
                        top: 8,
                        right: 8,
                        child: IconButton.filledTonal(
                          tooltip: 'Hapus foto',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: busy
                              ? null
                              : () => setState(() {
                                  photo = null;
                                  manual = true;
                                  readable = false;
                                  ocrStatus = null;
                                  ocrSuccess = false;
                                }),
                        ),
                      ),
                    ],
                  ),
                ],
                if (ocrStatus != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: ocrSuccess
                          ? primary.withValues(alpha: 0.1)
                          : Theme.of(context)
                              .colorScheme
                              .surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          ocrSuccess
                              ? Icons.check_circle_rounded
                              : Icons.info_outline_rounded,
                          size: 18,
                          color: ocrSuccess ? primary : AppColors.muted,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            ocrStatus!,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: ocrSuccess
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: ocrSuccess ? primary : AppColors.muted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                TextField(
                  key: const Key('entry-plate'),
                  controller: plate,
                  enabled: !busy,
                  textCapitalization: TextCapitalization.characters,
                  onChanged: changedPlate,
                  decoration: const InputDecoration(
                    labelText: 'Nomor polisi',
                    hintText: 'AB 1234 XY',
                    helperText:
                        'Terisi otomatis dari foto plat nomor, atau ketik/koreksi manual.',
                    helperMaxLines: 3,
                  ),
                ),
                const SizedBox(height: 12),
                if (lookingUp) const LinearProgressIndicator(),
                if (lookupError != null)
                  TextButton.icon(
                    onPressed: () => changedPlate(plate.text),
                    icon: const Icon(Icons.refresh),
                    label: Text(lookupError!),
                  ),
                if (blockedByOverdue) ...[
                  Container(
                    key: const Key('entry-overdue-block'),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.danger.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppColors.danger),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.block_rounded,
                          color: AppColors.danger,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'AKSES MASUK DIBLOKIR (Auto-Block > 1×24 jam): Pemilik nopol ini memiliki tunggakan Bayar Nanti sebesar ${money(overdueAmount)}. Minta pengendara melunasi di aplikasi QPark (otomatis terpotong saat Top Up Dompet).',
                            style: const TextStyle(
                              color: AppColors.danger,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                if (registeredType != null) ...[
                  Text(
                    'Kategori tersimpan: ${registeredType == 'MOTOR' ? 'Motor' : 'Mobil'}',
                    key: const Key('entry-known-category'),
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: primary,
                    ),
                  ),
                  const Text(
                    'Auto-Tiket aktif · tiket langsung muncul di HP pemilik.',
                    style: TextStyle(color: AppColors.muted, fontSize: 12),
                  ),
                ]
                else if (resolvedPlate == normalizedPlate &&
                    normalizedPlate.isNotEmpty)
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      for (final kind in ['MOBIL', 'MOTOR'])
                        ChoiceChip(
                          key: ValueKey('entry-type-$kind'),
                          label: Text(
                            kind == 'MOBIL' ? 'Masuk Mobil' : 'Masuk Motor',
                          ),
                          selected: vehicleType == kind,
                          onSelected: busy
                              ? null
                              : (_) => setState(() => vehicleType = kind),
                        ),
                    ],
                  ),
                const SizedBox(height: 12),
                CheckboxListTile(
                  key: const Key('entry-verify'),
                  contentPadding: EdgeInsets.zero,
                  value: verified,
                  onChanged: (!manual && photo == null) || busy
                      ? null
                      : (v) => setState(() => verified = v!),
                  title: const Text(
                    'Saya telah mencocokkan nopol dan memastikan kendaraan benar-benar ada',
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  key: const Key('entry-save'),
                  onPressed:
                      busy ||
                          scanningOcr ||
                          blockedByOverdue ||
                          !s.online ||
                          (registeredType ?? vehicleType) == null ||
                          lookingUp ||
                          resolvedPlate != normalizedPlate ||
                          (!manual && (photo == null || !readable)) ||
                          !verified ||
                          plate.text.trim().isEmpty ||
                          s.capacity?['categories']?[registeredType ??
                                  vehicleType]?['full'] ==
                              true
                      ? null
                      : save,
                  icon: Icon(
                    blockedByOverdue
                        ? Icons.block_rounded
                        : Icons.add_circle_outline,
                  ),
                  label: Text(
                    busy
                        ? 'Menyimpan…'
                        : blockedByOverdue
                        ? 'Diblokir · tunggakan Bayar Nanti'
                        : s.capacity?['categories']?[registeredType ??
                                  vehicleType]?['full'] ==
                              true
                        ? 'Penuh · kendaraan ditolak'
                        : 'Verifikasi & terima kendaraan',
                  ),
                ),
                if (photo != null) ...[
                  const SizedBox(height: 10),
                  const Text(
                    'Foto diproses lokal di perangkat (offline) dan tidak diunggah atau disimpan permanen.',
                    style: TextStyle(color: AppColors.muted, fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
