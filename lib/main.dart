import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'dart:io' show File;
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

late SharedPreferences prefs;
final ValueNotifier<int> appEpoch = ValueNotifier<int>(0);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  prefs = await SharedPreferences.getInstance();
  themeMode.value = prefs.getString('theme') == 'light' ? ThemeMode.light : ThemeMode.dark;
  if (prefs.getBool('seed_user_v1') != true) {
    final hasData = _bkKeys.any((k) => prefs.getString(k) != null);
    if (!hasData) {
      final d = parseBackup(_seedBackup);
      if (d != null) await writeBackupToPrefs(d);
    }
    await prefs.setBool('seed_user_v1', true);
  }
  try {
    await initNotifications();
    await rescheduleAll();
  } catch (_) {}
  runApp(const App());
}

// ---------- Yardımcılar ----------
typedef Rec = Map<String, dynamic>;

class Pal {
  final Color bg, surface, surface2, line, text, muted;
  const Pal(this.bg, this.surface, this.surface2, this.line, this.text, this.muted);
  static const dark = Pal(Color(0xFF0B1020), Color(0xFF141A2E), Color(0xFF1C2440), Color(0xFF262F4D), Color(0xFFF2F4FF), Color(0xFF98A2C3));
  static const light = Pal(Color(0xFFF4F5FA), Color(0xFFFFFFFF), Color(0xFFEEF0F8), Color(0xFFE3E6F0), Color(0xFF12162B), Color(0xFF6B7494));
}

Pal pal(BuildContext c) => Theme.of(c).brightness == Brightness.dark ? Pal.dark : Pal.light;
Color accent(BuildContext c, Color a) =>
    Theme.of(c).brightness == Brightness.dark ? a : Color.lerp(a, Colors.black, 0.35)!;
final ValueNotifier<ThemeMode> themeMode = ValueNotifier<ThemeMode>(ThemeMode.dark);

String todayLabel() {
  final d = DateTime.now();
  return '${d.day} ${_monthNames[d.month - 1]} ${d.year} ${_weekNames[d.weekday - 1]}';
}

Color dueColorC(BuildContext c, int d) {
  final dark = Theme.of(c).brightness == Brightness.dark;
  if (d < 0) return dark ? const Color(0xFFFF6B6B) : const Color(0xFFD9480F);
  if (d <= 30) return dark ? const Color(0xFFFFB020) : const Color(0xFFE08A00);
  return dark ? const Color(0xFF3DDC97) : const Color(0xFF2B8A3E);
}

String dueShort(int d) => d < 0 ? '${-d} gün geçti' : (d == 0 ? 'Bugün' : '$d gün');

Widget pill(BuildContext c, String text, Color color) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(color: color.withOpacity(0.16), borderRadius: BorderRadius.circular(12)),
      child: Text(text, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600)),
    );

List<Rec> loadList(String key) {
  final s = prefs.getString(key);
  if (s == null) return [];
  return (jsonDecode(s) as List).map((e) => Rec.from(e as Map)).toList();
}

Future<void> saveList(String key, List<Rec> l) =>
    prefs.setString(key, jsonEncode(l));

String newId() => DateTime.now().microsecondsSinceEpoch.toString();
String two(int n) => n.toString().padLeft(2, '0');
String fmtDate(DateTime d) => '${two(d.day)}.${two(d.month)}.${d.year}';
String ym(DateTime d) => '${d.year}-${two(d.month)}';

DateTime parseDate(dynamic s) {
  final p = (s ?? '').toString().split('.');
  if (p.length == 3) {
    final d = int.tryParse(p[0]), m = int.tryParse(p[1]), y = int.tryParse(p[2]);
    if (d != null && m != null && y != null) return DateTime(y, m, d);
  }
  return DateTime(2000);
}

double toNum(dynamic s) =>
    double.tryParse((s ?? '').toString().replaceAll(',', '.')) ?? 0;

String money(num v) => '${v.toStringAsFixed(2)} ₺';

Future<bool> confirmDelete(BuildContext c, [String? msg]) async {
  final r = await showDialog<bool>(
    context: c,
    builder: (ctx) => AlertDialog(
      title: const Text('Silinsin mi?'),
      content: msg == null ? null : Text(msg),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Vazgeç')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Sil')),
      ],
    ),
  );
  return r ?? false;
}

// ---------- Bildirimler ----------
final FlutterLocalNotificationsPlugin notifPlugin = FlutterLocalNotificationsPlugin();

const NotificationDetails _notifDetails = NotificationDetails(
  android: AndroidNotificationDetails(
    'hatirlatma',
    'Hatırlatmalar',
    channelDescription: 'Kişisel hatırlatmalar',
    importance: Importance.max,
    priority: Priority.high,
  ),
);

Future<void> initNotifications() async {
  tzdata.initializeTimeZones();
  tz.setLocalLocation(tz.getLocation('Europe/Istanbul'));
  const init = InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher'));
  await notifPlugin.initialize(init);
  final a = notifPlugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  try {
    await a?.requestNotificationsPermission();
    final ok = await a?.canScheduleExactNotifications();
    if (ok == false) await a?.requestExactAlarmsPermission();
  } catch (_) {}
}

DateTime? parseAt(String date, String time) {
  final d = parseDate(date);
  final p = time.split(':');
  if (p.length != 2) return null;
  final h = int.tryParse(p[0]), m = int.tryParse(p[1]);
  if (h == null || m == null) return null;
  return DateTime(d.year, d.month, d.day, h, m);
}

int newNid() => 1000000000 + DateTime.now().microsecondsSinceEpoch % 900000000;

Future<void> scheduleReminder(Rec r) async {
  if (r['at'] == null || r['nid'] == null) return;
  final when = tz.TZDateTime.from(DateTime.parse('${r['at']}'), tz.local);
  if (when.isBefore(tz.TZDateTime.now(tz.local))) return;
  final id = r['nid'] as int;
  final head = '${r['ntitle'] ?? 'Hatırlatma'}';
  final body = '${r['body'] ?? r['title']}';
  try {
    await notifPlugin.zonedSchedule(id, head, body, when, _notifDetails,
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime);
  } catch (_) {
    try {
      await notifPlugin.zonedSchedule(id, head, body, when, _notifDetails,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime);
    } catch (_) {}
  }
}

Future<void> rescheduleAll() async {
  for (final r in loadList('reminders')) {
    if (r['done'] != true) await scheduleReminder(r);
  }
  for (final r in loadList('vehicle_entries')) {
    if (r['kind'] == 'tax') await scheduleReminder(r);
  }
  for (final r in loadList('payments')) {
    await scheduleReminder(r);
  }
  for (final r in loadList('tasks')) {
    await scheduleReminder(r);
  }
  for (final r in loadRecurring()) {
    await scheduleRecurring(r);
  }
}

Future<void> scheduleRecurring(Rec r) async {
  if (r['nid'] == null) return;
  final t = '${r['time'] ?? ''}'.split(':');
  final h = t.length == 2 ? (int.tryParse(t[0]) ?? 9) : 9;
  final m = t.length == 2 ? (int.tryParse(t[1]) ?? 0) : 0;
  final base = (r['nid'] as int) * 10;
  for (final wd in (r['days'] as List)) {
    final w = wd as int;
    final now = tz.TZDateTime.now(tz.local);
    var when = tz.TZDateTime(tz.local, now.year, now.month, now.day, h, m);
    for (var i = 0; i < 9 && (when.weekday != w || !when.isAfter(now)); i++) {
      when = when.add(const Duration(days: 1));
    }
    try {
      await notifPlugin.zonedSchedule(base + w, 'Hatırlatma', '${r['title']}', when, _notifDetails,
          androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
          uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
          matchDateTimeComponents: DateTimeComponents.dayOfWeekAndTime);
    } catch (_) {
      try {
        await notifPlugin.zonedSchedule(base + w, 'Hatırlatma', '${r['title']}', when, _notifDetails,
            androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
            uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
            matchDateTimeComponents: DateTimeComponents.dayOfWeekAndTime);
      } catch (_) {}
    }
  }
}

Future<void> cancelRecurring(Rec r) async {
  if (r['nid'] == null) return;
  for (var w = 1; w <= 7; w++) {
    try {
      await notifPlugin.cancel((r['nid'] as int) * 10 + w);
    } catch (_) {}
  }
}

Future<void> cancelReminder(Rec r) async {
  try {
    await notifPlugin.cancel(r['nid'] as int);
  } catch (_) {}
}

class F {
  final String key, label, init;
  final bool number, date, time;
  final List<String> options;
  const F(this.key, this.label,
      {this.number = false, this.date = false, this.time = false, this.init = '', this.options = const []});
}

Future<Map<String, String>?> inputDialog(BuildContext context, String title, List<F> fields) {
  final ctrls = {for (final f in fields) f.key: TextEditingController(text: f.init)};
  return showDialog<Map<String, String>>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final f in fields)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (f.options.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Wrap(spacing: 6, runSpacing: 0, children: [
                        for (final o in f.options)
                          ActionChip(label: Text(o), onPressed: () => ctrls[f.key]!.text = o),
                      ]),
                    ),
                  TextField(
                    controller: ctrls[f.key],
                    readOnly: f.date || f.time,
                    keyboardType: f.number
                        ? const TextInputType.numberWithOptions(decimal: true)
                        : TextInputType.text,
                    decoration: InputDecoration(
                      labelText: f.label,
                      border: const OutlineInputBorder(),
                      suffixIcon: f.date ? const Icon(Icons.calendar_today) : (f.time ? const Icon(Icons.access_time) : null),
                    ),
                    onTap: f.time
                        ? () async {
                            final tm = await showTimePicker(context: ctx, initialTime: TimeOfDay.now());
                            if (tm != null) ctrls[f.key]!.text = '${two(tm.hour)}:${two(tm.minute)}';
                          }
                        : f.date
                        ? () async {
                            final t = ctrls[f.key]!.text;
                            final d = await showDatePicker(
                              context: ctx,
                              initialDate: t.isEmpty ? DateTime.now() : parseDate(t),
                              firstDate: DateTime(2000),
                              lastDate: DateTime(2100),
                            );
                            if (d != null) ctrls[f.key]!.text = fmtDate(d);
                          }
                        : null,
                  ),
                ]),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('İptal')),
        FilledButton(
          onPressed: () => Navigator.pop(
              ctx, {for (final e in ctrls.entries) e.key: e.value.text.trim()}),
          child: const Text('Kaydet'),
        ),
      ],
    ),
  );
}

Widget emptyState(String text) => Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.inbox_outlined, size: 56, color: Colors.grey),
          const SizedBox(height: 8),
          Text(text, textAlign: TextAlign.center, style: const TextStyle(color: Colors.grey)),
        ]),
      ),
    );

PreferredSizeWidget heroBar(String title, List<Color> colors, {PreferredSizeWidget? bottom}) => AppBar(
      toolbarHeight: 88,
      centerTitle: false,
      titleSpacing: 20,
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      bottom: bottom,
      title: Builder(builder: (c) {
        final p = pal(c);
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: -0.5, color: p.text)),
          const SizedBox(height: 2),
          Row(children: [
            Container(width: 6, height: 6, decoration: BoxDecoration(shape: BoxShape.circle, color: accent(c, colors[0]))),
            const SizedBox(width: 8),
            Text(todayLabel(), style: TextStyle(fontSize: 13, color: p.muted, fontWeight: FontWeight.w400)),
          ]),
        ]);
      }),
      actions: [
        Builder(
          builder: (c) => Padding(
            padding: const EdgeInsets.only(right: 20),
            child: CircleAvatar(
              radius: 22,
              backgroundColor: colors[0].withOpacity(0.18),
              child: Text('G', style: TextStyle(color: accent(c, colors[0]), fontWeight: FontWeight.w800, fontSize: 20)),
            ),
          ),
        ),
      ],
    );

const deleteHint = Padding(
  padding: EdgeInsets.fromLTRB(20, 0, 20, 6),
  child: Text('Düzenlemek veya silmek için kaydın üzerine uzun basın', style: TextStyle(color: Colors.grey, fontSize: 12)),
);

Future<bool> deleteSheet(BuildContext c, String title) async {
  final r = await showModalBottomSheet<bool>(
    context: c,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
        ),
        ListTile(
          leading: const Icon(Icons.delete_outline, color: Colors.red),
          title: const Text('Sil', style: TextStyle(color: Colors.red)),
          onTap: () => Navigator.pop(ctx, true),
        ),
        ListTile(
          leading: const Icon(Icons.close),
          title: const Text('Vazgeç'),
          onTap: () => Navigator.pop(ctx, false),
        ),
      ]),
    ),
  );
  return r ?? false;
}

