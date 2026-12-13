import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:firebase_auth/firebase_auth.dart' show FirebaseAuth, FirebaseAuthException;
import 'tabibak_firebase.dart';
import 'tabebik_auth.dart'; // نفس الملف المستخدم في تطبيق الطبيب (TabibakAuth: بريد/Google + PIN)

// ═══════════════ طبيبك — تطبيق المركز (Center app) ═══════════════
// يستخدم نفس تصميم تطبيق المستخدمين. البيانات في الذاكرة (Db) وتتحدّث لحظياً بين الشاشات.
//
// الدخول والتسجيل: بريد إلكتروني أو Google + رمز PIN من 6 أرقام (نفس طريقة تطبيق الطبيب — لا OTP ولا SMS).
//   • الهوية: حساب Firebase (TabibakAuth). عضوية المركز محفوظة بمعرّف البريد وتُربط بـ uid الجلسة.
//   • مدير المركز: حساب جديد ← بيانات المركز (الهاتف للتواصل فقط) ← مراجعة طبيبك.
//   • موظف الاستقبال: يضيفه المدير ببريده، ثم ينشئ حسابه بنفس البريد؛ لا يدخل إلا إذا كان عضواً فعّالاً بالمركز.
//   • إضافة أخصائي: يُبحث برقم تسجيله في المجلس الطبي؛ إن كان مسجّلاً في طبيبك (فعّل حسابه) تُرسل له دعوة انضمام
//     بشروط المركز. وإن لم يكن مسجّلاً يُسجَّل باسمه ورقمه وصورته ومواعيد عمله: يراها المركز، ويظهر للمرضى
//     ببطاقة رمادية بلا حجز عبر التطبيق، وتصله دعوة المركز تلقائياً حين يسجّل بنفس الرقم.
//
// تنبيه: ما يزال اعتماد الترخيص، الإشعارات، الصلاحيات، وحذف الحساب يحتاج إلى فرض كامل من الخادم.

const kRed = Color(0xFFD9141E), kInk = Color(0xFF1B2A4A), kGrey = Color(0xFF7B8494), kLine = Color(0xFFE9EDF2);
const kBg = Color(0xFFF7F8FB), kChip = Color(0xFFF1F3F7), kGreen = Color(0xFF2A8F4F), kAmber = Color(0xFFB7791F);
const kGrad = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFFE0161F), Color(0xFFB30B15)]);
const kAmberBg = Color(0xFFFFF1D6), kGreenBg = Color(0xFFD9F3E1);

TextStyle t(double s, {FontWeight w = FontWeight.w700, Color c = kInk, double? h}) => GoogleFonts.cairo(fontSize: s, fontWeight: w, color: c, height: h);
void go(BuildContext c, Widget w) => Navigator.push(c, MaterialPageRoute(builder: (_) => w));
Icon chev([Color c = kRed, double s = 24]) => Icon(Icons.chevron_left_rounded, color: c, size: s, textDirection: TextDirection.ltr);
BoxDecoration card([double r = 18]) => BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(r), border: Border.all(color: const Color(0xFFF0F2F6)), boxShadow: const [BoxShadow(color: Color(0x14000000), blurRadius: 16, offset: Offset(0, 6))]);
Widget gap([double h = 12]) => SizedBox(height: h);
Widget pill(String s, Color bg, Color fg) => Container(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4), decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10)), child: Text(s, style: t(11.5, c: fg)));
Widget sec(String s) => Padding(padding: const EdgeInsets.only(top: 18, bottom: 10), child: Text(s, style: t(15.5, w: FontWeight.w800)));
String money(int n) => n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (m) => ',');
void snack(BuildContext c, String m) => ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(m, style: t(13, c: Colors.white))));

/// سبب الفشل بكلمة واحدة (مثل permission-denied) ليظهر في رسالة الخطأ بدل الرسالة العامة.
String errWhy(Object e) {
  debugPrint('saveCenter failed: $e');
  final m = RegExp(r'\[\w+/([\w\-]+)\]').firstMatch('$e');
  if (m != null) return m.group(1)!;
  final s = '$e';
  return s.length > 40 ? s.substring(0, 40) : s;
}

/// يحوّل الأرقام العربية (٠-٩) والفارسية (۰-۹) إلى لاتينية حتى تعمل كل الحقول مع لوحة المفاتيح العربية.
String latin(String s) => String.fromCharCodes(s.runes.map((r) => r >= 0x660 && r <= 0x669 ? r - 0x660 + 48 : r >= 0x6F0 && r <= 0x6F9 ? r - 0x6F0 + 48 : r));
int parseNum(String s) => int.tryParse(latin(s).replaceAll(',', '').trim()) ?? 0;

/// يقبل الأرقام اللاتينية والعربية فقط.
final digitsFmt = FilteringTextInputFormatter.allow(RegExp('[0-9\u0660-\u0669\u06F0-\u06F9]'));

/// يوحّد رقم الهاتف السوداني إلى الصيغة الدولية +249XXXXXXXXX، ويرجع null إن لم يكن صالحاً.
/// يقبل: 912345678 · 0912345678 · +249912345678 · 00249912345678 (وبالأرقام العربية).
String? normPhone(String raw) {
  var s = latin(raw).replaceAll(RegExp(r'[\s\-().]'), '');
  if (s.startsWith('00')) {
    s = '+${s.substring(2)}';
  } else if (s.startsWith('+')) {
    // جاهز
  } else if (s.startsWith('249')) {
    s = '+$s';
  } else if (s.startsWith('0')) {
    s = '+249${s.substring(1)}';
  } else {
    s = '+249$s';
  }
  return RegExp(r'^\+249[19]\d{8}$').hasMatch(s) ? s : null;
}

String fmtPhone(String p) => p.length == 13 && p.startsWith('+249') ? '${p.substring(0, 4)} ${p.substring(4, 7)} ${p.substring(7, 10)} ${p.substring(10)}' : p;

/// يوحّد البريد الإلكتروني (حروف صغيرة بلا مسافات)، ويرجع null إن لم يكن صالحاً. (نسخة طبق الأصل من تطبيق الطبيب)
String? normEmail(String raw) {
  final s = raw.trim().toLowerCase();
  return RegExp(r'^[a-z0-9._%+\-]+@[a-z0-9\-]+(\.[a-z0-9\-]+)*\.[a-z]{2,}$').hasMatch(s) ? s : null;
}

/// رمز PIN: 6 أرقام بالضبط (بعد تحويل الأرقام العربية إلى لاتينية بـ latin). (نسخة طبق الأصل من تطبيق الطبيب)
bool isPin(String s) => RegExp(r'^\d{6}$').hasMatch(s);
/// رقم التسجيل في المجلس الطبي بصيغته القانونية: أرقام فقط (عربية أو لاتينية)، بدون أصفار بادئة، من 3 إلى 8 أرقام.
/// نفس الدالة موجودة في تطبيق الطبيب — أبقِ النسختين متطابقتين (أو انقلهما إلى حزمة مشتركة).
String? normLic(String raw) {
  final d = latin(raw).replaceAll(RegExp(r'\D'), '').replaceFirst(RegExp(r'^0+'), '');
  return d.length >= 3 && d.length <= 8 ? d : null;
}

/// «5:30 م» / «٥:٣٠ م» / «17:30» → دقائق منذ منتصف الليل، أو null إن كانت الصيغة غير صالحة.
int? parseTime(String raw) {
  final m = RegExp(r'^(\d{1,2})(?::(\d{2}))?\s*([صم])?$').firstMatch(latin(raw).trim());
  if (m == null) return null;
  var h = int.parse(m.group(1)!);
  final mn = m.group(2) == null ? 0 : int.parse(m.group(2)!);
  final ap = m.group(3);
  if (mn > 59) return null;
  if (ap != null) {
    if (h < 1 || h > 12) return null;
    h = h % 12 + (ap == 'م' ? 12 : 0);
  } else if (h > 23) {
    return null;
  }
  return h * 60 + mn;
}

/// الدقائق منذ منتصف الليل → «5:30 م» (نفس صيغة تطبيق الطبيب).
String fmtTime(int m) {
  final h24 = m ~/ 60, mn = m % 60;
  final h12 = h24 % 12 == 0 ? 12 : h24 % 12;
  return '$h12:${mn.toString().padLeft(2, '0')} ${h24 >= 12 ? 'م' : 'ص'}';
}

String centersTxt(int n) => n <= 0 ? 'لا مراكز أخرى' : n == 1 ? 'مركز واحد' : n == 2 ? 'مركزان' : n <= 10 ? '$n مراكز' : '$n مركزاً';

Widget badge(String s) {
  const m = {'جديد': (Color(0xFFFDE8EA), kRed), 'مؤكد': (Color(0xFFD9F3E1), kGreen), 'مكتمل': (kChip, kInk), 'مرفوض': (Color(0xFFFFF1D6), kAmber), 'ملغي': (Color(0xFFEDEEF2), kGrey)};
  final x = m[s] ?? (kChip, kGrey);
  return pill(s, x.$1, x.$2);
}

Widget tile(IconData i, {double size = 44, bool dark = false}) => Container(
      width: size, height: size, alignment: Alignment.center,
      decoration: BoxDecoration(gradient: dark ? kGrad : null, color: dark ? null : const Color(0xFFFDE8EA), borderRadius: BorderRadius.circular(size / 3.2)),
      child: Icon(i, color: dark ? Colors.white : kRed, size: size * .52),
    );

Widget btn(String text, VoidCallback onTap, {bool outline = false, double h = 50}) => Semantics(
      button: true,
      label: text,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(h / 2),
          child: Container(
        height: h, width: double.infinity, alignment: Alignment.center,
        decoration: BoxDecoration(
          gradient: outline ? null : kGrad, color: outline ? Colors.white : null, borderRadius: BorderRadius.circular(h / 2),
          border: outline ? Border.all(color: kRed, width: 1.6) : null,
          boxShadow: outline ? null : const [BoxShadow(color: Color(0x4DD9141E), blurRadius: 14, offset: Offset(0, 7))],
        ),
        child: Text(text, style: t(16, w: FontWeight.w800, c: outline ? kRed : Colors.white)),
          ),
        ),
      ),
    );

Widget bar(BuildContext c, List<Widget> ch) => Padding(
      padding: EdgeInsets.fromLTRB(16, 8, 16, MediaQuery.of(c).padding.bottom + 12),
      child: Column(mainAxisSize: MainAxisSize.min, children: [for (final w in ch) Padding(padding: const EdgeInsets.only(top: 8), child: w)]),
    );

Widget panel(List<Widget> ch) => Container(width: double.infinity, margin: const EdgeInsets.only(bottom: 12), padding: const EdgeInsets.all(14), decoration: card(), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: ch));
Widget kv(String k, String v, {bool bold = false}) => Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Row(children: [Expanded(child: Text(k, style: t(13, w: FontWeight.w500, c: kGrey))), Flexible(child: Text(v, textAlign: TextAlign.end, style: t(13.5, c: bold ? kRed : kInk)))]));
Widget two(String a, String b) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(a, style: t(14.5, w: FontWeight.w800)), Text(b, style: t(12, w: FontWeight.w500, c: kGrey))]);

/// حقل نصي. ltr: للأرقام (هاتف/ترخيص). prefix: عنصر ثابت في بداية الحقل (مثل +249). enabled=false: حقل للقراءة فقط.
Widget fld(String l, TextEditingController c, {String? hint, int lines = 1, TextInputType? kb, bool obscure = false, bool enabled = true, bool ltr = false, Widget? prefix, List<TextInputFormatter>? fmt, ValueChanged<String>? onChanged, ValueChanged<String>? onSubmit, TextStyle? style, TextAlign align = TextAlign.start}) {
  Widget f = TextField(
    controller: c, enabled: enabled, maxLines: lines, keyboardType: kb, obscureText: obscure, inputFormatters: fmt, onChanged: onChanged, onSubmitted: onSubmit, textAlign: align,
    style: style ?? t(14, w: FontWeight.w600, c: enabled ? kInk : kGrey),
    decoration: InputDecoration(border: InputBorder.none, hintText: hint, hintStyle: t(13, w: FontWeight.w500, c: kGrey), prefixIcon: prefix, prefixIconConstraints: const BoxConstraints(), contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13)),
  );
  if (ltr) f = Directionality(textDirection: TextDirection.ltr, child: f);
  return Padding(
    padding: const EdgeInsets.only(top: 14),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(l, style: t(12.5)),
      gap(6),
      Container(
        decoration: BoxDecoration(color: enabled ? Colors.white : kChip, borderRadius: BorderRadius.circular(16), border: Border.all(color: kLine)),
        child: f,
      ),
    ]),
  );
}

/// حقل هاتف سوداني: يعرض +249 ثابتاً ويقبل 9XXXXXXXX أو 09XXXXXXXX. استخدم normPhone للتحقق.
Widget phoneFld(String l, TextEditingController c, {bool enabled = true}) => fld(l, c,
    hint: '9XX XXX XXX', kb: TextInputType.phone, enabled: enabled, ltr: true,
    fmt: [digitsFmt, LengthLimitingTextInputFormatter(10)],
    prefix: Padding(padding: const EdgeInsets.symmetric(horizontal: 14), child: Text('+249', style: t(14, w: FontWeight.w700, c: kGrey))));

/// صف للقراءة فقط (قيمة مقفلة) بنفس شكل الحقول.
Widget lockedRow(String l, String v, {Widget? tail}) => Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(l, style: t(12.5)),
        gap(6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          decoration: BoxDecoration(color: kChip, borderRadius: BorderRadius.circular(16), border: Border.all(color: kLine)),
          child: Row(children: [Expanded(child: Text(v, textDirection: TextDirection.ltr, style: t(14, w: FontWeight.w600, c: kGrey))), if (tail != null) tail]),
        ),
      ]),
    );

/// قائمة منسدلة بقيم مرقّمة.
Widget dd(int v, List<String> items, ValueChanged<int> on) => Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16), border: Border.all(color: kLine)),
      child: DropdownButton<int>(
        value: v, isExpanded: true, underline: const SizedBox(),
        items: [for (var i = 0; i < items.length; i++) DropdownMenuItem(value: i, child: Text(items[i], style: t(13.5, w: FontWeight.w600)))],
        onChanged: (x) {
          if (x != null) on(x);
        },
      ),
    );

Widget switchRow(String s, bool v, ValueChanged<bool> on) => Padding(padding: const EdgeInsets.only(top: 6), child: Row(children: [Expanded(child: Text(s, style: t(13.5))), Switch(value: v, onChanged: on)]));

/// مؤشّر خطوات (للتسجيل متعدد الخطوات).
Widget stepper(int cur, List<String> names) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (var i = 0; i < names.length; i++)
        Expanded(
          child: Column(children: [
            Container(
              width: 30, height: 30, alignment: Alignment.center,
              decoration: BoxDecoration(gradient: i <= cur ? kGrad : null, color: i <= cur ? null : kChip, shape: BoxShape.circle),
              child: i < cur ? const Icon(Icons.check_rounded, color: Colors.white, size: 18) : Text('${i + 1}', style: t(13, c: i <= cur ? Colors.white : kGrey)),
            ),
            gap(4),
            Text(names[i], textAlign: TextAlign.center, style: t(11, w: i == cur ? FontWeight.w800 : FontWeight.w500, c: i == cur ? kRed : kGrey)),
          ]),
        ),
    ]);

/// Chips bound to a Set<int> owned by the parent State (call setState via [refresh]).
Widget chips(List<String> items, Set<int> sel, VoidCallback refresh, {bool multi = false}) => Wrap(spacing: 8, runSpacing: 8, children: [
      for (var i = 0; i < items.length; i++)
        GestureDetector(
          onTap: () {
            if (multi) {
              sel.contains(i) ? sel.remove(i) : sel.add(i);
            } else {
              sel..clear()..add(i);
            }
            refresh();
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
            decoration: BoxDecoration(gradient: sel.contains(i) ? kGrad : null, color: sel.contains(i) ? null : kChip, borderRadius: BorderRadius.circular(20)),
            child: Text(items[i], style: t(13, c: sel.contains(i) ? Colors.white : const Color(0xFF4B5873))),
          ),
        ),
    ]);

Widget empty(IconData i, String s) => Center(child: Padding(padding: const EdgeInsets.all(32), child: Column(mainAxisSize: MainAxisSize.min, children: [tile(i, size: 84), gap(14), Text(s, textAlign: TextAlign.center, style: t(14, c: kGrey))])));

/// نافذة تأكيد لإجراء لا رجعة فيه.
void confirm(BuildContext c, String title, String msg, String okText, VoidCallback onYes) => showDialog(
      context: c,
      builder: (ctx) => AlertDialog(
        title: Text(title, style: t(15)),
        content: Text(msg, style: t(13, w: FontWeight.w500, c: kGrey, h: 1.6)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text('إلغاء', style: t(14, c: kGrey))),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              onYes();
            },
            child: Text(okText, style: t(14, c: kRed)),
          ),
        ],
      ),
    );

// ═══════════════ Constants ═══════════════
const kDays = ['السبت', 'الأحد', 'الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة'];
// نفس قائمة تطبيق الطبيب حرفياً — أي تعديل هنا يُعدَّل هناك أيضاً (المطابقة بالنص).
const kSpecs = ['باطنية', 'أطفال', 'نساء وتوليد', 'جراحة عامة', 'قلب', 'عظام', 'جلدية', 'أنف وأذن وحنجرة', 'عيون', 'مسالك بولية', 'أعصاب', 'نفسية', 'طب أسرة', 'أسنان', 'أخرى'];
/// يفعّل أزرار «محاكاة» لقرارات الطرف الآخر (موافقة الطبيب...). اجعله false عند الربط بالخادم.
const kSimulate = true;
const kCenterKinds = ['مستشفى', 'مجمع طبي', 'عيادات تخصصية', 'مركز تشخيصي ومختبر'];
const kStates = ['الخرطوم', 'الجزيرة', 'البحر الأحمر', 'كسلا', 'القضارف', 'سنار', 'النيل الأبيض', 'النيل الأزرق', 'نهر النيل', 'الشمالية', 'شمال كردفان', 'جنوب كردفان', 'غرب كردفان', 'شمال دارفور', 'جنوب دارفور', 'غرب دارفور', 'وسط دارفور', 'شرق دارفور'];
const kRoles = ['مدير المركز', 'استقبال']; // الفهرس = Member.role
const kPerms = ['الحجوزات: قبول ورفض وإنهاء', 'الأسرّة', 'الأخصائيون والخدمات المنزلية', 'التقارير والإيرادات']; // الفهرس = رقم الصلاحية في Db.can
const kSupportPhone = '+249 912 000 000'; // TODO: استبدله برقم الدعم الحقيقي (نفس الرقم في تطبيق الأطباء)
const kDemoManager = '+249912000111', kDemoReception = '+249923000222';
const kDemoManagerEmail = 'manager@demo.tabibak.sd', kDemoReceptionEmail = 'reception@demo.tabibak.sd', kDemoPin = '123456'; // للعرض المحلي فقط (بدون Firebase)

// ═══════════════ Data ═══════════════
class Booking {
  String lic = '', dateIso = ''; // الطبيب ويوم الموعد (لحساب الأماكن المتبقية)
  String offerTitle = ''; // العرض الذي خُصم منه سعر الحجز (إن وُجد)
  int offerDisc = 0;
  List<String> offers = const []; // معرّفات كل العروض التي انطبقت شروطها على هذا الحجز (تُستخدم لعدّ «العميل رقم N»)
  Booking(this.id, this.type, this.patient, this.phone, this.title, this.when, this.price, this.extra, {this.status = 'جديد', this.svc = 0});
  final int id, type, svc; // type: 0 طبيب · 1 سرير · 2 خدمة منزلية — svc (للخدمة المنزلية فقط): 0 زيارة طبيب · 1 تمريض · 2 سحب عينات
  final String patient, phone, title, when, price, extra;
  String status, note = '', assigned = '';
  String fid = ''; // Firestore booking document id shared with patient and doctor apps.
}

/// الملف العام للأخصائي في طبيبك (مشترك بين كل المراكز). يُعثر عليه برقم التسجيل في المجلس الطبي.
class DocProfile {
  DocProfile(this.lic, this.name, this.spec, this.quals, this.exp, {this.gender = 0, this.phone = '', this.verified = true, this.mine = false, this.others = 0, this.grade = 1, bool? claimed}) : claimed = claimed ?? !mine;
  String lic, name, spec, quals, exp, phone; // lic بصيغة normLic · phone بصيغة +249XXXXXXXXX
  int gender, others, grade; // gender: 0 ذكر · 1 أنثى — others: عدد المراكز الأخرى (غير هذا المركز) التي يعمل بها — grade: بترتيب الملف العام (0 استشاري · 1 أخصائي)
  bool verified, mine, claimed; // verified: وثّقه فريق طبيبك — mine: سجّله هذا المركز — claimed: دخل الطبيب بنفسه وفعّل حسابه (بعدها الهوية ملكه ولا يعدّلها المركز)
  Uint8List? photo; // صورة صغيرة (≈256px) يرفعها المركز لأخصائي لم يسجّل بعد؛ تُحفظ في ملفه العام (photoB64) ويراها المركز فقط
}

/// صورة الأخصائي: تُصغَّر لتصلح للتخزين داخل وثيقة ملفه العام (وإن تعذّر التصغير تُرجع الأصل).
Future<Uint8List> shrinkPhoto(Uint8List src, {int side = 256}) async {
  try {
    final codec = await ui.instantiateImageCodec(src, targetWidth: side);
    final frame = await codec.getNextFrame();
    final bd = await frame.image.toByteData(format: ui.ImageByteFormat.png);
    return bd == null ? src : bd.buffer.asUint8List();
  } catch (_) {
    return src;
  }
}

Uint8List? decodePhoto(Object? v) {
  if (v is! String || v.isEmpty) return null;
  try {
    return base64Decode(v);
  } catch (_) {
    return null;
  }
}

/// صورة الأخصائي (مربع بحواف دائرية) أو الأيقونة الافتراضية إن لم تُرفع صورة.
Widget docAvatar(DocProfile p, {double size = 52}) => p.photo == null
    ? tile(Icons.person_rounded, size: size)
    : ClipRRect(
        borderRadius: BorderRadius.circular(size * .3),
        child: Image.memory(p.photo!, width: size, height: size, fit: BoxFit.cover, errorBuilder: (_, __, ___) => tile(Icons.person_rounded, size: size)),
      );

/// ارتباط أخصائي بهذا المركز: ملفه العام + شروط عمله هنا (السعر والدوام والزيارات المنزلية).
class Doc {
  Doc(this.p, {this.price = '', Set<int>? wd, this.from = '8:00 ص', this.to = '6:00 م', this.on = true, this.home = false, this.homePrice = '', this.invited = false, this.cap = 0}) : wd = wd ?? {0, 1, 2, 3, 4};
  final DocProfile p;
  String price, from, to, homePrice; // homePrice فارغ = استخدم السعر الافتراضي للزيارة المنزلية
  Set<int> wd; // أيام العمل (فهرس kDays)
  bool on, home; // home: يقدّم زيارات منزلية
  int cap; // أقصى عدد مرضى في اليوم (0 = غير محدد)
  bool invited; // دعوة من المركز بانتظار موافقة الطبيب — لا يظهر للمرضى ولا تُسند له حجوزات حتى يوافق
  String get name => p.name;
  String get spec => p.spec;
  String get quals => p.quals;
  String get lic => p.lic;
  String get exp => p.exp;
  String get hours => '$from - $to';
  String get days {
    final s = wd.toList()..sort();
    if (s.isEmpty) return '—';
    if (s.length == 1) return kDays[s.first];
    return s.last - s.first == s.length - 1 ? '${kDays[s.first]} - ${kDays[s.last]}' : s.map((i) => kDays[i]).join('، ');
  }
}

/// طلب انضمام وصل من طبيب (من تطبيق الطبيب) بشروطه المقترحة. عند القبول يتحوّل إلى [Doc] فعّال.
class JoinReq {
  JoinReq(this.p, {this.price = '', Set<int>? wd, this.from = '8:00 ص', this.to = '6:00 م'}) : wd = wd ?? {0, 1, 2, 3, 4};
  final DocProfile p;
  final String price, from, to;
  final Set<int> wd;
  String get days {
    final s = wd.toList()..sort();
    if (s.isEmpty) return '—';
    return s.length == 1 ? kDays[s.first] : (s.last - s.first == s.length - 1 ? '${kDays[s.first]} - ${kDays[s.last]}' : s.map((i) => kDays[i]).join('، '));
  }
}

class Bed {
  Bed(this.type, this.no, this.floor, this.price, this.equip, {this.free = true});
  String type, no, floor, price, equip;
  bool free;
}

class Svc {
  Svc(this.name, this.price, {this.on = true});
  String name, price;
  bool on;
}

/// بيانات المركز. status: 0 قيد المراجعة · 1 معتمد · 2 مرفوض.
class CenterProfile {
  CenterProfile({this.name = '', this.kind = 1, this.lic = '', this.state = 0, this.locality = '', this.address = '', this.phone = '', this.from = '8:00 ص', this.to = '10:00 م', Set<int>? svc, this.status = 0, this.reqNo = '', this.reason = '', this.docAttached = false, this.regAt = 0}) : svc = svc ?? {0, 1, 2};
  String name, lic, locality, address, phone, from, to, reqNo, reason;
  int kind, state, status;
  bool docAttached;
  Set<int> svc;

  /// الترخيص (الرقم + الصورة) اختياري عند التسجيل، وللمركز مهلة [licGraceDays] يوماً من وقت التسجيل لاستكماله.
  /// regAt: وقت التسجيل بالميلي ثانية (0 = غير معروف فلا تبدأ المهلة). في الإنتاج يجب أن يضعه الخادم لا التطبيق.
  static const licGraceDays = 180;
  int regAt;
  bool get licOk => lic.trim().length >= 3 && docAttached;
  DateTime get licDeadline => DateTime.fromMillisecondsSinceEpoch(regAt == 0 ? DateTime.now().millisecondsSinceEpoch : regAt).add(const Duration(days: licGraceDays));
  int get licDaysLeft => licOk ? licGraceDays : (licDeadline.difference(DateTime.now()).inHours / 24).ceil();
  bool get licOverdue => !licOk && regAt != 0 && DateTime.now().isAfter(licDeadline);
}

