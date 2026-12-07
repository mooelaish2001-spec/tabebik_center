import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

// ═══════════════ طبيبك — المصادقة المشتركة (TabibakAuth) ═══════════════
// بريد إلكتروني (أو Google) + رمز PIN من 6 أرقام. لا OTP ولا SMS.
//
// • الهوية = حساب Firebase Auth بمزوّد بريد/كلمة مرور، وكلمة المرور هي رمز PIN نفسه.
// • مع Google: يتحقق Google من ملكية البريد، ثم يُربط به رمز PIN (linkWithCredential)
//   فيستطيع المستخدم لاحقاً الدخول بالبريد + PIN مباشرة.
// • الملف لا يعرف شيئاً عن المراكز أو الأطباء: عضوية المركز/الطبيب تُفحص في التطبيق بعد نجاح الدخول.
//
// واجهة الاستخدام (كما في تطبيق المركز):
//   TabibakAuth.signUp(email, pin, google: bool)  → TabibakAuthResult
//   TabibakAuth.signIn(email, pin)                → TabibakAuthResult
//   TabibakAuth.pickGoogle()                      → TabibakAuthResult (فيه email)
//   TabibakAuth.clearGoogleSelection()
//   TabibakAuth.signOut()
//
// مهم: ما دام تطبيق الطبيب ومركز والمرضى على مشروع Firebase واحد، يجب أن تكون دالة
// [_password] متطابقة في كل التطبيقات، وإلا فلن يدخل الحساب نفسه من تطبيق آخر.
// أبقِ نسخة واحدة من هذا الملف في الثلاثة (أو انقله إلى حزمة مشتركة).

class TabibakAuthResult {
  const TabibakAuthResult.success({this.email})
      : ok = true,
        error = null;
  const TabibakAuthResult.failure(this.error)
      : ok = false,
        email = null;

  final bool ok;
  final String? error; // رسالة عربية جاهزة للعرض
  final String? email; // بريد Google الموثّق (في pickGoogle فقط)
}

class TabibakAuth {
  TabibakAuth._();

  static FirebaseAuth get _auth => FirebaseAuth.instance;

  /// كلمة مرور Firebase المشتقة من PIN. Firebase يشترط 6 أحرف كحد أدنى وPIN يحقق ذلك بالضبط.
  static String _password(String pin) => pin;

  // احتفظ بكائن UserCredential كاملاً مثل تطبيق الطبيب العامل؛
  // الاعتماد على currentUser وحده أو تخزين AuthCredential فقط قد يفقد مرجع المستخدم.
  static UserCredential? _googleCredential;

  static String? _normEmail(String? raw) {
    final s = raw?.trim().toLowerCase();
    return s == null || s.isEmpty ? null : s;
  }

  // ───────────────────────── Google ─────────────────────────

  /// يفتح نافذة اختيار حساب Google ويرجع البريد الموثّق.
  /// تبقى الجلسة مفتوحة مؤقتاً إلى أن يكتمل [signUp] أو [signIn] أو يُستدعى [clearGoogleSelection].
  static Future<TabibakAuthResult> pickGoogle() async {
    try {
      await _auth.setLanguageCode('ar');
      final result = await _auth.signInWithProvider(GoogleAuthProvider());
      final email = _normEmail(result.user?.email);
      if (email == null) {
        await _auth.signOut();
        return const TabibakAuthResult.failure('تعذّر قراءة البريد من حساب Google.');
      }
      // احتفظ بـ UserCredential نفسه، كما يفعل تطبيق الطبيب.
      _googleCredential = result;
      return TabibakAuthResult.success(email: email);
    } on FirebaseAuthException catch (e) {
      return TabibakAuthResult.failure(_msg(e, google: true));
    } catch (_) {
      return const TabibakAuthResult.failure('تعذّر اختيار حساب Google. حاول مجدداً.');
    }
  }

  /// إلغاء اختيار Google المعلّق.
  static Future<void> clearGoogleSelection() async {
    if (_googleCredential == null) return;
    _googleCredential = null;
    try {
      await _auth.signOut();
    } catch (_) {}
  }

  // ───────────────────────── حساب جديد ─────────────────────────