Future<String?> actionSheet(BuildContext c, String title) {
  return showModalBottomSheet<String>(
    context: c,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
        ),
        ListTile(
          leading: const Icon(Icons.edit_outlined),
          title: const Text('Düzenle'),
          onTap: () => Navigator.pop(ctx, 'edit'),
        ),
        ListTile(
          leading: const Icon(Icons.delete_outline, color: Colors.red),
          title: const Text('Sil', style: TextStyle(color: Colors.red)),
          onTap: () => Navigator.pop(ctx, 'delete'),
        ),
        ListTile(
          leading: const Icon(Icons.close),
          title: const Text('Vazgeç'),
          onTap: () => Navigator.pop(ctx),
        ),
      ]),
    ),
  );
}

class Tile extends StatelessWidget {
  final Color color;
  final Widget? leading, title, subtitle, trailing;
  final VoidCallback? onTap, onLongPress;
  final bool isThreeLine;
  const Tile({super.key, required this.color, this.leading, this.title, this.subtitle, this.trailing, this.onTap, this.onLongPress, this.isThreeLine = false});
  @override
  Widget build(BuildContext c) {
    final p = pal(c);
    return Card(
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      color: p.surface,
      margin: const EdgeInsets.fromLTRB(16, 5, 16, 5),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: BorderSide(color: p.line)),
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
        leading: leading == null
            ? null
            : Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(shape: BoxShape.circle, color: color.withOpacity(0.16)),
                child: IconTheme(data: IconThemeData(color: accent(c, color), size: 22), child: leading!),
              ),
        title: title,
        subtitle: subtitle,
        trailing: trailing,
        onTap: onTap,
        onLongPress: onLongPress,
        isThreeLine: isThreeLine,
      ),
    );
  }
}

class CTile extends StatelessWidget {
  final Color color;
  final bool? value;
  final ValueChanged<bool?>? onChanged;
  final Widget? title, subtitle, secondary;
  final VoidCallback? onLongPress;
  const CTile({super.key, required this.color, this.value, this.onChanged, this.title, this.subtitle, this.secondary, this.onLongPress});
  @override
  Widget build(BuildContext c) {
    final p = pal(c);
    return GestureDetector(
      onLongPress: onLongPress,
      child: Card(
        elevation: 0,
        clipBehavior: Clip.antiAlias,
        color: p.surface,
        margin: const EdgeInsets.fromLTRB(16, 5, 16, 5),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: BorderSide(color: p.line)),
        child: CheckboxListTile(
          value: value,
          onChanged: onChanged,
          title: title,
          subtitle: subtitle,
          secondary: secondary,
          activeColor: accent(c, color),
          checkColor: const Color(0xFF0B1020),
          controlAffinity: ListTileControlAffinity.leading,
        ),
      ),
    );
  }
}

ThemeData buildTheme(Brightness b) {
  final dark = b == Brightness.dark;
  final p = dark ? Pal.dark : Pal.light;
  final cs = ColorScheme.fromSeed(seedColor: const Color(0xFF5C7CFA), brightness: b).copyWith(
    primary: const Color(0xFF5C7CFA),
    onPrimary: dark ? const Color(0xFF0B1020) : Colors.white,
    surface: p.surface,
    onSurface: p.text,
    onSurfaceVariant: p.muted,
    outline: p.line,
    outlineVariant: p.line,
    surfaceContainerLowest: p.bg,
    surfaceContainerLow: p.surface,
    surfaceContainer: p.surface,
    surfaceContainerHigh: p.surface2,
    surfaceContainerHighest: p.surface2,
  );
  return ThemeData(
    useMaterial3: true,
    brightness: b,
    colorScheme: cs,
    scaffoldBackgroundColor: p.bg,
    canvasColor: p.surface,
    dividerColor: p.line,
    bottomSheetTheme: BottomSheetThemeData(backgroundColor: p.surface, surfaceTintColor: Colors.transparent),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(elevation: 4, shape: StadiumBorder()),
  );
}

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<ThemeMode>(
        valueListenable: themeMode,
        builder: (_, mode, __) => MaterialApp(
        themeMode: mode,
        title: 'Kişisel Takip',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        locale: const Locale('tr', 'TR'),
        supportedLocales: const [Locale('tr', 'TR')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: ValueListenableBuilder<int>(valueListenable: appEpoch, builder: (_, e, __) => Home(key: ValueKey(e))),
      ));
}

class _NavItem {
  final IconData icon;
  final String label;
  final Color color;
  const _NavItem(this.icon, this.label, this.color);
}

const _navItems = [
  _NavItem(Icons.checklist, 'Günlük', Color(0xFF5C7CFA)),
  _NavItem(Icons.directions_car, 'Araçlar', Color(0xFF22D3EE)),
  _NavItem(Icons.notifications_active, 'Hatırlat', Color(0xFFFF6B9A)),
  _NavItem(Icons.calendar_month, 'Vardiya', Color(0xFFA78BFA)),
  _NavItem(Icons.payments, 'Ödemeler', Color(0xFF34D399)),
  _NavItem(Icons.settings, 'Ayarlar', Color(0xFF74C0FC)),
];

class _FloatNav extends StatelessWidget {
  final int index;
  final ValueChanged<int> onTap;
  const _FloatNav({required this.index, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = pal(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        child: Container(
          height: 68,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: BorderRadius.circular(34),
            border: Border.all(color: p.line),
            boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.3), blurRadius: 24, offset: const Offset(0, 10))],
          ),
          child: Row(children: [
            for (var i = 0; i < _navItems.length; i++) _item(context, i, p),
          ]),
        ),
      ),
    );
  }

  Widget _item(BuildContext context, int i, Pal p) {
    final it = _navItems[i];
    final on = i == index;
    final c = accent(context, it.color);
    return Expanded(
      flex: on ? 3 : 1,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onTap(i),
        child: Center(
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            height: 48,
            padding: EdgeInsets.symmetric(horizontal: on ? 12 : 0),
            decoration: BoxDecoration(
              color: on ? it.color.withOpacity(0.2) : Colors.transparent,
              borderRadius: BorderRadius.circular(24),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(it.icon, size: 22, color: on ? c : p.muted),
              if (on) ...[
                const SizedBox(width: 6),
                Flexible(
                  child: Text(it.label,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.fade,
                      style: TextStyle(color: c, fontSize: 12.5, fontWeight: FontWeight.w600)),
                ),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  int i = 0;
  @override
  Widget build(BuildContext context) => Scaffold(
        body: IndexedStack(index: i, children: const [
          TasksPage(),
          VehiclesPage(),
          RemindersPage(),
          ShiftPage(),
          PaymentsPage(),
          SettingsPage(),
        ]),
        bottomNavigationBar: _FloatNav(index: i, onTap: (v) => setState(() => i = v)),
      );
}

// ---------- 1) ARAÇLAR ----------
const _vehC1 = Color(0xFF22D3EE);
const _vehC2 = Color(0xFF22B8CF);

int daysLeft(dynamic due) {
  final d = parseDate(due), n = DateTime.now();
  return DateTime.utc(d.year, d.month, d.day).difference(DateTime.utc(n.year, n.month, n.day)).inDays;
}

String dueText(int d) => d < 0 ? '${-d} gün geçti' : (d == 0 ? 'Bugün' : '$d gün kaldı');
Color dueColor(int d) => d < 0 ? Colors.red : (d <= 30 ? Colors.orange.shade800 : Colors.green.shade700);

class VehiclesPage extends StatefulWidget {
  const VehiclesPage({super.key});
  @override
  State<VehiclesPage> createState() => _VehiclesPageState();
}

class _VehiclesPageState extends State<VehiclesPage> {
  List<Rec> items = loadList('vehicles');

  List<Rec> upcoming() {
    final res = <Rec>[];
    for (final e in loadList('vehicle_entries')) {
      if (e['kind'] != 'tax') continue;
      if ((e['date'] ?? '').toString().isEmpty) continue;
      final d = daysLeft(e['date']);
      if (d < 0 || d > 30) continue;
      final v = items.where((x) => x['id'] == e['vid']).toList();
      if (v.isEmpty) continue;
      final plate = (v.first['plate'] ?? '').toString();
      res.add({'title': e['title'], 'veh': plate.isEmpty ? v.first['name'] : plate, 'days': d});
    }
    res.sort((a, b) => (a['days'] as int).compareTo(b['days'] as int));
    return res;
  }

  Future<void> add() async {
    final r = await inputDialog(context, 'Araç ekle',
        [const F('name', 'Araç (marka / model)'), const F('plate', 'Plaka')]);
    if (r == null || r['name']!.isEmpty) return;
    setState(() => items.add({'id': newId(), ...r}));
    await saveList('vehicles', items);
  }

  Future<void> editVehicle(Rec v) async {
    final r = await inputDialog(context, 'Aracı düzenle', [
      F('name', 'Araç (marka / model)', init: '${v['name'] ?? ''}'),
      F('plate', 'Plaka', init: '${v['plate'] ?? ''}'),
    ]);
    if (r == null || r['name']!.isEmpty) return;
    setState(() {
      v['name'] = r['name'];
      v['plate'] = r['plate'];
    });
    await saveList('vehicles', items);
    final all = loadList('vehicle_entries');
    final label = r['plate']!.isEmpty ? r['name']! : r['plate']!;
    for (final e in all.where((e) => e['vid'] == v['id'] && e['kind'] == 'tax')) {
      e['body'] = '$label  •  ${e['title']}';
      await cancelReminder(e);
      await scheduleReminder(e);
    }
    await saveList('vehicle_entries', all);
  }

  Future<void> actions(Rec v) async {
    final a = await actionSheet(context, '${v['name']} ${v['plate'] ?? ''}');
    if (a == 'edit') {
      await editVehicle(v);
    } else if (a == 'delete') {
      await remove(v);
    }
  }

  Future<void> remove(Rec v) async {
    final all = loadList('vehicle_entries');
    for (final x in all.where((x) => x['vid'] == v['id'])) {
      await cancelReminder(x);
    }
    setState(() => items.remove(v));
    await saveList('vehicles', items);
    all.removeWhere((x) => x['vid'] == v['id']);
    await saveList('vehicle_entries', all);
  }

  @override
  Widget build(BuildContext context) {
    final up = upcoming();
    return Scaffold(
      appBar: heroBar('Araçlarım', const [_vehC1, _vehC2]),
      floatingActionButton: FloatingActionButton(
          backgroundColor: _vehC1, foregroundColor: const Color(0xFF0B1020), onPressed: add, child: const Icon(Icons.add)),
      body: items.isEmpty
          ? emptyState('Araç eklemek için + tuşuna basın.')
          : ListView(
              padding: const EdgeInsets.only(top: 8, bottom: 90),
              children: [
                deleteHint,
                if (up.isNotEmpty)
                  Card(
                    elevation: 0,
                    color: Colors.orange.withOpacity(0.15),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                    margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const Row(children: [
                          Icon(Icons.notifications_active, color: Colors.orange),
                          SizedBox(width: 8),
                          Text('Yaklaşan tarihler', style: TextStyle(fontWeight: FontWeight.bold)),
                        ]),
                        for (final u in up)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text('${u['veh']}  •  ${u['title']}  •  ${dueText(u['days'] as int)}',
                                style: TextStyle(fontWeight: FontWeight.w600, color: dueColor(u['days'] as int))),
                          ),
                      ]),
                    ),
                  ),
                for (final v in items)
                  Tile(
                    color: _vehC1,
                    leading: const Icon(Icons.local_shipping),
                    title: Text(v['name']),
                    subtitle: Text(v['plate'] ?? ''),
                    onLongPress: () => actions(v),
                    onTap: () async {
                      await Navigator.push(context, MaterialPageRoute(builder: (_) => VehicleDetail(v)));
                      setState(() {});
                    },
                  ),
              ],
            ),
    );
  }
}

class VehicleDetail extends StatefulWidget {
  final Rec v;
  const VehicleDetail(this.v, {super.key});
  @override
  State<VehicleDetail> createState() => _VehicleDetailState();
}

class _VehicleDetailState extends State<VehicleDetail> with SingleTickerProviderStateMixin {
  late TabController tc;
  List<Rec> all = loadList('vehicle_entries');
  static const taxTypes = ['Kasko', 'Trafik Sigortası', 'MTV', 'Muayene'];

  @override
  void initState() {
    super.initState();
    tc = TabController(length: 2, vsync: this);
    tc.addListener(() {
      if (!tc.indexIsChanging) setState(() {});
    });
  }