/// نص حالة مهلة الترخيص (فارغ إن اكتمل الترخيص).
String licGraceText(CenterProfile c) {
  if (c.licOk) return '';
  if (c.licOverdue) return 'انتهت مهلة استكمال الترخيص (6 أشهر). أضف رقم الترخيص وصورته من «بيانات المركز» لمتابعة قبول الحجوزات.';
  final d = c.licDaysLeft < 1 ? 1 : c.licDaysLeft;
  final days = d == 1 ? 'يوم واحد' : (d == 2 ? 'يومان' : (d <= 10 ? '$d أيام' : '$d يوماً'));
  final what = c.lic.trim().length < 3 ? (c.docAttached ? 'رقم الترخيص' : 'رقم الترخيص وصورته') : 'صورة الترخيص';
  return 'تبقّى $days من مهلة الستة أشهر لإضافة $what.';
}

/// المركز يدخل التطبيق وهو قيد التحقق؛ المرفوض فقط يبقى في شاشة الحالة.
Widget homeFor() => db.center.status == 2 ? const PendingScreen() : const HomeScreen();

Widget statusBanner(BuildContext c) {
  final no = db.center.status == 2;
  final fg = no ? kRed : kAmber;
  return GestureDetector(
    onTap: () => go(c, const PendingScreen()),
    child: Container(
      margin: const EdgeInsets.fromLTRB(5, 0, 5, 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: no ? const Color(0xFFFDE8EA) : kAmberBg, borderRadius: BorderRadius.circular(16)),
      child: Row(children: [
        Icon(no ? Icons.error_outline_rounded : Icons.hourglass_top_rounded, color: fg),
        const SizedBox(width: 10),
        Expanded(child: Text(no ? 'تعذّر اعتماد الحساب — اضغط لمعرفة السبب' : 'حسابك قيد التحقق', style: t(13, c: fg))),
        chev(fg, 20),
      ]),
    ),
  );
}

Widget licBanner(BuildContext c) {
  final over = db.center.licOverdue;
  return GestureDetector(
    onTap: () => go(c, const CenterInfoScreen()),
    child: Container(
      margin: const EdgeInsets.fromLTRB(5, 0, 5, 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: over ? const Color(0xFFFDE8EA) : const Color(0xFFFFF1D6), borderRadius: BorderRadius.circular(16)),
      child: Row(children: [
        Icon(over ? Icons.error_outline_rounded : Icons.hourglass_bottom_rounded, color: over ? kRed : kAmber, size: 22),
        const SizedBox(width: 10),
        Expanded(child: Text(licGraceText(db.center), style: t(12.5, w: FontWeight.w600, c: over ? kRed : kAmber, h: 1.6))),
        const Icon(Icons.chevron_left_rounded, color: kGrey),
      ]),
    ),
  );
}

/// مستخدم للمركز. role: 0 مدير · 1 استقبال. perms: أرقام الصلاحيات (kPerms) — للمدير كلها.
class Member {
  Member(this.name, this.phone, this.role, {Set<int>? perms, this.active = true, this.email = ''}) : perms = perms ?? (role == 0 ? {0, 1, 2, 3} : {0, 1});
  String name, phone, email; // email: هوية الدخول (بريد أو Google). phone: للتواصل فقط (+249XXXXXXXXX أو فارغ)
  int role;
  bool active;
  Set<int> perms;
}

final noticeKey = GlobalKey<ScaffoldMessengerState>();

/// عرض خصم يضعه المركز: نسبة + فترة + شروط. يراه المرضى ويُطبَّق على سعر الطلب إن تحققت شروطه.
/// scope: 0 حجز العيادة · 1 خدمات منزلية · 2 فحوصات المعمل · 3 حجز الأسرّة.
/// الحقول الجديدة كلها اختيارية؛ العروض القديمة المحفوظة تعمل كما هي بلا شروط:
///  • docs: يخص أخصائيين معيّنين (لحجز العيادة فقط؛ فارغ = كل الأخصائيين).
///  • needDoc: لا يستفيد إلا من حجز عند هذا الأخصائي (مثال: احجز عند د. عمر واحصل على خصم في الفحوصات).
///  • luckyN/luckyPct: العميل رقم N (من الحجوزات التي انطبق عليها العرض) يحصل على خصم luckyPct% (100 = مجاناً).
const kOfferScopes = ['حجز العيادة', 'خدمات منزلية', 'فحوصات المعمل', 'حجز الأسرّة'];

class Offer {
  Offer(this.pct, this.fromMs, this.toMs, {this.on = true, Set<int>? scope, this.title = '', this.minOrder = 0, this.maxDisc = 0, this.newOnly = false, String? id, List<String>? docs, this.needDoc = '', this.luckyN = 0, this.luckyPct = 100, this.served = 0})
      : scope = scope ?? {1},
        id = id ?? 'o${DateTime.now().microsecondsSinceEpoch}',
        docs = docs ?? <String>[];
  int pct, fromMs, toMs, minOrder, maxDisc, luckyN, luckyPct, served; // served: عدد الحجوزات الفعّالة التي انطبق عليها العرض (يحسبه تطبيق المركز)
  bool on, newOnly;
  String title, id, needDoc;
  Set<int> scope;
  List<String> docs;
  bool get ended => DateTime.now().millisecondsSinceEpoch > toMs;
  bool get upcoming => DateTime.now().millisecondsSinceEpoch < fromMs;
  static String _d(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.day}/${d.month}/${d.year}';
  }

  String get fromText => _d(fromMs);
  String get toText => _d(toMs);
  String get scopeText => (scope.toList()..sort()).where((x) => x < kOfferScopes.length).map((x) => kOfferScopes[x]).join('، ');
  String get conds => [
        if (minOrder > 0) 'للطلبات من ${money(minOrder)} ج.س فأكثر',
        if (maxDisc > 0) 'بحد أقصى ${money(maxDisc)} ج.س',
        if (newOnly) 'للمرضى الجدد فقط',
      ].join(' · ');

  Map<String, dynamic> toMap() => {
        'id': id, 'pct': pct, 'from': fromMs, 'to': toMs, 'on': on, 'scope': (scope.toList()..sort()),
        'title': title, 'minOrder': minOrder, 'maxDisc': maxDisc, 'newOnly': newOnly,
        'docs': docs, 'needDoc': needDoc, 'luckyN': luckyN, 'luckyPct': luckyPct, 'served': served,
      };
}

class Db extends ChangeNotifier {
  Db() {
    loadDemo();
  }

  CenterProfile center = CenterProfile();
  Member? me; // المستخدم المسجّل دخوله
  bool notifyNew = true;
  final members = <Member>[];
  /// حسابات العرض المحلي فقط (بدون Firebase): بريد ← PIN. لا تُستخدم أبداً مع Fb.on.
  final demoPins = <String, String>{};

  /// سجل الأخصائيين في طبيبك (على مستوى المنصة — في الإنتاج يأتي من الخادم).
  final registry = <DocProfile>[
    DocProfile('12345', 'د. أحمد محمد علي', 'باطنية', 'ماجستير + دكتوراه باطنية - جامعة الخرطوم', '10', phone: '+249911000001', others: 1),
    DocProfile('23456', 'د. سارة عبد الله', 'نساء وتوليد', 'بكالوريوس الطب + دبلوم نساء وتوليد', '7', gender: 1, phone: '+249911000002', others: 2),
    DocProfile('34567', 'د. حسن محمود', 'أطفال', 'ماجستير طب الأطفال', '9', phone: '+249911000003'),
    DocProfile('45678', 'د. منى الطيب', 'جلدية', 'ماجستير الأمراض الجلدية - جامعة النيلين', '8', gender: 1, phone: '+249911000004', others: 2),
    DocProfile('56789', 'د. عثمان صالح', 'عظام', 'بورد جراحة العظام - المجلس السوداني للتخصصات الطبية', '14', phone: '+249911000005', others: 1),
    DocProfile('67890', 'د. ياسر إبراهيم', 'قلب', 'دكتوراه أمراض القلب - جامعة أم درمان الإسلامية', '11', phone: '+249911000006', others: 3),
    DocProfile('78901', 'د. إيمان حسن', 'أنف وأذن وحنجرة', 'بكالوريوس الطب والجراحة + دبلوم أنف وأذن', '4', gender: 1, phone: '+249911000007', verified: false, others: 1),
    // سجّله هذا المركز ولم يفعّل حسابه بعد (claimed=false): يُربط ملفه تلقائياً حين يدخل تطبيق الطبيب بالمجلس 89012 والهاتف 912345001.
    DocProfile('89012', 'د. طارق يوسف', 'عيون', 'بكالوريوس الطب والجراحة + دبلوم عيون', '5', phone: '+249912345001', verified: false, mine: true),
  ];

  final bookings = <Booking>[];
  final joinReqs = <JoinReq>[]; // طلبات انضمام واردة من أطباء
  final docs = <Doc>[];
  final beds = <Bed>[];
  final svcs = <Svc>[Svc('زيارة طبيب للمنزل', '8,000'), Svc('تمريض منزلي', '3,000'), Svc('سحب عينات المعمل', '500', on: false)];
  final staff = <String>[];
  // كتالوج التمريض المنزلي (سعر كل خدمة كامل) وكتالوج التحاليل (يُضاف إليها رسوم السحب = svcs[2])
  final nursing = <Svc>[Svc('حقن عضلية', '1,500'), Svc('حقن وريدي ومحاليل', '3,000'), Svc('تغيير جروح وضمادات', '2,500'), Svc('قياس ضغط وسكر', '1,000'), Svc('رعاية كبار السن (ساعة)', '2,000', on: false)];
  final tests = <Svc>[Svc('صورة دم كاملة (CBC)', '150'), Svc('سكر صائم', '80'), Svc('سكر تراكمي HbA1c', '250'), Svc('وظائف كبد', '300'), Svc('وظائف كلى', '280'), Svc('فحص ملاريا', '120', on: false)];
  final visitSlots = <int>{0, 2}, labSlots = <int>{0, 1};

  // Firebase live state shared with the patient and doctor applications.
  String remoteCenterId = '';
  StreamSubscription<List<Map<String, dynamic>>>? _remoteBookings, _remoteMembers, _remoteMemberships;
  StreamSubscription<Map<String, dynamic>?>? _remoteCenter;

  void clearDemoForLive() {
    _remoteBookings?.cancel();
    _remoteMembers?.cancel();
    _remoteMemberships?.cancel();
    _remoteCenter?.cancel();
    center = CenterProfile();
    me = null;
    members.clear();
    registry.clear();
    bookings.clear();
    joinReqs.clear();
    docs.clear();
    beds.clear();
    staff.clear();
    remoteCenterId = '';
    _bookingsLoaded = false;
    _bedsLoaded = false;
    _lastBeds = '';
    _lastBedsList = '';
    closedBeds.clear();
    notifyListeners();
  }