  static Future<TabibakAuthResult> signUp(String email, String pin, {bool google = false}) async {
    final e = _normEmail(email);
    if (e == null) return const TabibakAuthResult.failure('أدخل بريداً إلكترونياً صحيحاً.');
    try {
      if (google) {
        // نفس أسلوب تطبيق الطبيب: استخدم User المحفوظ داخل UserCredential أولاً،
        // ثم currentUser كخيار احتياطي. لا نعيد تسجيل Google اعتماداً على credential خام.
        final user = _googleCredential?.user ?? _auth.currentUser;
        if (user == null) {
          return const TabibakAuthResult.failure(
            'أعد اختيار حساب Google ثم حاول مجدداً.',
          );
        }

        final googleEmail = _normEmail(user.email);
        if (googleEmail == null || googleEmail != e) {
          await clearGoogleSelection();
          return const TabibakAuthResult.failure(
            'حساب Google المختار لا يطابق البريد الإلكتروني.',
          );
        }

        final hasPassword = user.providerData.any((p) => p.providerId == 'password');
        if (hasPassword) {
          _googleCredential = null;
          try { await _auth.signOut(); } catch (_) {}
          return const TabibakAuthResult.failure(
            'هذا البريد مسجّل مسبقاً. اختر «لدي حساب» وسجّل الدخول بالبريد ورمز PIN.',
          );
        }

        try {
          await user.linkWithCredential(
            EmailAuthProvider.credential(email: googleEmail, password: _password(pin)),
          );
          _googleCredential = null;
          return const TabibakAuthResult.success();
        } on FirebaseAuthException catch (x) {
          return TabibakAuthResult.failure(_msg(x));
        } catch (_) {
          return const TabibakAuthResult.failure(
            'تعذّر ربط رمز PIN بحساب Google. حاول مجدداً.',
          );
        }
      }
      await clearGoogleSelection();
          return const TabibakAuthResult.failure(
            'تعذّر استعادة حساب Google المختار. اضغط «تغيير» واختر الحساب مرة أخرى.',
          );
        }

        try {
          final hasPassword = u.providerData.any((p) => p.providerId == 'password');
          if (hasPassword) {
            // الحساب مسجّل مسبقاً؛ لا نسمح بتجاوز PIN عبر مسار إنشاء حساب جديد.
            _googlePending = false;
            _googleIsNew = false;
            _googleCredential = null;
            await _auth.signOut();
            return const TabibakAuthResult.failure(
              'هذا البريد مسجّل مسبقاً. اختر «لدي حساب» وسجّل الدخول بالبريد ورمز PIN.',
            );
          }
          await u.linkWithCredential(
            EmailAuthProvider.credential(email: e, password: _password(pin)),
          );
        } on FirebaseAuthException catch (x) {
          _googlePending = false;
          _googleIsNew = false;
          _googleCredential = null;
          await _auth.signOut();
          return TabibakAuthResult.failure(_msg(x));
        }
        _googlePending = false;
        _googleIsNew = false;
        _googleCredential = null;
        return const TabibakAuthResult.success();
      }
      await _dropPendingGoogle();
      await _auth.createUserWithEmailAndPassword(email: e, password: _password(pin));
      return const TabibakAuthResult.success();
    } on FirebaseAuthException catch (x) {
      return TabibakAuthResult.failure(_msg(x));
    } catch (_) {
      return const TabibakAuthResult.failure('تعذّر إنشاء الحساب. تحقق من الاتصال وحاول مجدداً.');
    }
  }

  // ───────────────────────── دخول ─────────────────────────

  static Future<TabibakAuthResult> signIn(String email, String pin) async {
    final e = _normEmail(email);
    if (e == null) return const TabibakAuthResult.failure('أدخل بريداً إلكترونياً صحيحاً.');
    try {
      // جلسة Google المؤقتة كانت لاختيار البريد فقط؛ الدخول الفعلي بالبريد + PIN.
      await _dropPendingGoogle();
      await _auth.signInWithEmailAndPassword(email: e, password: _password(pin));
      return const TabibakAuthResult.success();
    } on FirebaseAuthException catch (x) {
      return TabibakAuthResult.failure(_msg(x));
    } catch (_) {
      return const TabibakAuthResult.failure('تعذّر تسجيل الدخول. تحقق من الاتصال وحاول مجدداً.');
    }
  }

  static Future<void> signOut() async {
    _googleCredential = null;
    try {
      await _auth.signOut();
    } catch (_) {}
  }

  // ───────────────────────── رسائل الأخطاء ─────────────────────────

  static String _msg(FirebaseAuthException e, {bool google = false}) {
    switch (e.code) {
      case 'invalid-email':
        return 'البريد الإلكتروني غير صالح.';
      case 'user-not-found':
      case 'wrong-password':
      case 'invalid-credential':
      case 'invalid-login-credentials':
        return 'البريد أو رمز PIN غير صحيح.';
      case 'user-disabled':
        return 'تم إيقاف هذا الحساب. تواصل مع الدعم.';
      case 'too-many-requests':
        return 'محاولات كثيرة. انتظر قليلاً ثم حاول مجدداً.';
      case 'network-request-failed':
        return 'لا يوجد اتصال بالإنترنت.';
      case 'email-already-in-use':
      case 'provider-already-linked':
      case 'credential-already-in-use':
        return 'هذا البريد مسجّل مسبقاً. استخدم «تسجيل الدخول».';
      case 'weak-password':
        return 'رمز PIN ضعيف. اختر 6 أرقام غير متكررة.';
      case 'operation-not-allowed':
        return 'طريقة الدخول هذه غير مفعّلة في المشروع. تواصل مع الدعم.';
      case 'account-exists-with-different-credential':
        return 'هذا البريد مسجّل بطريقة دخول أخرى. سجّل الدخول بالبريد ورمز PIN.';
      case 'canceled':
      case 'cancelled':
      case 'popup-closed-by-user':
      case 'web-context-canceled':
      case 'sign_in_canceled':
        return google ? 'أُلغي اختيار حساب Google.' : 'أُلغيت العملية.';
      default:
        return google ? 'تعذّر اختيار حساب Google. حاول مجدداً.' : 'تعذّرت العملية. حاول مجدداً.';
    }
  }
}