  @override
  void dispose() {
    tc.dispose();
    super.dispose();
  }

  void snack(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> persist() => saveList('vehicle_entries', all);

  List<Rec> of(String kind) {
    final l = all.where((e) => e['vid'] == widget.v['id'] && e['kind'] == kind).toList();
    if (kind == 'tax') {
      l.sort((a, b) => parseDate(a['date']).compareTo(parseDate(b['date'])));
    } else {
      l.sort((a, b) => parseDate(b['date']).compareTo(parseDate(a['date'])));
    }
    return l;
  }

  Future<void> add() async {
    if (tc.index == 0) {
      final r = await inputDialog(context, 'Vergi / sigorta ekle', [
        const F('title', 'Tür (seçin ya da yazın)', options: taxTypes),
        const F('date', 'Tarih', date: true),
      ]);
      if (r == null) return;
      if (r['title']!.isEmpty || r['date']!.isEmpty) {
        snack('Tür ve tarih girmelisiniz.');
        return;
      }
      final plate = '${widget.v['plate'] ?? ''}'.trim();
      final label = plate.isEmpty ? '${widget.v['name']}' : plate;
      final at = parseAt(r['date']!, '09:00');
      final rec = <String, dynamic>{
        'id': newId(),
        'nid': newNid(),
        'vid': widget.v['id'],
        'kind': 'tax',
        'title': r['title'],
        'date': r['date'],
        'at': at?.toIso8601String(),
        'ntitle': 'Araç hatırlatması',
        'body': '$label  •  ${r['title']}',
      };
      setState(() => all.add(rec));
      await persist();
      await scheduleReminder(rec);
    } else {
      final r = await inputDialog(context, 'Bakım kaydı aç', [
        F('date', 'Tarih', date: true, init: fmtDate(DateTime.now())),
        const F('km', 'Kilometre', number: true),
      ]);
      if (r == null || r['date']!.isEmpty) return;
      final rec = <String, dynamic>{
        'id': newId(),
        'vid': widget.v['id'],
        'kind': 'service',
        'items': <Rec>[],
        ...r
      };
      setState(() => all.add(rec));
      await persist();
      await addItem(rec);
    }
  }

  Future<void> addItem(Rec rec) async {
    final r = await inputDialog(context, 'Yapılan iş ekle', [
      const F('name', 'Yapılan iş'),
      const F('price', 'Tutar (₺) - isteğe bağlı', number: true),
    ]);
    if (r == null || r['name']!.isEmpty) return;
    setState(() => (rec['items'] as List).add({'name': r['name'], 'price': r['price']}));
    await persist();
  }

  Future<void> itemActions(Rec rec, int i) async {
    final it = (rec['items'] as List)[i] as Map;
    final a = await actionSheet(context, '${it['name']}');
    if (a == 'edit') {
      final r = await inputDialog(context, 'Yapılan işi düzenle', [
        F('name', 'Yapılan iş', init: '${it['name'] ?? ''}'),
        F('price', 'Tutar (₺) - isteğe bağlı', number: true, init: '${it['price'] ?? ''}'),
      ]);
      if (r == null || r['name']!.isEmpty) return;
      setState(() {
        it['name'] = r['name'];
        it['price'] = r['price'];
      });
      await persist();
    } else if (a == 'delete') {
      setState(() => (rec['items'] as List).removeAt(i));
      await persist();
    }
  }

  Future<void> removeEntry(Rec e) async {
    final label = e['kind'] == 'service' ? 'Bakım kaydı  ${e['date']}' : '${e['title']}';
    final a = await actionSheet(context, label);
    if (a == 'edit') {
      await editEntry(e);
    } else if (a == 'delete') {
      if (e['kind'] == 'tax') await cancelReminder(e);
      setState(() => all.removeWhere((x) => x['id'] == e['id']));
      await persist();
    }
  }

  Future<void> editEntry(Rec e) async {
    if (e['kind'] == 'tax') {
      final r = await inputDialog(context, 'Vergi / sigorta düzenle', [
        F('title', 'Tür (seçin ya da yazın)', options: taxTypes, init: '${e['title'] ?? ''}'),
        F('date', 'Tarih', date: true, init: '${e['date'] ?? ''}'),
      ]);
      if (r == null) return;
      if (r['title']!.isEmpty || r['date']!.isEmpty) {
        snack('Tür ve tarih girmelisiniz.');
        return;
      }
      await cancelReminder(e);
      final plate = '${widget.v['plate'] ?? ''}'.trim();
      final label = plate.isEmpty ? '${widget.v['name']}' : plate;
      setState(() {
        e['title'] = r['title'];
        e['date'] = r['date'];
        e['at'] = parseAt(r['date']!, '09:00')?.toIso8601String();
        e['body'] = '$label  •  ${r['title']}';
      });
      await persist();
      await scheduleReminder(e);
    } else {
      final r = await inputDialog(context, 'Bakım kaydını düzenle', [
        F('date', 'Tarih', date: true, init: '${e['date'] ?? ''}'),
        F('km', 'Kilometre', number: true, init: '${e['km'] ?? ''}'),
      ]);
      if (r == null || r['date']!.isEmpty) return;
      setState(() {
        e['date'] = r['date'];
        e['km'] = r['km'];
      });
      await persist();
    }
  }

  Widget taxList() {
    final l = of('tax');
    if (l.isEmpty) {
      return emptyState('Kasko, sigorta, MTV, muayene tarihlerini eklemek için + tuşuna basın. Günü gelince bildirim gelir.');
    }
    return ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 90),
      children: [
        deleteHint,
        for (final e in l)
          Tile(
            color: _vehC1,
            leading: const Icon(Icons.event),
            title: Text('${e['title']}'),
            subtitle: Text('${e['date']}'),
            trailing: Builder(builder: (ctx) {
              final d = daysLeft(e['date']);
              return pill(ctx, dueShort(d), dueColorC(ctx, d));
            }),
            onLongPress: () => removeEntry(e),
          ),
      ],
    );
  }

  Widget serviceCard(Rec rec) {
    final its = (rec['items'] as List? ?? []).map((x) => Rec.from(x as Map)).toList();
    final total = its.fold<double>(0, (s, x) => s + toNum(x['price']));
    return GestureDetector(
      onLongPress: () => removeEntry(rec),
      child: Card(
        elevation: 0,
        color: pal(context).surface,
        clipBehavior: Clip.antiAlias,
        margin: const EdgeInsets.fromLTRB(16, 5, 16, 5),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: pal(context).line)),
        child: ExpansionTile(
          key: PageStorageKey(rec['id']),
          initiallyExpanded: true,
          shape: const Border(),
          collapsedShape: const Border(),
          leading: const Icon(Icons.build_circle, color: _vehC1, size: 32),
          title: Text('${rec['date']}  •  ${rec['km'] ?? ''} km', style: const TextStyle(fontWeight: FontWeight.bold)),
          subtitle: Text('${its.length} kalem${total > 0 ? '  •  ${money(total)}' : ''}'),
          children: [
            for (var i = 0; i < its.length; i++)
              ListTile(
                dense: true,
                leading: Text('${i + 1}.'),
                title: Text('${its[i]['name'] ?? ''}'),
                trailing: toNum(its[i]['price']) > 0 ? Text(money(toNum(its[i]['price']))) : null,
                onLongPress: () => itemActions(rec, i),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Row(children: [
                TextButton.icon(onPressed: () => addItem(rec), icon: const Icon(Icons.add), label: const Text('Ekle')),
              ]),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> exportPdf({bool share = false}) async {
    final recs = of('service');
    if (recs.isEmpty) {
      snack('Bu araçta bakım kaydı yok.');
      return;
    }
    try {
      final bytes = await buildMaintenancePdf(widget.v, recs);
      final n = DateTime.now();
      final nm = safeName('${widget.v['name']}_${widget.v['plate'] ?? ''}');
      final fn = 'bakim_${nm}_${n.year}-${two(n.month)}-${two(n.day)}.pdf';
      if (share) {
        final plate = '${widget.v['plate'] ?? ''}'.trim();
        await sharePdf(context, fn, bytes, 'Bakım Kayıtları - ${widget.v['name']}${plate.isEmpty ? '' : ' $plate'}');
      } else {
        await savePdf(context, fn, bytes);
      }
    } catch (e) {
      snack('PDF oluşturulamadı.');
    }
  }

  Widget serviceList() {
    final l = of('service');
    if (l.isEmpty) {
      return emptyState('Bakım kaydı açmak için + tuşuna basın. Sonra yapılan işleri ekleyin.');
    }
    return ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 90),
      children: [
        deleteHint,
        for (final rec in l) serviceCard(rec),
        pdfButtons(() => exportPdf(), () => exportPdf(share: true)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: heroBar(
          '${widget.v['name']} ${widget.v['plate'] ?? ''}',
          const [_vehC1, _vehC2],
          bottom: TabBar(
            controller: tc,
            labelColor: accent(context, _vehC1),
            unselectedLabelColor: pal(context).muted,
            indicatorColor: _vehC1,
            dividerColor: pal(context).line,
            tabs: const [Tab(text: 'Vergi / Sigorta'), Tab(text: 'Bakım')],
          ),
        ),
        floatingActionButton: FloatingActionButton.extended(
          backgroundColor: _vehC1,
          foregroundColor: const Color(0xFF0B1020),
          onPressed: add,
          icon: const Icon(Icons.add),
          label: Text(tc.index == 0 ? 'Tarih ekle' : 'Bakım kaydı'),
        ),
        body: TabBarView(controller: tc, children: [taxList(), serviceList()]),
      );
}

// ---------- 2) ÖDEMELER ----------
const _payC1 = Color(0xFF34D399);
const _payC2 = Color(0xFF51CF66);

class PaymentsPage extends StatefulWidget {
  const PaymentsPage({super.key});
  @override
  State<PaymentsPage> createState() => _PaymentsPageState();
}

class _PaymentsPageState extends State<PaymentsPage> {
  List<Rec> items = loadList('payments');

  void snack(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> add() async {
    final r = await inputDialog(context, 'Ödeme ekle', [
      const F('name', 'Ödeme adı (Kira, Fatura...)'),
      const F('date', 'Tarih', date: true),
    ]);
    if (r == null) return;
    if (r['name']!.isEmpty || r['date']!.isEmpty) {
      snack('Ödeme adı ve tarih girmelisiniz.');
      return;
    }
    final at = parseAt(r['date']!, '09:00');
    final rec = <String, dynamic>{
      'id': newId(),
      'nid': newNid(),
      'name': r['name'],
      'title': r['name'],
      'date': r['date'],
      'at': at?.toIso8601String(),
      'ntitle': 'Ödeme günü',
      'body': '${r['name']}',
    };
    setState(() => items.add(rec));
    await saveList('payments', items);
    await scheduleReminder(rec);
  }

  Future<void> remove(Rec e) async {
    final a = await actionSheet(context, '${e['name']}');
    if (a == 'edit') {
      final r = await inputDialog(context, 'Ödemeyi düzenle', [
        F('name', 'Ödeme adı', init: '${e['name'] ?? ''}'),
        F('date', 'Tarih', date: true, init: '${e['date'] ?? ''}'),
      ]);
      if (r == null) return;
      if (r['name']!.isEmpty || r['date']!.isEmpty) {
        snack('Ödeme adı ve tarih girmelisiniz.');
        return;
      }
      await cancelReminder(e);
      setState(() {
        e['name'] = r['name'];
        e['title'] = r['name'];
        e['body'] = r['name'];
        e['date'] = r['date'];
        e['at'] = parseAt(r['date']!, '09:00')?.toIso8601String();
      });
      await saveList('payments', items);
      await scheduleReminder(e);
    } else if (a == 'delete') {
      await cancelReminder(e);
      setState(() => items.remove(e));
      await saveList('payments', items);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sorted = [...items]..sort((a, b) => parseDate(a['date']).compareTo(parseDate(b['date'])));
    return Scaffold(
      appBar: heroBar('Ödemeler', const [_payC1, _payC2]),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: _payC1,
        foregroundColor: const Color(0xFF0B1020),
        onPressed: add,
        icon: const Icon(Icons.add),
        label: const Text('Ödeme ekle'),
      ),
      body: items.isEmpty
          ? emptyState('Ödeme eklemek için + tuşuna basın. Seçtiğiniz günün sabahı bildirim gelir.')
          : ListView(
              padding: const EdgeInsets.only(top: 8, bottom: 90),
              children: [
                deleteHint,
                for (final e in sorted)
                  Tile(
                    color: _payC1,
                    leading: const Icon(Icons.payments),
                    title: Text('${e['name']}'),
                    subtitle: Text('${e['date']}'),
            trailing: Builder(builder: (ctx) {
              final d = daysLeft(e['date']);
              return pill(ctx, dueShort(d), dueColorC(ctx, d));
            }),
                    onLongPress: () => remove(e),
                  ),
              ],
            ),
    );
  }
}

// ---------- 3) HATIRLATMALAR ----------
const _remC1 = Color(0xFFFF6B9A);
const _remC2 = Color(0xFFFF922B);

String remainText(DateTime at) {
  final m = at.difference(DateTime.now()).inMinutes;
  if (m < 0) return 'Zamanı geçti';
  if (m < 60) return '$m dk sonra';
  if (m < 1440) return '${(m / 60).round()} saat sonra';
  return '${(m / 1440).round()} gün sonra';
}

class RemindersPage extends StatefulWidget {
  const RemindersPage({super.key});
  @override
  State<RemindersPage> createState() => _RemindersPageState();
}

class _RemindersPageState extends State<RemindersPage> {
  List<Rec> items = loadList('reminders');

  void snack(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> add() async {
    final r = await inputDialog(context, 'Hatırlatma ekle', [
      const F('title', 'Ne hatırlatılsın?'),
      F('date', 'Tarih', date: true, init: fmtDate(DateTime.now())),
      const F('time', 'Saat', time: true),
    ]);
    if (r == null) return;
    final at = parseAt(r['date']!, r['time']!);
    if (r['title']!.isEmpty || at == null) {
      snack('Başlık, tarih ve saat girmelisiniz.');
      return;
    }
    final rec = <String, dynamic>{
      'id': newId(),
      'nid': DateTime.now().millisecondsSinceEpoch % 2000000000,
      'title': r['title'],
      'at': at.toIso8601String(),
      'done': false,
    };
    setState(() => items.add(rec));
    await saveList('reminders', items);
    await scheduleReminder(rec);
    if (at.isBefore(DateTime.now())) snack('Seçilen zaman geçmiş, bildirim gelmeyecek.');
  }

  Future<void> toggle(Rec e, bool v) async {
    setState(() => e['done'] = v);
    await saveList('reminders', items);
    if (v) {
      await cancelReminder(e);
    } else {
      await scheduleReminder(e);
    }
  }

  Future<void> remove(Rec e) async {
    if (!await confirmDelete(context)) return;
    await cancelReminder(e);
    setState(() => items.remove(e));
    await saveList('reminders', items);
  }

  @override
  Widget build(BuildContext context) {
    final sorted = [...items];
    sorted.sort((a, b) {
      final da = a['done'] == true ? 1 : 0, db = b['done'] == true ? 1 : 0;
      if (da != db) return da.compareTo(db);
      return DateTime.parse(a['at']).compareTo(DateTime.parse(b['at']));
    });
    return Scaffold(
      appBar: heroBar('Hatırlatmalar', const [_remC1, _remC2]),
      floatingActionButton: FloatingActionButton(
          backgroundColor: _remC1, foregroundColor: const Color(0xFF0B1020), onPressed: add, child: const Icon(Icons.add)),
      body: items.isEmpty
          ? emptyState('Hatırlatma eklemek için + tuşuna basın. Seçtiğiniz tarih ve saatte telefonunuza bildirim gelir.')
          : ListView(
              padding: const EdgeInsets.only(top: 8, bottom: 90),
              children: [
                for (final e in sorted)
                  CTile(
                    color: _remC1,
                    value: e['done'] == true,
                    onChanged: (v) => toggle(e, v ?? false),
                    title: Text('${e['title']}',
                        style: TextStyle(decoration: e['done'] == true ? TextDecoration.lineThrough : null)),
                    subtitle: Builder(builder: (_) {
                      final at = DateTime.parse(e['at']);
                      final done = e['done'] == true;
                      final late = !done && at.isBefore(DateTime.now());
                      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('${fmtDate(at)}  •  ${two(at.hour)}:${two(at.minute)}'),
                        Text(done ? 'Tamamlandı ✓' : remainText(at),
                            style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: done ? Colors.green.shade700 : (late ? Colors.red : _remC1))),
                      ]);
                    }),
                    secondary: IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => remove(e)),
                  ),
              ],
            ),
    );
  }
}

// ---------- 4) GÜNLÜK İŞLER ----------
const _taskC1 = Color(0xFF5C7CFA);
const _taskC2 = Color(0xFF7950F2);
const _dayNames = ['Pzt', 'Sal', 'Çar', 'Per', 'Cum', 'Cmt', 'Paz'];

List<Rec> loadRecurring() {
  final l = prefs.getString('recurring') == null ? <Rec>[] : loadList('recurring');
  var changed = false;
  if (prefs.getInt('rec_seed') != 2) {
    final seeds = <Rec>[
      {'title': 'Birsen’i kursa götür', 'days': [1, 2], 'time': '14:00'},
      {'title': 'Birsen’i okuldan al', 'days': [1, 2, 3, 4, 5], 'time': '12:40'},
      {'title': 'Mete’yi kreşten al', 'days': [1, 2, 3, 4, 5], 'time': '16:30'},
    ];
    for (final sd in seeds) {
      if (!l.any((r) => r['title'] == sd['title'])) {
        l.add({'id': newId(), ...sd, 'doneDates': <String>[]});
      }
    }
    prefs.setInt('rec_seed', 2);
    changed = true;
  }
  var k = DateTime.now().millisecondsSinceEpoch % 100000000;
  for (final r in l) {
    if (r['nid'] == null) {
      r['nid'] = k++;
      changed = true;
    }
  }
  if (changed) saveList('recurring', l);
  return l;
}

String recSub(Rec r, {bool withTime = true}) {
  final t = '${r['time'] ?? ''}';
  final days = (r['days'] as List).map((d) => _dayNames[(d as int) - 1]).join(', ');
  final dl = r['days'] as List;
  final weekdays = dl.join(',') == '1,2,3,4,5';
  final txt = weekdays ? 'Hafta içi her gün' : (dl.length == 7 ? 'Her gün' : 'Her hafta $days');
  return '${(t.isEmpty || !withTime) ? '' : '$t  •  '}$txt';
}

class _TaskRow {
  final String time, title, sub;
  final bool isRec;
  final Rec data;
  const _TaskRow(this.time, this.title, this.sub, this.isRec, this.data);
}

class TasksPage extends StatefulWidget {
  const TasksPage({super.key});
  @override
  State<TasksPage> createState() => _TasksPageState();
}

class _TasksPageState extends State<TasksPage> {
  List<Rec> items = loadList('tasks');
  List<Rec> rec = loadRecurring();
  DateTime day = DateTime.now();

  List<Rec> get todays => items.where((e) => e['date'] == fmtDate(day)).toList();
  List<Rec> get todaysRec => rec.where((r) => (r['days'] as List).contains(day.weekday)).toList();

  void snack(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> add() async {
    final c = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Ne eklemek istersiniz?'),
        children: [
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 1), child: const Text('Bu güne bir iş')),
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 2), child: const Text('Her hafta tekrarlayan iş')),
        ],
      ),
    );
    if (c == 1) {
      await addOnce();
    } else if (c == 2) {
      await addRecurring();
    }
  }

  Future<void> addOnce() async {
    final r = await inputDialog(context, 'İş ekle', [
      const F('title', 'Yapılacak iş'),
      const F('time', 'Saat (isteğe bağlı)', time: true),
    ]);
    if (r == null || r['title']!.isEmpty) return;
    final time = r['time']!;
    final at = parseAt(fmtDate(day), time.isEmpty ? '09:00' : time);
    final nr = <String, dynamic>{
      'id': newId(),
      'nid': newNid(),
      'title': r['title'],
      'date': fmtDate(day),
      'time': time,
      'at': at?.toIso8601String(),
      'ntitle': 'Günlük iş',
    };
    setState(() => items.add(nr));
    await saveList('tasks', items);
    await scheduleReminder(nr);
  }

  Future<void> addRecurring([Rec? ex]) async {
    final title = TextEditingController(text: ex == null ? '' : '${ex['title']}');
    final time = TextEditingController(text: ex == null ? '' : '${ex['time'] ?? ''}');
    final days = <int>{if (ex != null) ...(ex['days'] as List).map((d) => d as int)};
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Tekrarlayan iş'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: title,
                  decoration: const InputDecoration(labelText: 'Yapılacak iş', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 14),
                const Text('Hangi günler?'),
                Wrap(spacing: 6, children: [
                  for (var i = 0; i < 7; i++)
                    FilterChip(
                      label: Text(_dayNames[i]),
                      selected: days.contains(i + 1),
                      onSelected: (v) => setS(() {
                        if (v) {
                          days.add(i + 1);
                        } else {
                          days.remove(i + 1);
                        }
                      }),
                    ),
                ]),
                const SizedBox(height: 14),
                TextField(
                  controller: time,
                  readOnly: true,
                  decoration: const InputDecoration(
                    labelText: 'Saat (isteğe bağlı)',
                    border: OutlineInputBorder(),
                    suffixIcon: Icon(Icons.access_time),
                  ),
                  onTap: () async {
                    final tm = await showTimePicker(
                        context: ctx, initialTime: const TimeOfDay(hour: 14, minute: 0));
                    if (tm != null) time.text = '${two(tm.hour)}:${two(tm.minute)}';
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('İptal')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Kaydet')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    if (title.text.trim().isEmpty || days.isEmpty) {
      snack('İş adı yazın ve en az bir gün seçin.');
      return;
    }
    final d = days.toList()..sort();
    if (ex != null) {
      await cancelRecurring(ex);
      setState(() {
        ex['title'] = title.text.trim();
        ex['days'] = d;
        ex['time'] = time.text.trim();
      });
      await saveList('recurring', rec);
      await scheduleRecurring(ex);
      return;
    }
    final nr = <String, dynamic>{
      'id': newId(),
      'nid': DateTime.now().millisecondsSinceEpoch % 100000000,
      'title': title.text.trim(),
      'days': d,
      'time': time.text.trim(),
      'doneDates': <String>[],
    };
    setState(() => rec.add(nr));
    await saveList('recurring', rec);
    await scheduleRecurring(nr);
  }

  Future<void> removeOnce(Rec e) async {
    final a = await actionSheet(context, '${e['title']}');
    if (a == 'edit') {
      final r = await inputDialog(context, 'İşi düzenle', [
        F('title', 'Yapılacak iş', init: '${e['title'] ?? ''}'),
        F('time', 'Saat (isteğe bağlı)', time: true, init: '${e['time'] ?? ''}'),
      ]);
      if (r == null || r['title']!.isEmpty) return;
      await cancelReminder(e);
      final time = r['time']!;
      setState(() {
        e['title'] = r['title'];
        e['time'] = time;
        e['at'] = parseAt('${e['date']}', time.isEmpty ? '09:00' : time)?.toIso8601String();
      });
      await saveList('tasks', items);
      await scheduleReminder(e);
    } else if (a == 'delete') {
      await cancelReminder(e);
      setState(() => items.remove(e));
      await saveList('tasks', items);
    }
  }

  Future<void> removeRec(Rec r) async {
    final a = await actionSheet(context, '${r['title']}  (tekrarlayan iş)');
    if (a == 'edit') {
      await addRecurring(r);
    } else if (a == 'delete') {
      await cancelRecurring(r);
      setState(() => rec.remove(r));
      await saveList('recurring', rec);
    }
  }

  Future<void> pick() async {
    final d = await showDatePicker(
        context: context, initialDate: day, firstDate: DateTime(2000), lastDate: DateTime(2100));
    if (d != null) setState(() => day = d);
  }

  @override
  Widget build(BuildContext context) {
    final rows = <_TaskRow>[
      for (final r in todaysRec) _TaskRow('${r['time'] ?? ''}', '${r['title']}', recSub(r, withTime: false), true, r),
      for (final e in todays) _TaskRow('${e['time'] ?? ''}', '${e['title']}', '', false, e),
    ];
    rows.sort((a, b) => (a.time.isEmpty ? '99:99' : a.time).compareTo(b.time.isEmpty ? '99:99' : b.time));
    final isToday = fmtDate(day) == fmtDate(DateTime.now());
    return Scaffold(
      appBar: heroBar('Günlük İşler', const [_taskC1, _taskC2]),
      floatingActionButton: FloatingActionButton(
          backgroundColor: _taskC1, foregroundColor: const Color(0xFF0B1020), onPressed: add, child: const Icon(Icons.add)),
      body: Column(children: [
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          IconButton(
              icon: const Icon(Icons.chevron_left),
              onPressed: () => setState(() => day = day.subtract(const Duration(days: 1)))),
          TextButton(
              onPressed: pick,
              child: Text(isToday ? 'Bugün  (${fmtDate(day)})' : fmtDate(day), style: const TextStyle(fontSize: 16))),
          IconButton(
              icon: const Icon(Icons.chevron_right),
              onPressed: () => setState(() => day = day.add(const Duration(days: 1)))),
        ]),
        Expanded(
          child: rows.isEmpty
              ? emptyState('Bu gün için iş yok. + tuşu ile ekleyin.')
              : ListView(padding: const EdgeInsets.only(top: 4, bottom: 90), children: [
                  deleteHint,
                  for (final x in rows)
                    Tile(
                      color: _taskC1,
                      leading: Icon(x.isRec ? Icons.repeat : Icons.task_alt),
                      title: Text(x.title),
                      subtitle: x.sub.isEmpty ? null : Text(x.sub),
                      trailing: x.time.isEmpty ? null : pill(context, x.time, accent(context, _taskC1)),
                      onLongPress: () {
                        if (x.isRec) {
                          removeRec(x.data);
                        } else {
                          removeOnce(x.data);
                        }
                      },
                    ),
                ]),
        ),
      ]),
    );
  }
}

