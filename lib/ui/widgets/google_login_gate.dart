import 'package:flutter/material.dart';
import '../../logic/remote_service.dart';
import '../common.dart';

/// Prompts a 1-tap Google login dialog when the user is in guest mode
/// (can only view slots/promos until signed in). Returns true if signed in.
Future<bool> ensureGoogleSignedIn(
  BuildContext context,
  RemoteService service, {
  String title = 'Masuk dengan Google',
  String description =
      'Login Google 1× untuk membuka Dompet QPark, Bayar Nanti Rp25.000, Klaim Nopol (maks. 2 Mobil & 2 Motor), Auto-Tiket, Scan QR, dan Book EV.',
}) async {
  if (!service.isGuestMode) return true;
  final ok = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      var signingIn = false;
      String? authError;
      return StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(description),
              if (authError != null) ...[
                const SizedBox(height: 10),
                Text(
                  authError!,
                  style: const TextStyle(
                    color: AppColors.danger,
                    fontSize: 12,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: signingIn
                  ? null
                  : () => Navigator.pop(dialogContext, false),
              child: const Text('Nanti saja'),
            ),
            FilledButton.icon(
              key: const Key('vehicle-google-login'),
              onPressed: signingIn
                  ? null
                  : () async {
                      setDialog(() {
                        signingIn = true;
                        authError = null;
                      });
                      try {
                        await service.loginCustomerGoogle();
                        if (dialogContext.mounted) {
                          Navigator.pop(dialogContext, true);
                        }
                      } catch (e) {
                        if (dialogContext.mounted) {
                          setDialog(() {
                            authError = e.toString();
                            signingIn = false;
                          });
                        }
                      }
                    },
              icon: signingIn
                  ? const ActionProgress()
                  : const Icon(Icons.login_rounded),
              label: Text(signingIn ? 'Menghubungkan…' : 'Masuk dengan Google'),
            ),
          ],
        ),
      );
    },
  );
  return ok == true && !service.isGuestMode;
}

/// Full-card lock state shown on tabs (Dompet, Aktivitas) before Google login.
class GoogleLoginGateCard extends StatefulWidget {
  const GoogleLoginGateCard({
    super.key,
    required this.service,
    required this.icon,
    required this.title,
    required this.description,
  });

  final RemoteService service;
  final IconData icon;
  final String title;
  final String description;

  @override
  State<GoogleLoginGateCard> createState() => _GoogleLoginGateCardState();
}

class _GoogleLoginGateCardState extends State<GoogleLoginGateCard> {
  bool busy = false;

  Future<void> _signIn() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await widget.service.loginCustomerGoogle();
    } catch (e) {
      if (mounted) {
        showMessage(context, e.toString(), error: true);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SurfaceCard(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: primary.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(widget.icon, color: primary, size: 38),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                widget.title,
                textAlign: TextAlign.center,
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              Text(
                widget.description,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.muted, fontSize: 13),
              ),
              const SizedBox(height: 18),
              FilledButton.icon(
                key: const Key('gate-google-login'),
                onPressed: busy ? null : _signIn,
                icon: busy
                    ? const ActionProgress()
                    : const Icon(Icons.login_rounded),
                label: Text(
                  busy ? 'Menghubungkan Google…' : 'Masuk dengan Google',
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                'Tanpa login, Anda tetap dapat memantau ketersediaan slot parkir & EV di Beranda.',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.muted, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
