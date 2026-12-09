import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../logic/remote_service.dart';
import '../common.dart';

/// 2-step Indonesian phone + 6-digit OTP verification dialog (WhatsApp/SMS simulation)
/// so Bayar Nanti cannot be activated with an unverified phone number.
Future<bool> showPhoneOtpVerificationDialog(
  BuildContext context,
  RemoteService service, {
  String? initialPhone,
}) async {
  final phoneCtrl = TextEditingController(text: initialPhone ?? '');
  final otpCtrl = TextEditingController();
  String? phoneErr;
  String? otpErr;
  String? sentOtp;
  var saving = false;

  String normalizePhoneLocal(String raw) {
    var digits = raw.trim().replaceAll(RegExp(r'[^0-9+]'), '');
    if (digits.startsWith('+62')) {
      digits = '0${digits.substring(3)}';
    } else if (digits.startsWith('62') && digits.length >= 11) {
      digits = '0${digits.substring(2)}';
    }
    return digits;
  }

  final result = await showDialog<bool>(
    context: context,
    builder: (dCtx) => StatefulBuilder(
      builder: (ctx, setD) => AlertDialog(
        scrollable: true,
        title: const Text('Verifikasi Nomor HP + OTP'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Untuk keamanan Bayar Nanti (maks. 1 tagihan, batas 1×24 jam), verifikasi nomor HP aktif Anda dengan kode OTP 6 digit.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('paylater-phone-input'),
              controller: phoneCtrl,
              enabled: !saving && sentOtp == null,
              keyboardType: TextInputType.phone,
              decoration: InputDecoration(
                labelText: 'Nomor HP Indonesia aktif',
                hintText: '081234567890',
                prefixIcon: const Icon(Icons.phone_android_rounded),
                errorText: phoneErr,
              ),
            ),
            if (sentOtp != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.successBackground,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Simulasi Notifikasi WhatsApp OTP',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 12,
                        color: AppColors.primary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Kode OTP QPark Anda: $sentOtp (berlaku 5 menit)',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('paylater-otp-input'),
                controller: otpCtrl,
                enabled: !saving,
                keyboardType: TextInputType.number,
                maxLength: 6,
                decoration: InputDecoration(
                  labelText: 'Masukkan 6 digit kode OTP',
                  hintText: sentOtp,
                  prefixIcon: const Icon(Icons.lock_outline_rounded),
                  errorText: otpErr,
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: saving ? null : () => Navigator.pop(dCtx, false),
            child: const Text('Batal'),
          ),
          if (sentOtp == null)
            FilledButton.icon(
              key: const Key('paylater-send-otp'),
              onPressed: saving
                  ? null
                  : () {
                      final norm = normalizePhoneLocal(phoneCtrl.text);
                      if (!RegExp(r'^08[0-9]{7,12}$').hasMatch(norm)) {
                        setD(() {
                          phoneErr =
                              'Gunakan nomor Indonesia aktif (08xxxxxxxxxx).';
                        });
                        return;
                      }
                      final code = (100000 + math.Random().nextInt(900000))
                          .toString();
                      setD(() {
                        phoneCtrl.text = norm;
                        phoneErr = null;
                        sentOtp = code;
                        otpErr = null;
                      });
                    },
              icon: const Icon(Icons.sms_outlined, size: 18),
              label: const Text('Kirim OTP (Simulasi)'),
            )
          else
            FilledButton.icon(
              key: const Key('paylater-verify-otp'),
              onPressed: saving
                  ? null
                  : () async {
                      if (otpCtrl.text.trim() != sentOtp) {
                        setD(() => otpErr = 'Kode OTP belum sesuai.');
                        return;
                      }
                      setD(() {
                        saving = true;
                        otpErr = null;
                      });
                      try {
                        await service.saveCustomerPhone(phoneCtrl.text);
                        if (dCtx.mounted) Navigator.pop(dCtx, true);
                      } catch (e) {
                        if (dCtx.mounted) {
                          setD(() {
                            otpErr = e.toString();
                            saving = false;
                          });
                        }
                      }
                    },
              icon: saving
                  ? const ActionProgress()
                  : const Icon(Icons.verified_outlined, size: 18),
              label: Text(saving ? 'Menyimpan…' : 'Verifikasi & Simpan'),
            ),
        ],
      ),
    ),
  );
  phoneCtrl.dispose();
  otpCtrl.dispose();
  return result == true;
}