  /// يستعيد جلسة مستخدم المركز بعد نجاح الدخول بالبريد/Google + PIN.
  /// عضوية المركز محفوظة بمعرّف البريد، ولا تُمنح إلا إن كان uid المربوط فيها = uid الجلسة الحالية.
  Future<bool> restoreRemoteSession(String email) async {
    if (!Fb.on || Fb.uid == null || email.isEmpty) return false;
    try {
      final member = await Fb.centerMember(email);
      if (member == null || member['active'] == false) return false;
      final boundUid = (member['uid'] ?? '') as String;
      // لا نترك حساباً جديداً يستولي على عضوية غير مربوطة من تلقاء نفسه؛ الربط يتمّ في afterSignIn وتفرضه قواعد Firestore.
      if (boundUid.isEmpty || boundUid != Fb.uid) return false;
      final cid = (member['centerId'] ?? '') as String;
      if (cid.isEmpty) return false;
      final row = await Fb.getCenter(cid);
      if (row == null) return false;
      remoteCenterId = cid;
      center = CenterProfile(
        name: (row['name'] ?? '') as String,
        kind: ((row['kind'] ?? 1) as num).toInt(),
        lic: (row['lic'] ?? '') as String,
        state: ((row['state'] ?? 0) as num).toInt(),
        locality: (row['city'] ?? row['locality'] ?? '') as String,
        address: (row['address'] ?? '') as String,
        phone: (row['phone'] ?? '') as String,
        from: (row['from'] ?? '8:00 ص') as String,
        to: (row['to'] ?? '10:00 م') as String,
        status: ((row['status'] ?? 0) as num).toInt(),
        reqNo: (row['reqNo'] ?? '') as String,
        reason: (row['reason'] ?? '') as String,
        svc: <int>{for (final x in ((row['svc'] ?? const []) as List)) (x as num).toInt()},
        docAttached: ((row['licensePath'] ?? '') as String).isNotEmpty,
        regAt: ((row['regAt'] ?? 0) as num).toInt(),
      );
      me = Member(
        (member['name'] ?? '') as String,
        (member['phone'] ?? '') as String,
        ((member['role'] ?? 0) as num).toInt(),
        perms: <int>{for (final x in ((member['perms'] ?? const [0, 1, 2, 3]) as List)) (x as num).toInt()},
        active: member['active'] != false,
        email: email,
      );
      members
        ..clear()
        ..add(me!);
      // مع Firebase: لا أسرّة تجريبية. أسرّة المركز الحقيقية تُقرأ من وثيقة المركز.
      beds.clear();
      _bedsLoaded = false;
      _lastBeds = '';
      _lastBedsList = '';
      startRemoteSync();
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  void startRemoteSync() {
    if (!Fb.on || remoteCenterId.isEmpty) return;
    _remoteBookings?.cancel();
    _remoteMembers?.cancel();
    _remoteMemberships?.cancel();
    _remoteCenter?.cancel();
    _remoteCenter = Fb.watchCenter(remoteCenterId).listen((row) {
      if (row == null) return;
      _readHomeSvcs(row);
      _readOffers(row);
      _publishServed();
      _readClosed(row);
      _readBeds(row);
      if (row['homeSvcs'] is! List && !_seeded && ((row['svc'] ?? const []) as List).contains(2)) {
        _seeded = true;
        syncHomeSvcs();
      }
      center
        ..name = (row['name'] ?? center.name) as String
        ..status = ((row['status'] ?? center.status) as num).toInt()
        ..reason = (row['reason'] ?? center.reason) as String;
      notifyListeners();
    });
    _remoteBookings = Fb.bookingsOfCenter(remoteCenterId).listen((rows) {
      bookings
        ..clear()
        ..addAll([
          for (var i = 0; i < rows.length; i++)
            Booking(
              _bkId((rows[i]['id'] ?? '') as String, i),
              ((rows[i]['type'] ?? 0) as num).toInt(),
              (rows[i]['name'] ?? '') as String,
              (rows[i]['phone'] ?? '') as String,
              (rows[i]['title'] ?? '') as String,
              (rows[i]['when'] ?? '') as String,
              money(((rows[i]['price'] ?? 0) as num).toInt()),
              (rows[i]['extra'] ?? '') as String,
              status: (rows[i]['status'] ?? 'جديد') as String,
              svc: ((rows[i]['svc'] ?? 0) as num).toInt(),
            )
              ..fid = (rows[i]['id'] ?? '') as String
              ..note = (rows[i]['note'] ?? '') as String
              ..assigned = (rows[i]['assigned'] ?? '') as String
          ..lic = (rows[i]['doctorLic'] ?? '') as String
          ..dateIso = (rows[i]['dateIso'] ?? '') as String
          ..offerTitle = (rows[i]['offerTitle'] ?? '') as String
          ..offerDisc = ((rows[i]['disc'] ?? 0) as num).toInt()
          ..offers = rows[i]['offers'] is List ? [for (final x in rows[i]['offers'] as List) '$x'] : const <String>[],
        ]);
      _bookingsLoaded = true;
      _publishLoad();
      _syncBeds();
      _publishBeds();
      _publishServed();
      notifyListeners();
    });
    _remoteMembers = Fb.membersOfCenter(remoteCenterId).listen((rows) {
      final myUid = Fb.uid;
      final next = <Member>[];
      Member? mine;
      for (final r in rows) {
        final m = Member(
          (r['name'] ?? '') as String,
          (r['phone'] ?? '') as String,
          ((r['role'] ?? 1) as num).toInt(),
          perms: <int>{for (final x in ((r['perms'] ?? const [0, 1]) as List)) (x as num).toInt()},
          active: r['active'] != false,
          email: (r['email'] ?? '') as String,
        );
        next.add(m);
        // «أنا» = العضوية المربوطة بـ uid الجلسة الحالية فقط (لا بالبريد ولا بالهاتف).
        if (mine == null && myUid != null && (r['uid'] ?? '') == myUid) mine = m;
      }
      members
        ..clear()
        ..addAll(next);
      me = mine;
      notifyListeners();
    });
    _remoteMemberships = Fb.membershipsOfCenter(remoteCenterId).listen((rows) async {
      final nextDocs = <Doc>[];
      final nextReqs = <JoinReq>[];
      for (final row in rows) {
        final status = (row['status'] ?? '') as String;
        if (status == 'removed' || status == 'offApp') continue;
        final lic = (row['lic'] ?? '') as String;
        if (lic.isEmpty) continue;
        Map<String, dynamic> pData = row['doc'] is Map
            ? Map<String, dynamic>.from(row['doc'] as Map)
            : (await Fb.getDoctor(lic) ?? <String, dynamic>{});
        if (pData.isEmpty) continue;
        final p = DocProfile(
          lic,
          (pData['name'] ?? '') as String,
          (pData['spec'] ?? '') as String,
          (pData['quals'] ?? '') as String,
          '${pData['exp'] ?? 0}',
          gender: pData['female'] == true || ((pData['gender'] ?? 0) as num).toInt() == 1 ? 1 : 0,
          phone: '',
          verified: pData['verified'] == true,
          claimed: pData['claimed'] == true,
          grade: ((pData['grade'] ?? 1) as num).toInt().clamp(0, 1).toInt(),
        );
        // صورة من سجّلهم مركز ولم يفعّلوا حسابهم: تُقرأ من ملفهم العام مرة واحدة ثم تُحفظ في السجل المحلي.
        final known = registry.where((x) => x.lic == lic);
        if (known.isNotEmpty && known.first.photo != null) {
          p.photo = known.first.photo;
        } else if (!p.claimed) {
          try {
            p.photo = decodePhoto((await Fb.getDoctor(lic))?['photoB64']);
          } catch (_) {}
        }
        if (known.isNotEmpty) known.first.photo ??= p.photo;
        if (!registry.any((x) => x.lic == lic)) registry.add(p);
        final days = <int>{for (final x in ((row['days'] ?? const []) as List)) (x as num).toInt()};
        final fromMin = ((row['from'] ?? 480) as num).toInt();
        final toMin = ((row['to'] ?? 1080) as num).toInt();
        final price = money(((row['fee'] ?? 0) as num).toInt());
        if (status == 'requestedByDoctor') {
          nextReqs.add(JoinReq(p, price: price, wd: days, from: fmtTime(fromMin), to: fmtTime(toMin)));
        } else {
          nextDocs.add(Doc(
            p,
            price: price, cap: ((row['cap'] ?? 0) as num).toInt(),
            wd: days,
            from: fmtTime(fromMin),
            to: fmtTime(toMin),
            on: row['on'] != false && row['accepting'] != false,
            home: row['home'] == true,
            homePrice: money(((row['homePrice'] ?? 0) as num).toInt()),
            invited: status == 'invitedByCenter',
          ));
        }
      }
      docs
        ..clear()
        ..addAll(nextDocs);
      joinReqs
        ..clear()
        ..addAll(nextReqs);
      notifyListeners();
    });
  }

  Future<bool> loginRemote(String email) => restoreRemoteSession(email);

  /// بعد نجاح الدخول/التسجيل بالبريد أو Google: ماذا يفعل التطبيق؟
  ///   'member'   ← عضو فعّال في مركز، دخل
  ///   'new'      ← لا عضوية بهذا البريد (مدير يسجّل مركزاً جديداً)
  ///   'other'    ← عضوية هذا البريد مربوطة بحساب دخول آخر
  ///   'inactive' ← أوقف المدير هذا الحساب
  ///   'error'    ← تعذّر التحقق
  Future<String> afterSignIn(String email) async {
    final u = Fb.uid;
    if (!Fb.on || u == null) return 'error';
    try {
      if (await restoreRemoteSession(email)) return 'member';
      final member = await Fb.centerMember(email);
      if (member == null) return 'new';
      if (member['active'] == false) return 'inactive';
      final bound = (member['uid'] ?? '').toString();
      if (bound.isNotEmpty && bound != u) return 'other';
      if (bound.isEmpty) {
        // أول دخول لموظف مدعو: لا نربطه بالمركز قبل إثبات ملكيته للبريد.
        if (!TabibakAuth.emailVerified) return 'unverified';
        // موظف دعاه المدير بهذا البريد ودخل لأول مرة: نربط uid بعضويته.
        // قواعد Firestore يجب أن تشترط تطابق بريد الجلسة مع بريد العضوية (انظر ملاحظات التسليم).
        final memberId = (member['id'] ?? '').toString();
        if (memberId.isEmpty) return 'error';
        await Fb.saveMember(memberId, {'uid': u, 'email': email});
        return await restoreRemoteSession(email) ? 'member' : 'error';
      }
      return 'error';
    } catch (_) {
      return 'error';
    }
  }

  Future<void> persistMembership(Doc d, {String? status}) async {
    if (!Fb.on || remoteCenterId.isEmpty) return;
    final st = status ?? (d.invited ? 'invitedByCenter' : 'active');
    await Fb.setMembership('${d.lic}_$remoteCenterId', {
      'lic': d.lic,
      'centerId': remoteCenterId,
      'centerName': center.name,
      'status': st,
      'fee': parseNum(d.price),
        'cap': d.cap,
      'days': d.wd.toList()..sort(),
      'from': parseTime(d.from) ?? 480,
      'to': parseTime(d.to) ?? 1080,
      'kind': center.kind,
      'city': center.locality,
      'address': center.address,
      'centerPhone': center.phone,
      'home': d.home,
      'homePrice': parseNum(d.homePrice),
      'accepting': d.on,
      'on': d.on,
      if (st == 'invitedByCenter') 'initiatedBy': 'center',
      'doc': {
        'name': d.p.name,
        'spec': d.p.spec,
        'quals': d.p.quals,
        'exp': parseNum(d.p.exp),
        'female': d.p.gender == 1,
        'verified': d.p.verified,
        'claimed': d.p.claimed,
        'grade': d.p.grade,
      },
    });
  }

  Future<void> removeMembership(Doc d) async {
    if (!Fb.on || remoteCenterId.isEmpty) return;
    await Fb.setMembership('${d.lic}_$remoteCenterId', {'status': 'removed'});
  }

  DocProfile _p(String lic) => registry.firstWhere((p) => p.lic == lic);

  /// يحمّل مركزاً تجريبياً كاملاً (حجوزات وأخصائيون وأسرّة ومستخدمون).
  void loadDemo() {
    center = CenterProfile(name: 'مركز المسباح الطبي', kind: 1, lic: '8841', state: 0, locality: 'بحري', address: 'المسبح، شارع 15', phone: '+249 912 000 111', status: 1, reqNo: '20260001', docAttached: true);
    members
      ..clear()
      ..addAll([Member('إبراهيم الحاج', kDemoManager, 0, email: kDemoManagerEmail), Member('منى عثمان', kDemoReception, 1, email: kDemoReceptionEmail)]);
    demoPins[kDemoManagerEmail] = kDemoPin;
    demoPins[kDemoReceptionEmail] = kDemoPin;
    me = null;
    bookings
      ..clear()
      ..addAll([
        Booking(1, 0, 'محمد عبد الرحيم', '+249 912 345 678', 'كشف · د. أحمد محمد علي (باطنية)', 'السبت 18 أكتوبر · 6:30 م', '10,000', ''),
        Booking(2, 0, 'آمنة إبراهيم', '+249 923 111 222', 'كشف · د. سارة عبد الله (نساء وتوليد)', 'الأحد 19 أكتوبر · 6:00 م', '8,000', ''),
        Booking(3, 1, 'خالد يوسف', '+249 91 555 0101', 'حجز سرير ICU · 3 أيام', 'دخول السبت 18 أكتوبر', '45,000', 'ICU'),
        Booking(4, 2, 'فاطمة أحمد', '+249 99 888 7766', 'تمريض منزلي · حقن وريدي', 'الاثنين 20 أكتوبر · 9:00 ص', '3,000', 'الخرطوم - بحري - المسبح', svc: 1),
        Booking(5, 2, 'عمر حسن', '+249 90 321 4455', 'سحب عينات · صورة دم + سكر', 'الثلاثاء 21 أكتوبر · 8:00 ص', '730', 'أم درمان - الثورة', status: 'مؤكد', svc: 2),
        Booking(6, 0, 'ليلى محمود', '+249 92 444 3322', 'كشف · د. حسن محمود (أطفال)', 'الأحد 19 أكتوبر · 5:00 م', '7,500', '', status: 'مؤكد'),
        Booking(7, 1, 'سمير علي', '+249 91 777 6655', 'حجز سرير HDU · 2 أيام', 'دخول 12 أكتوبر', '24,000', 'HDU', status: 'مكتمل'),
        Booking(8, 2, 'نجلاء إبراهيم', '+249 91 222 3344', 'زيارة طبيب · طبيب عمومي', 'الأربعاء 22 أكتوبر · 5:00 م', '8,000', 'الخرطوم - شرق النيل - الرياض', svc: 0),
      ]);
    docs
      ..clear()
      ..addAll([
        Doc(_p('12345'), price: '10,000', wd: {0, 1, 2, 3, 4, 5}, from: '5:00 م', to: '8:00 م', home: true, homePrice: '15,000'),
        Doc(_p('23456'), price: '8,000', wd: {1, 2, 3, 4, 5}, from: '9:00 ص', to: '5:00 م', home: true),
        Doc(_p('34567'), price: '7,500', wd: {0, 1, 2, 3, 4}, from: '10:00 ص', to: '6:00 م', on: false),
        Doc(_p('89012'), price: '6,000', wd: {0, 1, 2, 3, 4}, from: '9:00 ص', to: '3:00 م', invited: true),
      ]);
    joinReqs
      ..clear()
      ..add(JoinReq(_p('45678'), price: '9,000', wd: {1, 3}, from: '4:00 م', to: '8:00 م'));
    beds
      ..clear()
      ..addAll([
        Bed('ICU', '101', '1', '15,000', 'جهاز تنفس · مونيتور'), Bed('ICU', '102', '1', '15,000', 'جهاز تنفس · مونيتور', free: false), Bed('ICU', '103', '1', '15,000', 'مونيتور'),
        Bed('HDU', '201', '2', '12,000', 'مونيتور · أكسجين'), Bed('HDU', '202', '2', '12,000', 'أكسجين'), Bed('CCU', '301', '3', '18,000', 'مونيتور قلب', free: false),
        Bed('عادية', '401', '4', '6,000', 'تكييف'), Bed('عادية', '402', '4', '6,000', 'تكييف'), Bed('عادية', '403', '4', '6,000', '', free: false),
      ]);
    staff
      ..clear()
      ..addAll(['أحمد عثمان · ممرض', 'هالة محمد · ممرضة', 'معتز علي · فني مختبر']);
    notifyListeners();
  }

  /// معرّفات الحجوزات ثابتة (بمعرّف Firestore) حتى لا تتبدّل أرقام الصفوف مع كل لقطة جديدة.
  final _bkIds = <String, int>{};
  int _bkId(String fid, int i) => fid.isEmpty ? i + 1 : _bkIds.putIfAbsent(fid, () => _bkIds.length + 1);

  /// النسخة الحيّة من الحجز (الشاشة قد تحمل كائناً قديماً بعد وصول لقطة جديدة من الخادم).
  Booking liveOf(Booking b) {
    if (b.fid.isEmpty) return b;
    for (final x in bookings) {
      if (x.fid == b.fid) return x;
    }
    return b;
  }

  /// حالة السرير تُشتقّ من الحجوزات: سرير مخصّص لحجز «مؤكد» مشغول، ويتحرر عند الإلغاء أو الرفض أو الإنهاء.
  void _syncBeds() {
    for (final b in bookings) {
      if (b.type != 1 || b.assigned.isEmpty) continue;
      for (final bed in beds.where((x) => 'سرير ${x.no}' == b.assigned)) {
        bed.free = b.status != 'مؤكد';
      }
    }
  }

  /// يرجع false إن لم يُطبَّق التغيير لأن المريض ألغى الحجز (لا يُعاد إحياء حجز ملغى).
  bool _seeded = false;
  String _lastLoad = '', _lastBeds = '', _lastBedsList = '';
  bool _bedsLoaded = false; // لا يُنشر شيء عن الأسرّة قبل قراءة المحفوظ من الخادم (حتى لا تُمحى بقائمة فارغة)
  final load = <String, int>{}; // 'رخصة الطبيب|تاريخ' → عدد الحجوزات الفعّالة
  final closed = <String>{}; // أيام أغلق المركز الحجز فيها (بقرار المركز)
  final _alerted = <String>{};
  bool _loadReady = false;

  Doc? _docOf(String lic) => docs.where((d) => d.lic == lic).firstOrNull;

  int get fullDays => load.entries.where((e) {
        final c = _docOf(e.key.split('|')[0])?.cap ?? 0;
        return c > 0 && e.value >= c;
      }).length;

  String _todayIso() {
    final n = DateTime.now();
    return '${n.year}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}';
  }

  /// تنبيه عند بلوغ الحد اليومي لأخصائي. لا يُغلق الحجز تلقائياً: القرار للمركز.
  void _alertFull(Map<String, int> m) {
    for (final e in m.entries) {
      final d = _docOf(e.key.split('|')[0]);
      if (d == null || d.cap <= 0 || e.value < d.cap) {
        _alerted.remove(e.key);
        continue;
      }
      if (!_alerted.add(e.key) || !_loadReady) continue;
      warn('وصل ${d.name} الحد اليومي (${d.cap} مريض) ليوم ${e.key.split('|')[1]}', action: SnackBarAction(label: 'إغلاق الحجز', onPressed: () => setClosed(e.key, true)));
    }
    if (docs.isNotEmpty) _loadReady = true;
  }

  void setClosed(String k, bool v) {
    v ? closed.add(k) : closed.remove(k);
    notifyListeners();
    if (!Fb.on || remoteCenterId.isEmpty) return;
    final today = _todayIso();
    Fb.saveCenter(remoteCenterId, {'closedDays': [for (final x in closed) if (x.split('|')[1].compareTo(today) >= 0) x]}).then<void>((_) {}, onError: (Object e) => warn('تعذّر حفظ إغلاق الحجز (${errWhy(e)}). حاول مرة أخرى.'));
  }

  /// أنواع الأسرّة التي أغلق المركز حجزها (ICU · HDU · CCU · عادية).
  final closedBeds = <String>{};
  final _bedAlerted = <String>{};
  bool _bedReady = false;

  void setBedClosed(String type, bool v) {
    v ? closedBeds.add(type) : closedBeds.remove(type);
    notifyListeners();
    _publishBeds();
    if (!Fb.on || remoteCenterId.isEmpty) return;
    Fb.saveCenter(remoteCenterId, {'closedBeds': closedBeds.toList()}).then<void>((_) {}, onError: (Object e) => warn('تعذّر حفظ إغلاق الأسرّة (${errWhy(e)}). حاول مرة أخرى.'));
  }

  /// طلبات سرير جديدة لم يردّ عليها المركز بعد (تُحجز من الأسرّة المعروضة حتى لا يزيد الطلب عن المتاح).
  int pendingBeds(String type) => bookings.where((b) => b.type == 1 && b.extra == type && b.status == 'جديد').length;

  /// المتاح فعلاً للمرضى: الأسرّة الشاغرة ناقص الطلبات المعلّقة.
  int availBeds(String type) {
    final n = beds.where((b) => b.type == type && b.free).length - pendingBeds(type);
    return n < 0 ? 0 : n;
  }

  /// يقرأ أسرّة المركز المحفوظة (bedsList). غياب الحقل = مركز بلا أسرّة بعد.
  void _readBeds(Map row) {
    final l = row['bedsList'];
    final parsed = <Bed>[
      if (l is List)
        for (final e in l)
          if (e is Map) Bed('${e['type'] ?? ''}', '${e['no'] ?? ''}', '${e['floor'] ?? ''}', '${e['price'] ?? ''}', '${e['equip'] ?? ''}', free: e['free'] != false),
    ];
    final sig = jsonEncode([for (final b in parsed) _bedMap(b)]);
    if (!_bedsLoaded || sig != _lastBedsList) {
      // لقطة مطابقة لما كتبناه للتوّ لا تُعيد بناء القائمة (حتى لا تتغيّر كائنات تُحرَّر الآن).
      beds
        ..clear()
        ..addAll(parsed);
      _lastBedsList = sig;
    }
    if (parsed.isEmpty && _lastBeds.isEmpty) _lastBeds = '[]'; // لا نكتب قائمة فارغة عند أول تحميل لمركز بلا أسرّة
    _bedsLoaded = true;
    notifyListeners();
    _publishBeds();
  }

  Map<String, dynamic> _bedMap(Bed b) => {'type': b.type, 'no': b.no, 'floor': b.floor, 'price': b.price, 'equip': b.equip, 'free': b.free};

  void _readClosed(Map row) {
    final cb = row['closedBeds'];
    if (cb is List) {
      closedBeds
        ..clear()
        ..addAll([for (final x in cb) '$x']);
    }
    final l = row['closedDays'];
    if (l is! List) return;
    closed
      ..clear()
      ..addAll([for (final x in l) '$x']);
  }

  /// يحفظ عدد الأسرّة الفارغة لكل نوع ليراها المرضى عند حجز سرير.
  void _publishBeds() {
    if (!Fb.on || remoteCenterId.isEmpty || !_bedsLoaded) return;
    final by = <String, List<Bed>>{};
    for (final b in beds) {
      (by[b.type] ??= <Bed>[]).add(b);
    }
    final list = [for (final e in by.entries) {'type': e.key, 'price': parseNum(e.value.first.price), 'free': availBeds(e.key), 'total': e.value.length, 'closed': closedBeds.contains(e.key)}];
    // تنبيه عند اكتمال أسرّة نوع ما (القرار بعدها للمركز: إغلاق الحجز أو الانتظار).
    for (final e in by.entries) {
      if (availBeds(e.key) > 0) {
        _bedAlerted.remove(e.key);
      } else if (_bedAlerted.add(e.key) && _bedReady && !closedBeds.contains(e.key)) {
        warn('اكتملت أسرّة ${e.key}', action: SnackBarAction(label: 'إغلاق الحجز', onPressed: () => setBedClosed(e.key, true)));
      }
    }
    if (beds.isNotEmpty && bookings.isNotEmpty) _bedReady = true;
    final saved = [for (final b in beds) _bedMap(b)];
    final sig = jsonEncode(list), sig2 = jsonEncode(saved);
    if (sig == _lastBeds && sig2 == _lastBedsList) return;
    _lastBeds = sig;
    _lastBedsList = sig2;
    // bedsList: أسرّة المركز بتفاصيلها (يقرؤها المركز) · bedsAvail: ملخّص المتاح الذي يراه المرضى.
    Fb.saveCenter(remoteCenterId, {'bedsAvail': list, 'bedsList': saved}).then<void>((_) {}, onError: (Object e) {
      _lastBeds = '';
      _lastBedsList = '';
      warn('تعذّر حفظ الأسرّة (${errWhy(e)}). حاول مرة أخرى.');
    });
  }

  /// يجمّع الحجوزات الفعّالة لكل طبيب في كل يوم ويحفظها في وثيقة المركز ليعرف المرضى الأماكن المتبقية.
  void _publishLoad() {
    if (!Fb.on || remoteCenterId.isEmpty) return;
    final n = DateTime.now();
    final today = '${n.year}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}';
    final m = <String, int>{};
    for (final b in bookings) {
      if (b.type != 0 || b.lic.isEmpty || b.dateIso.isEmpty || b.dateIso.compareTo(today) < 0) continue;
      if (b.status == 'ملغي' || b.status == 'مرفوض') continue;
      final k = '${b.lic}|${b.dateIso}';
      m[k] = (m[k] ?? 0) + 1;
    }
    load
      ..clear()
      ..addAll(m);
    _alertFull(m);
    final list = [for (final e in m.entries) {'lic': e.key.split('|')[0], 'd': e.key.split('|')[1], 'n': e.value}];
    final sig = jsonEncode(list);
    if (sig == _lastLoad) return;
    _lastLoad = sig;
    Fb.saveCenter(remoteCenterId, {'load': list}).then<void>((_) {}, onError: (Object e) => _lastLoad = '');
  }
  final offers = <Offer>[];

  void _readOffers(Map row) {
    final l = row['offers'];
    if (l is! List) return;
    offers
      ..clear()
      ..addAll([for (final m in l) if (m is Map) Offer(((m['pct'] ?? 0) as num).toInt(), ((m['from'] ?? 0) as num).toInt(), ((m['to'] ?? 0) as num).toInt(), on: m['on'] == true, scope: m['scope'] is List ? {for (final x in m['scope'] as List) (x as num).toInt()} : {1}, title: '${m['title'] ?? ''}', minOrder: ((m['minOrder'] ?? 0) as num).toInt(), maxDisc: ((m['maxDisc'] ?? 0) as num).toInt(), newOnly: m['newOnly'] == true, id: '${m['id'] ?? 'o${m['from'] ?? 0}'}', docs: m['docs'] is List ? [for (final x in m['docs'] as List) '$x'] : null, needDoc: '${m['needDoc'] ?? ''}', luckyN: ((m['luckyN'] ?? 0) as num).toInt(), luckyPct: ((m['luckyPct'] ?? 100) as num).toInt(), served: ((m['served'] ?? 0) as num).toInt())]);
  }

  bool _bookingsLoaded = false;

  /// يحسب لكل عرض عدد الحجوزات الفعّالة التي انطبقت عليها شروطه ويحفظه في العرض،
  /// فيعرف تطبيق المرضى أيّ حجز هو «العميل رقم N». يُحسب من تطبيق المركز أثناء فتحه؛
  /// للدقة الكاملة عند الحجز المتزامن يلزم عدّاد على الخادم (Cloud Function).
  void _publishServed() {
    if (!_bookingsLoaded || !Fb.on || remoteCenterId.isEmpty) return;
    var changed = false;
    for (final o in offers) {
      final n = bookings.where((b) => b.offers.contains(o.id) && b.status != 'ملغي' && b.status != 'مرفوض').length;
      if (n != o.served) {
        o.served = n;
        changed = true;
      }
    }
    if (changed) {
      notifyListeners();
      syncOffers();
    }
  }

  void syncOffers() {
    if (!Fb.on || remoteCenterId.isEmpty) return;
    Fb.saveCenter(remoteCenterId, {'offers': [for (final o in offers) o.toMap()]}).then<void>((_) {}, onError: (Object e) => warn('تعذّر حفظ العروض (${errWhy(e)}). حاول مرة أخرى.'));
  }

  void warn(String m, {SnackBarAction? action}) => noticeKey.currentState?..hideCurrentSnackBar()..showSnackBar(SnackBar(content: Text(m), action: action, duration: Duration(seconds: action == null ? 4 : 10)));

  /// يقرأ تفعيل الخدمات المنزلية وأسعارها من وثيقة المركز.
  void _readHomeSvcs(Map row) {
    final l = row['homeSvcs'];
    if (l is! List) return;
    for (var i = 0; i < l.length && i < svcs.length; i++) {
      final m = l[i];
      if (m is! Map) continue;
      svcs[i].on = m['on'] == true;
      final p = (m['price'] as num?)?.toInt();
      if (p != null && p > 0) svcs[i].price = money(p);
    }
  }

  /// يحفظ تفعيل الخدمات المنزلية وأسعارها ليراها تطبيق المرضى.
  void syncHomeSvcs() {
    if (!Fb.on || remoteCenterId.isEmpty) return;
    Fb.saveCenter(remoteCenterId, {'homeSvcs': [for (final x in svcs) {'name': x.name, 'price': parseNum(x.price).toInt(), 'on': x.on}]}).then<void>((_) {}, onError: (Object e) => warn('تعذّر حفظ إعدادات الخدمات المنزلية (${errWhy(e)}). حاول مرة أخرى.'));
  }

  bool set(Booking b, String s, {String note = '', String who = ''}) {
    final live = liveOf(b);
    if (live.status == 'ملغي' && s != 'ملغي') return false;
    final old = [for (final x in {b, live}) [x, x.status, x.note, x.assigned]];
    for (final x in {b, live}) {
      x.status = s;
      x.note = note;
      x.assigned = who;
    }
    if (Fb.on && b.fid.isNotEmpty) {
      Fb.updateBooking(b.fid, {'status': s, 'note': note, 'assigned': who}).timeout(const Duration(seconds: 15)).then<void>((_) {}, onError: (Object e) {
        if (e is TimeoutException) {
          warn('الشبكة ضعيفة. سيصل التحديث عند عودة الاتصال.');
          return;
        }
        for (final o in old) {
          final x = o[0] as Booking;
          x.status = o[1] as String;
          x.note = o[2] as String;
          x.assigned = o[3] as String;
        }
        warn('تعذّر حفظ التحديث، أُعيد الحجز لحالته السابقة. حاول مرة أخرى.');
        notifyListeners();
      });
    }
    notifyListeners();
    return true;
  }

  void ping() {
    notifyListeners();
    _publishBeds();
  }

  // ── الحساب والصلاحيات ──
  Member? memberByEmail(String email) {
    for (final m in members) {
      if (m.email == email) return m;
    }
    return null;
  }

  Member? get manager {
    for (final m in members) {
      if (m.role == 0) return m;
    }
    return null;
  }

  Member? get reception {
    for (final m in members) {
      if (m.role == 1) return m;
    }
    return null;
  }

  bool get isManager => me == null || me!.role == 0;

  /// صلاحية المستخدم الحالي: 0 حجوزات · 1 أسرّة · 2 أخصائيون وخدمات · 3 تقارير. المدير يملك الكل.
  bool can(int perm) {
    final m = me;
    return m == null || m.role == 0 || m.perms.contains(perm);
  }

  String newReq() => '${DateTime.now().year}${1000 + Random().nextInt(9000)}';

  /// تسجيل مركز جديد: يبدأ بلا حجوزات ولا أخصائيين ولا أسرّة. (في الإنتاج: طلب إلى الخادم.)
  void register(CenterProfile c, Member mgr, Member? rec) {
    bookings.clear();
    docs.clear();
    beds.clear();
    staff.clear();
    joinReqs.clear();
    members
      ..clear()
      ..add(mgr);
    if (rec != null) members.add(rec);
    center = c;
    me = mgr;
    notifyListeners();
  }

  /// إعادة إرسال طلب مرفوض بعد تعديل بياناته.
  void resubmit(CenterProfile c, String mgrName, Member? rec) {
    center = c;
    final m = manager;
    if (m != null) m.name = mgrName;
    members.removeWhere((x) => x.role == 1);
    if (rec != null) members.add(rec);
    notifyListeners();
  }

  /// حذف حساب المركز وكل بياناته (متطلب متاجر التطبيقات). في الإنتاج يُنفَّذ على الخادم.
  void deleteAccount() {
    bookings.clear();
    docs.clear();
    beds.clear();
    staff.clear();
    joinReqs.clear();
    members.clear();
    center = CenterProfile();
    me = null;
    notifyListeners();
  }

  // ── سجل الأخصائيين ──
  /// يبحث برقم التسجيل في المجلس الطبي. يرجع null إن لم يكن مسجّلاً في طبيبك.
  DocProfile? lookup(String raw) {
    final n = normLic(raw);
    if (n == null) return null;
    for (final p in registry) {
      if (p.lic == n) return p;
    }
    return null;
  }

  /// ارتباط هذا المركز بالأخصائي إن كان مضافاً.
  Doc? linked(DocProfile p) {
    for (final d in docs) {
      if (d.p.lic == p.lic) return d; // بالرقم لا بالمرجع، حتى يصحّ بعد جلب البيانات من الخادم
    }
    return null;
  }

  /// من يستخدم هذا الرقم؟ يرجع اسمه (أخصائي في السجل أو مستخدم في المركز) أو null إن كان حرّاً.
  String? phoneOwner(String phone, {DocProfile? except}) {
    for (final p in registry) {
      if (p.phone == phone && !identical(p, except) && p.lic != except?.lic) return p.name;
    }
    for (final m in members) {
      if (m.phone == phone) return '${m.name} · مستخدم في المركز';
    }
    return null;
  }

  /// هل للأخصائي حجوزات قادمة (جديدة أو مؤكدة)؟ ملاحظة: الحجز لا يحمل رقم الأخصائي بعد، فالمطابقة بالاسم داخل العنوان.
  bool hasUpcoming(Doc d) => bookings.any((b) => b.type != 1 && (b.status == 'جديد' || b.status == 'مؤكد') && b.title.contains(d.name));

  /// الفريق المتاح لتكليفه بطلب خدمة منزلية: 1 ممرضون · 2 فنيو مختبر (زيارة الطبيب بلا تكليف)
  List<String> team(int svc) => staff.where((x) => x.contains(svc == 1 ? 'ممرض' : 'مختبر')).toList();
  int get fresh => bookings.where((b) => b.status == 'جديد').length;
  int get freeBeds => beds.where((b) => b.free).length;
  int get revenue => bookings.where((b) => b.status == 'مؤكد' || b.status == 'مكتمل').fold<int>(0, (a, b) => a + parseNum(b.price));
}

final db = Db();
const kTypes = ['حجز طبيب', 'حجز سرير', 'خدمة منزلية'];
const kTypeIcons = [Icons.medical_services_rounded, Icons.bed_rounded, Icons.home_rounded];
const kBedTypes = ['ICU', 'HDU', 'CCU', 'عادية'];
const kHomeNames = ['زيارة طبيب', 'تمريض منزلي', 'سحب عينات'];
const kHomeIcons = [Icons.medical_services_rounded, Icons.vaccines_rounded, Icons.bloodtype_rounded];
const kWho = ['طبيب', 'ممرض', 'فني مختبر'];

// ═══════════════ Shell ═══════════════
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Fb.init();
  if (Fb.on) {
    db.clearDemoForLive();
    // استعادة الجلسة: مستخدم Firebase الحالي (بريد/Google + PIN) ← عضوية مركزه.
    final email = normEmail(FirebaseAuth.instance.currentUser?.email ?? '');
    if (Fb.uid != null && email != null) {
      await db.restoreRemoteSession(email);
    }
  }
  runApp(MaterialApp(
      scaffoldMessengerKey: noticeKey,
    debugShowCheckedModeBanner: false,
    title: 'طبيبك للمراكز',
    theme: ThemeData(useMaterial3: true, colorSchemeSeed: kRed, scaffoldBackgroundColor: Colors.white, textTheme: GoogleFonts.cairoTextTheme(ThemeData.light().textTheme)),
    builder: (c, child) => Directionality(textDirection: TextDirection.rtl, child: child!),
    home: db.me == null ? const LoginScreen() : homeFor(),
  ));
}

const roots = <Widget>[HomeScreen(), BookingsScreen(), ManageScreen(), AccountScreen()];

class Nav extends StatelessWidget {
  const Nav(this.i, {super.key});
  final int i;
  static const items = [(Icons.dashboard_rounded, 'الرئيسية'), (Icons.event_note_rounded, 'الحجوزات'), (Icons.apps_rounded, 'الإدارة'), (Icons.person_rounded, 'حسابي')];
  @override
  Widget build(BuildContext context) => Container(
        decoration: const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.vertical(top: Radius.circular(26)), boxShadow: [BoxShadow(color: Color(0x14000000), blurRadius: 18, offset: Offset(0, -4))]),
        child: SafeArea(
          top: false,
          child: Row(children: [
            for (var k = 0; k < items.length; k++)
              Expanded(
                child: InkWell(
                  onTap: () {
                    if (k != i) Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => roots[k]), (r) => false);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Icon(items[k].$1, color: k == i ? kRed : kGrey),
                      Text(items[k].$2, style: t(10.5, w: k == i ? FontWeight.w800 : FontWeight.w500, c: k == i ? kRed : kGrey)),
                    ]),
                  ),
                ),
              ),
          ]),
        ),
      );
}

/// Red header + rounded sheet. [nav] != null => root page (no back arrow, bottom nav).
class RPage extends StatelessWidget {
  const RPage(this.title, {super.key, required this.body, this.nav, this.action, this.bottom});
  final String title;
  final Widget body;
  final int? nav;
  final Widget? action, bottom;
  @override
  Widget build(BuildContext context) => Scaffold(
        body: Container(
          decoration: const BoxDecoration(gradient: kGrad),
          child: Column(children: [
            SafeArea(
              bottom: false,
              child: SizedBox(
                height: 60,
                child: Row(children: [
                  SizedBox(width: 56, child: action),
                  Expanded(child: Text(title, textAlign: TextAlign.center, style: t(20, w: FontWeight.w800, c: Colors.white))),
                  SizedBox(
                    width: 56,
                    child: nav != null ? null : IconButton(onPressed: () => Navigator.maybePop(context), icon: const Icon(Icons.chevron_left_rounded, color: Colors.white, size: 36, textDirection: TextDirection.ltr)),
                  ),
                ]),
              ),
            ),
            Expanded(
              child: Container(
                clipBehavior: Clip.antiAlias,
                decoration: const BoxDecoration(color: kBg, borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
                child: Column(children: [Expanded(child: body), if (bottom != null) bottom!, if (nav != null) Nav(nav!)]),
              ),
            ),
          ]),
        ),
      );
}

// ═══════════════ 1. Auth — Login (بريد/Google + PIN) · Register · Pending ═══════════════
Widget authHeader(String sub, {IconData icon = Icons.local_hospital_rounded, String title = 'طبيبك', double size = 34, double h = 250}) => Container(
      height: h, width: double.infinity,
      decoration: const BoxDecoration(gradient: kGrad, borderRadius: BorderRadius.vertical(bottom: Radius.circular(80))),
      child: SafeArea(
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(icon, color: Colors.white, size: 58),
          Text(title, style: t(size, w: FontWeight.w900, c: Colors.white)),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: Text(sub, textAlign: TextAlign.center, style: t(13, w: FontWeight.w500, c: Colors.white))),
        ]),
      ),
    );

/// بعد نجاح الدخول: المركز المعتمد → الرئيسية، وإلا شاشة حالة الطلب.
void enterApp(BuildContext c, Member m) {
  db.me = m;
  final Widget w = homeFor();
  Navigator.pushAndRemoveUntil(c, MaterialPageRoute(builder: (_) => w), (r) => false);
}

void logout(BuildContext c) {
  if (Fb.on) {
    Fb.signOut();
    TabibakAuth.signOut();
    db.clearDemoForLive();
  } else {
    db.me = null;
  }
  Navigator.pushAndRemoveUntil(c, MaterialPageRoute(builder: (_) => const LoginScreen()), (r) => false);
}

// ── Login / حساب جديد: بريد أو Google + رمز PIN من 6 أرقام (نفس طريقة تطبيق الطبيب — بلا OTP ولا SMS) ──
// الهوية = حساب Firebase (بريد/Google + PIN عبر TabibakAuth). عضوية المركز محفوظة بمعرّف البريد وتُربط بـ uid الجلسة.
// الهاتف للتواصل فقط ولا يُستخدم للدخول.
const _kSub = Color(0xFF4B5873);

class GoogleAccount {
  const GoogleAccount(this.email);
  final String email;
}

/// اختيار حساب Google. مع Firebase: نافذة Google الحقيقية عبر TabibakAuth.pickGoogle (tabibak_auth.dart).
/// بدونه (عرض محلي): محاكاة تطلب عنوان Gmail ولا تتصل بـGoogle.
Future<GoogleAccount?> pickGoogleAccount(BuildContext c) async {
  if (Fb.on) {
    final r = await TabibakAuth.pickGoogle();
    if (!r.ok && c.mounted) snack(c, r.error ?? 'تعذّر اختيار حساب Google');
    final e = r.email;
    return r.ok && e != null ? GoogleAccount(e) : null;
  }
  return showDialog<GoogleAccount>(context: c, builder: (_) => const _GoogleSimDialog());
}

class _GoogleSimDialog extends StatefulWidget {
  const _GoogleSimDialog();
  @override
  State<_GoogleSimDialog> createState() => _GoogleSimDialogState();
}

class _GoogleSimDialogState extends State<_GoogleSimDialog> {
  final ctl = TextEditingController();
  String? err;

  @override
  void dispose() {
    ctl.dispose();
    super.dispose();
  }

  void ok() {
    final e = normEmail(ctl.text);
    if (e == null || !(e.endsWith('@gmail.com') || e.endsWith('@googlemail.com'))) {
      setState(() => err = 'أدخل عنوان Gmail صحيحاً (name@gmail.com)');
      return;
    }
    Navigator.pop(context, GoogleAccount(e));
  }

  @override
  Widget build(BuildContext context) => Dialog(
        backgroundColor: Colors.white,
        insetPadding: const EdgeInsets.symmetric(horizontal: 28),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            tile(Icons.account_circle_rounded, size: 60),
            gap(14),
            Text('المتابعة عبر Google', textAlign: TextAlign.center, style: t(17)),
            gap(6),
            Text('وضع المحاكاة: اكتب عنوان Gmail. في النسخة الفعلية تظهر نافذة اختيار حساب Google.', textAlign: TextAlign.center, style: t(13, w: FontWeight.w500, c: kGrey, h: 1.6)),
            fld('عنوان Gmail', ctl, hint: 'name@gmail.com', kb: TextInputType.emailAddress, ltr: true, onChanged: (_) {
              if (err != null) setState(() => err = null);
            }),
            if (err != null) Padding(padding: const EdgeInsets.only(top: 5), child: Align(alignment: AlignmentDirectional.centerStart, child: Text(err!, style: t(11.5, w: FontWeight.w600, c: kRed)))),
            gap(18),
            btn('متابعة', ok, h: 48),
            gap(10),
            btn('إلغاء', () => Navigator.pop(context), outline: true, h: 46),
          ]),
        ),
      );
}