// ---------- 5) VARDİYA ----------
const _shC1 = Color(0xFFA78BFA);
const _shC2 = Color(0xFFDA77F2);
const _monthNames = ['Ocak', 'Şubat', 'Mart', 'Nisan', 'Mayıs', 'Haziran', 'Temmuz', 'Ağustos', 'Eylül', 'Ekim', 'Kasım', 'Aralık'];
const _weekNames = ['Pazartesi', 'Salı', 'Çarşamba', 'Perşembe', 'Cuma', 'Cumartesi', 'Pazar'];

// Döngü (4 gün): 0 = herkes izinli, 1 = Murat gündüz, 2 = Murat gece + Raziye gündüz, 3 = Raziye gece
const Map<String, List<Object>> _hol = {
  '2027-01-01': ['Yılbaşı', 8],
  '2027-03-08': ['Ramazan Bayramı arifesi (yarım gün)', 4],
  '2027-03-09': ['Ramazan Bayramı', 8],
  '2027-03-10': ['Ramazan Bayramı', 8],
  '2027-03-11': ['Ramazan Bayramı', 8],
  '2027-04-23': ['Ulusal Egemenlik ve Çocuk Bayramı', 8],
  '2027-05-01': ['Emek ve Dayanışma Günü', 8],
  '2027-05-15': ['Kurban Bayramı arifesi (yarım gün)', 4],
  '2027-05-16': ['Kurban Bayramı', 8],
  '2027-05-17': ['Kurban Bayramı', 8],
  '2027-05-18': ['Kurban Bayramı', 8],
  '2027-05-19': ['Kurban Bayramı / 19 Mayıs', 8],
  '2027-07-15': ['Demokrasi ve Milli Birlik Günü', 8],
  '2027-08-30': ['Zafer Bayramı', 8],
  '2027-10-28': ['Cumhuriyet Bayramı arifesi (yarım gün)', 4],
  '2027-10-29': ['Cumhuriyet Bayramı', 8],
};

