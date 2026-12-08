import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../data/remote_repository.dart';
import '../../config.dart';
import '../common.dart';
import '../remote_common.dart';
import '../widgets/receipt_button.dart';
import '../widgets/payment_confirmation.dart';

class PaymentPage extends StatefulWidget {
  const PaymentPage({super.key, required this.args, this.active = true});
  final bool active;
  final RemoteArgs args;
  @override
  State<PaymentPage> createState() => _PaymentPageState();
}

class _PaymentPageState extends State<PaymentPage> {
  bool ready = false, busy = false;
  String? sessionId, invoiceId, confirmedSessionId;
  Timer? ticker;
  @override
  void initState() {
    super.initState();
    ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.active && widget.args.service.foreground) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    ticker?.cancel();
    super.dispose();
  }

  Future<void> quickPayWallet(Json ticket) async {
    if (busy) return;
    final service = widget.args.service;
    setState(() => busy = true);
    try {
      final invResp = await service.post('/api/invoice', {
        'session_id': ticket['id'],
      });
      final inv = invResp['invoice'] as Json?;
      if (inv == null || !mounted) return;
      final amount = (inv['amount'] as num? ?? 0).toInt();
      if (service.walletBalance < amount) {
        setState(() => invoiceId = inv['id'] as String?);
        showMessage(
          context,
          'Saldo Dompet QPark (${money(service.walletBalance)}) kurang untuk tagihan ${money(amount)}. Silakan Top Up di tab Dompet atau pilih Bayar Nanti.',
          error: true,
        );
        return;
      }
      final r = await service.payWithWallet(invoiceId: inv['id'] as String);
      if (!mounted) return;
      if (r['outcome'] == 'SUCCESS') {
        setState(() => confirmedSessionId = ticket['id'] as String?);
        showMessage(
          context,
          'Lunas pakai Dompet QPark (${money(amount)})! Anda bisa langsung keluar tanpa QR.',
        );
      }
    } catch (e) {
      if (mounted) remoteError(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> invoice() async {
    final ticket = widget.args.service.ticket;
    if (ticket == null || busy) return;
    setState(() => busy = true);
    try {
      final r = await widget.args.service.post('/api/invoice', {
        'session_id': ticket['id'],
      });
      if (mounted) {
        setState(() => invoiceId = (r['invoice'] as Json?)?['id'] as String?);
      }
    } catch (e) {
      if (mounted) remoteError(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> pay(Json invoice, String outcome) async {
    if (busy) return;
    final owner = widget.args.service.operationOwner;
    final payingSessionId = widget.args.service.ticket?['id'];
    setState(() => busy = true);
    try {
      final r = await widget.args.service.post('/api/payment', {
        'invoice_id': invoice['id'],
        'outcome': outcome,
      }, idempotent: true);
      if (!mounted ||
          owner != widget.args.service.operationOwner ||
          payingSessionId != widget.args.service.ticket?['id']) {
        return;
      }
      if (r['outcome'] == 'SUCCESS' && r['session']?['id'] == payingSessionId) {
        setState(() => confirmedSessionId = payingSessionId as String?);
      }
      showMessage(
        context,
        r['outcome'] == 'SUCCESS'
            ? 'Pembayaran simulasi berhasil. Waktu keluar 15 menit sudah dimulai.'
            : r['outcome'] == 'FAILED'
            ? 'Pembayaran simulasi gagal. Belum ada izin keluar.'
            : 'Pembayaran masih menunggu.',
        error: r['outcome'] == 'FAILED',
      );
    } catch (e) {
      if (mounted) remoteError(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget qr(String value) => Center(
    child: Container(
      color: Colors.white,
      padding: const EdgeInsets.all(12),
      child: QrImageView(
        data: value,
        size: (MediaQuery.sizeOf(context).width - 112).clamp(140.0, 210.0),
        gapless: true,
        backgroundColor: Colors.white,
        semanticsLabel: 'Kode QR QPark',
      ),
    ),
  );
  @override
  Widget build(BuildContext context) {
    final service = widget.args.service, s = service.ticket;
    if (sessionId != s?['id']) {
      sessionId = s?['id'] as String?;
      invoiceId = null;
      confirmedSessionId = null;
      ready = false;
    }
    if (s == null) {
      return Column(
        children: [
          const PageHeading(
            'Tiket & pembayaran',
            'Pilih nopol yang telah dicatat petugas.',
          ),
          const SurfaceCard(
            child: EmptyState(
              title: 'Belum ada tiket aktif',
              description:
                  'Simpan dan pilih nopol pada Beranda. Tiket muncul setelah kendaraan masuk diverifikasi.',
            ),
          ),
          FilledButton.icon(
            onPressed: () => widget.args.navigate(0),
            icon: const Icon(Icons.directions_car_outlined),
            label: const Text('Pilih kendaraan'),
          ),
        ],
      );
    }
    final invoices = (s['invoices'] as List).cast<Json>();
    final selected = invoices.where((i) => i['id'] == invoiceId);
    final current = selected.isEmpty ? null : selected.first;
    final window = s['window'] as Json?;
    final valid = s['window_status'] == 'VALID';
    final completed = s['state'] == 'COMPLETED';
    final pendingPenalty = invoices.any(
      (i) => i['kind'] == 'PENALTY' && i['state'] == 'PENDING',
    );
    final isPayLater = invoices.any(
      (i) => i['state'] == 'PAID' && i['payment_method'] == 'BAYAR_NANTI',
    );
    final paymentContent = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (completed)
          SurfaceCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const EmptyState(
                  title: 'Kendaraan sudah keluar',
                  description:
                      'Sesi selesai dan kapasitas slot parkir sudah dilepas (+1). Bukti transaksi PDF tersedia di bawah.',
                ),
                const SizedBox(height: 8),
                ReceiptButton(session: s),
              ],
            ),
          )
        else if (valid && window != null)
          SurfaceCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primary,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.verified_rounded,
                        color: Colors.white,
                        size: 28,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isPayLater
                                  ? 'PARKIR RESMI · BAYAR NANTI'
                                  : 'PARKIR RESMI · LUNAS',
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 0.6,
                              ),
                            ),
                            Text(
                              '${s['plate']} · ${s['location_name'] ?? 'QPark'}',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Siap keluar · Tanpa QR',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                Text(
                  isPayLater
                      ? 'Bayar Nanti aktif (lunasi dalam 1×24 jam di tab Dompet). Anda tidak perlu berhenti atau menunjukkan QR — plat nomor otomatis terdeteksi keluar.'
                      : 'Pembayaran lunas. Anda tidak perlu berhenti atau menunjukkan QR — plat nomor otomatis terdeteksi keluar oleh sistem tracking plat.',
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.successBackground,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Column(
                    children: [
                      Icon(
                        Icons.directions_car_filled_rounded,
                        size: 40,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        service.online
                            ? (s['state'] == 'EXIT_AUTHORIZED'
                                  ? 'Status: ${remaining(s['authorization']['expires_at'], service.serverNow)}'
                                  : 'Jendela keluar: ${remaining(window['deadline'], service.serverNow)}')
                            : 'Offline · Status keluar akan disinkronkan saat koneksi kembali.',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          color: Theme.of(context).colorScheme.primary,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Batas keluar: ${wib(window['deadline'])}',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                FilledButton.icon(
                  key: const Key('customer-simulate-exit'),
                  onPressed: busy || !service.online
                      ? null
                      : () async {
                          setState(() => busy = true);
                          try {
                            await service.simulateCustomerExit(
                              s['id'] as String,
                            );
                            if (context.mounted) {
                              showMessage(
                                context,
                                'Simulasi keluar berhasil! Slot parkir otomatis +1 dan struk PDF siap diunduh.',
                              );
                            }
                          } catch (e) {
                            if (context.mounted) remoteError(context, e);
                          } finally {
                            if (mounted) setState(() => busy = false);
                          }
                        },
                  icon: busy
                      ? const ActionProgress()
                      : const Icon(Icons.exit_to_app_rounded),
                  label: const Text('Simulasi Sudah Keluar (Slot +1)'),
                ),
                const SizedBox(height: 8),
                ReceiptButton(session: s),
              ],
            ),
          )
        else ...[
          SurfaceCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  pendingPenalty
                      ? 'Tambahan keterlambatan'
                      : 'Siap meninggalkan parkir?',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 12),
                Text(
                  pendingPenalty
                      ? 'Batas keluar terlewati. Tambahan ${money((s['hourly_rate'] as num? ?? 7000).toInt())} berlaku satu kali untuk jendela ini. Setelah dibayar, tersedia 15 menit baru.'
                      : 'Tarif ${money((s['hourly_rate'] as num? ?? 7000).toInt())} per jam penuh, minimum satu jam. Sisa menit tidak dibulatkan ke atas.',
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  key: const Key('payment-quick-ewallet'),
                  onPressed: busy || !service.online
                      ? null
                      : () => quickPayWallet(s),
                  icon: busy
                      ? const ActionProgress()
                      : const Icon(Icons.account_balance_wallet_rounded),
                  label: Text(
                    busy
                        ? 'Memproses…'
                        : 'Bayar Cepat · Dompet QPark (${money(service.walletBalance)})',
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  key: const Key('payment-pay-later'),
                  onPressed:
                      busy ||
                          !service.online ||
                          service.postpaidUnpaidCount >= 1
                      ? null
                      : () async {
                          // Require active phone number before activating Bayar Nanti
                          if (service.customerIdentity != null &&
                              (service.customerPhone == null ||
                                  service.customerPhone!.isEmpty)) {
                            final phoneCtrl = TextEditingController();
                            String? phoneErr;
                            var savingPhone = false;
                            final saved = await showDialog<bool>(
                              context: context,
                              builder: (dCtx) => StatefulBuilder(
                                builder: (ctx, setD) => AlertDialog(
                                  title: const Text(
                                    'Verifikasi Nomor HP Aktif',
                                  ),
                                  content: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Text(
                                        'Untuk keamanan Bayar Nanti (maks. 1 tagihan, batas 1×24 jam), simpan nomor HP aktif Anda 1× terlebih dahulu.',
                                      ),
                                      const SizedBox(height: 12),
                                      TextField(
                                        key: const Key('paylater-phone-input'),
                                        controller: phoneCtrl,
                                        keyboardType: TextInputType.phone,
                                        decoration: InputDecoration(
                                          labelText: 'Nomor HP aktif',
                                          hintText: '081234567890',
                                          errorText: phoneErr,
                                        ),
                                      ),
                                    ],
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: savingPhone
                                          ? null
                                          : () => Navigator.pop(dCtx, false),
                                      child: const Text('Batal'),
                                    ),
                                    FilledButton(
                                      onPressed: savingPhone
                                          ? null
                                          : () async {
                                              setD(() {
                                                savingPhone = true;
                                                phoneErr = null;
                                              });
                                              try {
                                                await service.saveCustomerPhone(
                                                  phoneCtrl.text,
                                                );
                                                if (dCtx.mounted) {
                                                  Navigator.pop(dCtx, true);
                                                }
                                              } catch (e) {
                                                if (dCtx.mounted) {
                                                  setD(() {
                                                    phoneErr = e.toString();
                                                    savingPhone = false;
                                                  });
                                                }
                                              }
                                            },
                                      child: Text(
                                        savingPhone ? 'Menyimpan…' : 'Simpan',
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                            phoneCtrl.dispose();
                            if (saved != true || !context.mounted) return;
                          }
                          if (!await confirm(
                            context,
                            title: 'Keluar dulu, bayar nanti di aplikasi?',
                            body:
                                'Anda langsung mendapat izin keluar agar tidak menghambat antrean gerbang. Maks. 1 tagihan berjalan (limit ${money(service.postpaidLimit)}), wajib lunas dalam 1×24 jam (auto-debit saat Top Up, auto-block jika terlambat).',
                            action: 'Aktifkan Bayar Nanti',
                          )) {
                            return;
                          }
                          if (!context.mounted) return;
                          setState(() => busy = true);
                          try {
                            await service.payLater(s['id'] as String);
                            if (context.mounted) {
                              setState(
                                () => confirmedSessionId = s['id'] as String?,
                              );
                              showMessage(
                                context,
                                'Bayar Nanti aktif! Lunasi dalam 1×24 jam di tab Dompet (atau otomatis terpotong saat Top Up).',
                              );
                            }
                          } catch (e) {
                            if (context.mounted) remoteError(context, e);
                          } finally {
                            if (mounted) setState(() => busy = false);
                          }
                        },
                  icon: const Icon(Icons.schedule_send_rounded),
                  label: Text(
                    service.postpaidUnpaidCount >= 1
                        ? 'Bayar Nanti terkunci (lunasi 1 tagihan aktif dulu)'
                        : 'Keluar Dulu · Bayar Nanti (Maks. 1 tagihan · 24 jam)',
                  ),
                ),
                const SizedBox(height: 14),
                const Divider(),
                const SizedBox(height: 6),
                Text(
                  'Atau bayar lewat QRIS simulasi',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: AppColors.muted,
                  ),
                ),
                CheckboxListTile(
                  key: const Key('payment-ready'),
                  contentPadding: EdgeInsets.zero,
                  value: ready,
                  onChanged: busy ? null : (v) => setState(() => ready = v!),
                  title: const Text(
                    'Saya memastikan kendaraan siap keluar dalam 15 menit setelah pembayaran berhasil',
                  ),
                ),
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  key: const Key('invoice-open'),
                  onPressed: ready && !busy && service.online ? invoice : null,
                  icon: busy
                      ? const ActionProgress()
                      : const Icon(Icons.qr_code_rounded),
                  label: Text(
                    busy ? 'Memproses…' : 'Buka tagihan & QR pembayaran',
                  ),
                ),
                if (current != null && ready) ...[
                  const SizedBox(height: 24),
                  const Divider(),
                  const SizedBox(height: 12),
                  Text(
                    current['kind'] == 'PENALTY'
                        ? 'Tambahan keterlambatan'
                        : 'Tagihan dasar',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  Text(
                    money(current['amount'] as int),
                    style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: AppColors.primary,
                    ),
                  ),
                  if (current['kind'] == 'BASE')
                    Text(
                      '${current['hours']} jam × ${money((s['hourly_rate'] as num? ?? 7000).toInt())} · snapshot ${durationText(Duration(seconds: (current['duration'] as num).toInt()))}',
                    ),
                  Text(
                    current['expires_at'] == null
                        ? 'Nominal tambahan tidak kedaluwarsa.'
                        : 'Berlaku sebelum: ${wib(current['expires_at'])}',
                  ),
                  const SizedBox(height: 12),
                  const StatusPill('QRIS simulasi · bukan QR merchant'),
                  const SizedBox(height: 12),
                  if (current['state'] == 'PENDING' &&
                      (current['expires_at'] == null ||
                          service.serverNow <
                              (current['expires_at'] as num))) ...[
                    qr('QPP.SIMULASI.${current['id']}'),
                    const SizedBox(height: 16),
                    const Text(
                      'Kontrol simulator untuk demonstrasi. Pilih hasil pembayaran:',
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        FilledButton.icon(
                          key: const Key('payment-ewallet'),
                          onPressed: busy || !service.online
                              ? null
                              : () async {
                                  if (service.walletBalance <
                                      (current['amount'] as num).toInt()) {
                                    showMessage(
                                      context,
                                      'Saldo Dompet QPark (${money(service.walletBalance)}) kurang. Top up di tab Dompet.',
                                      error: true,
                                    );
                                    return;
                                  }
                                  setState(() => busy = true);
                                  try {
                                    final r = await service.payWithWallet(
                                      invoiceId: current['id'] as String,
                                    );
                                    if (!context.mounted) return;
                                    if (r['outcome'] == 'SUCCESS') {
                                      setState(
                                        () => confirmedSessionId =
                                            s['id'] as String?,
                                      );
                                      showMessage(
                                        context,
                                        'Berhasil dibayar pakai Dompet QPark. Waktu keluar 15 menit dimulai.',
                                      );
                                    }
                                  } catch (e) {
                                    if (context.mounted) {
                                      remoteError(context, e);
                                    }
                                  } finally {
                                    if (mounted) setState(() => busy = false);
                                  }
                                },
                          icon: const Icon(
                            Icons.account_balance_wallet_outlined,
                          ),
                          label: Text(
                            'Bayar pakai Dompet (${money(service.walletBalance)})',
                          ),
                        ),
                        FilledButton.tonal(
                          key: const Key('payment-success'),
                          onPressed:
                              busy || !service.online || !AppConfig.simulation
                              ? null
                              : () => pay(current, 'SUCCESS'),
                          child: const Text('Simulasi berhasil'),
                        ),
                        ExpansionTile(
                          key: const PageStorageKey('payment-scenarios'),
                          tilePadding: EdgeInsets.zero,
                          title: const Text('Skenario demo lainnya'),
                          children: [
                            Wrap(
                              spacing: 12,
                              runSpacing: 12,
                              children: [
                                OutlinedButton(
                                  onPressed:
                                      busy ||
                                          !service.online ||
                                          !AppConfig.simulation
                                      ? null
                                      : () => pay(current, 'FAILED'),
                                  child: const Text('Gagal'),
                                ),
                                OutlinedButton(
                                  onPressed:
                                      busy ||
                                          !service.online ||
                                          !AppConfig.simulation
                                      ? null
                                      : () => pay(current, 'PENDING'),
                                  child: const Text('Menunggu'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ],
                    ),
                  ] else
                    const Text(
                      'Tagihan tidak lagi berlaku. Buka tagihan baru atau periksa status terbaru.',
                      style: TextStyle(color: AppColors.danger),
                    ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          SurfaceCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Atau validasi di kasir tenant (Mall & Restoran)',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Tunjukkan QR tiket ini ke kasir restoran/tenant mall saat membayar transaksi untuk bayar parkir sekaligus atau klaim promo Gratis Parkir.',
                  style: TextStyle(color: AppColors.muted, fontSize: 13),
                ),
                const SizedBox(height: 14),
                qr('QPK.${s['id']}'),
                const SizedBox(height: 10),
                Text(
                  'QPK.${s['id']}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: AppColors.muted,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                TextButton.icon(
                  key: const Key('copy-cashier-qr'),
                  onPressed: () async {
                    await Clipboard.setData(
                      ClipboardData(text: 'QPK.${s['id']}'),
                    );
                    if (context.mounted) {
                      showMessage(
                        context,
                        'Kode QR kasir disalin untuk bantuan demo.',
                      );
                    }
                  },
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  label: const Text('Salin Kode QR Kasir'),
                ),
              ],
            ),
          ),
        ],
      ],
    );
    final summary = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SurfaceCard(child: SessionSummary(s)),
        ReceiptButton(session: s),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageHeading(
          'Tiket & pembayaran',
          'Pembayaran digital simulasi · tidak memindahkan uang sungguhan.',
        ),
        if (confirmedSessionId == s['id'] &&
            valid &&
            !completed &&
            service.online)
          PaymentConfirmation(key: ValueKey('payment-confirmed-${s['id']}')),
        LayoutBuilder(
          builder: (context, bounds) {
            if (bounds.maxWidth >= 850) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 4, child: summary),
                  const SizedBox(width: 24),
                  Expanded(flex: 6, child: paymentContent),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [summary, const SizedBox(height: 24), paymentContent],
            );
          },
        ),
      ],
    );
  }
}