/// حقل رمز PIN: 6 أرقام مخفية مع زر إظهار (نسخة من تطبيق الطبيب).
class PinField extends StatefulWidget {
  const PinField(this.label, {super.key, required this.controller, this.error, this.onChanged});
  final String label;
  final TextEditingController controller;
  final String? error;
  final ValueChanged<String>? onChanged;
  @override
  State<PinField> createState() => _PinFieldState();
}

class _PinFieldState extends State<PinField> {
  bool hide = true;
  @override
  Widget build(BuildContext context) {
    final e = widget.error;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(padding: const EdgeInsets.only(top: 14, bottom: 7), child: Text(widget.label, style: t(12.5, c: _kSub))),
      Container(
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16), border: Border.all(color: e != null ? kRed : kLine, width: e != null ? 1.5 : 1)),
        child: TextField(
          controller: widget.controller,
          obscureText: hide,
          enableSuggestions: false,
          autocorrect: false,
          keyboardType: TextInputType.number,
          inputFormatters: [digitsFmt, LengthLimitingTextInputFormatter(6)],
          onChanged: widget.onChanged,
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.left,
          style: t(18, w: FontWeight.w700).copyWith(letterSpacing: 6),
          decoration: InputDecoration(
            border: InputBorder.none,
            hintText: '••••••',
            hintStyle: t(16, w: FontWeight.w500, c: kGrey).copyWith(letterSpacing: 6),
            prefixIcon: const Icon(Icons.lock_outline_rounded, color: kGrey, size: 20),
            suffixIcon: IconButton(
              tooltip: hide ? 'إظهار الرمز' : 'إخفاء الرمز',
              icon: Icon(hide ? Icons.visibility_off_outlined : Icons.visibility_outlined, color: kGrey, size: 20),
              onPressed: () => setState(() => hide = !hide),
            ),
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          ),
        ),
      ),
      if (e != null) Padding(padding: const EdgeInsets.only(top: 5, right: 4), child: Text(e, style: t(11.5, w: FontWeight.w600, c: kRed))),
    ]);
  }
}

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final em = TextEditingController();
  final pinC = TextEditingController();
  final pin2C = TextEditingController();
  bool signInMode = true, busy = false;
  String? gEmail; // بريد Google الموثّق (إن اختار المتابعة عبر Google)
  String? eEmail, ePin, ePin2, err;

  @override
  void dispose() {
    em.dispose();
    pinC.dispose();
    pin2C.dispose();
    super.dispose();
  }

  void setMode(bool signIn) {
    if (busy || signIn == signInMode) return;
    FocusScope.of(context).unfocus();
    if (Fb.on) TabibakAuth.clearGoogleSelection();
    setState(() {
      signInMode = signIn;
      gEmail = null;
      pinC.clear();
      pin2C.clear();
      err = eEmail = ePin = ePin2 = null;
    });
  }

  // ───── Google ─────
  Future<void> google() async {
    if (busy) return;
    FocusScope.of(context).unfocus();
    final g = await pickGoogleAccount(context);
    if (g == null || !mounted) return;
    setState(() {
      gEmail = g.email;
      em.text = g.email;
      eEmail = err = null;
    });
  }

  void unlinkGoogle() {
    if (Fb.on) TabibakAuth.clearGoogleSelection();
    setState(() {
      gEmail = null;
      em.clear();
    });
  }

  // ───── بعد نجاح Firebase Auth (دخول أو تسجيل): عضو مركز ← الرئيسية، بلا عضوية ← تسجيل مركز جديد ─────
  Future<void> _enter(String email, {required bool signUp}) async {
    final res = await db.afterSignIn(email);
    if (!mounted) return;
    final m = db.me;
    if (res == 'member' && m != null) {
      snack(context, 'تم الدخول');
      enterApp(context, m);
      return;
    }
    if (res == 'new') {
      if (!signUp) snack(context, 'لا يوجد مركز مرتبط بهذا البريد. أكمل تسجيل مركزك.');
      Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => RegisterWizard(email)), (r) => false);
      return;
    }
    if (res == 'unverified') {
      final r = await TabibakAuth.sendVerification();
      await Fb.signOut();
      await TabibakAuth.signOut();
      if (!mounted) return;
      setState(() {
        signInMode = true;
        gEmail = null;
        pinC.clear();
        pin2C.clear();
        err = r.error;
      });
      if (r.ok) notice('أكّد بريدك', 'أرسلنا رابط تحقق إلى $email. افتحه ثم ارجع وسجّل الدخول. إن لم تجده راجع الرسائل غير المرغوبة.');
      return;
    }
    // لا نترك جلسة Firebase مفتوحة بلا عضوية صالحة.
    await Fb.signOut();
    await TabibakAuth.signOut();
    if (!mounted) return;
    setState(() => err = switch (res) {
          'inactive' => 'تم إيقاف هذا الحساب من مدير المركز.',
          'other' => 'عضوية هذا البريد مربوطة بحساب دخول آخر. تواصل مع مدير المركز أو الدعم.',
          _ => 'تعذّر التحقق من حسابك. تحقق من الاتصال وحاول مجدداً.',
        });
  }

  // ───── حساب جديد: بريد/Google + PIN (مدير مركز جديد، أو موظف أضافه المدير بنفس البريد) ─────
  Future<void> register() async {
    if (busy) return;
    FocusScope.of(context).unfocus();
    final email = normEmail(em.text);
    final pin = latin(pinC.text), pin2 = latin(pin2C.text);
    setState(() {
      eEmail = email == null ? 'أدخل بريداً إلكترونياً صحيحاً (مثال: name@gmail.com)' : null;
      ePin = isPin(pin) ? null : 'رمز PIN يتكوّن من 6 أرقام';
      ePin2 = !isPin(pin) || pin == pin2 ? null : 'رمز PIN غير متطابق';
      err = null;
    });
    if (email == null || !isPin(pin) || pin != pin2) return;
    if (!Fb.on) {
      _demoSignUp(email, pin);
      return;
    }
    setState(() => busy = true);
    try {
      final r = await TabibakAuth.signUp(email, pin, google: gEmail != null);
      if (!r.ok) {
        if (mounted) setState(() => err = r.error);
        return;
      }
      await _enter(email, signUp: true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  // ───── الدخول: بريد/Google + PIN ─────
  Future<void> signIn() async {
    if (busy) return;
    FocusScope.of(context).unfocus();
    final email = normEmail(em.text);
    final pin = latin(pinC.text);
    setState(() {
      eEmail = email == null ? 'أدخل بريداً إلكترونياً صحيحاً' : null;
      ePin = isPin(pin) ? null : 'أدخل رمز PIN من 6 أرقام';
      err = null;
    });
    if (email == null || !isPin(pin)) return;
    if (!Fb.on) {
      _demoSignIn(email, pin);
      return;
    }
    setState(() => busy = true);
    try {
      final r = await TabibakAuth.signIn(email, pin);
      if (!r.ok) {
        if (mounted) {
          setState(() {
            err = r.error;
            pinC.clear();
          });
        }
        return;
      }
      await _enter(email, signUp: false);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  // ───── نسيت رمز PIN: Firebase يرسل إلى البريد رابط تعيين رمز جديد ─────
  Future<void> forgotPin() async {
    if (busy) return;
    FocusScope.of(context).unfocus();
    final email = normEmail(em.text);
    if (email == null) {
      setState(() => eEmail = 'اكتب بريدك أولاً ثم اضغط «نسيت رمز PIN؟»');
      return;
    }
    if (!Fb.on) {
      snack(context, 'وضع العرض لا يرسل بريداً. رمز الحسابات التجريبية: $kDemoPin');
      return;
    }
    setState(() {
      busy = true;
      eEmail = ePin = err = null;
    });
    String? fail;
    try {
      await FirebaseAuth.instance.setLanguageCode('ar');
      await FirebaseAuth.instance.sendPasswordResetEmail(email: email);
    } on FirebaseAuthException catch (e) {
      // لا نكشف للمستخدم إن كان البريد مسجّلاً أم لا.
      if (e.code != 'user-not-found') {
        fail = switch (e.code) {
          'too-many-requests' => 'محاولات كثيرة. انتظر قليلاً ثم حاول مجدداً.',
          'network-request-failed' => 'تحقق من الاتصال بالإنترنت ثم حاول مجدداً.',
          _ => 'تعذّر إرسال الرسالة. حاول مجدداً.',
        };
      }
    } catch (_) {
      fail = 'تعذّر إرسال الرسالة. حاول مجدداً.';
    }
    if (!mounted) return;
    setState(() {
      busy = false;
      err = fail;
    });
    if (fail != null) return;
    pinC.clear();
    await notice('راجع بريدك', 'إن كان $email مسجّلاً فستصله رسالة فيها رابط. افتحه واكتب رمزاً جديداً من 6 أرقام إنجليزية (0-9)، ثم ارجع وسجّل الدخول. إن لم تجدها راجع الرسائل غير المرغوبة.');
  }

  Future<void> notice(String title, String body) => showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          backgroundColor: Colors.white,
          title: Text(title, style: t(17)),
          content: Text(body, style: t(13, w: FontWeight.w500, c: kGrey, h: 1.7)),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: Text('حسناً', style: t(14, c: kRed)))],
        ),
      );

  // ───── العرض المحلي (بدون Firebase): حسابات في الذاكرة فقط ─────
  void _demoSignIn(String email, String pin) {
    final saved = db.demoPins[email];
    if (saved == null) {
      setState(() => eEmail = 'هذا البريد غير مسجّل. اختر «حساب جديد».');
      return;
    }
    if (saved != pin) {
      setState(() {
        err = 'رمز PIN غير صحيح';
        pinC.clear();
      });
      return;
    }
    final m = db.memberByEmail(email);
    if (m == null) {
      Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => RegisterWizard(email)), (r) => false);
      return;
    }
    if (!m.active) {
      setState(() => err = 'تم إيقاف هذا الحساب من مدير المركز');
      return;
    }
    snack(context, 'تم الدخول');
    enterApp(context, m);
  }

  void _demoSignUp(String email, String pin) {
    if (db.demoPins.containsKey(email)) {
      setState(() => eEmail = 'هذا البريد مسجّل مسبقاً. اختر «لدي حساب».');
      return;
    }
    db.demoPins[email] = pin;
    final m = db.memberByEmail(email);
    if (m != null) {
      if (!m.active) {
        setState(() => err = 'تم إيقاف هذا الحساب من مدير المركز');
        return;
      }
      snack(context, 'تم إنشاء حسابك وأنت مضاف في المركز');
      enterApp(context, m);
      return;
    }
    Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => RegisterWizard(email)), (r) => false);
  }

  void demo(String email) => setState(() {
        signInMode = true;
        gEmail = null;
        em.text = email;
        pinC.text = kDemoPin;
        err = eEmail = ePin = null;
      });

  // ───── الواجهة ─────
  Widget modeTab(String text, IconData icon, bool on, VoidCallback tap) => Expanded(
        child: Semantics(
          button: true,
          selected: on,
          label: text,
          excludeSemantics: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: tap,
            child: Container(
              height: 44,
              decoration: BoxDecoration(
                color: on ? Colors.white : Colors.transparent,
                borderRadius: BorderRadius.circular(14),
                boxShadow: on ? const [BoxShadow(color: Color(0x1A1B2A4A), blurRadius: 10, offset: Offset(0, 3))] : null,
              ),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(icon, size: 18, color: on ? kRed : kGrey),
                const SizedBox(width: 6),
                Text(text, style: t(13.5, c: on ? kRed : kGrey)),
              ]),
            ),
          ),
        ),
      );

  Widget modeToggle() => Container(
        height: 52,
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(color: kChip, borderRadius: BorderRadius.circular(18)),
        child: Row(children: [
          modeTab('لدي حساب', Icons.login_rounded, signInMode, () => setMode(true)),
          modeTab('حساب جديد', Icons.person_add_alt_1_rounded, !signInMode, () => setMode(false)),
        ]),
      );

  Widget errText(String? e) => e == null ? const SizedBox.shrink() : Padding(padding: const EdgeInsets.only(top: 5, right: 4), child: Text(e, style: t(11.5, w: FontWeight.w600, c: kRed)));

  Widget googleBtn() => Semantics(
        button: true,
        label: signInMode ? 'الدخول عبر Google' : 'المتابعة عبر Google',
        excludeSemantics: true,
        child: GestureDetector(
          onTap: google,
          child: Container(
            height: 54,
            width: double.infinity,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16), border: Border.all(color: kLine, width: 1.5)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text('G', style: t(22, c: const Color(0xFF3B6EF5), h: 1.1)),
              const SizedBox(width: 10),
              Text(signInMode ? 'الدخول عبر Google' : 'المتابعة عبر Google', style: t(14)),
            ]),
          ),
        ),
      );

  Widget googleLinked() => Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(color: kGreenBg, borderRadius: BorderRadius.circular(16)),
        child: Row(children: [
          const Icon(Icons.check_circle_rounded, color: kGreen, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('تم التحقق عبر Google', style: t(12.5, c: kGreen)),
              Text(gEmail ?? '', textDirection: TextDirection.ltr, style: t(12, w: FontWeight.w600, c: _kSub)),
            ]),
          ),
          GestureDetector(onTap: unlinkGoogle, child: Padding(padding: const EdgeInsets.all(6), child: Text('تغيير', style: t(12.5, c: kRed)))),
        ]),
      );

  Widget orDivider() => Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 2),
        child: Row(children: [
          const Expanded(child: Divider(color: kLine, height: 1)),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Text('أو بالبريد الإلكتروني', style: t(11.5, w: FontWeight.w600, c: kGrey))),
          const Expanded(child: Divider(color: kLine, height: 1)),
        ]),
      );

  Widget accountBlock() => gEmail != null
      ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [googleLinked(), errText(eEmail)])
      : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          googleBtn(),
          orDivider(),
          fld('البريد الإلكتروني', em, hint: 'name@example.com', kb: TextInputType.emailAddress, ltr: true, fmt: [FilteringTextInputFormatter.deny(RegExp(r'\s'))], onChanged: (_) => setState(() {
                eEmail = null;
                err = null;
              })),
          errText(eEmail),
        ]);

  Widget signUpBody() => Column(
        key: const ValueKey('up'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('أنشئ حساب المركز', style: t(21, w: FontWeight.w800)),
          gap(5),
          Text('سجّل ببريدك الإلكتروني أو حساب Google، ثم اختر رمز PIN من 6 أرقام. مدير المركز يكمل بيانات المركز بعدها، وموظف الاستقبال يستخدم نفس البريد الذي أضافه به المدير. الموظف المضاف إلى مركز يؤكد بريده برابط مرة واحدة. لا نرسل رسائل SMS.', style: t(12.5, w: FontWeight.w500, c: kGrey, h: 1.6)),
          gap(14),
          accountBlock(),
          PinField('رمز PIN (6 أرقام)', controller: pinC, error: ePin, onChanged: (_) => setState(() {
                ePin = null;
                ePin2 = null;
                err = null;
              })),
          PinField('تأكيد رمز PIN', controller: pin2C, error: ePin2, onChanged: (_) => setState(() {
                ePin2 = null;
                err = null;
              })),
        ],
      );

  Widget signInBody() => Column(
        key: const ValueKey('in'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('تسجيل دخول المركز', style: t(21, w: FontWeight.w800)),
          gap(5),
          Text('ادخل ببريدك الإلكتروني أو عبر Google، ثم اكتب رمز PIN الخاص بك. لا نرسل رسائل SMS.', style: t(12.5, w: FontWeight.w500, c: kGrey, h: 1.6)),
          gap(14),
          accountBlock(),
          PinField('رمز PIN', controller: pinC, error: ePin, onChanged: (_) => setState(() {
                ePin = null;
                err = null;
              })),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(onPressed: busy ? null : forgotPin, child: Text('نسيت رمز PIN؟', style: t(12.5, c: kRed))),
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final compact = mq.viewInsets.bottom > 0 || mq.size.height < 620;
    return Scaffold(
      body: Column(children: [
        authHeader('بوابة المراكز الطبية', h: compact ? 190.0 : 250.0),
        Expanded(
          child: ListView(
            padding: EdgeInsets.fromLTRB(22, 20, 22, mq.padding.bottom + 20),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            children: [
              modeToggle(),
              gap(20),
              signInMode ? signInBody() : signUpBody(),
              if (err != null) Container(margin: const EdgeInsets.only(top: 14), padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: const Color(0xFFFDE8EA), borderRadius: BorderRadius.circular(14)), child: Text(err!, style: t(12.5, c: kRed))),
              gap(18),
              btn(busy ? 'جارٍ التحقق...' : (signInMode ? 'تسجيل الدخول' : 'إنشاء الحساب'), busy ? () {} : (signInMode ? signIn : register)),
              gap(14),
              if (!Fb.on) panel([
                Text('حسابات تجريبية (بيانات نموذجية) — PIN: $kDemoPin', style: t(12.5, c: kAmber)),
                gap(8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  GestureDetector(onTap: () => demo(kDemoManagerEmail), child: pill('مدير المركز', kChip, kInk)),
                  GestureDetector(onTap: () => demo(kDemoReceptionEmail), child: pill('موظفة الاستقبال', kChip, kInk)),
                ]),
              ]),
              GestureDetector(
                onTap: () => go(context, const TermsScreen()),
                child: Padding(padding: const EdgeInsets.all(10), child: Center(child: Text('قراءة الشروط وسياسة الخصوصية', style: t(12, c: kRed)))),
              ),
              Center(child: Text('حساب المركز يُفعَّل بعد مراجعة بياناته من إدارة طبيبك', textAlign: TextAlign.center, style: t(11.5, w: FontWeight.w500, c: kGrey, h: 1.6))),
            ],
          ),
        ),
      ]),
    );
  }
}

// ── تسجيل مركز جديد: نموذج بيانات المركز (3 خطوات) بعد إنشاء الحساب ──
class RegisterWizard extends StatefulWidget {
  const RegisterWizard(this.email, {super.key, this.again = false});
  final String email; // بريد المدير (هوية الدخول)
  final bool again; // إعادة إرسال طلب مرفوض (الحقول معبّأة من بيانات الطلب السابق)
  @override
  State<RegisterWizard> createState() => _WizardState();
}

class _WizardState extends State<RegisterWizard> {
  static const names = ['المركز', 'الموقع والخدمات', 'الاستقبال والترخيص'];
  int step = 0;
  final sc = ScrollController();
  CenterProfile? get pre => widget.again ? db.center : null;
  Member? get rec0 => widget.again ? db.reception : null;

  late final n = TextEditingController(text: pre?.name), lic = TextEditingController(text: pre?.lic), cph = TextEditingController(text: pre?.phone);
  late final mgr = TextEditingController(text: widget.again ? db.manager?.name : '');
  late final loc = TextEditingController(text: pre?.locality), adr = TextEditingController(text: pre?.address);
  late final from = TextEditingController(text: pre?.from ?? '8:00 ص'), to = TextEditingController(text: pre?.to ?? '10:00 م');
  late final rn = TextEditingController(text: rec0?.name), rp = TextEditingController(text: rec0?.email), mph = TextEditingController(text: widget.again ? db.manager?.phone.replaceFirst('+249', '') : '');
  late final kind = {pre?.kind ?? 1}, svc = {...(pre?.svc ?? {0, 1, 2})};
  late int state = pre?.state ?? 0;
  late bool self = widget.again && db.reception == null;
  Uint8List? licenseBytes;
  bool get docOk => licenseBytes != null;
  bool agree = false;

  @override
  void dispose() {
    for (final c in [n, lic, cph, mgr, loc, adr, from, to, rn, rp, mph]) {
      c.dispose();
    }
    sc.dispose();
    super.dispose();
  }

  void toTop() {
    if (sc.hasClients) sc.jumpTo(0);
  }

  String? check() {
    if (step == 0) {
      if (n.text.trim().length < 3) return 'أدخل اسم المركز';
      if (lic.text.trim().isNotEmpty && lic.text.trim().length < 3) return 'رقم الترخيص قصير جداً — أو اتركه فارغاً واستكمله خلال 6 أشهر';
      if (latin(cph.text).replaceAll(RegExp(r'\D'), '').length < 9) return 'أدخل هاتف المركز';
      if (mgr.text.trim().length < 3) return 'أدخل اسم مدير المركز';
      if (normPhone(mph.text) == null) return 'أدخل هاتف مدير المركز (للتواصل فقط)';
    } else if (step == 1) {
      if (loc.text.trim().length < 2) return 'أدخل المحلية أو الحي';
      if (from.text.trim().isEmpty || to.text.trim().isEmpty) return 'حدّد ساعات الدوام';
      if (svc.isEmpty) return 'اختر خدمة واحدة على الأقل';
    } else {
      if (!self) {
        if (rn.text.trim().length < 3) return 'أدخل اسم موظف الاستقبال';
        final re = normEmail(rp.text);
        if (re == null) return 'أدخل بريد موظف الاستقبال صحيحاً';
        if (re == widget.email) return 'بريد الاستقبال يجب أن يختلف عن بريد المدير';
      }
      if (!agree) return 'يجب الموافقة على الشروط وسياسة الخصوصية';
    }
    return null;
  }

  Future<void> next() async {
    final e = check();
    if (e != null) return snack(context, e);
    if (step < 2) {
      setState(() => step++);
      toTop();
    } else {
      await submit();
    }
  }

  Future<void> submit() async {
    final mphone = normPhone(mph.text) ?? '';
    final profile = CenterProfile(
      name: n.text.trim(), kind: kind.first, lic: lic.text.trim(), state: state, locality: loc.text.trim(), address: adr.text.trim(),
      phone: cph.text.trim(), from: from.text.trim(), to: to.text.trim(), svc: {...svc}, status: 0, reqNo: db.newReq(), docAttached: docOk || (widget.again && db.center.docAttached),
      regAt: widget.again && db.center.regAt != 0 ? db.center.regAt : DateTime.now().millisecondsSinceEpoch,
    );
    final rec = self ? null : Member(rn.text.trim(), '', 1, email: normEmail(rp.text)!);
    if (Fb.on) {
      if (Fb.uid == null) {
        return snack(context, 'سجّل الدخول أولاً قبل إرسال الطلب');
      }
      try {
        final id = widget.again && db.remoteCenterId.isNotEmpty
            ? db.remoteCenterId
            : Fb.newCenterId();
        final centerData = {
          'name': profile.name,
          'kind': profile.kind,
          'lic': profile.lic,
          'state': profile.state,
          'city': profile.locality,
          'hood': profile.locality,
          'daysText': '',
          'hours': profile.from + ' - ' + profile.to,
          'address': profile.address,
          'phone': profile.phone,
          'from': profile.from,
          'to': profile.to,
          'svc': profile.svc.toList(),
          'status': 0,
          'reqNo': profile.reqNo,
          'reason': '',
          'managerUid': Fb.uid,
          'managerPhone': mphone, // للتواصل فقط
          'managerEmail': widget.email,
          'regAt': profile.regAt, // بداية مهلة الترخيص (6 أشهر) — في الإنتاج يضعه الخادم
        };
        if (widget.again && db.remoteCenterId.isNotEmpty) {
          await Fb.saveCenter(id, centerData);
          await Fb.saveMember(widget.email, {
            'email': widget.email,
            'phone': mphone,
            'name': mgr.text.trim(),
            'role': 0,
            'perms': [0, 1, 2, 3],
            'active': true,
          });
        } else {
          await Fb.createCenter(id, centerData, widget.email, {
            'uid': Fb.uid,
            'centerId': id,
            'email': widget.email,
            'phone': mphone,
            'name': mgr.text.trim(),
            'role': 0,
            'perms': [0, 1, 2, 3],
            'active': true,
          });
        }
        if (licenseBytes != null) {
          final licensePath = await Fb.uploadPrivate(
            'licenses/$id/${DateTime.now().millisecondsSinceEpoch}.jpg',
            licenseBytes!,
          );
          await Fb.saveCenter(id, {'licensePath': licensePath});
        }
        if (rec != null) {
          await Fb.saveMember(rec.email, {
            'uid': '',
            'centerId': id,
            'email': rec.email,
            'phone': rec.phone,
            'name': rec.name,
            'role': 1,
            'perms': [0, 1],
            'active': true,
          });
        }
        db.clearDemoForLive();
        await db.restoreRemoteSession(widget.email);
        if (!mounted) return;
        Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => db.me == null ? const LoginScreen() : const HomeScreen()), (r) => false);
      } catch (e) {
        if (mounted) snack(context, 'تعذّر إرسال طلب التسجيل: ${e.toString()}');
      }
      return;
    }
    if (widget.again) {
      db.resubmit(profile, mgr.text.trim(), rec);
    } else {
      db.register(profile, Member(mgr.text.trim(), mphone, 0, email: widget.email), rec);
    }
    Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => db.me == null ? const LoginScreen() : const HomeScreen()), (r) => false);
  }

  List<Widget> s0() => [
        fld('اسم المركز', n, hint: 'مثال: مركز المسباح الطبي'),
        sec('نوع المركز'),
        chips(kCenterKinds, kind, () => setState(() {})),
        fld('رقم ترخيص المركز (اختياري الآن)', lic, ltr: true, hint: 'كما في الشهادة — يمكنك إضافته خلال 6 أشهر'),
        fld('هاتف المركز', cph, kb: TextInputType.phone, ltr: true, hint: 'رقم يتواصل عليه المرضى', fmt: [FilteringTextInputFormatter.allow(RegExp('[0-9+\u0660-\u0669\u06F0-\u06F9 ]'))]),
        fld('اسم مدير المركز', mgr, hint: 'الاسم الثلاثي'),
        lockedRow('بريد مدير المركز (حساب الدخول)', widget.email, tail: pill('بريد + PIN', kGreenBg, kGreen)),
        phoneFld('هاتف مدير المركز (للتواصل فقط)', mph),
      ];

  List<Widget> s1() => [
        sec('الولاية'),
        dd(state, kStates, (v) => setState(() => state = v)),
        fld('المحلية / الحي', loc, hint: 'مثال: بحري - المسبح'),
        fld('العنوان التفصيلي (اختياري)', adr, lines: 2, hint: 'الشارع وأقرب معلم'),
        Row(children: [Expanded(child: fld('بداية الدوام', from)), const SizedBox(width: 12), Expanded(child: fld('نهاية الدوام', to))]),
        sec('الخدمات التي يقدّمها المركز'),
        chips(kTypes, svc, () => setState(() {}), multi: true),
      ];

  List<Widget> s2() => [
        panel([
          switchRow('أتولى استقبال الحجوزات بنفسي', self, (v) => setState(() => self = v)),
          Text('موظف الاستقبال يستلم طلبات الحجز ويقبلها أو يرفضها، ويدخل ببريده الإلكتروني ورمز PIN خاص به. يمكنك إضافة غيره لاحقاً من «مستخدمو المركز».', style: t(11.5, w: FontWeight.w500, c: kGrey, h: 1.6)),
        ]),
        if (!self) ...[
          fld('اسم موظف الاستقبال', rn, hint: 'الاسم الثلاثي'),
          fld('بريد موظف الاستقبال (للدخول)', rp, hint: 'name@gmail.com', kb: TextInputType.emailAddress, ltr: true, fmt: [FilteringTextInputFormatter.deny(RegExp(r'\s'))]),
        ],
        sec('ترخيص المركز (اختياري — مهلة 6 أشهر)'),
        Container(
          padding: const EdgeInsets.all(12), decoration: card(16),
          child: Row(children: [
            tile(docOk ? Icons.check_circle_rounded : Icons.upload_file_rounded, size: 40),
            const SizedBox(width: 12),
            Expanded(child: two('صورة شهادة الترخيص', docOk ? 'تم إرفاق صورة الترخيص' : 'أرفقها الآن أو خلال 6 أشهر من التسجيل')),
            GestureDetector(
              onTap: () async {
                final bytes = await Fb.pickImage();
                if (bytes == null) return;
                if (!mounted) return;
                setState(() => licenseBytes = bytes);
              },
              child: Text(docOk ? 'إزالة' : 'إرفاق', style: t(13, c: kRed)),
            ),
          ]),
        ),
        gap(12),
        Row(children: [
          Checkbox(value: agree, activeColor: kRed, onChanged: (v) => setState(() => agree = v ?? false)),
          Expanded(
            child: Wrap(children: [
              Text('أوافق على ', style: t(12.5, w: FontWeight.w500)),
              GestureDetector(onTap: () => go(context, const TermsScreen()), child: Text('شروط الاستخدام وسياسة الخصوصية', style: t(12.5, c: kRed))),
            ]),
          ),
        ]),
      ];

  @override
  Widget build(BuildContext context) => RPage(
        widget.again ? 'تعديل طلب التسجيل' : 'تسجيل مركز جديد',
        bottom: bar(context, [
          btn(step == 2 ? (widget.again ? 'إعادة إرسال الطلب' : 'إرسال طلب التسجيل') : 'التالي', next),
          if (step > 0)
            btn('السابق', () {
              setState(() => step--);
              toTop();
            }, outline: true, h: 44),
        ]),
        body: ListView(controller: sc, padding: const EdgeInsets.fromLTRB(16, 16, 16, 16), children: [
          stepper(step, names),
          ...(step == 0 ? s0() : step == 1 ? s1() : s2()),
        ]),
      );
}