String holKey(int y, int m, int d) => '$y-${two(m)}-${two(d)}';

DateTime shiftAnchor() => parseDate(prefs.getString('shift_anchor') ?? '01.11.2026');

int cyclePos(DateTime d, DateTime a) {
  final diff = DateTime.utc(d.year, d.month, d.day).difference(DateTime.utc(a.year, a.month, a.day)).inDays;
  return ((diff % 4) + 4) % 4;
}

class ShiftStat {
  final int murat, raziye, mesai;
  const ShiftStat(this.murat, this.raziye, this.mesai);
}

ShiftStat monthStat(int y, int m, DateTime a) {
  final n = DateTime(y, m + 1, 0).day;
  var mu = 0, ra = 0, wd = 0;
  for (var d = 1; d <= n; d++) {
    final p = cyclePos(DateTime(y, m, d), a);
    if (p == 1 || p == 2) mu++;
    if (p == 2 || p == 3) ra++;
    if (DateTime(y, m, d).weekday <= 5) {
      final h = _hol[holKey(y, m, d)];
      wd += 8 - (h == null ? 0 : h[1] as int);
    }
  }
  return ShiftStat(mu * 12, ra * 12, wd);
}

String sgn(int v) => v > 0 ? '+$v' : '$v';

class _C {
  final String text;
  final int flex;
  final Color? bg, fg;
  final bool bold;
  final bool left;
  const _C(this.text, this.flex, {this.bg, this.fg, this.bold = false, this.left = false});
}

Widget shLine(List<_C> cs, Color line, {VoidCallback? onTap}) {
  final row = Row(children: [
    for (final c in cs)
      Expanded(
        flex: c.flex,
        child: Container(
          alignment: c.left ? Alignment.centerLeft : Alignment.center,
          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 3),
          decoration: BoxDecoration(color: c.bg, border: Border.all(color: line, width: 0.5)),
          child: Text(c.text,
              style: TextStyle(fontSize: 13, fontWeight: c.bold ? FontWeight.bold : FontWeight.normal, color: c.fg)),
        ),
      ),
  ]);
  return onTap == null ? row : InkWell(onTap: onTap, child: row);
}

class ShiftPage extends StatefulWidget {
  const ShiftPage({super.key});
  @override
  State<ShiftPage> createState() => _ShiftPageState();
}

class _ShiftPageState extends State<ShiftPage> {
  late int y, m;

  @override
  void initState() {
    super.initState();
    final n = DateTime.now();
    y = n.year < 2027 ? 2027 : n.year;
    m = n.year < 2027 ? 1 : n.month;
  }

  void move(int delta) {
    setState(() {
      m += delta;
      if (m < 1) {
        m = 12;
        y--;
      } else if (m > 12) {
        m = 1;
        y++;
      }
    });
  }

  Future<void> settings() async {
    final r = await inputDialog(context, 'Vardiya döngüsü', [
      F('a', 'Herkesin izinli olduğu gün (döngü başlangıcı)', date: true, init: fmtDate(shiftAnchor())),
    ]);
    if (r == null || r['a']!.isEmpty) return;
    await prefs.setString('shift_anchor', r['a']!);
    setState(() {});
  }

  Future<void> exportPdf({bool share = false}) async {
    try {
      final bytes = await buildShiftPdf(y, m, shiftAnchor());
      final fn = 'vardiya_$y-${two(m)}.pdf';
      if (share) {
        await sharePdf(context, fn, bytes, 'Vardiya Çizelgesi - ${_monthNames[m - 1]} $y');
      } else {
        await savePdf(context, fn, bytes);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('PDF oluşturulamadı.')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = shiftAnchor();
    final st = monthStat(y, m, a);
    final n = DateTime(y, m + 1, 0).day;
    final now = DateTime.now();
    final line = Theme.of(context).colorScheme.outlineVariant;
    const yellow = Color(0xFFFFEB3B);
    final red = accent(context, _shC1);
    final todayBg = _shC1.withOpacity(0.2);
    final hols = <String>[];
    for (var d = 1; d <= n; d++) {
      final h = _hol[holKey(y, m, d)];
      if (h != null) hols.add('$d ${_monthNames[m - 1]} ${h[0]}');
    }

    var tm = 0, tr = 0, tx = 0;
    final yearRows = <Widget>[];
    for (var i = 1; i <= 12; i++) {
      final s = monthStat(y, i, a);
      tm += s.murat;
      tr += s.raziye;
      tx += s.mesai;
      yearRows.add(shLine([
        _C(_monthNames[i - 1], 3, left: true),
        _C('${s.murat}', 2),
        _C('${s.raziye}', 2),
        _C('${s.mesai}', 2),
      ], line, onTap: () => setState(() => m = i)));
    }

    return Scaffold(
      appBar: heroBar('Vardiya', const [_shC1, _shC2]),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 24),
        children: [
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton(icon: const Icon(Icons.chevron_left), onPressed: () => move(-1)),
            SizedBox(
              width: 160,
              child: Center(
                child: Text('${_monthNames[m - 1]} $y',
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              ),
            ),
            IconButton(icon: const Icon(Icons.chevron_right), onPressed: () => move(1)),
            IconButton(icon: const Icon(Icons.settings), tooltip: 'Döngü ayarı', onPressed: settings),
          ]),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            child: Text(
              'Döngü: izin → Murat gündüz → Murat gece + Raziye gündüz → Raziye gece',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey, fontSize: 12),
            ),
          ),
          const SizedBox(height: 8),
          shLine([_C(_monthNames[m - 1].toUpperCase(), 4, bold: true, fg: red), _C('MURAT', 4, bold: true, fg: red), _C('RAZİYE', 4, bold: true, fg: red)], line),
          shLine([const _C('', 4), const _C('GÜNDÜZ', 2, bold: true), const _C('GECE', 2, bold: true), const _C('GÜNDÜZ', 2, bold: true), const _C('GECE', 2, bold: true)], line),
          for (var d = 1; d <= n; d++)
            Builder(builder: (_) {
              final date = DateTime(y, m, d);
              final p = cyclePos(date, a);
              final off = p == 0;
              final isToday = now.year == y && now.month == m && now.day == d;
              final dayBg = isToday ? todayBg : null;
              Color? c(bool on) => off ? yellow : (isToday ? todayBg : null);
              return shLine([
                _C('$d', 1, bold: isToday, bg: dayBg),
                _C('${_weekNames[date.weekday - 1]}${_hol[holKey(y, m, d)] != null ? ' ★' : ''}', 3, left: true, bold: isToday, bg: dayBg),
                _C(p == 1 ? '12' : '', 2, bg: c(p == 1), fg: off ? Colors.black : null),
                _C(p == 2 ? '12' : '', 2, bg: c(p == 2), fg: off ? Colors.black : null),
                _C(p == 2 ? '12' : '', 2, bg: c(p == 2), fg: off ? Colors.black : null),
                _C(p == 3 ? '12' : '', 2, bg: c(p == 3), fg: off ? Colors.black : null),
              ], line);
            }),
          shLine([_C('Toplam', 4, bold: true, fg: red), _C('${st.murat}', 4, bold: true), _C('${st.raziye}', 4, bold: true)], line),
          shLine([_C('Mesai ${st.mesai}', 4, bold: true, fg: red), _C(sgn(st.murat - st.mesai), 4, bold: true), _C(sgn(st.raziye - st.mesai), 4, bold: true)], line),
          if (hols.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
              child: Text('★ Resmî tatil: ${hols.join(' • ')} (hafta içine denk gelenler mesaiden düşüldü)',
                  style: const TextStyle(color: Colors.grey, fontSize: 12)),
            ),
          pdfButtons(() => exportPdf(), () => exportPdf(share: true)),
          const SizedBox(height: 20),
          Text('$y yıllık özet (saat)', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const Text('Ayı açmak için satıra dokunun  •  Mesai: hafta içi × 8 saat, resmî tatil ve arifeler düşüldü', style: TextStyle(color: Colors.grey, fontSize: 12)),
          const SizedBox(height: 8),
          shLine([_C('Ay', 3, bold: true, fg: red), _C('Murat', 2, bold: true, fg: red), _C('Raziye', 2, bold: true, fg: red), _C('Mesai', 2, bold: true, fg: red)], line),
          ...yearRows,
          shLine([const _C('Yıl', 3, bold: true), _C('$tm', 2, bold: true), _C('$tr', 2, bold: true), _C('$tx', 2, bold: true)], line),
        ],
      ),
    );
  }
}

