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

  // حالة اختيار Google الجارية (قبل ربط PIN أو الدخول).
  static bool _googlePending = false;
  static bool _googleIsNew = false;

  static String? _normEmail(String? raw) {
    final s = raw?.trim().toLowerCase();
    return s == null || s.isEmpty ? null : s;
  }

  // ───────────────────────── Google ─────────────────────────

  /// يفتح نافذة اختيار حساب Google ويرجع البريد الموثّق.
  /// تبقى الجلسة مفتوحة مؤقتاً إلى أن يكتمل [signUp] أو [signIn] أو يُستدعى [clearGoogleSelection].
  static Future<TabibakAuthResult> pickGoogle() async {
    await _dropPendingGoogle();
    try {
      final provider = GoogleAuthProvider()
        ..addScope('email')
        ..setCustomParameters({'prompt': 'select_account'});
      final cred = kIsWeb ? await _auth.signInWithPopup(provider) : await _auth.signInWithProvider(provider);
      final email = _normEmail(cred.user?.email);
      if (email == null) {
        await _auth.signOut();
        return const TabibakAuthResult.failure('تعذّر قراءة البريد من حساب Google.');
      }
      _googlePending = true;
      _googleIsNew = cred.additionalUserInfo?.isNewUser ?? false;
      return TabibakAuthResult.success(email: email);
    } on FirebaseAuthException catch (e) {
      return TabibakAuthResult.failure(_msg(e, google: true));
    } catch (_) {
      return const TabibakAuthResult.failure('تعذّر اختيار حساب Google. حاول مجدداً.');
    }
  }

  /// يلغي اختيار Google المعلّق (عند تبديل الوضع أو فك الربط).
  static Future<void> clearGoogleSelection() => _dropPendingGoogle();

  static Future<void> _dropPendingGoogle() async {
    if (!_googlePending) return;
    final wasNew = _googleIsNew;
    _googlePending = false;
    _googleIsNew = false;
    final u = _auth.currentUser;
    try {
      // حساب أُنشئ للتو بـ Google فقط ولم يُربط به PIN: نحذفه كي لا يبقى حساب يتيم.
      final googleOnly = u != null && u.providerData.every((p) => p.providerId == 'google.com');
      if (wasNew && googleOnly) await u.delete();
    } catch (_) {
      // لا يهم: نكمل بتسجيل الخروج.
    }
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
        final u = _auth.currentUser;
        if (!_googlePending || u == null || _normEmail(u.email) != e) {
          await _dropPendingGoogle();
          return const TabibakAuthResult.failure('انتهت جلسة Google. اختر حسابك من جديد.');
        }
        try {
          await u.linkWithCredential(EmailAuthProvider.credential(email: e, password: _password(pin)));
        } on FirebaseAuthException catch (x) {
          // الحساب موجود وله PIN من قبل: لا نكتب فوقه، ونُخرج المستخدم لوضع الدخول.
          _googlePending = false;
          _googleIsNew = false;
          await _auth.signOut();
          return TabibakAuthResult.failure(_msg(x));
        }
        _googlePending = false;
        _googleIsNew = false;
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
    _googlePending = false;
    _googleIsNew = false;
    try {
      await _auth.signOut();
    } catch (_) {}
  }

  // ───────────────────────── تأكيد ملكية البريد ─────────────────────────

  /// هل أثبت صاحب الجلسة ملكيته للبريد؟
  static bool get emailVerified => _auth.currentUser?.emailVerified ?? false;

  /// يرسل رابط التحقق إلى بريد الجلسة الحالية.
  static Future<TabibakAuthResult> sendVerification() async {
    final u = _auth.currentUser;
    if (u == null) return const TabibakAuthResult.failure('انتهت الجلسة. سجّل الدخول من جديد.');
    try {
      await _auth.setLanguageCode('ar');
      await u.sendEmailVerification();
      return const TabibakAuthResult.success();
    } on FirebaseAuthException catch (x) {
      return TabibakAuthResult.failure(_msg(x));
    } catch (_) {
      return const TabibakAuthResult.failure('تعذّر إرسال رابط التحقق. حاول مجدداً.');
    }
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