// ── Pending: حالة طلب التسجيل (قيد المراجعة / معتمد / مرفوض) ──
class PendingScreen extends StatelessWidget {
  const PendingScreen({super.key});
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: db,
        builder: (c, _) {
          final cn = db.center;
          final info = switch (cn.status) {
            0 => (Icons.hourglass_top_rounded, 'حسابك قيد التحقق', 'نراجع بيانات المركز (والترخيص إن أُرفق) قبل تفعيل الحساب'),
            1 => (Icons.verified_rounded, 'تم اعتماد مركزك', 'يمكنك الآن استقبال الحجوزات وإدارة مركزك'),
            _ => (Icons.error_outline_rounded, 'تعذّر اعتماد الطلب', 'راجع السبب أدناه ثم عدّل بياناتك وأعد الإرسال'),
          };
          final rec = db.reception;
          return Scaffold(
            body: Column(children: [
              authHeader(info.$3, icon: info.$1, title: info.$2, size: 26),
              Expanded(
                child: ListView(padding: const EdgeInsets.fromLTRB(20, 20, 20, 16), children: [
                  panel([
                    kv('رقم الطلب', cn.reqNo),
                    kv('المركز', cn.name),
                    kv('رقم الترخيص', cn.lic.isEmpty ? 'لم يُضَف بعد (مهلة 6 أشهر)' : cn.lic),
                    kv('بريد المدير', db.manager?.email ?? ''),
                    if (rec != null) kv('الاستقبال', '${rec.name} · ${rec.email}'),
                  ]),
                  if (!cn.licOk) panel([Text(licGraceText(cn), style: t(12, w: FontWeight.w600, c: cn.licOverdue ? kRed : kAmber, h: 1.6))]),
                  if (cn.status == 2) panel([Text('سبب الرفض', style: t(13, c: kAmber)), gap(4), Text(cn.reason, style: t(13, w: FontWeight.w500, h: 1.6))]),
                  if (cn.status == 0 && !Fb.on)
                    panel([
                      Text('وضع تجريبي', style: t(12.5, c: kAmber)),
                      gap(4),
                      Text('قرار الاعتماد يصدر من لوحة إدارة طبيبك. استخدم الزرين التاليين لمحاكاته:', style: t(12, w: FontWeight.w500, c: kGrey, h: 1.6)),
                      gap(10),
                      btn('محاكاة: اعتماد المركز', () {
                        cn.status = 1;
                        db.ping();
                      }, h: 44),
                      gap(8),
                      btn('محاكاة: رفض الطلب', () {
                        cn.status = 2;
                        cn.reason = 'صورة شهادة الترخيص غير واضحة، أعد رفعها.';
                        db.ping();
                      }, outline: true, h: 44),
                    ]),
                  if (cn.status == 1) btn('ابدأ الآن', () => Navigator.pushAndRemoveUntil(c, MaterialPageRoute(builder: (_) => const HomeScreen()), (r) => false)),
                  if (cn.status == 2) ...[
                    btn('تعديل البيانات وإعادة الإرسال', () => go(c, RegisterWizard(db.manager?.email ?? '', again: true))),
                    gap(8),
                    btn('المساعدة والدعم', () => go(c, const HelpScreen()), outline: true, h: 44),
                  ],
                  if (cn.status != 1 && Navigator.canPop(c)) ...[gap(8), btn('الرجوع للتطبيق', () => Navigator.pop(c), outline: true, h: 44)],
                  gap(16),
                  Center(child: GestureDetector(onTap: () => logout(c), child: Text('تسجيل الخروج', style: t(13.5, c: kRed)))),
                ]),
              ),
            ]),
          );
        },
      );
}

// ═══════════════ 2. Dashboard ═══════════════
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});
  Widget stat(IconData i, String v, String l) => Expanded(
        child: Container(
          margin: const EdgeInsets.all(5), padding: const EdgeInsets.all(14), decoration: card(),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [tile(i), gap(8), Text(v, style: t(21, w: FontWeight.w800)), Text(l, style: t(11.5, w: FontWeight.w500, c: kGrey))]),
        ),
      );
  Widget quick(BuildContext c, IconData i, String s, Widget to) => Expanded(
        child: GestureDetector(
          onTap: () => go(c, to),
          child: Container(margin: const EdgeInsets.all(5), padding: const EdgeInsets.symmetric(vertical: 12), decoration: card(), child: Column(children: [tile(i, dark: true), gap(6), Text(s, textAlign: TextAlign.center, style: t(11.5))])),
        ),
      );
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: db,
        builder: (c, _) {
          final fresh = db.bookings.where((b) => b.status == 'جديد').toList();
          // الإجراءات السريعة تظهر حسب صلاحيات المستخدم (الاستقبال لا يرى التقارير مثلاً).
          final acts = <Widget>[
            if (db.can(2)) quick(c, Icons.person_add_alt_1_rounded, 'إضافة أخصائي', const DoctorLookupScreen()),
            if (db.can(1)) quick(c, Icons.add_box_rounded, 'إضافة سرير', const BedForm()),
            if (db.can(3)) quick(c, Icons.bar_chart_rounded, 'التقارير', const ReportsScreen()),
          ];
          return RPage(
            db.center.name.isEmpty ? 'طبيبك' : db.center.name,
            nav: 0,
            action: IconButton(onPressed: () => go(c, const NotifsScreen()), icon: const Icon(Icons.notifications_rounded, color: Colors.white, size: 28)),
            body: ListView(padding: const EdgeInsets.all(12), children: [
              if (db.center.status != 1) statusBanner(c),
              if (db.isManager && !db.center.licOk) licBanner(c),
              Row(children: [stat(Icons.mark_email_unread_rounded, '${db.fresh}', 'طلبات جديدة'), stat(Icons.event_available_rounded, '${db.bookings.where((b) => b.status == 'مؤكد').length}', 'حجوزات مؤكدة')]),
              Row(children: [
                stat(Icons.bed_rounded, '${db.freeBeds}/${db.beds.length}', 'أسرّة متاحة'),
                db.can(3) ? stat(Icons.payments_rounded, '${money(db.revenue)} ج.س', 'الإيرادات') : stat(Icons.event_note_rounded, '${db.bookings.where((b) => b.status != 'ملغي').length}', 'إجمالي الحجوزات'),
              ]),
              if (acts.isNotEmpty) Row(children: [...acts, for (var i = acts.length; i < 3; i++) const Expanded(child: SizedBox())]),
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 4, 6, 0),
                child: Row(children: [Expanded(child: sec('طلبات تنتظر ردّك')), GestureDetector(onTap: () => go(c, const BookingsScreen()), child: Text('عرض الكل', style: t(12.5, c: kRed)))]),
              ),
              if (fresh.isEmpty) SizedBox(height: 160, child: empty(Icons.done_all_rounded, 'لا توجد طلبات جديدة')),
              for (final b in fresh.take(4)) Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: BookingCard(b)),
            ]),
          );
        },
      );
}

// ═══════════════ 3. Bookings inbox ═══════════════
class BookingCard extends StatelessWidget {
  const BookingCard(this.b, {super.key});
  final Booking b;
  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: () => go(context, BookingDetails(b)),
        child: Container(
          margin: const EdgeInsets.only(bottom: 12), padding: const EdgeInsets.all(14), decoration: card(),
          child: Column(children: [
            Row(children: [tile(b.type == 2 ? kHomeIcons[b.svc] : kTypeIcons[b.type]), const SizedBox(width: 12), Expanded(child: two(b.patient, b.title)), badge(b.status)]),
            gap(8),
            Row(children: [
              const Icon(Icons.access_time_rounded, size: 16, color: kGrey),
              const SizedBox(width: 6),
              Expanded(child: Text(b.when, style: t(12, w: FontWeight.w600, c: const Color(0xFF4B5873)))),
              Text('${b.price} ج.س', style: t(13.5)),
            ]),
          ]),
        ),
      );
}

class BookingsScreen extends StatefulWidget {
  const BookingsScreen({super.key});
  @override
  State<BookingsScreen> createState() => _BookingsState();
}

class _BookingsState extends State<BookingsScreen> {
  final type = {0}, st = {0};
  static const sts = ['الكل', 'جديد', 'مؤكد', 'مكتمل', 'مرفوض', 'ملغي'];
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: db,
        builder: (c, _) {
          final list = db.bookings.where((b) => (type.first == 0 || b.type == type.first - 1) && (st.first == 0 || b.status == sts[st.first])).toList();
          return RPage(
            'الحجوزات',
            nav: 1,
            body: Column(children: [
              Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 8), child: chips(['الكل', ...kTypes], type, () => setState(() {}))),
              Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: chips(sts, st, () => setState(() {}))),
              Expanded(child: list.isEmpty ? empty(Icons.inbox_rounded, 'لا توجد حجوزات مطابقة') : ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 8), children: [for (final b in list) BookingCard(b)])),
            ]),
          );
        },
      );
}

// ═══════════════ 4. Booking details + accept / reject / complete ═══════════════
class BookingDetails extends StatefulWidget {
  const BookingDetails(this.b, {super.key});
  final Booking b;
  @override
  State<BookingDetails> createState() => _BookingDetailsState();
}

class _BookingDetailsState extends State<BookingDetails> {
  String? sel;
  Booking get b => db.liveOf(widget.b); // النسخة الحيّة (قد تتغيّر حالتها من المريض أو الطبيب أثناء فتح الشاشة)

  /// زيارة الطبيب المنزلية: المركز يرسل أي طبيب عمومي متاح (بلا اختيار ولا اسم) ويتحمّل المسؤولية.
  bool get gpVisit => b.type == 2 && b.svc == 0;

  List<String> get options => b.type == 1 ? [for (final x in db.beds.where((x) => x.free && x.type == b.extra)) 'سرير ${x.no}'] : db.team(b.svc);

  void accept() {
    if (b.status == 'ملغي') return snack(context, 'ألغى المريض هذا الحجز');
    if (db.center.licOverdue) return snack(context, 'انتهت مهلة استكمال الترخيص — أضف رقم الترخيص وصورته من «بيانات المركز» لمتابعة قبول الحجوزات');
    if (b.type != 0 && !gpVisit && sel == null) return snack(context, b.type == 1 ? 'اختر السرير أولاً' : 'اختر ${kWho[b.svc]} أولاً');
    if (!db.set(b, 'مؤكد', who: gpVisit ? 'طبيب عمومي · ${db.center.name}' : sel ?? '')) return snack(context, 'ألغى المريض هذا الحجز');
    if (b.type == 1) db.beds.firstWhere((x) => 'سرير ${x.no}' == sel).free = false;
    snack(context, 'تم قبول الحجز داخل التطبيق؛ إشعار المريض يحتاج ربط خادم');
    Navigator.pop(context);
  }

  void reject() {
    const reasons = ['الطبيب غير متاح في هذا الموعد', 'لا توجد أسرّة متاحة', 'خارج نطاق التغطية', 'سبب آخر'];
    var r = 0;
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => Padding(
          padding: EdgeInsets.fromLTRB(20, 20, 20, MediaQuery.of(ctx).padding.bottom + 20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('سبب الرفض', style: t(17, w: FontWeight.w800)),
            gap(8),
            for (var i = 0; i < reasons.length; i++)
              ListTile(
                contentPadding: EdgeInsets.zero,
                onTap: () => set(() => r = i),
                leading: Icon(r == i ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded, color: r == i ? kRed : kGrey),
                title: Text(reasons[i], style: t(13.5, w: FontWeight.w600)),
              ),
            gap(8),
            btn('تأكيد الرفض', () {
              final applied = db.set(b, 'مرفوض', note: reasons[r]);
              Navigator.pop(ctx);
              if (!applied) snack(context, 'ألغى المريض هذا الحجز');
              Navigator.pop(context);
            }),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: db,
        builder: (c, _) => RPage(
          'تفاصيل الحجز',
          bottom: !db.can(0)
              ? null
              : b.status == 'جديد'
              ? bar(c, [btn('قبول الحجز', accept), btn('رفض الحجز', reject, outline: true, h: 44)])
              : b.status == 'مؤكد'
                  ? (b.type == 0 && Fb.on
                      ? null // كشف الطبيب يُنهيه الطبيب من تطبيقه فيصل الحجز هنا «مكتملاً» تلقائياً
                      : bar(c, [btn('تم إنهاء الخدمة', () {
                          if (!db.set(b, 'مكتمل', who: b.assigned)) {
                            snack(c, 'ألغى المريض هذا الحجز');
                            return;
                          }
                          if (b.type == 1) {
                            for (final bed in db.beds.where((x) => 'سرير ${x.no}' == b.assigned)) {
                              bed.free = true;
                            }
                          }
                          Navigator.pop(c);
                        })]))
                  : null,
          body: ListView(padding: const EdgeInsets.all(16), children: [
            panel([
              Row(children: [
                tile(Icons.person_rounded, size: 52, dark: true),
                const SizedBox(width: 12),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(b.patient, style: t(16, w: FontWeight.w800)), Directionality(textDirection: TextDirection.ltr, child: Text(b.phone, style: t(12.5, w: FontWeight.w500, c: kGrey)))])),
                const CircleAvatar(backgroundColor: kRed, child: Icon(Icons.phone_rounded, color: Colors.white)),
              ]),
            ]),
            panel([
              Row(children: [Expanded(child: Text(b.type == 2 ? 'خدمة منزلية · ${kHomeNames[b.svc]}' : kTypes[b.type], style: t(15))), badge(b.status)]),
              const Divider(color: kLine, height: 22),
              kv('الخدمة', b.title),
              kv('الموعد', b.when),
              if (b.type == 1) kv('نوع السرير', b.extra),
              if (b.type == 2) kv('العنوان', b.extra),
              kv('المبلغ', '${b.price} ج.س', bold: true),
              if (b.offerDisc > 0) kv('العرض المطبّق', '${b.offerTitle.isEmpty ? 'عرض المركز' : b.offerTitle} · خصم ${money(b.offerDisc)} ج.س'),
              kv('طريقة الدفع', b.type == 2 ? 'نقداً عند الزيارة' : 'مدفوع عبر التطبيق'),
              if (b.assigned.isNotEmpty) kv(b.type == 1 ? 'السرير المخصص' : 'المكلّف', b.assigned),
              if (b.note.isNotEmpty) kv('سبب الرفض', b.note),
            ]),
            if (b.status == 'ملغي') panel([Text('ألغى المريض هذا الحجز ولا يحتاج إلى أي إجراء.', style: t(12.5, w: FontWeight.w600, c: kGrey, h: 1.6))]),
            if (b.status == 'مؤكد' && b.type == 0 && Fb.on) panel([Text('يُنهي الطبيب الكشف من تطبيقه، ويتحدّث هذا الحجز إلى «مكتمل» تلقائياً.', style: t(12, w: FontWeight.w500, c: kGrey, h: 1.6))]),
            if (b.status == 'جديد' && gpVisit && db.can(0)) panel([Text('عند القبول يرسل المركز أي طبيب عمومي متاح لديه ويتحمّل مسؤولية الزيارة.', style: t(12, w: FontWeight.w500, c: kGrey, h: 1.6))]),
            if (b.status == 'جديد' && b.type != 0 && !gpVisit && db.can(0)) ...[
              sec(b.type == 1 ? 'تخصيص سرير' : 'تكليف ${kWho[b.svc]}'),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14), decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16), border: Border.all(color: kLine)),
                child: DropdownButton<String>(
                  value: sel, isExpanded: true, underline: const SizedBox(), hint: Text(options.isEmpty ? (b.type == 1 ? 'لا توجد أسرّة متاحة من هذا النوع' : 'لا يوجد ${kWho[b.svc]} متاح — أضفه من صفحة الخدمة') : 'اختر', style: t(13, w: FontWeight.w500, c: kGrey)),
                  items: [for (final o in options) DropdownMenuItem(value: o, child: Text(o, style: t(13.5, w: FontWeight.w600)))],
                  onChanged: (v) => setState(() => sel = v),
                ),
              ),
            ],
          ]),
        ),
      );
}

// ═══════════════ 5. Management hub ═══════════════
class ManageScreen extends StatelessWidget {
  const ManageScreen({super.key});
  Widget item(BuildContext c, IconData i, String s, String sub, Widget to) => GestureDetector(
        onTap: () => go(c, to),
        child: Container(padding: const EdgeInsets.all(14), decoration: card(), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [tile(i, dark: true, size: 50), const Spacer(), Text(s, style: t(15, w: FontWeight.w800)), Text(sub, style: t(11.5, w: FontWeight.w500, c: kGrey))])),
      );
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: db,
        builder: (c, _) => RPage(
          'الإدارة',
          nav: 2,
          body: GridView.count(crossAxisCount: 2, padding: const EdgeInsets.all(16), mainAxisSpacing: 14, crossAxisSpacing: 14, childAspectRatio: 1.05, children: [
            if (db.can(2)) item(c, Icons.medical_services_rounded, 'الأخصائيون', '${db.docs.length} أخصائي${db.joinReqs.isEmpty ? '' : ' · ${db.joinReqs.length} طلب جديد'}', const DoctorsScreen()),
            if (db.can(1)) item(c, Icons.bed_rounded, 'الأسرّة', '${db.freeBeds} متاح من ${db.beds.length}', const BedsScreen()),
            if (db.can(2)) item(c, Icons.home_rounded, 'الخدمات المنزلية', '${db.svcs.where((s) => s.on).length} خدمة مفعّلة', const HomeSvcScreen()),
            item(c, Icons.local_offer_rounded, 'العروض', '${db.offers.where((o) => o.on && !o.ended && !o.upcoming).length} عرض ساري', const OffersScreen()),
            item(c, Icons.event_seat_rounded, 'المقاعد اليومية', '${db.fullDays} يوم وصل الحد', const SeatsScreen()),
            if (db.can(3)) item(c, Icons.bar_chart_rounded, 'التقارير', 'الإيرادات والحجوزات', const ReportsScreen()),
            item(c, Icons.notifications_rounded, 'الإشعارات', '${db.fresh} جديد', const NotifsScreen()),
            if (db.isManager) item(c, Icons.group_rounded, 'المستخدمون', '${db.members.length} مستخدم', const UsersScreen()),
          ]),
        ),
      );
}

// ═══════════════ 6. Doctors ═══════════════
class DoctorsScreen extends StatelessWidget {
  const DoctorsScreen({super.key});

  Future<void> _accept(BuildContext c, JoinReq r) async {
    final d = db.linked(r.p) ?? Doc(r.p, price: r.price, wd: {...r.wd}, from: r.from, to: r.to);
    if (!db.docs.contains(d)) db.docs.add(d);
    try {
      await db.persistMembership(d, status: 'active');
    } catch (_) {
      snack(c, 'تعذّر تأكيد الانضمام. حاول مجدداً.');
      return;
    }
    db.joinReqs.remove(r);
    db.ping();
    snack(c, 'تمت إضافة ${r.p.name} إلى مركزك');
  }

  Widget reqCard(BuildContext c, JoinReq r) => Container(
        margin: const EdgeInsets.only(bottom: 12), padding: const EdgeInsets.all(14), decoration: card(),
        child: Column(children: [
          Row(children: [
            tile(Icons.person_add_alt_1_rounded, size: 52),
            const SizedBox(width: 12),
            Expanded(child: two(r.p.name, '${r.p.spec} · ${r.p.exp} سنوات خبرة')),
            r.p.verified ? pill('موثّق', kGreenBg, kGreen) : pill('قيد التحقق', kAmberBg, kAmber),
          ]),
          gap(6),
          kv('رقم التسجيل', r.p.lic),
          kv('الدوام المقترح', '${r.days} · ${r.from} - ${r.to}'),
          kv('سعر الكشف المقترح', '${r.price} ج.س', bold: true),
          gap(6),
          Row(children: [
            Expanded(child: btn('قبول', () => _accept(c, r), h: 42)),
            const SizedBox(width: 10),
            Expanded(
              child: btn('رفض', () => confirm(c, 'رفض الطلب', 'سيُبلَّغ ${r.p.name} برفض طلب الانضمام.', 'رفض', () {
                    if (Fb.on) {
                      Fb.setMembership('${r.p.lic}_${db.remoteCenterId}', {'status': 'removed'}).catchError((_) {});
                    }
                    db.joinReqs.remove(r);
                    db.ping();
                  }), outline: true, h: 42),
            ),
          ]),
        ]),
      );

  Widget docCard(BuildContext c, Doc d) => GestureDetector(
        onTap: () => go(c, DoctorForm(d: d)),
        child: Container(
          margin: const EdgeInsets.only(bottom: 12), padding: const EdgeInsets.all(14), decoration: card(),
          child: Column(children: [
            Row(children: [
              docAvatar(d.p, size: 52),
              const SizedBox(width: 12),
              Expanded(child: two(d.name, '${d.spec} · ${d.exp} سنوات خبرة')),
              if (d.invited)
                (d.p.claimed ? pill('بانتظار موافقته', kAmberBg, kAmber) : pill('غير مسجّل في التطبيق', kChip, kGrey))
              else ...[
                if (!d.p.verified) ...[pill('قيد التحقق', kAmberBg, kAmber), const SizedBox(width: 6)],
                Switch(value: d.on, onChanged: (v) {
                  d.on = v;
                  db.persistMembership(d, status: d.invited ? 'invitedByCenter' : 'active').catchError((_) {});
                  db.ping();
                }),
              ],
            ]),
            gap(6),
            kv('المؤهلات', d.quals),
            kv('الدوام', '${d.days} · ${d.hours}'),
            kv('سعر الكشف', '${d.price} ج.س', bold: true),
            if (d.invited) Padding(padding: const EdgeInsets.only(top: 4), child: Text(d.p.claimed ? 'أُرسلت له دعوة الانضمام؛ لا يظهر للمرضى حتى يوافق.' : 'غير مسجّل في طبيبك: يظهر للمرضى ببطاقة رمادية (اسمه ومواعيد عمله) ولا يمكن الحجز له عبر التطبيق. تصله دعوتك تلقائياً حين يسجّل بهذا الرقم.', style: t(11.5, w: FontWeight.w500, c: d.p.claimed ? kAmber : kGrey, h: 1.6))),
            if (d.invited && kSimulate && !Fb.on)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: () {
                    d.invited = false;
                    d.p.claimed = true;
                    db.ping();
                  },
                  child: Text('محاكاة: موافقة الطبيب على الانضمام', style: t(12, c: kAmber)),
                ),
              ),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: db,
        builder: (c, _) => RPage(
          'الأخصائيون',
          bottom: bar(c, [btn('+ إضافة أخصائي', () => go(c, const DoctorLookupScreen()))]),
          body: db.docs.isEmpty && db.joinReqs.isEmpty
              ? empty(Icons.person_off_rounded, 'لم تضف أي أخصائي بعد')
              : ListView(padding: const EdgeInsets.all(16), children: [
                  if (db.joinReqs.isNotEmpty) ...[
                    Text('طلبات انضمام (${db.joinReqs.length})', style: t(15.5, w: FontWeight.w800)),
                    gap(10),
                    for (final r in db.joinReqs) reqCard(c, r),
                    gap(6),
                  ],
                  for (final d in db.docs) docCard(c, d),
                ]),
        ),
      );
}

/// بطاقة الملف العام للأخصائي (للقراءة فقط) — تُعرض عند العثور عليه برقم التسجيل وعند فتح بياناته.
Widget profileCard(DocProfile p) => panel([
      Row(children: [
        docAvatar(p, size: 60),
        const SizedBox(width: 12),
        Expanded(child: two(p.name, '${p.spec} · ${p.exp} سنوات خبرة')),
        p.verified ? pill('موثّق', kGreenBg, kGreen) : pill('قيد التحقق', kAmberBg, kAmber),
      ]),
      const Divider(color: kLine, height: 22),
      kv('رقم التسجيل', p.lic),
      kv('الجنس', p.gender == 0 ? 'ذكر' : 'أنثى'),
      kv('المؤهلات', p.quals),
      kv('يعمل في', centersTxt(p.others + (db.linked(p) != null ? 1 : 0))),
      if (!p.verified) Padding(padding: const EdgeInsets.only(top: 6), child: Text('لا يُتاح الحجز له عبر التطبيق حتى يسجّل ويوثّقه فريق طبيبك.', style: t(11.5, w: FontWeight.w500, c: kAmber))),
      if (!p.claimed) Padding(padding: const EdgeInsets.only(top: 6), child: Text('غير مسجّل في التطبيق: يظهر للمرضى ببطاقة رمادية بلا حجز، ويُربط ملفه وتصله دعوتك تلقائياً عند دخوله برقم المجلس وهاتفه المسجّلين.', style: t(11.5, w: FontWeight.w500, c: kAmber, h: 1.6))),
    ]);

/// شروط عمل الأخصائي في هذا المركز (السعر والدوام والزيارات المنزلية). تُستخدم في البحث وفي نموذج الأخصائي.
class Terms {
  final price = TextEditingController(), from = TextEditingController(), to = TextEditingController(), homePrice = TextEditingController();
  final cap = TextEditingController();
  final wd = <int>{};
  bool home = false;