// ---------- PDF ----------
// Gömülü yazı tipi: Liberation Sans (SIL Open Font License 1.1), Latin + Türkçe karakterlere küçültüldü.
const _pdfFontReg = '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ACkAIAAyADAAMQAwACAARwBvAG8AZwBsAGUAIABDAG8AcgBwAG8AcgBhAHQAaQBvAG4ALgAgAAoAQwBvAHAAeQByAGkAZwBoAHQAIAAoAGMAKQAgADIAMAAxADIAIABSAGUAZAAgAEgAYQB0ACwAIABJAG4AYwAuAEwAaQBiAGUAcgBhAHQAaQBvAG4AIABTAGEAbgBzAFIAZQBnAHUAbABhAHIAQQBzAGMAZQBuAGQAZQByACAALQAgAEwAaQBiAGUAcgBhAHQAaQBvAG4AIABTAGEAbgBzAFYAZQByAHMAaQBvAG4AIAAyAC4AMQAuADUATABpAGIAZQByAGEAdABpAG8AbgBTAGEAbgBzAEwAaQBiAGUAcgBhAHQAaQBvAG4AIABpAHMAIABhACAAdAByAGEAZABlAG0AYQByAGsAIABvAGYAIABSAGUAZAAgAEgAYQB0ACwAIABJAG4AYwAuACAAcgBlAGcAaQBzAHQAZQByAGUAZAAgAGkAbgAgAFUALgBTAC4AIABQAGEAdABlAG4AdAAgAGEAbgBkACAAVAByAGEAZABlAG0AYQByAGsAIABPAGYAZgBpAGMAZQAgAGEAbgBkACAAYwBlAHIAdABhAGkAbgAgAG8AdABoAGUAcgAgAGoAdQByAGkAcwBkAGkAYwB0AGkAbwBuAHMALgBBAHMAYwBlAG4AZABlAHIAIABDAG8AcgBwAG8AcgBhAHQAaQBvAG4AUwB0AGUAdgBlACAATQBhAHQAdABlAHMAbwBuAEIAYQBzAGUAZAAgAG8AbgAgAEEAcgBpAG0AbwAsACAAdwBoAGkAYwBoACAAdwBhAHMAIABkAGUAcwBpAGcAbgBlAGQAIABiAHkAIABTAHQAZQB2AGUAIABNAGEAdAB0AGUAcwBvAG4AIABhAHMAIABhAG4AIABpAG4AbgBvAHYAYQB0AGkAdgBlACwAIAByAGUAZgByAGUAcwBoAGkAbgBnACAAcwBhAG4AcwAgAHMAZQByAGkAZgAgAGQAZQBzAGkAZwBuACAAdABoAGEAdAAgAGkAcwAgAG0AZQB0AHIAaQBjAGEAbABsAHkAIABjAG8AbQBwAGEAdABpAGIAbABlACAAdwBpAHQAaAAgAEEAcgBpAGEAbCEiAC4AIABBAHIAaQBtAG8AIABvAGYAZgBlAHIAcwAgAGkAbQBwAHIAbwB2AGUAZAAgAG8AbgAtAHMAYwByAGUAZQBuACAAcgBlAGEAZABhAGIAaQBsAGkAdAB5ACAAYwBoAGEAcgBhAGMAdABlAHIAaQBzAHQAaQBjAHMAIABhAG4AZAAgAHQAaABlACAAcABhAG4ALQBFAHUAcgBvAHAAZQBhAG4AIABXAEcATAAgAGMAaABhAHIAYQBjAHQAZQByACAAcwBlAHQAIABhAG4AZAAgAHMAbwBsAHYAZQBzACAAdABoAGUAIABuAGUAZQBkAHMAIABvAGYAIABkAGUAdgBlAGwAbwBwAGUAcgBzACAAbABvAG8AawBpAG4AZwAgAGYAbwByACAAdwBpAGQAdABoAC0AYwBvAG0AcABhAHQAaQBiAGwAZQAgAGYAbwBuAHQAcwAgAHQAbwAgAGEAZABkAHIAZQBzAHMAIABkAG8AYwB1AG0AZQBuAHQAIABwAG8AcgB0AGEAYgBpAGwAaQB0AHkAIABhAGMAcgBvAHMAcwAgAHAAbABhAHQAZgBvAHIAbQBzAC4AaAB0AHQAcAA6AC8ALwB3AHcAdwAuAGEAcwBjAGUAbgBkAGUAcgBjAG8AcgBwAC4AYwBvAG0ALwBoAHQAdABwADoALwAvAHcAdwB3AC4AYQBzAGMAZQBuAGQAZQByAGMAbwByAHAALgBjAG8AbQAvAHQAeQBwAGUAZABlAHMAaQBnAG4AZQByAHMALgBoAHQAbQBsAEwAaQBjAGUAbgBzAGUAZAAgAHUAbgBkAGUAcgAgAHQAaABlACAAUwBJAEwAIABPAHAAZQBuACAARgBvAG4AdAAgAEwAaQBjAGUAbgBzAGUALAAgAFYAZQByAHMAaQBvAG4AIAAxAC4AMQBoAHQAdABwADoALwAvAHMAYwByAGkAcAB0AHMALgBzAGkAbAAuAG8AcgBnAC8ATwBGAEwAAAADAAAAAAAA/70AlgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAwAIAAIAEQAB//8AAw==';
const _pdfFontBold = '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AAEECQAOADQGdgBEAGkAZwBpAHQAaQB6AGUAZAAgAGQAYQB0AGEAIABjAG8AcAB5AHIAaQBnAGgAdAAgACgAYwApACAAMgAwADEAMAAgAEcAbwBvAGcAbABlACAAQwBvAHIAcABvAHIAYQB0AGkAbwBuAC4ACgBDAG8AcAB5AHIAaQBnAGgAdAAgACgAYwApACAAMgAwADEAMgAgAFIAZQBkACAASABhAHQALAAgAEkAbgBjAC4ATABpAGIAZQByAGEAdABpAG8AbgAgAFMAYQBuAHMAQgBvAGwAZABBAHMAYwBlAG4AZABlAHIAIAAtACAATABpAGIAZQByAGEAdABpAG8AbgAgAFMAYQBuAHMATABpAGIAZQByAGEAdABpAG8AbgAgAFMAYQBuAHMAIABCAG8AbABkAFYAZQByAHMAaQBvAG4AIAAyAC4AMQAuADUATABpAGIAZQByAGEAdABpAG8AbgBTAGEAbgBzAC0AQgBvAGwAZABMAGkAYgBlAHIAYQB0AGkAbwBuACAAaQBzACAAYQAgAHQAcgBhAGQAZQBtAGEAcgBrACAAbwBmACAAUgBlAGQAIABIAGEAdAAsACAASQBuAGMALgAgAHIAZQBnAGkAcwB0AGUAcgBlAGQAIABpAG4AIABVAC4AUwAuACAAUABhAHQAZQBuAHQAIABhAG4AZAAgAFQAcgBhAGQAZQBtAGEAcgBrACAATwBmAGYAaQBjAGUAIABhAG4AZAAgAGMAZQByAHQAYQBpAG4AIABvAHQAaABlAHIAIABqAHUAcgBpAHMAZABpAGMAdABpAG8AbgBzAC4AQQBzAGMAZQBuAGQAZQByACAAQwBvAHIAcABvAHIAYQB0AGkAbwBuAFMAdABlAHYAZQAgAE0AYQB0AHQAZQBzAG8AbgBCAGEAcwBlAGQAIABvAG4AIABBAHIAaQBtAG8ALAAgAHcAaABpAGMAaAAgAHcAYQBzACAAZABlAHMAaQBnAG4AZQBkACAAYgB5ACAAUwB0AGUAdgBlACAATQBhAHQAdABlAHMAbwBuACAAYQBzACAAYQBuACAAaQBuAG4AbwB2AGEAdABpAHYAZQAsACAAcgBlAGYAcgBlAHMAaABpAG4AZwAgAHMAYQBuAHMAIABzAGUAcgBpAGYAIABkAGUAcwBpAGcAbgAgAHQAaABhAHQAIABpAHMAIABtAGUAdAByAGkAYwBhAGwAbAB5ACAAYwBvAG0AcABhAHQAaQBiAGwAZQAgAHcAaQB0AGgAIABBAHIAaQBhAGwhIgAuACAAQQByAGkAbQBvACAAbwBmAGYAZQByAHMAIABpAG0AcAByAG8AdgBlAGQAIABvAG4ALQBzAGMAcgBlAGUAbgAgAHIAZQBhAGQAYQBiAGkAbABpAHQAeQAgAGMAaABhAHIAYQBjAHQAZQByAGkAcwB0AGkAYwBzACAAYQBuAGQAIAB0AGgAZQAgAHAAYQBuAC0ARQB1AHIAbwBwAGUAYQBuACAAVwBHAEwAIABjAGgAYQByAGEAYwB0AGUAcgAgAHMAZQB0ACAAYQBuAGQAIABzAG8AbAB2AGUAcwAgAHQAaABlACAAbgBlAGUAZABzACAAbwBmACAAZABlAHYAZQBsAG8AcABlAHIAcwAgAGwAbwBvAGsAaQBuAGcAIABmAG8AcgAgAHcAaQBkAHQAaAAtAGMAbwBtAHAAYQB0AGkAYgBsAGUAIABmAG8AbgB0AHMAIAB0AG8AIABhAGQAZAByAGUAcwBzACAAZABvAGMAdQBtAGUAbgB0ACAAcABvAHIAdABhAGIAaQBsAGkAdAB5ACAAYQBjAHIAbwBzAHMAIABwAGwAYQB0AGYAbwByAG0AcwAuAGgAdAB0AHAAOgAvAC8AdwB3AHcALgBhAHMAYwBlAG4AZABlAHIAYwBvAHIAcAAuAGMAbwBtAC8AaAB0AHQAcAA6AC8ALwB3AHcAdwAuAGEAcwBjAGUAbgBkAGUAcgBjAG8AcgBwAC4AYwBvAG0ALwB0AHkAcABlAGQAZQBzAGkAZwBuAGUAcgBzAC4AaAB0AG0AbABMAGkAYwBlAG4AcwBlAGQAIAB1AG4AZABlAHIAIAB0AGgAZQAgAFMASQBMACAATwBwAGUAbgAgAEYAbwBuAHQAIABMAGkAYwBlAG4AcwBlACwAIABWAGUAcgBzAGkAbwBuACAAMQAuADEAaAB0AHQAcAA6AC8ALwBzAGMAcgBpAHAAdABzAC4AcwBpAGwALgBvAHIAZwAvAE8ARgBMAAMAAAAAAAD//gDXAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAADAAgAAgAKAAP//wAD';

pw.Font _pf(String b64) {
  final b = base64Decode(b64);
  return pw.Font.ttf(ByteData.view(b.buffer, b.offsetInBytes, b.length));
}

String fmtKm(dynamic v) {
  final s = '${v ?? ''}'.trim();
  final n = int.tryParse(s);
  if (n == null) return s;
  if (n == 0) return '-';
  final t = n.toString();
  final b = StringBuffer();
  for (var i = 0; i < t.length; i++) {
    if (i > 0 && (t.length - i) % 3 == 0) b.write('.');
    b.write(t[i]);
  }
  return b.toString();
}

String safeName(String s) =>
    s.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_').replaceAll(RegExp(r'^_+|_+$'), '');

pw.Widget _pc(String t,
        {bool bold = false, PdfColor? bg, PdfColor? fg, pw.Alignment al = pw.Alignment.center, double size = 9}) =>
    pw.Container(
      alignment: al,
      color: bg,
      padding: pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
      child: pw.Text(t,
          style: pw.TextStyle(
              fontSize: size,
              fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
              color: fg ?? PdfColors.black)),
    );

Future<void> savePdf(BuildContext context, String fileName, Uint8List bytes) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final out = await FilePicker.saveFile(dialogTitle: 'PDF kaydet', fileName: fileName, bytes: bytes);
    if (out == null) return;
    messenger.showSnackBar(SnackBar(content: Text('PDF kaydedildi: $fileName')));
  } catch (e) {
    messenger.showSnackBar(const SnackBar(content: Text('PDF kaydedilemedi.')));
  }
}

Future<void> sharePdf(BuildContext context, String fileName, Uint8List bytes, String text) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/$fileName');
    await f.writeAsBytes(bytes, flush: true);
    await SharePlus.instance.share(ShareParams(
      files: [XFile(f.path, mimeType: 'application/pdf')],
      text: text,
      subject: text,
      title: text,
    ));
  } catch (e) {
    messenger.showSnackBar(const SnackBar(content: Text('PDF paylaşılamadı.')));
  }
}

Widget _exportTile(BuildContext c, IconData icon, Color color, String title, String sub, VoidCallback onTap) {
  final p = pal(c);
  final ic = accent(c, color);
  return Material(
    color: p.surface,
    borderRadius: BorderRadius.circular(20),
    child: InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        height: 72,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withOpacity(0.38)),
        ),
        child: Row(children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(shape: BoxShape.circle, color: color.withOpacity(0.16)),
            child: Icon(icon, size: 22, color: ic),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5, color: p.text)),
              const SizedBox(height: 2),
              Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, color: p.muted)),
            ]),
          ),
        ]),
      ),
    ),
  );
}

