import 'package:flutter/material.dart';

/// Dialog for the local PIN step used by the Passkey flow.
Future<String> requestSecurityPin(
  BuildContext context, {
  bool confirm = false,
}) async {
  final controller = TextEditingController();
  final confirmation = TextEditingController();
  String? error;

  final result = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        title: Text(confirm ? 'إنشاء رمز PIN' : 'أدخل رمز PIN'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: controller,
              autofocus: true,
              keyboardType: TextInputType.number,
              obscureText: true,
              maxLength: 6,
              decoration: const InputDecoration(
                labelText: 'PIN من 6 أرقام',
                counterText: '',
              ),
            ),
            if (confirm)
              TextField(
                controller: confirmation,
                keyboardType: TextInputType.number,
                obscureText: true,
                maxLength: 6,
                decoration: const InputDecoration(
                  labelText: 'تأكيد PIN',
                  counterText: '',
                ),
              ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  error!,
                  style: const TextStyle(color: Colors.red),
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () {
              final pin = controller.text;
              if (!RegExp(r'^\d{6}$').hasMatch(pin)) {
                setDialogState(() => error = 'أدخل 6 أرقام بالضبط.');
                return;
              }
              if (confirm && confirmation.text != pin) {
                setDialogState(() => error = 'رمزا PIN غير متطابقين.');
                return;
              }
              Navigator.of(dialogContext).pop(pin);
            },
            child: Text(confirm ? 'إنشاء' : 'متابعة'),
          ),
        ],
      ),
    ),
  );

  controller.dispose();
  confirmation.dispose();
  return result ?? '';
}

/// Convert authentication exceptions to a readable message.
String passkeyErrorText(Object error, String fallback) {
  final message = error.toString().trim();
  if (message.isEmpty || message == 'Exception') return fallback;
  return message;
}

class PasskeyOrb extends StatelessWidget {
  const PasskeyOrb({super.key, this.busy = false, this.size = 110});

  final bool busy;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: const Color(0xFFFDE8EA),
          border: Border.all(color: const Color(0xFFD9141E).withValues(alpha: .18), width: 2),
        ),
        child: Center(
          child: busy
              ? const CircularProgressIndicator(color: Color(0xFFD9141E))
              : Icon(
                  Icons.fingerprint_rounded,
                  size: size * .62,
                  color: const Color(0xFFD9141E),
                ),
        ),
      );
}

class PasskeyErrorBox extends StatelessWidget {
  const PasskeyErrorBox(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFFFEEEE),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFE8B4B4)),
        ),
        child: Text(
          message,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: Color(0xFFB00020),
            fontSize: 12,
          ),
        ),
      );
}