  void load([Doc? d]) {
    price.text = d?.price.replaceAll(',', '') ?? '';
    cap.text = (d?.cap ?? 0) > 0 ? '${d!.cap}' : '';
    from.text = d?.from ?? '8:00 ص';
    to.text = d?.to ?? '6:00 م';
    homePrice.text = d?.homePrice.replaceAll(',', '') ?? '';
    wd
      ..clear()
      ..addAll(d?.wd ?? const {0, 1, 2, 3, 4});
    home = d?.home ?? false;
  }

  void dispose() {
    price.dispose();
    from.dispose();
    to.dispose();
    homePrice.dispose();
    cap.dispose();
  }

  /// يرجع رسالة الخطأ أو null إن كانت الشروط صالحة.
  String? check() {
    if (parseNum(price.text) <= 0) return 'أدخل سعر الكشف';
    if (wd.isEmpty) return 'اختر يوم عمل واحداً على الأقل';
    final f = parseTime(from.text), e = parseTime(to.text);
    if (f == null || e == null) return 'اكتب ساعات الدوام بصيغة مثل 8:00 ص أو 5:30 م';
    if (e <= f) return 'وقت نهاية الدوام يجب أن يكون بعد وقت البدء';
    return null;
  }

  void fill(Doc d) {
    d.price = money(parseNum(price.text));
    d.cap = parseNum(cap.text);
    d.wd = {...wd};
    d.from = fmtTime(parseTime(from.text) ?? 480); // check() يسبق fill() دائماً — القيمة الاحتياطية للأمان فقط
    d.to = fmtTime(parseTime(to.text) ?? 1080);
    d.home = home;
    d.homePrice = home && parseNum(homePrice.text) > 0 ? money(parseNum(homePrice.text)) : '';
  }

  List<Widget> view(VoidCallback refresh) => [
        sec('شروط العمل في مركزك'),
        fld('سعر الكشف (ج.س)', price, kb: TextInputType.number, fmt: [digitsFmt]),
        fld('عدد المرضى في اليوم (اختياري)', cap, kb: TextInputType.number, fmt: [digitsFmt]),
        sec('أيام العمل'),
        chips(kDays, wd, refresh, multi: true),
        Row(children: [Expanded(child: fld('من', from, hint: '8:00 ص')), const SizedBox(width: 12), Expanded(child: fld('إلى', to, hint: '6:00 م'))]),
      ];
}

// ── إضافة أخصائي: البحث برقم التسجيل في المجلس الطبي ──
enum Look { idle, busy, found, already, none }

class DoctorLookupScreen extends StatefulWidget {
  const DoctorLookupScreen({super.key});
  @override
  State<DoctorLookupScreen> createState() => _LookupState();
}

class _LookupState extends State<DoctorLookupScreen> {
  final lic = TextEditingController();
  final tm = Terms();
  Look st = Look.idle;
  DocProfile? prof;
  String searched = '';

  @override
  void dispose() {
    lic.dispose();
    tm.dispose();
    super.dispose();
  }

  String get digits => latin(lic.text).replaceAll(RegExp(r'\D'), '');

  Future<void> search() async {
    final n = normLic(lic.text);
    if (n == null) {
      snack(context, 'أدخل رقم التسجيل صحيحاً (من 3 إلى 8 أرقام)');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => st = Look.busy);
    DocProfile? p;
    if (Fb.on) {
      try {
        final row = await Fb.getDoctor(n);
        if (row != null) {
          p = DocProfile(
            n,
            (row['name'] ?? '') as String,
            (row['spec'] ?? '') as String,
            (row['quals'] ?? '') as String,
            '${row['exp'] ?? 0}',
            gender: row['female'] == true ? 1 : 0,
            verified: row['verified'] == true,
            claimed: row['claimed'] == true,
          );
          p?.photo = decodePhoto(row['photoB64']);
        }
      } catch (_) {
        if (mounted) setState(() => st = Look.idle);
        if (mounted) snack(context, 'تعذّر البحث في سجل الأطباء. تحقق من الاتصال والصلاحيات.');
        return;
      }
    } else {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      p = db.lookup(n);
    }
    if (!mounted) return;
    if (normLic(lic.text) != n) {
      setState(() => st = Look.idle);
      return;
    }
    final found = p;
    setState(() {
      searched = n;
      prof = found;
      if (found == null) {
        st = Look.none;
      } else if (db.linked(found) != null) {
        st = Look.already;
      } else {
        st = Look.found;
        tm.load();
      }
    });
  }

  /// أي تعديل على الرقم بعد ظهور نتيجة يعيد الصفحة إلى حالة البحث.
  void edited(String v) {
    if (st != Look.idle && (normLic(v) ?? '') != searched) {
      setState(() {
        st = Look.idle;
        prof = null;
      });
    }
  }

  Future<void> add() async {
    final e = tm.check();
    if (e != null) {
      snack(context, e);
      return;
    }
    final d = Doc(prof!, invited: true);
    tm.fill(d);
    db.docs.add(d);
    try {
      await db.persistMembership(d, status: 'invitedByCenter');
    } catch (_) {
      db.docs.remove(d);
      db.ping();
      if (mounted) snack(context, 'تعذّر إرسال الدعوة. تحقق من اتصال Firebase وصلاحيات المركز.');
      return;
    }
    db.ping();
    if (mounted) {
      snack(context, prof!.claimed ? 'أُرسلت دعوة الانضمام إلى ${prof!.name} — تُفعَّل بعد موافقته' : 'أُضيف ${prof!.name}: يظهر للمرضى ببطاقة رمادية بلا حجز حتى يسجّل ويوافق على دعوتك');
      Navigator.pop(context);
    }
  }

  void openExisting() {
    final d = db.linked(prof!);
    if (d == null) return;
    Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => DoctorForm(d: d)));
  }

  void registerNew() => Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => DoctorForm(lic: searched)));

  @override
  Widget build(BuildContext context) {
    final bottom = switch (st) {
      Look.found => bar(context, [btn((prof?.claimed ?? true) ? 'إرسال دعوة الانضمام' : 'إضافة للمركز (ظاهر بلا حجز)', add)]),
      Look.already => bar(context, [btn('فتح بياناته في المركز', openExisting)]),
      Look.none => bar(context, [btn('تسجيل أخصائي جديد', registerNew)]),
      Look.busy => bar(context, [btn('جارٍ البحث...', () {})]),
      Look.idle => bar(context, [btn('بحث', search)]),
    };
    return RPage(
      'إضافة أخصائي',
      bottom: bottom,
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 16), children: [
        gap(10),
        panel([
          Row(children: [
            tile(Icons.badge_rounded, dark: true),
            const SizedBox(width: 12),
            Expanded(child: Text('أدخل رقم تسجيل الأخصائي في المجلس الطبي. إن كان مسجّلاً في طبيبك تُرسل له دعوة انضمام. وإن لم يكن مسجّلاً تسجّله باسمه ورقمه وصورته ومواعيد عمله، فيظهر للمرضى ببطاقة رمادية بلا حجز عبر التطبيق حتى يسجّل.', style: t(12.5, w: FontWeight.w500, c: kGrey, h: 1.6))),
          ]),
        ]),
        fld('رقم التسجيل (المجلس الطبي)', lic, kb: TextInputType.number, ltr: true, hint: 'مثال: 12345', fmt: [digitsFmt], onChanged: edited, onSubmit: (_) => search()),
        gap(14),
        if (st == Look.busy) const Padding(padding: EdgeInsets.all(28), child: Center(child: CircularProgressIndicator(color: kRed))),
        if (st == Look.found) ...[
          panel([Row(children: [const Icon(Icons.check_circle_rounded, color: kGreen), const SizedBox(width: 8), Expanded(child: Text('تم العثور على الأخصائي في طبيبك', style: t(13.5, c: kGreen)))])]),
          profileCard(prof!),
          if (!prof!.claimed) panel([Row(children: [const Icon(Icons.info_outline_rounded, color: kGrey, size: 20), const SizedBox(width: 8), Expanded(child: Text('هذا الأخصائي غير مسجّل في التطبيق بعد: سيظهر للمرضى ببطاقة رمادية (اسمه ومواعيد عمله) ولا يمكن الحجز له عبر التطبيق، وتصله دعوتك تلقائياً حين يسجّل بهذا الرقم.', style: t(12, w: FontWeight.w500, c: kGrey, h: 1.6)))])]),
          ...tm.view(() => setState(() {})),
        ],
        if (st == Look.already) ...[
          profileCard(prof!),
          panel([Text('هذا الأخصائي مضاف مسبقاً إلى مركزك. يمكنك فتح بياناته لتعديل شروط عمله.', style: t(12.5, w: FontWeight.w600, c: kAmber, h: 1.6))]),
        ],
        if (st == Look.none)
          panel([
            Row(children: [tile(Icons.person_search_rounded, size: 48), const SizedBox(width: 12), Expanded(child: two('لا يوجد أخصائي بهذا الرقم', 'رقم التسجيل: $searched'))]),
            gap(8),
            Text('يبدو أنه غير مسجّل في طبيبك بعد. سجّله الآن باسمه وصورته ومواعيد عمله: يظهر للمرضى ببطاقة رمادية بلا حجز عبر التطبيق، وتصله دعوتك تلقائياً حين يسجّل بهذا الرقم.', style: t(12.5, w: FontWeight.w500, c: kGrey, h: 1.6)),
          ]),
      ]),
    );
  }
}

// ── نموذج الأخصائي: تسجيل أخصائي جديد (lic) أو تعديل شروط أخصائي مضاف (d) ──
class DoctorForm extends StatefulWidget {
  const DoctorForm({super.key, this.d, this.lic}) : assert(d != null || lic != null);
  final Doc? d; // أخصائي مضاف للمركز
  final String? lic; // رقم تسجيل أخصائي جديد لم يوجد في السجل
  @override
  State<DoctorForm> createState() => _DoctorFormState();
}

class _DoctorFormState extends State<DoctorForm> {
  Doc? get d => widget.d;

  /// بيانات الهوية (الاسم والتخصص...) تعدَّل فقط للأخصائي الجديد أو الذي سجّله هذا المركز ولم يُوثَّق بعد؛
  /// غير ذلك فهي من ملفه العام في طبيبك وتبقى للقراءة فقط.
  bool get editId => d == null || (d!.p.mine && !d!.p.verified && !d!.p.claimed); // بعد أن يفعّل الطبيب حسابه تصبح الهوية ملكه

  late final n = TextEditingController(text: d?.p.name), q = TextEditingController(text: d?.p.quals), exp = TextEditingController(text: d?.p.exp);
  late final licC = TextEditingController(text: d?.p.lic ?? widget.lic), ph = TextEditingController(text: d?.p.phone.replaceFirst('+249', ''));
  late final spec = <int>{if (d != null && kSpecs.contains(d!.p.spec)) kSpecs.indexOf(d!.p.spec)}; // لا تخصص افتراضي لأخصائي جديد
  late final gender = {d?.p.gender ?? 0};
  late final grade = {d?.p.grade ?? 1}; // 0 استشاري · 1 أخصائي
  late final tm = Terms()..load(d);
  late Uint8List? photo = d?.p.photo;
  bool photoChanged = false;

  Future<void> pickPhoto() async {
    final b = await Fb.pickImage();
    if (b == null || !mounted) return;
    final s = await shrinkPhoto(b);
    if (!mounted) return;
    setState(() {
      photo = s;
      photoChanged = true;
    });
  }

  Map<String, dynamic> _ident(DocProfile p) => {
        'name': p.name,
        'spec': p.spec,
        'quals': p.quals,
        'exp': parseNum(p.exp),
        'female': p.gender == 1,
        'verified': false,
        'claimed': false,
        'uid': '',
        'grade': p.grade,
        'createdBy': db.remoteCenterId,
      };

  /// ينشر صورة الأخصائي في ملفه العام (photoB64) بمحاولة مستقلة: فشلها لا يمنع تسجيله.
  Future<void> _publishPhoto(DocProfile p, String phone) async {
    if (!Fb.on || photo == null) return;
    try {
      await Fb.saveDoctor(p.lic, {..._ident(p), 'photoB64': base64Encode(photo!)}, key: {'phone': phone, 'createdBy': db.remoteCenterId});
    } catch (_) {}
  }

  @override
  void dispose() {
    n.dispose();
    q.dispose();
    exp.dispose();
    licC.dispose();
    ph.dispose();
    tm.dispose();
    super.dispose();
  }

  Future<void> save() async {
    String? phone;
    if (editId) {
      if (n.text.trim().isEmpty) return snack(context, 'أدخل اسم الأخصائي');
      if (q.text.trim().isEmpty) return snack(context, 'أدخل المؤهلات العلمية');
      phone = normPhone(ph.text);
      if (phone == null) return snack(context, 'أدخل رقم هاتف الأخصائي صحيحاً');
      if (spec.isEmpty) return snack(context, 'اختر التخصص');
      final owner = db.phoneOwner(phone, except: d?.p);
      if (owner != null) return snack(context, 'هذا الرقم مرتبط بحساب آخر (' + owner + ')');
    }
    final e = tm.check();
    if (e != null) return snack(context, e);

    final council = normLic(licC.text);
    if (d == null && council == null) return snack(context, 'أدخل رقم المجلس الطبي الصحيح');
    if (d == null && Fb.on) {
      try {
        if (await Fb.getDoctor(council!) != null) return snack(context, 'هذا الرقم مسجّل مسبقاً في طبيبك');
      } catch (_) {
        return snack(context, 'تعذّر التحقق من رقم المجلس. حاول مجدداً.');
      }
    } else if (d == null && db.lookup(council!) != null) {
      return snack(context, 'هذا الرقم مسجّل مسبقاً في طبيبك');
    }

    final nm = n.text.trim().startsWith('د.') ? n.text.trim() : 'د. ' + n.text.trim();
    final ex = exp.text.trim().isEmpty ? '0' : parseNum(exp.text).toString();
    try {
      if (d == null) {
        final p = DocProfile(council!, nm, kSpecs[spec.first], q.text.trim(), ex, gender: gender.first, phone: phone!, verified: false, mine: true, claimed: false, grade: grade.first);
        final nd = Doc(p, invited: true);
        tm.fill(nd);
        if (Fb.on) {
          await Fb.saveDoctor(p.lic, {
            'name': p.name,
            'spec': p.spec,
            'quals': p.quals,
            'exp': parseNum(p.exp),
            'female': p.gender == 1,
            'verified': false,
            'claimed': false,
            'uid': '',
            'grade': p.grade,
            'createdBy': db.remoteCenterId,
          }, key: {'phone': phone, 'createdBy': db.remoteCenterId});
        }
        p.photo = photo;
        await _publishPhoto(p, phone!);
        db.registry.add(p);
        db.docs.add(nd);
        await db.persistMembership(nd, status: 'invitedByCenter');
      } else {
        final x = d!;
        if (editId) {
          x.p
            ..name = nm
            ..spec = kSpecs[spec.first]
            ..quals = q.text.trim()
            ..exp = ex
            ..gender = gender.first
            ..grade = grade.first
            ..phone = phone!;
          if (Fb.on) {
            // تعديل هوية أخصائي سجّله هذا المركز ولم يفعّل حسابه: يُحفظ في ملفه العام أيضاً (كان يبقى محلياً ويضيع).
            await Fb.saveDoctor(x.p.lic, {
              'name': x.p.name,
              'spec': x.p.spec,
              'quals': x.p.quals,
              'exp': parseNum(x.p.exp),
              'female': x.p.gender == 1,
              'verified': false,
              'claimed': false,
              'uid': '',
              'grade': x.p.grade,
              'createdBy': db.remoteCenterId,
            }, key: {'phone': phone, 'createdBy': db.remoteCenterId});
          }
          x.p.photo = photo;
          if (photoChanged) await _publishPhoto(x.p, phone!);
        }
        tm.fill(x);
        await db.persistMembership(x, status: x.invited ? 'invitedByCenter' : 'active');
      }
    } catch (_) {
      if (mounted) snack(context, 'تعذّر حفظ بيانات الأخصائي أو دعوته. تحقق من اتصال Firebase وصلاحيات المركز.');
      return;
    }
    db.ping();
    if (mounted) {
      snack(context, d == null ? 'سُجّل الأخصائي: يظهر للمرضى ببطاقة رمادية بلا حجز حتى يسجّل ويوافق على دعوتك' : 'تم حفظ بيانات الأخصائي');
      Navigator.pop(context);
    }
  }
  @override
  Widget build(BuildContext context) => RPage(
        d == null ? 'تسجيل أخصائي جديد' : 'بيانات الأخصائي',
        bottom: bar(context, [
          btn(d == null ? 'تسجيل وإضافة للمركز' : 'حفظ', save),
          if (d != null)
            btn('إزالة من المركز', () {
              if (db.hasUpcoming(d!)) return snack(context, 'لا يمكن الإزالة: لدى ${d!.name} حجوزات قادمة. أنهِها أو ارفضها أولاً، أو أوقف استقباله من القائمة.');
              confirm(context, 'إزالة الأخصائي', 'سيُزال ${d!.name} من مركزك فقط، ويبقى ملفه في طبيبك.', 'إزالة', () {
                db.removeMembership(d!).catchError((_) {});
                db.docs.remove(d);
                db.ping();
                Navigator.pop(context);
              });
            }, outline: true, h: 44),
        ]),
        body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 16), children: [
          gap(10),
          if (!editId) ...[
            profileCard(d!.p),
            panel([Text('بيانات الأخصائي تأتي من ملفه في طبيبك ولا تُعدَّل من المركز؛ يمكنك تعديل شروط عمله في مركزك فقط.', style: t(12, w: FontWeight.w500, c: kGrey, h: 1.6))]),
          ] else ...[
            panel([Row(children: [const Icon(Icons.info_outline_rounded, color: kGrey, size: 20), const SizedBox(width: 8), Expanded(child: Text('إن لم يكن الأخصائي مسجّلاً في تطبيق طبيبك يظهر للمرضى ببطاقة رمادية (اسمه ومواعيد عمله) ولا يمكن الحجز له عبر التطبيق. وحين يسجّل بنفس رقم المجلس تصله دعوتك تلقائياً.', style: t(12, w: FontWeight.w500, c: kGrey, h: 1.6)))])]),
            Center(
              child: GestureDetector(
                onTap: pickPhoto,
                child: Stack(children: [
                  CircleAvatar(
                    radius: 44,
                    backgroundColor: const Color(0xFFE3E7EE),
                    backgroundImage: photo == null ? null : MemoryImage(photo!),
                    child: photo == null ? const Icon(Icons.person_rounded, size: 58, color: Color(0xFF6B7788)) : null,
                  ),
                  Positioned(bottom: 0, left: 0, child: Container(padding: const EdgeInsets.all(6), decoration: const BoxDecoration(color: kRed, shape: BoxShape.circle), child: const Icon(Icons.camera_alt_rounded, color: Colors.white, size: 15))),
                ]),
              ),
            ),
            Padding(padding: const EdgeInsets.only(top: 6, bottom: 4), child: Center(child: Text(photo == null ? 'أضف صورة للأخصائي (اختيارية)' : 'اضغط على الصورة لتغييرها', style: t(11.5, w: FontWeight.w500, c: kGrey)))),
            fld('الاسم الكامل', n, hint: 'مثال: أحمد محمد علي'),
            sec('التخصص'),
            chips(kSpecs, spec, () => setState(() {})),
            fld('المؤهلات العلمية', q, hint: 'مثال: ماجستير باطنية - جامعة الخرطوم', lines: 3),
            lockedRow('رقم التسجيل (المجلس الطبي)', licC.text),
            fld('سنوات الخبرة', exp, kb: TextInputType.number, fmt: [digitsFmt]),
            sec('الجنس'),
            chips(['ذكر', 'أنثى'], gender, () => setState(() {})),
            sec('الدرجة المهنية'),
            chips(['استشاري', 'أخصائي'], grade, () => setState(() {})),
            phoneFld('رقم هاتف الأخصائي', ph),
            Padding(padding: const EdgeInsets.only(top: 6), child: Text('يجب أن يدخل الأخصائي تطبيق طبيبك بنفس رقم المجلس ونفس هذا الرقم ليُربط ملفه تلقائياً، وإن اختلف الرقم يُمنع من المطالبة بالملف. يبدأ الحجز عبر التطبيق بعد موافقته على دعوتك وتوثيق فريق طبيبك لتسجيله المهني.', style: t(11.5, w: FontWeight.w500, c: kGrey, h: 1.6))),
          ],
          ...tm.view(() => setState(() {})),
        ]),
      );
}

// ═══════════════ 7. Beds ═══════════════
class BedsScreen extends StatelessWidget {
  const BedsScreen({super.key});
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: db,
        builder: (c, _) => RPage(
          'الأسرّة',
          bottom: bar(c, [btn('+ إضافة سرير', () => go(c, const BedForm()))]),
          body: ListView(padding: const EdgeInsets.all(16), children: [
            Row(children: [
              for (final ty in kBedTypes)
                Expanded(
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 4), padding: const EdgeInsets.symmetric(vertical: 10), decoration: card(14),
                    child: Column(children: [
                      Text(ty, style: t(12, c: kGrey)),
                      Text('${db.availBeds(ty)}/${db.beds.where((b) => b.type == ty).length}', style: t(16, c: kRed)),
                      Text(db.closedBeds.contains(ty) ? 'مغلق' : 'إغلاق الحجز', style: t(10, c: db.closedBeds.contains(ty) ? kRed : kGrey)),
                      Transform.scale(scale: .75, child: Switch(value: db.closedBeds.contains(ty), onChanged: (v) => db.setBedClosed(ty, v))),
                    ]),
                  ),
                ),
            ]),
            gap(14),
            for (final b in db.beds)
              GestureDetector(
                onTap: () => go(c, BedForm(b: b)),
                child: Container(
                  margin: const EdgeInsets.only(bottom: 10), padding: const EdgeInsets.all(12), decoration: card(16),
                  child: Row(children: [
                    tile(Icons.bed_rounded),
                    const SizedBox(width: 12),
                    Expanded(child: two('${b.type} · سرير ${b.no}', 'الطابق ${b.floor} · ${b.price} ج.س / يوم')),
                    pill(b.free ? 'متاح' : 'مشغول', b.free ? const Color(0xFFD9F3E1) : const Color(0xFFFDE8EA), b.free ? kGreen : kRed),
                    Switch(value: b.free, onChanged: (v) { b.free = v; db.ping(); }),
                  ]),
                ),
              ),
          ]),
        ),
      );
}

class BedForm extends StatefulWidget {
  const BedForm({super.key, this.b});
  final Bed? b;
  @override
  State<BedForm> createState() => _BedFormState();
}

class _BedFormState extends State<BedForm> {
  static const equip = ['جهاز تنفس', 'مونيتور', 'أكسجين', 'تكييف', 'حمّام خاص'];
  late final type = {kBedTypes.indexOf(widget.b?.type ?? 'ICU').clamp(0, 3).toInt()};
  late final no = TextEditingController(text: widget.b?.no), floor = TextEditingController(text: widget.b?.floor), price = TextEditingController(text: widget.b?.price);
  late final eq = {for (var i = 0; i < equip.length; i++) if ((widget.b?.equip ?? '').contains(equip[i])) i};
  late final free = {widget.b?.free == false ? 1 : 0};

  void save() {
    if (no.text.trim().isEmpty || price.text.trim().isEmpty) return snack(context, 'أدخل رقم السرير وسعر اليوم');
    final b = widget.b ?? Bed('', '', '', '', '');
    b.type = kBedTypes[type.first];
    b.no = no.text.trim();
    b.floor = floor.text.trim().isEmpty ? '1' : floor.text.trim();
    b.price = price.text.trim();
    b.equip = [for (final i in eq) equip[i]].join(' · ');
    b.free = free.first == 0;
    if (widget.b == null) db.beds.add(b);
    db.ping();
    snack(context, 'تم حفظ السرير');
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => RPage(
        widget.b == null ? 'إضافة سرير' : 'تعديل سرير',
        bottom: bar(context, [btn('حفظ', save), if (widget.b != null) btn('حذف السرير', () { db.beds.remove(widget.b); db.ping(); Navigator.pop(context); }, outline: true, h: 44)]),
        body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 16), children: [
          sec('نوع السرير'),
          chips(kBedTypes, type, () => setState(() {})),
          Row(children: [Expanded(child: fld('رقم السرير', no, kb: TextInputType.number)), const SizedBox(width: 12), Expanded(child: fld('الطابق', floor, kb: TextInputType.number))]),
          fld('السعر لليوم (ج.س)', price, kb: TextInputType.number),
          sec('التجهيزات'),
          chips(equip, eq, () => setState(() {}), multi: true),
          sec('الحالة'),
          chips(['متاح', 'مشغول'], free, () => setState(() {})),
        ]),
      );
}

// ═══════════════ 8. Home services — hub + 3 pages (طبيب · تمريض · سحب عينات) ═══════════════
/// Small text dialog shared by the home-service pages.
void ask(BuildContext c, String title, String hint, String init, ValueChanged<String> ok, {TextInputType? kb, String? suffix}) {
  final ctl = TextEditingController(text: init);
  showDialog(
    context: c,
    builder: (ctx) => AlertDialog(
      title: Text(title, style: t(15)),
      content: TextField(controller: ctl, keyboardType: kb, decoration: InputDecoration(hintText: hint, suffixText: suffix)),
      actions: [TextButton(onPressed: () { ok(ctl.text.trim()); Navigator.pop(ctx); }, child: Text('حفظ', style: t(14, c: kRed)))],
    ),
  );
}