Widget pdfButtons(VoidCallback onDownload, VoidCallback onShare) => Builder(
      builder: (c) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
        child: Row(children: [
          Expanded(
            child: _exportTile(c, Icons.picture_as_pdf_rounded, const Color(0xFFFF6B6B), 'PDF indir', 'Telefona kaydet', onDownload),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _exportTile(c, Icons.chat_rounded, const Color(0xFF25D366), 'WhatsApp', 'PDF’i gönder', onShare),
          ),
        ]),
      ),
    );

Future<Uint8List> buildMaintenancePdf(Rec veh, List<Rec> recs) async {
  final theme = pw.ThemeData.withFont(base: _pf(_pdfFontReg), bold: _pf(_pdfFontBold));
  final doc = pw.Document();
  final plate = '${veh['plate'] ?? ''}'.trim();
  var grand = 0.0;
  var itemCount = 0;
  final rows = <pw.TableRow>[
    pw.TableRow(
      decoration: pw.BoxDecoration(color: PdfColor.fromHex('#E7E9F7')),
      children: [
        _pc('Tarih', bold: true),
        _pc('Km', bold: true),
        _pc('Yapılan işler', bold: true, al: pw.Alignment.centerLeft),
        _pc('Tutar (TL)', bold: true),
      ],
    ),
  ];
  for (final r in recs) {
    final its = (r['items'] as List? ?? []).map((x) => Rec.from(x as Map)).toList();
    var tot = 0.0;
    for (final it in its) {
      tot += toNum(it['price']);
    }
    grand += tot;
    itemCount += its.length;
    rows.add(pw.TableRow(verticalAlignment: pw.TableCellVerticalAlignment.top, children: [
      _pc('${r['date']}'),
      _pc(fmtKm(r['km'])),
      pw.Container(
        alignment: pw.Alignment.centerLeft,
        padding: pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          for (final it in its)
            pw.Text('- ${it['name'] ?? ''}${toNum(it['price']) > 0 ? '  (${toNum(it['price']).toStringAsFixed(2)} TL)' : ''}',
                style: pw.TextStyle(fontSize: 9)),
          if (its.isEmpty) pw.Text('-', style: pw.TextStyle(fontSize: 9)),
        ]),
      ),
      _pc(tot > 0 ? tot.toStringAsFixed(2) : ''),
    ]));
  }
  doc.addPage(pw.MultiPage(
    pageTheme: pw.PageTheme(pageFormat: PdfPageFormat.a4, margin: pw.EdgeInsets.all(32), theme: theme),
    build: (ctx) => [
      pw.Text('Bakım Kayıtları', style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold)),
      pw.SizedBox(height: 4),
      pw.Text('${veh['name']}${plate.isEmpty ? '' : '  •  $plate'}', style: pw.TextStyle(fontSize: 12)),
      pw.Text('Oluşturulma: ${fmtDate(DateTime.now())}', style: pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
      pw.SizedBox(height: 12),
      pw.Table(
        border: pw.TableBorder.all(color: PdfColors.grey500, width: 0.5),
        columnWidths: {
          0: pw.FixedColumnWidth(62),
          1: pw.FixedColumnWidth(56),
          2: pw.FlexColumnWidth(),
          3: pw.FixedColumnWidth(66),
        },
        children: rows,
      ),
      pw.SizedBox(height: 10),
      pw.Text(
          'Toplam ${recs.length} kayıt, $itemCount kalem${grand > 0 ? '  •  Toplam tutar: ${grand.toStringAsFixed(2)} TL' : ''}',
          style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
    ],
  ));
  return doc.save();
}