void editFee(BuildContext c, String title, Svc s) => ask(c, title, '', s.price, (v) {
      final n = parseNum(v);
      if (n > 0) {
        s.price = money(n);
        db.ping(); db.syncHomeSvcs();
      }
    }, kb: TextInputType.number, suffix: 'ج.س');

void addItem(BuildContext c, String title, List<Svc> list) {
  final n = TextEditingController(), p = TextEditingController();
  showDialog(
    context: c,
    builder: (ctx) => AlertDialog(
      title: Text(title, style: t(15)),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: n, decoration: const InputDecoration(hintText: 'الاسم')),
        TextField(controller: p, keyboardType: TextInputType.number, decoration: const InputDecoration(hintText: 'السعر', suffixText: 'ج.س')),
      ]),
      actions: [
        TextButton(
          onPressed: () {
            if (n.text.trim().isEmpty || parseNum(p.text) == 0) return snack(ctx, 'أدخل الاسم والسعر');
            list.add(Svc(n.text.trim(), money(parseNum(p.text))));
            db.ping();
            Navigator.pop(ctx);
          },
          child: Text('إضافة', style: t(14, c: kRed)),
        ),
      ],
    ),
  );
}

void addStaff(BuildContext c, int svc) {
  final n = TextEditingController(), role = {0};
  final roles = svc == 1 ? ['ممرض', 'ممرضة'] : ['فني مختبر', 'فنية مختبر'];
  showDialog(
    context: c,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: Text(svc == 1 ? 'إضافة ممرض / ممرضة' : 'إضافة فني مختبر', style: t(15)),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(controller: n, decoration: const InputDecoration(hintText: 'الاسم')),
          gap(14),
          chips(roles, role, () => set(() {})),
        ]),
        actions: [
          TextButton(
            onPressed: () {
              if (n.text.trim().isEmpty) return snack(ctx, 'أدخل الاسم');
              final v = '${n.text.trim()} · ${roles[role.first]}';
              if (db.staff.contains(v)) return snack(ctx, 'الاسم موجود مسبقاً');
              db.staff.add(v);
              db.ping();
              Navigator.pop(ctx);
            },
            child: Text('إضافة', style: t(14, c: kRed)),
          ),
        ],
      ),
    ),
  );
}

Widget secAdd(String s, VoidCallback onAdd) => Row(children: [Expanded(child: sec(s)), GestureDetector(onTap: onAdd, child: Text('+ إضافة', style: t(13, c: kRed)))]);

/// Header card of a home-service page: icon, name, on/off switch and the editable fee line.
Widget svcHead(BuildContext c, int i, String sub, String feeLabel) {
  final s = db.svcs[i];
  return panel([
    Row(children: [tile(kHomeIcons[i], size: 52, dark: true), const SizedBox(width: 12), Expanded(child: two(s.name, sub)), Switch(value: s.on, onChanged: (v) { s.on = v; db.ping(); db.syncHomeSvcs(); })]),
    const Divider(color: kLine, height: 22),
    InkWell(
      onTap: () => editFee(c, feeLabel, s),
      child: Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Row(children: [Expanded(child: Text(feeLabel, style: t(13, w: FontWeight.w500, c: kGrey))), Text('${s.price} ج.س  ✎', style: t(13.5, c: kRed))])),
    ),
    if (!s.on) Padding(padding: const EdgeInsets.only(top: 8), child: Text('الخدمة متوقفة ولا تظهر للمرضى', style: t(11.5, w: FontWeight.w500, c: kAmber))),
  ]);
}

/// New / confirmed / completed counters for one home service.
Widget miniStats(int svc) => Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(children: [
        for (final s in const ['جديد', 'مؤكد', 'مكتمل'])
          Expanded(
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 4), padding: const EdgeInsets.symmetric(vertical: 10), decoration: card(14),
              child: Column(children: [Text(s, style: t(12, c: kGrey)), Text('${db.bookings.where((b) => b.type == 2 && b.svc == svc && b.status == s).length}', style: t(16, c: kRed))]),
            ),
          ),
      ]),
    );

/// Switchable price list (nursing procedures / lab tests).
Widget catalog(BuildContext c, List<Svc> list, IconData icon) => list.isEmpty
    ? panel([Text('القائمة فارغة — أضف أول عنصر', style: t(12.5, w: FontWeight.w500, c: kGrey))])
    : Column(children: [
        for (final s in list)
          Container(
            margin: const EdgeInsets.only(bottom: 10), padding: const EdgeInsets.all(12), decoration: card(16),
            child: Row(children: [
              tile(icon, size: 40),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(s.name, style: t(14)), GestureDetector(onTap: () => editFee(c, s.name, s), child: Text('${s.price} ج.س  ✎', style: t(12.5, c: kRed)))])),
              Switch(value: s.on, onChanged: (v) { s.on = v; db.ping(); db.syncHomeSvcs(); }),
              InkWell(onTap: () { list.remove(s); db.ping(); }, child: const Padding(padding: EdgeInsets.all(6), child: Icon(Icons.delete_outline_rounded, color: kGrey))),
            ]),
          ),
      ]);

/// Nurses (svc 1) or lab technicians (svc 2) taken from db.staff.
Widget crew(int svc) {
  final list = db.staff.where((x) => x.contains(svc == 1 ? 'ممرض' : 'مختبر')).toList();
  if (list.isEmpty) return panel([Text('لم تضف ${svc == 1 ? 'أي ممرض' : 'أي فني'} بعد', style: t(12.5, w: FontWeight.w500, c: kGrey))]);
  return Column(children: [
    for (final x in list) panel([Row(children: [tile(Icons.person_rounded, size: 40), const SizedBox(width: 12), Expanded(child: Text(x, style: t(13.5))), GestureDetector(onTap: () { db.staff.remove(x); db.ping(); }, child: const Icon(Icons.delete_outline_rounded, color: kGrey))])]),
  ]);
}

/// Requests of one home service (tap → details / accept / reject).
Widget reqs(int svc) {
  final l = db.bookings.where((b) => b.type == 2 && b.svc == svc).toList();
  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    sec('الطلبات'),
    if (l.isEmpty) panel([Text('لا توجد طلبات حتى الآن', style: t(12.5, w: FontWeight.w500, c: kGrey))]),
    for (final b in l) BookingCard(b),
  ]);
}

// ── Hub ──
/// إدارة العروض: خصم على حجز العيادة والخدمات المنزلية وفحوصات المعمل.
class OffersScreen extends StatelessWidget {
  const OffersScreen({super.key});

  Widget _state(Offer o) {
    if (o.ended) return pill('منتهي', kChip, kGrey);
    if (!o.on) return pill('موقوف', kAmberBg, kAmber);
    if (o.upcoming) return pill('يبدأ ${o.fromText}', kAmberBg, kAmber);
    return pill('ساري', kGreenBg, kGreen);
  }

  static String names(Iterable<String> lics) => lics.map((x) {
        final m = db.docs.where((d) => d.lic == x);
        return m.isEmpty ? x : m.first.name;
      }).join('، ');

  static String lucky(Offer o) {
    final left = o.luckyN - 1 - o.served % o.luckyN;
    return 'العميل رقم ${o.luckyN} ← ${o.luckyPct == 100 ? 'مجاناً' : 'خصم ${o.luckyPct}%'} · ${left == 0 ? 'القادم هو المحظوظ' : 'باقي $left حجزاً'}';
  }

  void _delete(BuildContext c, Offer o) => showDialog(
        context: c,
        builder: (ctx) => AlertDialog(
          title: Text('حذف العرض؟', style: t(16)),
          content: Text('سيختفي العرض من تطبيق المرضى فوراً.', style: t(13, w: FontWeight.w500, c: kGrey)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text('تراجع', style: t(14, c: kGrey))),
            TextButton(
              onPressed: () {
                db.offers.remove(o);
                db.ping();
                db.syncOffers();
                Navigator.pop(ctx);
              },
              child: Text('حذف', style: t(14, c: kRed)),
            ),
          ],
        ),
      );

  Widget _info(String s, [Color c = kGrey]) => Padding(padding: const EdgeInsets.only(top: 4), child: Text(s, style: t(12, w: FontWeight.w600, c: c, h: 1.5)));

  Widget _card(BuildContext c, Offer o) => GestureDetector(
        onTap: () => go(c, OfferForm(o: o)),
        child: Container(
          margin: const EdgeInsets.only(bottom: 10), padding: const EdgeInsets.all(14), decoration: card(),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(
                width: 52, padding: const EdgeInsets.symmetric(vertical: 8), alignment: Alignment.center,
                decoration: BoxDecoration(gradient: kGrad, borderRadius: BorderRadius.circular(12)),
                child: o.pct > 0 ? Text('${o.pct}%', style: t(15, c: Colors.white)) : const Icon(Icons.card_giftcard_rounded, color: Colors.white, size: 22),
              ),
              const SizedBox(width: 10),
              Expanded(child: two(o.title.isEmpty ? (o.pct > 0 ? 'خصم ${o.pct}%' : 'جائزة العميل رقم ${o.luckyN}') : o.title, o.scopeText)),
              _state(o),
            ]),
            gap(8),
            Text('من ${o.fromText} إلى ${o.toText}', style: t(12, w: FontWeight.w500, c: kGrey)),
            if (o.docs.isNotEmpty && o.scope.contains(0)) _info('خاص بـ: ${names(o.docs)}', kInk),
            if (o.needDoc.isNotEmpty) _info('لمن حجز عند: ${names([o.needDoc])}', kInk),
            if (o.luckyN > 0) _info(lucky(o), kRed),
            if (o.conds.isNotEmpty) _info(o.conds, kAmber),
            _info('انطبق على ${o.served} حجز'),
            Row(children: [
              Switch(value: o.on, onChanged: o.ended ? null : (v) { o.on = v; db.ping(); db.syncOffers(); }),
              Text(o.on ? 'مفعّل' : 'موقوف', style: t(12, w: FontWeight.w600, c: kGrey)),
              const Spacer(),
              TextButton.icon(onPressed: () => go(c, OfferForm(o: o)), icon: const Icon(Icons.edit_rounded, size: 18), label: Text('تعديل', style: t(13, c: kRed))),
              IconButton(icon: const Icon(Icons.delete_outline_rounded, color: kGrey), onPressed: () => _delete(c, o)),
            ]),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: db,
        builder: (c, _) {
          final live = db.offers.where((o) => o.on && !o.ended && !o.upcoming).length;
          final soon = db.offers.where((o) => o.on && o.upcoming).length;
          final old = db.offers.where((o) => o.ended).length;
          return RPage(
            'العروض',
            bottom: bar(c, [btn('+ عرض جديد', () => go(c, const OfferForm()))]),
            body: ListView(padding: const EdgeInsets.all(16), children: [
              Row(children: [
                for (final e in [('ساري', live, kGreen), ('مجدول', soon, kAmber), ('منتهي', old, kGrey)])
                  Expanded(
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 4), padding: const EdgeInsets.symmetric(vertical: 10), decoration: card(14),
                      child: Column(children: [Text('${e.$2}', style: t(18, c: e.$3)), Text(e.$1, style: t(12, c: kGrey))]),
                    ),
                  ),
              ]),
              gap(14),
              if (db.offers.isEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 30), child: Text('لا توجد عروض بعد. أضف عرضاً ليراه المرضى ويُخصم من سعر الطلب تلقائياً.', textAlign: TextAlign.center, style: t(13, w: FontWeight.w500, c: kGrey, h: 1.6))),
              for (final o in db.offers) _card(c, o),
            ]),
          );
        },
      );
}

/// إضافة/تعديل عرض: الاسم، النسبة، البدء والمدة، الخدمات، أخصائي معيّن، حجز مسبق عند أخصائي، العميل رقم N، أقل قيمة، سقف الخصم، المرضى الجدد.
class OfferForm extends StatefulWidget {
  const OfferForm({super.key, this.o});
  final Offer? o;
  @override
  State<OfferForm> createState() => _OfferFormState();
}

class _OfferFormState extends State<OfferForm> {
  static const starts = ['الآن', 'غداً', 'بعد 3 أيام', 'بعد أسبوع'];
  static const startDays = [0, 1, 3, 7];
  List<Doc> get myDocs => db.docs.toList(); // كل أخصائيي المركز (يشمل المدعوّين)، ويُقرأ عند كل بناء ليظهر فور تحميل القائمة
  late final title = TextEditingController(text: widget.o?.title ?? '');
  late final pct = TextEditingController(text: widget.o == null ? '' : '${widget.o!.pct}');
  late final days = TextEditingController(text: widget.o == null ? '14' : '${((widget.o!.toMs - widget.o!.fromMs) / 86400000).ceil().clamp(1, 90)}');
  late final minOrder = TextEditingController(text: (widget.o?.minOrder ?? 0) > 0 ? '${widget.o!.minOrder}' : '');
  late final maxDisc = TextEditingController(text: (widget.o?.maxDisc ?? 0) > 0 ? '${widget.o!.maxDisc}' : '');
  late final luckyN = TextEditingController(text: (widget.o?.luckyN ?? 0) > 0 ? '${widget.o!.luckyN}' : '');
  late final luckyPct = TextEditingController(text: '${widget.o?.luckyPct ?? 100}');
  late final scope = <int>{...(widget.o?.scope ?? <int>{0, 1, 2, 3})};
  late final start = <int>{widget.o == null ? 0 : -1}; // -1 = إبقاء موعد البدء الحالي
  late final docLics = <String>{...(widget.o?.docs ?? const <String>[])}; // رخص الأخصائيين المختارين
  late String needLic = widget.o?.needDoc ?? ''; // رخصة الأخصائي المشترط حجزه ('' = بدون)
  late bool newOnly = widget.o?.newOnly ?? false;

  @override
  void dispose() {
    for (final c in [title, pct, days, minOrder, maxDisc, luckyN, luckyPct]) {
      c.dispose();
    }
    super.dispose();
  }

  String get preview {
    final p = parseNum(pct.text), mo = parseNum(minOrder.text), md = parseNum(maxDisc.text), ln = parseNum(luckyN.text), lp = parseNum(luckyPct.text);
    final base = mo > 10000 ? mo : 10000;
    int disc(int x) {
      var d = base * x ~/ 100;
      if (md > 0 && d > md) d = md;
      return d;
    }

    return [
      if (p >= 1 && p <= 70) 'مثال: طلب بقيمة ${money(base)} ج.س ← خصم ${money(disc(p))} ← يدفع المريض ${money(base - disc(p))} ج.س',
      if (ln >= 2 && lp >= 1 && lp <= 100) 'العميل رقم $ln ← ${lp == 100 ? 'مجاناً' : 'خصم ${money(disc(lp))} ج.س'}',
    ].join('\n');
  }

  void save() {
    final p = parseNum(pct.text), d = parseNum(days.text), mo = parseNum(minOrder.text), md = parseNum(maxDisc.text), ln = parseNum(luckyN.text), lp = parseNum(luckyPct.text);
    if (p < 0 || p > 70 || (p == 0 && ln == 0)) return snack(context, 'نسبة الخصم من 1 إلى 70 (أو 0 إن كان العرض لجائزة العميل رقم N فقط)');
    if (d < 1 || d > 90) return snack(context, 'مدة العرض من 1 إلى 90 يوماً');
    if (scope.isEmpty) return snack(context, 'اختر خدمة واحدة على الأقل');
    if (ln != 0 && (ln < 2 || ln > 100000)) return snack(context, 'رقم العميل المحظوظ من 2 فأكثر');
    if (ln > 0 && (lp < 1 || lp > 100)) return snack(context, 'خصم العميل المحظوظ من 1 إلى 100');
    final now = DateTime.now();
    var from = widget.o?.fromMs ?? now.millisecondsSinceEpoch;
    if (start.first >= 0) {
      final off = startDays[start.first];
      from = off == 0 ? now.millisecondsSinceEpoch : DateTime(now.year, now.month, now.day + off).millisecondsSinceEpoch;
    }
    final o = widget.o ?? Offer(p, from, from + d * 86400000);
    o
      ..pct = p
      ..fromMs = from
      ..toMs = from + d * 86400000
      ..scope = {...scope}
      ..title = title.text.trim().length > 40 ? title.text.trim().substring(0, 40) : title.text.trim()
      ..minOrder = mo
      ..maxDisc = md
      ..newOnly = newOnly
      ..docs = scope.contains(0) ? docLics.toList() : <String>[]
      ..needDoc = needLic
      ..luckyN = ln
      ..luckyPct = ln > 0 ? lp : 100;
    if (widget.o == null) db.offers.add(o);
    db.ping();
    db.syncOffers();
    snack(context, 'تم حفظ العرض');
    Navigator.pop(context);
  }

  Widget _hint(String s) => Padding(padding: const EdgeInsets.only(top: 8), child: Text(s, style: t(11.5, w: FontWeight.w500, c: kGrey, h: 1.6)));

  String _label(Doc d) => d.invited ? '${d.name} (مدعو)' : d.name;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: db,
        builder: (context, _) {
          final ds = myDocs;
          final docIdx = <int>{for (var i = 0; i < ds.length; i++) if (docLics.contains(ds[i].lic)) i};
          final needIdx = <int>{ds.indexWhere((d) => d.lic == needLic) + 1}; // 0 = بدون
          return RPage(
            widget.o == null ? 'عرض جديد' : 'تعديل العرض',
            bottom: bar(context, [btn('حفظ العرض', save)]),
            body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 16), children: [
              fld('اسم العرض (اختياري)', title, hint: 'مثال: عرض د. عمر'),
              Row(children: [
                Expanded(child: fld('نسبة الخصم % (0 - 70)', pct, kb: TextInputType.number, fmt: [digitsFmt], onChanged: (_) => setState(() {}))),
                const SizedBox(width: 12),
                Expanded(child: fld('المدة بالأيام (1 - 90)', days, kb: TextInputType.number, fmt: [digitsFmt])),
              ]),
              sec('يبدأ'),
              if (widget.o != null && start.first < 0) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('يبدأ حالياً في ${widget.o!.fromText} — اختر خياراً لتغيير موعد البدء', style: t(12, w: FontWeight.w500, c: kGrey))),
              chips(starts, start, () => setState(() {})),
              sec('ينطبق على'),
              chips(kOfferScopes, scope, () => setState(() {}), multi: true),
              if (scope.contains(0)) ...[
                sec('خاص بأخصائي معيّن (اختياري)'),
                if (ds.isEmpty)
                  _hint('لا يوجد أخصائيون في مركزك بعد. أضفهم من صفحة «الأخصائيون».')
                else ...[
                  chips([for (final d in ds) _label(d)], docIdx, () => setState(() => docLics..clear()..addAll({for (final i in docIdx) ds[i].lic})), multi: true),
                  _hint('بدون اختيار = كل الأخصائيين. يخص «حجز العيادة» (مقابلة الأخصائي) فقط.'),
                ],
              ],
              sec('هدية الحجز: يشترط حجزاً عند أخصائي'),
              if (ds.isEmpty) _hint('لا يوجد أخصائيون في مركزك بعد.') else chips(['بدون', for (final d in ds) _label(d)], needIdx, () => setState(() => needLic = needIdx.first == 0 ? '' : ds[needIdx.first - 1].lic)),
              _hint('مثال: احجز عند د. عمر واحصل على خصم في فحوصات المعمل ← اختر «فحوصات المعمل» في «ينطبق على» ود. عمر هنا. يستفيد من لديه حجز غير ملغي عنده.'),
              sec('جائزة العميل رقم N (اختياري)'),
              Row(children: [
                Expanded(child: fld('كل عميل رقم', luckyN, hint: 'مثال: 100', kb: TextInputType.number, fmt: [digitsFmt], onChanged: (_) => setState(() {}))),
                const SizedBox(width: 12),
                Expanded(child: fld('خصمه % (100 = مجاناً)', luckyPct, kb: TextInputType.number, fmt: [digitsFmt], onChanged: (_) => setState(() {}))),
              ]),
              _hint('يُعدّ كل حجز غير ملغي انطبقت عليه شروط العرض. اجعل النسبة العامة 0 إن أردت الجائزة وحدها.'),
              sec('شروط أخرى (اختيارية)'),
              fld('أقل قيمة للطلب (ج.س)', minOrder, hint: '0 = بدون حد أدنى', kb: TextInputType.number, fmt: [digitsFmt], onChanged: (_) => setState(() {})),
              fld('أقصى قيمة للخصم (ج.س)', maxDisc, hint: '0 = بدون سقف', kb: TextInputType.number, fmt: [digitsFmt], onChanged: (_) => setState(() {})),
              switchRow('للمرضى الجدد فقط (لم يحجزوا في المركز من قبل)', newOnly, (v) => setState(() => newOnly = v)),
              gap(12),
              if (preview.isNotEmpty) panel([Text(preview, style: t(12.5, w: FontWeight.w600, c: kInk, h: 1.7))]),
              Text('إن تعدّدت العروض على نفس الخدمة يُطبَّق الأفضل للمريض فقط، ولا تُجمع العروض.', style: t(11.5, w: FontWeight.w500, c: kGrey, h: 1.6)),
            ]),
          );
        },
      );
}

/// المقاعد اليومية: الحجوزات مقابل الحد اليومي لكل أخصائي، وقرار إغلاق الحجز للمركز.
class SeatsScreen extends StatelessWidget {
  const SeatsScreen({super.key});

  Widget seatRow(String k) {
    final p = k.split('|');
    final d = db.docs.where((x) => x.lic == p[0]).firstOrNull;
    final n = db.load[k] ?? 0, cap = d?.cap ?? 0;
    final full = cap > 0 && n >= cap;
    return Container(
      margin: const EdgeInsets.only(bottom: 10), padding: const EdgeInsets.all(12), decoration: card(),
      child: Row(children: [
        Expanded(child: two('${d?.name ?? p[0]} · ${p[1]}', cap > 0 ? '$n من $cap${full ? ' · وصل الحد' : ''}' : '$n حجز')),
        Column(children: [
          Text('إغلاق الحجز', style: t(10.5, c: db.closed.contains(k) || full ? kRed : kGrey)),
          Switch(value: db.closed.contains(k), onChanged: (v) => db.setClosed(k, v)),
        ]),
      ]),
    );
  }

  /// إغلاق الحجز لأخصائي في يوم قادم حتى لو لم تصل حجوزات بعد (يُفتح لاحقاً من نفس القائمة).
  Future<void> addClosure(BuildContext c) async {
    final list = db.docs.where((d) => !d.invited).toList();
    if (list.isEmpty) return;
    final d = await showModalBottomSheet<Doc>(
      context: c,
      builder: (ctx) => SafeArea(child: ListView(shrinkWrap: true, children: [
        Padding(padding: const EdgeInsets.all(16), child: Text('اختر الأخصائي', style: t(15, w: FontWeight.w800))),
        for (final x in list) ListTile(title: Text(x.name, style: t(14, w: FontWeight.w700)), subtitle: Text(x.spec), onTap: () => Navigator.pop(ctx, x)),
      ])),
    );
    if (d == null || !c.mounted) return;
    final now = DateTime.now();
    final day = await showDatePicker(context: c, initialDate: now.add(const Duration(days: 1)), firstDate: now, lastDate: now.add(const Duration(days: 90)));
    if (day == null) return;
    final iso = '${day.year}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';
    db.setClosed('${d.lic}|$iso', true);
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: db,
    builder: (c, _) {
      final keys = {...db.load.keys, ...db.closed}.toList()..sort((a, b) => a.split('|')[1].compareTo(b.split('|')[1]));
      return RPage(
        'المقاعد اليومية',
        body: ListView(padding: const EdgeInsets.all(16), children: [
          OutlinedButton.icon(onPressed: () => addClosure(c), icon: const Icon(Icons.lock_clock_rounded), label: const Text('إغلاق الحجز ليوم محدد')),
          gap(12),
          if (keys.isEmpty) Text('لا حجوزات قادمة. حدد «عدد المرضى في اليوم» لكل أخصائي ليصلك تنبيه عند بلوغ الحد.', style: t(12.5, c: kGrey)),
          for (final k in keys) seatRow(k),
        ]),
      );
    },
  );
}

class HomeSvcScreen extends StatefulWidget {
  const HomeSvcScreen({super.key});
  @override
  State<HomeSvcScreen> createState() => _HomeSvcState();
}

class _HomeSvcState extends State<HomeSvcScreen> {
  final areas = {0, 1};
  static const pages = <Widget>[HomeDoctorScreen(), HomeNursingScreen(), HomeLabScreen()];