Future<Uint8List> buildShiftPdf(int y, int m, DateTime a) async {
  final theme = pw.ThemeData.withFont(base: _pf(_pdfFontReg), bold: _pf(_pdfFontBold));
  final doc = pw.Document();
  final st = monthStat(y, m, a);
  final n = DateTime(y, m + 1, 0).day;
  final head = PdfColor.fromHex('#E7E9F7');
  final yellow = PdfColor.fromHex('#FFE066');
  final hols = <String>[];
  final rows = <pw.TableRow>[
    pw.TableRow(
      decoration: pw.BoxDecoration(color: head),
      children: [
        _pc('Gün', bold: true),
        _pc('Gün adı', bold: true, al: pw.Alignment.centerLeft),
        _pc('Murat gündüz', bold: true),
        _pc('Murat gece', bold: true),
        _pc('Raziye gündüz', bold: true),
        _pc('Raziye gece', bold: true),
      ],
    ),
  ];
  for (var d = 1; d <= n; d++) {
    final date = DateTime(y, m, d);
    final p = cyclePos(date, a);
    final bg = p == 0 ? yellow : null;
    final h = _hol[holKey(y, m, d)];
    if (h != null) hols.add('$d ${_monthNames[m - 1]} ${h[0]}');
    String c(bool on) => on ? '12' : '';
    rows.add(pw.TableRow(children: [
      _pc('$d'),
      _pc('${_weekNames[date.weekday - 1]}${h != null ? ' *' : ''}', al: pw.Alignment.centerLeft),
      _pc(c(p == 1), bg: bg),
      _pc(c(p == 2), bg: bg),
      _pc(c(p == 2), bg: bg),
      _pc(c(p == 3), bg: bg),
    ]));
  }
  doc.addPage(pw.MultiPage(
    pageTheme: pw.PageTheme(pageFormat: PdfPageFormat.a4, margin: pw.EdgeInsets.all(32), theme: theme),
    build: (ctx) => [
      pw.Text('Vardiya Çizelgesi  -  ${_monthNames[m - 1]} $y', style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold)),
      pw.SizedBox(height: 4),
      pw.Text('Murat ve Raziye  •  12 saatlik gündüz / gece vardiyası', style: pw.TextStyle(fontSize: 11)),
      pw.Text('Oluşturulma: ${fmtDate(DateTime.now())}', style: pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
      pw.SizedBox(height: 10),
      pw.Table(
        border: pw.TableBorder.all(color: PdfColors.grey500, width: 0.5),
        columnWidths: {
          0: pw.FixedColumnWidth(30),
          1: pw.FlexColumnWidth(),
          2: pw.FixedColumnWidth(78),
          3: pw.FixedColumnWidth(78),
          4: pw.FixedColumnWidth(78),
          5: pw.FixedColumnWidth(78),
        },
        children: rows,
      ),
      pw.SizedBox(height: 10),
      pw.Text('Murat: ${st.murat} saat  •  Mesai ${st.mesai}  •  Fark ${sgn(st.murat - st.mesai)}',
          style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
      pw.Text('Raziye: ${st.raziye} saat  •  Mesai ${st.mesai}  •  Fark ${sgn(st.raziye - st.mesai)}',
          style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
      if (hols.isNotEmpty)
        pw.Padding(
          padding: pw.EdgeInsets.only(top: 6),
          child: pw.Text('* Resmî tatil: ${hols.join('  •  ')} (hafta içine denk gelenler mesaiden düşüldü)',
              style: pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
        ),
      pw.Padding(
        padding: pw.EdgeInsets.only(top: 4),
        child: pw.Text('Döngü: izin > Murat gündüz > Murat gece + Raziye gündüz > Raziye gece',
            style: pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
      ),
    ],
  ));
  return doc.save();
}

// ---------- 6) YEDEK ----------
const _bkC = Color(0xFF74C0FC);
const _bkKeys = ['vehicles', 'vehicle_entries', 'payments', 'tasks', 'reminders', 'recurring'];

Map<String, dynamic> buildBackup() {
  final data = <String, dynamic>{};
  for (final k in _bkKeys) {
    data[k] = loadList(k);
  }
  data['shift_anchor'] = prefs.getString('shift_anchor');
  data['rec_seed'] = prefs.getInt('rec_seed');
  return {
    'app': 'kisisel_takip',
    'version': 1,
    'exported': DateTime.now().toIso8601String(),
    'data': data,
  };
}

String backupSummary(Map<String, dynamic> d) {
  int n(String k) => (d[k] as List? ?? []).length;
  return '${n('vehicles')} araç, ${n('vehicle_entries')} araç kaydı, ${n('payments')} ödeme, '
      '${n('reminders')} hatırlatma, ${n('tasks')} günlük iş, ${n('recurring')} tekrarlayan iş';
}

Map<String, dynamic>? parseBackup(String text) {
  try {
    final j = jsonDecode(text.trim());
    if (j is! Map || j['app'] != 'kisisel_takip' || j['data'] is! Map) return null;
    final d = Map<String, dynamic>.from(j['data'] as Map);
    for (final k in _bkKeys) {
      if (d[k] != null && d[k] is! List) return null;
    }
    return d;
  } catch (_) {
    return null;
  }
}

const _seedBackup = r'''{"app":"kisisel_takip","version":1,"exported":"2026-11-27T19:00:10.805838","data":{"vehicles":[{"id":"1795507850994437","name":"POLO","plate":"45 FJ 432"},{"id":"1795507935154275","name":"PALİO","plate":"35 CUG 870"},{"id":"1795524455183200","name":"EV","plate":""},{"id":"1795537609546714","name":"KUBA","plate":"45 AYN 702"}],"vehicle_entries":[{"id":"1795507889646560","nid":1689646581,"vid":"1795507850994437","kind":"tax","title":"MTV","date":"01.01.2027","at":"2027-01-01T09:00:00.000","ntitle":"Araç hatırlatması","body":"45 FJ 432  •  MTV"},{"id":"1795518516209719","nid":1516209732,"vid":"1795507850994437","kind":"tax","title":"Muayene","date":"19.06.2028","at":"2028-06-19T09:00:00.000","ntitle":"Araç hatırlatması","body":"45 FJ 432  •  Muayene"},{"id":"1795518563600550","vid":"1795507850994437","kind":"service","items":[{"name":"buji","price":""},{"name":"ön fren balata","price":""}],"date":"24.11.2022","km":"60000"},{"id":"1795518606066708","vid":"1795507850994437","kind":"service","items":[{"name":"Devir Daim","price":""},{"name":"arka fren balata","price":""}],"date":"21.12.2022","km":"75000"},{"id":"1795518673509057","vid":"1795507850994437","kind":"service","items":[{"name":"Triger","price":""}],"date":"24.11.2023","km":"87000"},{"id":"1795518739042091","vid":"1795507850994437","kind":"service","items":[{"name":"Şanzıman yağı","price":""},{"name":"Hidrolik yağı","price":""}],"date":"24.11.2024","km":"102000"},{"id":"1795518940421244","vid":"1795507850994437","kind":"service","items":[{"name":"buji","price":""},{"name":"ön fren balata","price":""}],"date":"24.04.2025","km":"115000"},{"id":"1795518989637582","vid":"1795507850994437","kind":"service","items":[{"name":"baskı balata","price":""},{"name":"V kayışı","price":""}],"date":"24.11.2025","km":"122000"},{"id":"1795519168886968","vid":"1795507850994437","kind":"service","items":[{"name":"Bakım","price":""}],"date":"24.05.2026","km":"135000"},{"id":"1795519198603389","vid":"1795507850994437","kind":"service","items":[{"name":"bakım","price":""}],"date":"04.11.2026","km":"143000"},{"id":"1795519230551839","vid":"1795507850994437","kind":"service","items":[{"name":"akü 22.07.2026","price":""},{"name":"lastik 25.06.2025","price":""}],"date":"24.11.2021","km":"000000"},{"id":"1795519329892400","vid":"1795507850994437","kind":"service","items":[{"name":"arka fren balata","price":""},{"name":"motor temizleme","price":""}],"date":"12.12.2025","km":"125000"},{"id":"1795524476536031","nid":1176536044,"vid":"1795524455183200","kind":"tax","title":"Vergi","date":"01.01.2027","at":"2027-01-01T09:00:00.000","ntitle":"Araç hatırlatması","body":"EV  •  Vergi"},{"id":"1795524498254125","nid":1198254141,"vid":"1795524455183200","kind":"tax","title":"Vergi","date":"01.07.2027","at":"2027-07-01T09:00:00.000","ntitle":"Araç hatırlatması","body":"EV  •  Vergi"},{"id":"1795526503228679","nid":1403228685,"vid":"1795507850994437","kind":"tax","title":"Kasko","date":"05.12.2027","at":"2027-12-05T09:00:00.000","ntitle":"Araç hatırlatması","body":"45 FJ 432  •  Kasko"},{"id":"1795526526891980","nid":1426891993,"vid":"1795507850994437","kind":"tax","title":"Trafik Sigortası","date":"05.12.2027","at":"2027-12-05T09:00:00.000","ntitle":"Araç hatırlatması","body":"45 FJ 432  •  Trafik Sigortası"},{"id":"1795526545995576","nid":1445995588,"vid":"1795507850994437","kind":"tax","title":"MTV","date":"01.07.2027","at":"2027-07-01T09:00:00.000","ntitle":"Araç hatırlatması","body":"45 FJ 432  •  MTV"},{"id":"1795537241746780","vid":"1795507935154275","kind":"service","items":[{"name":"triger","price":""},{"name":"V kayışı","price":""},{"name":"su tankı","price":""},{"name":"devir daim","price":""},{"name":"motor takozu","price":""},{"name":"kapak contası","price":""},{"name":"arka fren balata","price":""},{"name":"bakım","price":""}],"date":"23.07.2026","km":"234000"},{"id":"1795537366844444","vid":"1795507935154275","kind":"service","items":[{"name":"yağ müşiri","price":""},{"name":"yağ filtresi","price":""},{"name":"yağ pompası","price":""}],"date":"28.08.2026","km":"235400"},{"id":"1795537501938614","nid":1601938628,"vid":"1795507935154275","kind":"tax","title":"Trafik Sigortası","date":"20.07.2027","at":"2027-07-20T09:00:00.000","ntitle":"Araç hatırlatması","body":"35 CUG 870  •  Trafik Sigortası"},{"id":"1795537515812341","nid":1615812349,"vid":"1795507935154275","kind":"tax","title":"MTV","date":"01.01.2027","at":"2027-01-01T09:00:00.000","ntitle":"Araç hatırlatması","body":"35 CUG 870  •  MTV"},{"id":"1795537525030247","nid":1625030260,"vid":"1795507935154275","kind":"tax","title":"MTV","date":"01.07.2027","at":"2027-07-01T09:00:00.000","ntitle":"Araç hatırlatması","body":"35 CUG 870  •  MTV"},{"id":"1795537557375237","nid":1657375243,"vid":"1795507935154275","kind":"tax","title":"Muayene","date":"09.06.2028","at":"2028-06-09T09:00:00.000","ntitle":"Araç hatırlatması","body":"35 CUG 870  •  Muayene"},{"id":"1795537637926500","nid":1737926508,"vid":"1795537609546714","kind":"tax","title":"Muayene","date":"23.12.2027","at":"2027-12-23T09:00:00.000","ntitle":"Araç hatırlatması","body":"45 AYN 702  •  Muayene"}],"payments":[{"id":"1795506922898335","nid":1622898348,"name":"Vakıfbank Kart","title":"Vakıfbank Kart","date":"15.01.2027","at":"2027-01-15T09:00:00.000","ntitle":"Ödeme günü","body":"Vakıfbank Kart"},{"id":"1795519415667126","nid":1515667139,"name":"Garanti Kart","title":"Garanti Kart","date":"27.03.2027","at":"2027-03-27T09:00:00.000","ntitle":"Ödeme günü","body":"Garanti Kart"},{"id":"1795519432387322","nid":1532387335,"name":"Halkbankası Kart","title":"Halkbankası Kart","date":"12.02.2027","at":"2027-02-12T09:00:00.000","ntitle":"Ödeme günü","body":"Halkbankası Kart"},{"id":"1795519443597913","nid":1543597924,"name":"Kreş","title":"Kreş","date":"12.02.2027","at":"2027-02-12T09:00:00.000","ntitle":"Ödeme günü","body":"Kreş"},{"id":"1795519458761806","nid":1558761819,"name":"Aidat","title":"Aidat","date":"13.02.2027","at":"2027-02-13T09:00:00.000","ntitle":"Ödeme günü","body":"Aidat"}],"tasks":[],"reminders":[{"id":"1795541946867909","nid":1541946867,"title":"Palio Akü-lastik-elfreni","at":"2027-01-30T18:39:00.000","done":false},{"id":"1795542236850340","nid":1542236850,"title":"Mete Kan tahlili","at":"2027-01-08T16:43:00.000","done":false},{"id":"1795770186729671","nid":1770186729,"title":"Palio su rengi seviyesi","at":"2027-03-20T15:03:00.000","done":false},{"id":"1795770226070235","nid":1770226070,"title":"Palio buji","at":"2027-02-20T15:03:00.000","done":false}],"recurring":[{"id":"1795506834801184","title":"Birsen’i okuldan al","days":[1,2,3,4,5],"time":"12:40","doneDates":[],"nid":6834802},{"id":"1795506834801185","title":"Mete’yi kreşten al","days":[1,2,3,4,5],"time":"16:30","doneDates":[],"nid":6834803},{"id":"1795508010093686","nid":8010093,"title":"Çocuklara vitamin ver.","days":[1,2,3,4,5,6,7],"time":"08:00","doneDates":[]},{"id":"1795518048872415","nid":18048872,"title":"Birseni kursa götür.","days":[1,2],"time":"13:15","doneDates":[]},{"id":"1795758071026544","nid":58071026,"title":"Birseni dicem götür.","days":[5],"time":"14:00","doneDates":[]}],"shift_anchor":null,"rec_seed":2}}''';

Future<void> writeBackupToPrefs(Map<String, dynamic> d) async {
  for (final k in _bkKeys) {
    if (d[k] is List) {
      await prefs.setString(k, jsonEncode(d[k]));
    } else {
      await prefs.remove(k);
    }
  }
  if (d['shift_anchor'] is String) {
    await prefs.setString('shift_anchor', d['shift_anchor'] as String);
  } else {
    await prefs.remove('shift_anchor');
  }
  if (d['rec_seed'] is int) {
    await prefs.setInt('rec_seed', d['rec_seed'] as int);
  } else {
    await prefs.remove('rec_seed');
  }
}

Future<void> wipeAll() async {
  try {
    await notifPlugin.cancelAll();
  } catch (_) {}
  for (final k in _bkKeys) {
    await prefs.setString(k, '[]');
  }
  for (final k in ['monthly', 'gold', 'shift_anchor', 'last_backup']) {
    await prefs.remove(k);
  }
  await prefs.setInt('rec_seed', 2);
  await prefs.setBool('seed_user_v1', true);
  appEpoch.value++;
}

Future<void> applyBackup(Map<String, dynamic> d) async {
  try {
    await notifPlugin.cancelAll();
  } catch (_) {}
  await writeBackupToPrefs(d);
  try {
    await rescheduleAll();
  } catch (_) {}
  appEpoch.value++;
}

Widget bkCard(BuildContext c, IconData icon, String title, String text, String button, VoidCallback onTap,
    {String? foot, bool danger = false}) {
  final dark = Theme.of(c).brightness == Brightness.dark;
  return Card(
    elevation: 0,
    color: pal(c).surface,
    margin: const EdgeInsets.symmetric(vertical: 6),
    shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: Theme.of(c).colorScheme.outlineVariant)),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, color: danger ? const Color(0xFFFF6B6B) : _bkC),
          const SizedBox(width: 10),
          Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
        ]),
        const SizedBox(height: 10),
        Text(text),
        if (foot != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(foot, style: const TextStyle(color: Colors.grey, fontSize: 12)),
          ),
        const SizedBox(height: 14),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: danger ? const Color(0xFFFF6B6B) : _bkC, foregroundColor: const Color(0xFF0B1020)),
            onPressed: onTap,
            icon: Icon(icon),
            label: Text(button),
          ),
        ),
      ]),
    ),
  );
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  void snack(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> downloadBackup() async {
    final n = DateTime.now();
    final name = 'kisisel_takip_yedek_${n.year}-${two(n.month)}-${two(n.day)}.json';
    try {
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode(buildBackup())));
      final out = await FilePicker.saveFile(
        dialogTitle: 'Yedeği kaydet',
        fileName: name,
        bytes: bytes,
      );
      if (out == null) return;
      await prefs.setString('last_backup', '${fmtDate(n)} ${two(n.hour)}:${two(n.minute)}');
      setState(() {});
      snack('Yedek kaydedildi: $name');
    } catch (e) {
      snack('Yedek kaydedilemedi.');
    }
  }

  Future<void> restoreBackup() async {
    try {
      final file = await FilePicker.pickFile();
      if (file == null) return;
      final bytes = await file.readAsBytes();
      final d = parseBackup(utf8.decode(bytes));
      if (d == null) {
        snack('Seçilen dosya geçerli bir yedek değil.');
        return;
      }
      if (!mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Veriler değiştirilsin mi?'),
          content: Text('Yedekte: ${backupSummary(d)}.\n\nŞu anki bütün verileriniz silinip bu yedekle değiştirilecek.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Vazgeç')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Yedeği yükle')),
          ],
        ),
      );
      if (ok != true) return;
      final messenger = ScaffoldMessenger.of(context);
      await applyBackup(d);
      messenger.showSnackBar(const SnackBar(content: Text('Yedek yüklendi.')));
    } catch (e) {
      snack('Dosya okunamadı.');
    }
  }

  Future<void> wipeDialog() async {
    final sum = backupSummary(Map<String, dynamic>.from(buildBackup()['data'] as Map));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Bütün veriler silinsin mi?'),
        content: Text('Şu an kayıtlı: $sum.\n\nBu işlem geri alınamaz. Silmeden önce yedek indirmeniz önerilir.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Vazgeç')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFFF6B6B), foregroundColor: const Color(0xFF0B1020)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Hepsini sil'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final messenger = ScaffoldMessenger.of(context);
    await wipeAll();
    messenger.showSnackBar(const SnackBar(content: Text('Bütün veriler silindi.')));
  }

  @override
  Widget build(BuildContext context) {
    final cur = backupSummary(Map<String, dynamic>.from(buildBackup()['data'] as Map));
    final last = prefs.getString('last_backup');
    return Scaffold(
      appBar: heroBar('Ayarlar', const [_bkC, Color(0xFF4DABF7)]),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 0, 4, 4),
            child: Text('GÖRÜNÜM',
                style: TextStyle(color: Colors.grey, fontSize: 11, letterSpacing: 0.8, fontWeight: FontWeight.w600)),
          ),
          Card(
            elevation: 0,
            color: pal(context).surface,
            margin: const EdgeInsets.only(top: 6, bottom: 18),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20), side: BorderSide(color: pal(context).line)),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Tema', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<ThemeMode>(
                    segments: const [
                      ButtonSegment(value: ThemeMode.dark, icon: Icon(Icons.dark_mode_outlined), label: Text('Koyu')),
                      ButtonSegment(value: ThemeMode.light, icon: Icon(Icons.light_mode_outlined), label: Text('Açık')),
                    ],
                    selected: {themeMode.value},
                    onSelectionChanged: (sel) async {
                      themeMode.value = sel.first;
                      await prefs.setString('theme', sel.first == ThemeMode.light ? 'light' : 'dark');
                      setState(() {});
                    },
                  ),
                ),
              ]),
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 0, 4, 4),
            child: Text('VERİ YEDEKLEME',
                style: TextStyle(color: Colors.grey, fontSize: 11, letterSpacing: 0.8, fontWeight: FontWeight.w600)),
          ),
          bkCard(
            context,
            Icons.download,
            'Yedek indir',
            'Bütün verileriniz (araçlar, ödemeler, hatırlatmalar, günlük işler, vardiya ayarı) bir yedek dosyası olarak telefona indirilir. '
                'Dosyayı telefonda veya bulutta saklayın.',
            'Yedeği indir',
            downloadBackup,
            foot: 'Şu an kayıtlı: $cur\nSon yedek: ${last ?? 'henüz alınmadı'}',
          ),
          bkCard(
            context,
            Icons.upload_file,
            'Yedekten yükle',
            'Daha önce indirdiğiniz yedek dosyasını seçin. Telefon değiştirdiğinizde de aynı şekilde yükleyebilirsiniz.',
            'Yedek dosyası seç',
            restoreBackup,
            foot: 'Dikkat: yükleme, şu anki verilerin yerine geçer.',
          ),
          const SizedBox(height: 14),
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 0, 4, 4),
            child: Text('VERİLERİ SİL',
                style: TextStyle(color: Colors.grey, fontSize: 11, letterSpacing: 0.8, fontWeight: FontWeight.w600)),
          ),
          bkCard(
            context,
            Icons.delete_forever_outlined,
            'Veri tabanını sil',
            'Uygulamadaki bütün veriler (araçlar, bakım kayıtları, ödemeler, hatırlatmalar, günlük işler, vardiya ayarı) kalıcı olarak silinir ve bildirimler iptal edilir.',
            'Bütün verileri sil',
            wipeDialog,
            foot: 'Bu işlem geri alınamaz. Önce yedek indirmeniz önerilir.',
            danger: true,
          ),
        ],
      ),
    );
  }
}