  Widget hubCard(BuildContext c, int i) {
    final s = db.svcs[i];
    final fresh = db.bookings.where((b) => b.type == 2 && b.svc == i && b.status == 'جديد').length;
    return GestureDetector(
      onTap: () => go(c, pages[i]),
      child: Container(
        margin: const EdgeInsets.only(bottom: 12), padding: const EdgeInsets.all(14), decoration: card(),
        child: Row(children: [
          tile(kHomeIcons[i], size: 52, dark: true),
          const SizedBox(width: 12),
          Expanded(child: two(s.name, '${fresh == 0 ? 'لا طلبات جديدة' : '$fresh طلب جديد'} · ${s.price} ج.س')),
          Switch(value: s.on, onChanged: (v) { s.on = v; db.ping(); db.syncHomeSvcs(); }),
          chev(kInk, 20),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: db,
        builder: (c, _) => RPage(
          'الخدمات المنزلية',
          body: ListView(padding: const EdgeInsets.all(16), children: [
            for (var i = 0; i < 3; i++) hubCard(c, i),
            sec('مناطق التغطية'),
            chips(['الخرطوم', 'بحري', 'أم درمان', 'شرق النيل'], areas, () => setState(() {}), multi: true),
          ]),
        ),
      );
}

// ── 8.1 Doctor home visit ──
class HomeDoctorScreen extends StatelessWidget {
  const HomeDoctorScreen({super.key});
  static const slots = ['صباحاً 8 - 12', 'ظهراً 12 - 4', 'مساءً 4 - 9'];
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: db,
        builder: (c, _) => RPage(
          'زيارة طبيب للمنزل',
          body: ListView(padding: const EdgeInsets.all(16), children: [
            svcHead(c, 0, 'طبيب عمومي يزور المريض في منزله', 'سعر الزيارة'),
            miniStats(0),
            panel([Text('يطلب المريض زيارة طبيب، ويرسل المركز أي طبيب عمومي متاح لديه ويتحمّل مسؤولية الزيارة.', style: t(12.5, w: FontWeight.w500, c: kGrey, h: 1.6))]),
            sec('فترات الزيارة'),
            chips(slots, db.visitSlots, db.ping, multi: true),
            reqs(0),
          ]),
        ),
      );
}

// ── 8.2 Home nursing ──
class HomeNursingScreen extends StatelessWidget {
  const HomeNursingScreen({super.key});
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: db,
        builder: (c, _) => RPage(
          'التمريض المنزلي',
          body: ListView(padding: const EdgeInsets.all(16), children: [
            svcHead(c, 1, 'ممرضون يقدّمون الرعاية في المنزل', 'السعر يبدأ من'),
            miniStats(1),
            secAdd('الخدمات التمريضية', () => addItem(c, 'إضافة خدمة تمريضية', db.nursing)),
            catalog(c, db.nursing, Icons.vaccines_rounded),
            secAdd('طاقم التمريض', () => addStaff(c, 1)),
            crew(1),
            reqs(1),
          ]),
        ),
      );
}

// ── 8.3 Home sample collection ──
class HomeLabScreen extends StatelessWidget {
  const HomeLabScreen({super.key});
  static const slots = ['صباحاً 6 - 9', 'صباحاً 9 - 12', 'مساءً 4 - 7'];
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: db,
        builder: (c, _) => RPage(
          'سحب العينات المنزلي',
          body: ListView(padding: const EdgeInsets.all(16), children: [
            svcHead(c, 2, 'فني المختبر يسحب العينة من المنزل', 'رسوم الانتقال والسحب'),
            miniStats(2),
            secAdd('التحاليل المتاحة', () => addItem(c, 'إضافة تحليل', db.tests)),
            catalog(c, db.tests, Icons.biotech_rounded),
            sec('فترات السحب'),
            chips(slots, db.labSlots, db.ping, multi: true),
            secAdd('فنيو المختبر', () => addStaff(c, 2)),
            crew(2),
            reqs(2),
          ]),
        ),
      );
}

// ═══════════════ 9. Reports ═══════════════
class ReportsScreen extends StatelessWidget {
  const ReportsScreen({super.key});
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: db,
        builder: (c, _) {
          const week = [.45, .7, .55, .9, .65, .8, .5];
          const names = ['س', 'ح', 'ن', 'ث', 'ر', 'خ', 'ج'];
          final total = db.bookings.length == 0 ? 1 : db.bookings.length;
          return RPage(
            'التقارير',
            body: ListView(padding: const EdgeInsets.all(16), children: [
              panel([Text('إجمالي الإيرادات', style: t(12.5, w: FontWeight.w500, c: kGrey)), Text('${money(db.revenue)} ج.س', style: t(26, c: kRed)), Text('من الحجوزات المؤكدة والمكتملة', style: t(11, w: FontWeight.w500, c: kGrey))]),
              panel([
                Text('الأسبوع الحالي', style: t(14)),
                gap(10),
                SizedBox(
                  height: 120,
                  child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    for (var i = 0; i < week.length; i++)
                      Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [Container(margin: const EdgeInsets.symmetric(horizontal: 6), height: 90 * week[i], decoration: BoxDecoration(gradient: kGrad, borderRadius: BorderRadius.circular(6))), gap(4), Text(names[i], style: t(11, c: kGrey))])),
                  ]),
                ),
              ]),
              panel([
                Text('الحجوزات حسب النوع', style: t(14)),
                gap(8),
                for (var i = 0; i < 3; i++)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(children: [
                      SizedBox(width: 90, child: Text(kTypes[i], style: t(12.5, w: FontWeight.w600))),
                      Expanded(child: ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(value: db.bookings.where((b) => b.type == i).length / total, minHeight: 8, color: kRed, backgroundColor: kLine))),
                      const SizedBox(width: 8),
                      Text('${db.bookings.where((b) => b.type == i).length}', style: t(12.5)),
                    ]),
                  ),
              ]),
              panel([Text('الأكثر طلباً', style: t(14)), gap(6), for (final d in db.docs.take(3)) kv(d.name, '${d.price} ج.س')]),
            ]),
          );
        },
      );
}

// ═══════════════ 10. Notifications ═══════════════
class NotifsScreen extends StatelessWidget {
  const NotifsScreen({super.key});
  @override
  Widget build(BuildContext context) => RPage(
        'الإشعارات',
        body: ListView(padding: const EdgeInsets.all(16), children: [
          for (final n in const [
            (Icons.mark_email_unread_rounded, 'حجز جديد', 'محمد عبد الرحيم حجز كشفاً مع د. أحمد - السبت 4:30 م', 'منذ 5 دقائق'),
            (Icons.bed_rounded, 'طلب حجز سرير', 'خالد يوسف يطلب سرير ICU لمدة 3 أيام', 'منذ ساعة'),
            (Icons.home_rounded, 'طلب خدمة منزلية', 'فاطمة أحمد تطلب تمريضاً منزلياً', 'منذ ساعتين'),
            (Icons.cancel_rounded, 'إلغاء حجز', 'ألغت آمنة إبراهيم موعد الأحد', 'أمس'),
            (Icons.star_rounded, 'تقييم جديد', 'حصل د. أحمد على تقييم 5 نجوم', 'أمس'),
          ])
            Container(
              margin: const EdgeInsets.only(bottom: 12), padding: const EdgeInsets.all(14), decoration: card(16),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                tile(n.$1), const SizedBox(width: 12),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(n.$2, style: t(14)), Text(n.$3, style: t(12, w: FontWeight.w500, c: kGrey, h: 1.5)), Text(n.$4, style: t(10.5, w: FontWeight.w500, c: const Color(0xFF9AA5B8)))])),
              ]),
            ),
        ]),
      );
}

// ═══════════════ 11. Account / center info ═══════════════
class AccountScreen extends StatelessWidget {
  const AccountScreen({super.key});
  Widget row(BuildContext c, IconData i, String s, {Widget? to, Widget? tr}) => InkWell(
        onTap: to == null ? null : () => go(c, to),
        child: Padding(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13), child: Row(children: [Icon(i, color: kRed), const SizedBox(width: 14), Expanded(child: Text(s, style: t(14))), tr ?? chev(kInk, 20)])),
      );
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: db,
        builder: (context, _) {
          final cn = db.center;
          final me = db.me;
          return RPage(
            'حسابي',
            nav: 3,
            body: ListView(padding: const EdgeInsets.all(16), children: [
              panel([
                Row(children: [
                  tile(Icons.local_hospital_rounded, size: 60, dark: true),
                  const SizedBox(width: 14),
                  Expanded(child: two(cn.name, '${kStates[cn.state]} - ${cn.locality} · ترخيص رقم ${cn.lic}')),
                  cn.status == 1 ? pill('موثّق', kGreenBg, kGreen) : pill(cn.status == 2 ? 'مرفوض' : 'قيد التحقق', kAmberBg, kAmber),
                ]),
                if (me != null) ...[
                  const Divider(color: kLine, height: 22),
                  kv('مسجّل الدخول باسم', '${me.name} · ${kRoles[me.role]}'),
                ],
              ]),
              Container(
                decoration: card(),
                child: Column(children: [
                  if (db.isManager) row(context, Icons.business_rounded, 'بيانات المركز وساعات العمل', to: const CenterInfoScreen()),
                  row(context, Icons.notifications_none_rounded, 'تنبيهات الحجوزات الجديدة', tr: Switch(value: db.notifyNew, onChanged: (v) {
                    db.notifyNew = v;
                    db.ping();
                  })),
                  if (db.isManager) row(context, Icons.group_rounded, 'مستخدمو المركز والصلاحيات', to: const UsersScreen()),
                  row(context, Icons.headset_mic_outlined, 'المساعدة والدعم', to: const HelpScreen()),
                  row(context, Icons.description_outlined, 'الشروط والخصوصية', to: const TermsScreen()),
                ]),
              ),
              gap(18),
              GestureDetector(
                onTap: () => logout(context),
                child: Padding(padding: const EdgeInsets.symmetric(horizontal: 14), child: Row(children: [const Icon(Icons.logout_rounded, color: kRed), const SizedBox(width: 12), Text('تسجيل الخروج', style: t(13.5, c: kRed))])),
              ),
              if (db.isManager) ...[
                gap(18),
                GestureDetector(
                  onTap: () => confirm(context, 'حذف حساب المركز', 'سيُحذف حساب المركز وكل بياناته (الحجوزات والأخصائيون والأسرّة والمستخدمون) نهائياً ولا يمكن التراجع.', 'حذف نهائي', () {
                    db.deleteAccount(); // في الإنتاج: طلب حذف إلى الخادم مع مراعاة الاحتفاظ بالسجلات النظامية
                    logout(context);
                  }),
                  child: Padding(padding: const EdgeInsets.symmetric(horizontal: 14), child: Row(children: [const Icon(Icons.delete_forever_rounded, color: kGrey), const SizedBox(width: 12), Text('حذف حساب المركز', style: t(13.5, w: FontWeight.w600, c: kGrey))])),
                ),
              ],
            ]),
          );
        },
      );
}

class CenterInfoScreen extends StatefulWidget {
  const CenterInfoScreen({super.key});
  @override
  State<CenterInfoScreen> createState() => _CenterInfoState();
}

class _CenterInfoState extends State<CenterInfoScreen> {
  CenterProfile get c => db.center;
  late final n = TextEditingController(text: c.name), ph = TextEditingController(text: c.phone), loc = TextEditingController(text: c.locality);
  late final ad = TextEditingController(text: c.address), from = TextEditingController(text: c.from), to = TextEditingController(text: c.to);
  late final licC = TextEditingController(text: c.lic); // يُحرَّر فقط ما دام الترخيص غير مكتمل (ضمن مهلة 6 أشهر)
  Uint8List? licBytes;
  late final kind = {c.kind}, svc = {...c.svc};
  late int state = c.state;

  @override
  void dispose() {
    for (final x in [n, ph, loc, ad, from, to, licC]) {
      x.dispose();
    }
    super.dispose();
  }

  Future<void> save() async {
    if (n.text.trim().length < 3) return snack(context, 'أدخل اسم المركز');
    if (svc.isEmpty) return snack(context, 'اختر خدمة واحدة على الأقل');
    final editLic = !c.licOk; // الترخيص المكتمل يتغيّر عبر الدعم فقط
    final newLic = licC.text.trim();
    if (editLic && newLic.isNotEmpty && newLic.length < 3) return snack(context, 'رقم الترخيص قصير جداً');
    if (editLic) {
      c.lic = newLic;
      if (licBytes != null) c.docAttached = true;
    }
    c
      ..name = n.text.trim()
      ..phone = ph.text.trim()
      ..locality = loc.text.trim()
      ..address = ad.text.trim()
      ..from = from.text.trim()
      ..to = to.text.trim()
      ..kind = kind.first
      ..state = state
      ..svc = {...svc};
    if (Fb.on && db.remoteCenterId.isNotEmpty) {
      try {
        await Fb.saveCenter(db.remoteCenterId, {
          'name': c.name,
          'phone': c.phone,
          'city': c.locality,
          'hood': c.locality,
          'hours': c.from + ' - ' + c.to,
          'address': c.address,
          'from': c.from,
          'to': c.to,
          'kind': c.kind,
          'state': c.state,
          'svc': c.svc.toList(),
          if (editLic) 'lic': c.lic,
        });
        if (editLic && licBytes != null) {
          final path = await Fb.uploadPrivate('licenses/${db.remoteCenterId}/${DateTime.now().millisecondsSinceEpoch}.jpg', licBytes!);
          await Fb.saveCenter(db.remoteCenterId, {'licensePath': path});
        }
      } catch (_) {
        return snack(context, 'تعذّر حفظ بيانات المركز على الخادم. حاول مجدداً.');
      }
    }
    db.ping();
    if (mounted) {
      snack(context, 'تم حفظ بيانات المركز');
      Navigator.pop(context);
    }
  }
  @override
  Widget build(BuildContext context) => RPage(
        'بيانات المركز',
        bottom: bar(context, [btn('حفظ التغييرات', save)]),
        body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 16), children: [
          fld('اسم المركز', n),
          sec('نوع المركز'),
          chips(kCenterKinds, kind, () => setState(() {})),
          if (c.licOk) ...[
            lockedRow('رقم الترخيص', c.lic),
            Padding(padding: const EdgeInsets.only(top: 6), child: Text('لتغيير رقم الترخيص تواصل مع الدعم لإعادة المراجعة.', style: t(11.5, w: FontWeight.w500, c: kGrey))),
          ] else ...[
            gap(8),
            panel([Text(licGraceText(c), style: t(12, w: FontWeight.w600, c: c.licOverdue ? kRed : kAmber, h: 1.6))]),
            fld('رقم ترخيص المركز', licC, ltr: true, hint: 'كما في شهادة الترخيص'),
            Container(
              padding: const EdgeInsets.all(12), decoration: card(16),
              child: Row(children: [
                tile((c.docAttached || licBytes != null) ? Icons.check_circle_rounded : Icons.upload_file_rounded, size: 40),
                const SizedBox(width: 12),
                Expanded(child: two('صورة شهادة الترخيص', (c.docAttached || licBytes != null) ? 'تم إرفاق صورة الترخيص' : 'صورة واضحة وسارية المفعول')),
                GestureDetector(
                  onTap: () async {
                    final bytes = await Fb.pickImage();
                    if (bytes == null || !mounted) return;
                    setState(() => licBytes = bytes);
                  },
                  child: Text(licBytes != null ? 'تغيير' : (c.docAttached ? 'استبدال' : 'إرفاق'), style: t(13, c: kRed)),
                ),
              ]),
            ),
            gap(8),
          ],
          fld('هاتف المركز', ph, kb: TextInputType.phone, ltr: true),
          sec('الولاية'),
          dd(state, kStates, (v) => setState(() => state = v)),
          fld('المحلية / الحي', loc),
          fld('العنوان التفصيلي', ad, lines: 2),
          Row(children: [Expanded(child: fld('بداية الدوام', from)), const SizedBox(width: 12), Expanded(child: fld('نهاية الدوام', to))]),
          sec('الخدمات التي يقدّمها المركز'),
          chips(kTypes, svc, () => setState(() {}), multi: true),
        ]),
      );
}

// ═══════════════ 12. Users & permissions (مستخدمو المركز والصلاحيات) ═══════════════
class UsersScreen extends StatelessWidget {
  const UsersScreen({super.key});
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: db,
        builder: (c, _) => RPage(
          'مستخدمو المركز',
          bottom: db.isManager ? bar(c, [btn('+ إضافة مستخدم', () => go(c, const MemberForm()))]) : null,
          body: !db.isManager
              ? empty(Icons.lock_rounded, 'هذه الصفحة لمدير المركز فقط')
              : ListView(padding: const EdgeInsets.all(16), children: [
                  panel([Text('كل مستخدم يدخل ببريده الإلكتروني (أو Google) ورمز PIN من 6 أرقام، بدون OTP. حدّد لموظف الاستقبال ما يستطيع فعله.', style: t(12, w: FontWeight.w500, c: kGrey, h: 1.6))]),
                  for (final m in db.members)
                    GestureDetector(
                      onTap: () => go(c, MemberForm(m: m)),
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 12), padding: const EdgeInsets.all(14), decoration: card(),
                        child: Row(children: [
                          tile(m.role == 0 ? Icons.admin_panel_settings_rounded : Icons.support_agent_rounded, size: 48, dark: m.role == 0),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text('${m.name}${identical(m, db.me) ? ' (أنت)' : ''}', style: t(14.5, w: FontWeight.w800)),
                              Text(m.email.isNotEmpty ? m.email : fmtPhone(m.phone), textDirection: TextDirection.ltr, style: t(12, w: FontWeight.w500, c: kGrey)),
                              gap(6),
                              Row(children: [pill(kRoles[m.role], kChip, kInk), if (!m.active) ...[const SizedBox(width: 6), pill('موقوف', kAmberBg, kAmber)]]),
                            ]),
                          ),
                          chev(kInk, 20),
                        ]),
                      ),
                    ),
                ]),
        ),
      );
}

class MemberForm extends StatefulWidget {
  const MemberForm({super.key, this.m});
  final Member? m;
  @override
  State<MemberForm> createState() => _MemberState();
}

class _MemberState extends State<MemberForm> {
  Member? get m => widget.m;
  late final n = TextEditingController(text: m?.name), em = TextEditingController(text: m?.email), ph = TextEditingController(text: m?.phone.replaceFirst('+249', ''));
  late final role = {m?.role ?? 1}, perms = {...(m?.perms ?? {0, 1})};
  late bool active = m?.active ?? true;

  bool get isMe => m != null && identical(m, db.me);
  bool get lastMgr => m != null && m!.role == 0 && db.members.where((x) => x.role == 0 && x.active).length <= 1;

  @override
  void dispose() {
    n.dispose();
    em.dispose();
    ph.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (n.text.trim().length < 3) return snack(context, 'أدخل اسم المستخدم');
    final email = m == null ? normEmail(em.text) : m!.email;
    // سجل قديم بلا بريد (كان مفتاحه الهاتف): نبقي مفتاحه كما هو.
    final key = m == null ? email : (m!.email.isNotEmpty ? m!.email : m!.phone);
    if (key == null || key.isEmpty) return snack(context, 'أدخل بريداً إلكترونياً صحيحاً للمستخدم');
    final p = ph.text.trim().isEmpty ? '' : normPhone(ph.text);
    if (p == null) return snack(context, 'رقم الهاتف غير صحيح — أو اتركه فارغاً');
    if (m == null && db.memberByEmail(email!) != null) return snack(context, 'هذا البريد مضاف مسبقاً');
    final r = role.first;
    if ((isMe || lastMgr) && (r != m!.role || !active)) return snack(context, isMe ? 'لا يمكنك تغيير دورك أو إيقاف حسابك' : 'لا يمكن إيقاف آخر مدير أو تغيير دوره');
    final ps = r == 0 ? {0, 1, 2, 3} : {...perms};
    final member = m ?? Member(n.text.trim(), p, r, perms: ps, email: email ?? '');
    member
      ..name = n.text.trim()
      ..phone = p
      ..role = r
      ..perms = ps
      ..active = active;
    try {
      if (Fb.on) {
        await Fb.saveMember(key, {
          if (m == null) 'uid': '',
          'centerId': db.remoteCenterId,
          if ((email ?? '').isNotEmpty) 'email': email,
          'phone': p,
          'name': member.name,
          'role': member.role,
          'perms': member.perms.toList(),
          'active': member.active,
        });
      }
    } catch (_) {
      return snack(context, 'تعذّر حفظ المستخدم على الخادم. تحقق من الصلاحيات.');
    }
    if (m == null) {
      db.members.add(member);
      snack(context, 'تمت إضافة ${member.name} — ينشئ حسابه من «حساب جديد» بنفس البريد ورمز PIN يختاره');
    } else {
      snack(context, 'تم حفظ التعديلات');
    }
    db.ping();
    if (mounted) Navigator.pop(context);
  }
  @override
  Widget build(BuildContext context) => RPage(
        m == null ? 'إضافة مستخدم' : 'تعديل مستخدم',
        bottom: bar(context, [
          btn('حفظ', save),
          if (m != null && !isMe && !lastMgr)
            btn('حذف المستخدم', () => confirm(context, 'حذف المستخدم', 'سيفقد ${m!.name} الدخول إلى المركز.', 'حذف', () async {
                  if (Fb.on) {
                    // لا توجد دالة حذف في Fb: نوقف العضوية على الخادم حتى يُسحب الدخول فعلاً (وإلا أعادها المستمع).
                    try {
                      await Fb.saveMember(m!.email.isNotEmpty ? m!.email : m!.phone, {'active': false});
                    } catch (_) {
                      if (mounted) snack(context, 'تعذّر سحب صلاحية المستخدم من الخادم. تحقق من الصلاحيات.');
                      return;
                    }
                  }
                  db.members.remove(m);
                  db.ping();
                  if (mounted) Navigator.pop(context);
                }), outline: true, h: 44),
        ]),
        body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 16), children: [
          fld('الاسم', n, hint: 'اسم الموظف'),
          m == null
              ? fld('البريد الإلكتروني (للدخول)', em, hint: 'name@gmail.com', kb: TextInputType.emailAddress, ltr: true, fmt: [FilteringTextInputFormatter.deny(RegExp(r'\s'))])
              : lockedRow('البريد الإلكتروني (للدخول)', m!.email.isNotEmpty ? m!.email : '—'),
          phoneFld('رقم الهاتف (للتواصل — اختياري)', ph),
          sec('الدور'),
          chips(kRoles, role, () => setState(() {})),
          if (role.first == 1) ...[
            sec('الصلاحيات'),
            chips(kPerms, perms, () => setState(() {}), multi: true),
          ] else
            Padding(padding: const EdgeInsets.only(top: 12), child: Text('المدير يملك كل الصلاحيات ويدير المستخدمين وبيانات المركز.', style: t(12, w: FontWeight.w500, c: kGrey, h: 1.6))),
          if (m != null) ...[
            gap(6),
            switchRow('الحساب فعّال', active, (v) => setState(() => active = v)),
          ],
        ]),
      );
}

// ═══════════════ 13. Help & Terms ═══════════════
class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key});
  static const faq = <(String, String)>[
    ('كيف أضيف أخصائياً لمركزي؟', 'من الإدارة ← الأخصائيون ← إضافة أخصائي، ثم أدخل رقم تسجيله في المجلس الطبي. إن كان مسجّلاً لدينا يظهر ملفه مباشرة فتضيفه بشروط مركزك (السعر والدوام)، وإلا تسجّله كأخصائي جديد.'),
    ('كيف أسجّل الدخول؟', 'تدخل ببريدك الإلكتروني (أو حساب Google) ورمز PIN من 6 أرقام. الموظف المضاف إلى مركز يؤكد بريده برابط مرة واحدة. لا نرسل رسائل SMS.'),
    ('نسيت رمز PIN، ماذا أفعل؟', 'في شاشة الدخول اكتب بريدك واضغط «نسيت رمز PIN؟». يصلك رابط تعيّن منه رمزاً جديداً من 6 أرقام إنجليزية (0-9).'),
    ('كيف أضيف موظف استقبال؟', 'من حسابي ← مستخدمو المركز والصلاحيات ← إضافة مستخدم. اكتب بريده الإلكتروني واختر دوره وصلاحياته، ثم ينشئ الموظف حسابه من «حساب جديد» بنفس البريد ورمز PIN يختاره، فيرتبط بالمركز تلقائياً.'),
    ('ماذا يعني «قيد التحقق»؟', 'فريق طبيبك يراجع ترخيص المركز وبياناته. أثناء ذلك تستطيع دخول التطبيق وتجهيز مركزك.'),
    ('كيف أغيّر رقم هاتف المدير؟', 'رقم المدير هو هوية الدخول، لذلك يتطلب تغييره تواصلاً مع الدعم للتحقق من هويتك.'),
  ];
  @override
  Widget build(BuildContext context) => RPage(
        'المساعدة والدعم',
        body: ListView(padding: const EdgeInsets.all(16), children: [
          panel([
            Text('تواصل مع الدعم', style: t(14)),
            gap(8),
            InkWell(
              onTap: () {
                Clipboard.setData(ClipboardData(text: kSupportPhone));
                snack(context, 'تم نسخ رقم الدعم');
              },
              child: Row(children: [
                const Icon(Icons.support_agent_rounded, color: kRed),
                const SizedBox(width: 10),
                Expanded(child: Text(kSupportPhone, textDirection: TextDirection.ltr, style: t(14.5))),
                const Icon(Icons.copy_rounded, size: 18, color: kGrey),
              ]),
            ),
          ]),
          sec('الأسئلة الشائعة'),
          Container(
            decoration: card(),
            child: Column(children: [
              for (final f in faq)
                Theme(
                  data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    iconColor: kRed, textColor: kInk, collapsedTextColor: kInk,
                    title: Text(f.$1, style: t(13.5)),
                    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                    expandedCrossAxisAlignment: CrossAxisAlignment.start,
                    children: [Text(f.$2, style: t(12.5, w: FontWeight.w500, c: kGrey, h: 1.7))],
                  ),
                ),
            ]),
          ),
          gap(14),
          GestureDetector(
            onTap: () => go(context, const TermsScreen()),
            child: Row(children: [const Icon(Icons.description_outlined, color: kRed), const SizedBox(width: 10), Text('الشروط والخصوصية', style: t(13.5, c: kRed))]),
          ),
        ]),
      );
}

class TermsScreen extends StatelessWidget {
  const TermsScreen({super.key});
  // نص مبدئي للعرض — يجب أن يراجعه مستشار قانوني قبل النشر.
  static const items = <(String, String)>[
    ('الاستخدام', 'يقدّم المركز خدماته الطبية عبر طبيبك، ويلتزم بصحة بيانات المركز وترخيصه وتحديثها عند أي تغيير.'),
    ('بيانات الأخصائيين', 'يلتزم المركز بإضافة الأخصائيين بعلمهم وموافقتهم، وبأن يكونوا مسجّلين لدى الجهة المهنية المختصة. يراجع فريق طبيبك تسجيل الأخصائي الجديد قبل ظهوره للمرضى.'),
    ('زيارة الطبيب المنزلية', 'يرسل المركز طبيباً عمومياً مسجّلاً لدى المجلس الطبي، ويعرّف الطبيب بنفسه ويبرز بطاقته للمريض، ويحتفظ المركز بسجل للطبيب الذي نفّذ كل زيارة، ويتحمّل المركز مسؤولية الزيارة.'),
    ('خصوصية المرضى', 'بيانات المرضى والحجوزات سرّية، ولا تُستخدم إلا لتقديم الخدمة المحجوزة، ولا يجوز مشاركتها مع أي طرف آخر.'),
    ('الحسابات والدخول', 'يتم الدخول بالبريد الإلكتروني (أو Google) ورمز PIN. المركز مسؤول عن مستخدميه وصلاحياتهم، وعن عدم مشاركة رموز PIN.'),
    ('الإيقاف والحذف', 'يحق لطبيبك إيقاف أي حساب يخالف هذه الشروط. ويمكن لمدير المركز حذف حساب المركز من صفحة حسابي.'),
  ];
  @override
  Widget build(BuildContext context) => RPage(
        'الشروط والخصوصية',
        body: ListView(padding: const EdgeInsets.all(16), children: [
          for (final it in items) panel([Text(it.$1, style: t(14.5, w: FontWeight.w800)), gap(6), Text(it.$2, style: t(12.5, w: FontWeight.w500, c: kGrey, h: 1.8))]),
          Center(child: Text('نص مبدئي للعرض', style: t(11, w: FontWeight.w500, c: kGrey))),
        ]),
      );
}
