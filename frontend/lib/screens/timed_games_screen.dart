import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/api_service.dart';
import '../services/permissions_service.dart';
import '../widgets/sale_receipt_dialog.dart';

const _gamesPath = '/api/sales/games';
const _gameLabels = {'playstation': 'بليستيشن', 'billiards': 'بليارد'};

int? _readInteger(String text) => int.tryParse(
  text.trim().replaceAllMapped(RegExp('[٠-٩۰-۹]'), (match) {
    final code = match[0]!.codeUnitAt(0);
    return (code >= 0x6f0 ? code - 0x6f0 : code - 0x660).toString();
  }),
);

class TimedGamesScreen extends StatefulWidget {
  const TimedGamesScreen({
    super.key,
    required this.tables,
    this.onAddToSale,
    this.onRemoveFromSale,
    this.onOpenStationTable,
    this.stationId,
    this.tableId,
    this.forDirectSale = false,
    this.onTableChanged,
  }) : assert(!forDirectSale || tableId == null);

  final List<Map<String, dynamic>> tables;
  final ValueChanged<Map<String, dynamic>>? onAddToSale;
  final ValueChanged<int>? onRemoveFromSale;
  final ValueChanged<Map<String, dynamic>>? onOpenStationTable;
  final int? stationId;
  final int? tableId;
  final bool forDirectSale;
  final Future<void> Function()? onTableChanged;

  @override
  State<TimedGamesScreen> createState() => _TimedGamesScreenState();
}

class _TimedGamesScreenState extends State<TimedGamesScreen> {
  final _clock = Stopwatch();
  late final Timer _timer;
  List<Map<String, dynamic>> _stations = [];
  Map<String, dynamic>? _lastSale;
  String? _error;
  int _revision = 0;
  bool _ready = false;
  bool _reading = false;
  bool _working = false;
  bool get _inSalePanel => widget.tableId != null || widget.forDirectSale;
  Iterable<Map<String, dynamic>> get _visibleStations => _stations.where(
    (station) => widget.stationId == null || station['id'] == widget.stationId,
  );

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (timer.tick % 10 == 0 && !_working) unawaited(_load());
      if (_clock.isRunning &&
          _stations.any((station) {
            final session = station['session'] as Map?;
            return session?['running'] == true;
          })) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  String _message(Object error) =>
      error.toString().replaceFirst('Exception: ', '');

  Future<void> _load({bool afterMutation = false}) async {
    if (_reading && !afterMutation) return;
    final revision = ++_revision;
    setState(() => _reading = true);
    try {
      final response = await ApiService.businessRequest('$_gamesPath/stations');
      if (!mounted || revision != _revision) return;
      setState(() {
        _stations = List<Map<String, dynamic>>.from(
          response['stations'] as List,
        );
        _clock
          ..reset()
          ..start();
        _ready = true;
        _error = null;
      });
    } catch (error) {
      if (!mounted || revision != _revision) return;
      setState(() {
        _clock.stop();
        _error = _message(error);
      });
    } finally {
      if (mounted && revision == _revision) setState(() => _reading = false);
    }
  }

  Future<bool> _mutate(
    String path, {
    String method = 'POST',
    Map<String, dynamic>? body,
    bool addRecordedToDirectSale = false,
  }) async {
    if (_working) return false;
    setState(() {
      _working = true;
      _revision++;
    });
    Map<String, dynamic>? result;
    try {
      result = await ApiService.businessRequest(
        '$_gamesPath/$path',
        method: method,
        body: body,
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_message(error))));
      }
    }
    if (!mounted) return false;
    await _load(afterMutation: true);
    if (result != null) await widget.onTableChanged?.call();
    if (!mounted) return false;
    setState(() => _working = false);
    if (result?['session'] case final Map<String, dynamic> session
        when (widget.forDirectSale || addRecordedToDirectSale) &&
            session['running'] == false &&
            session['paused'] != true) {
      widget.onAddToSale?.call(session);
    }
    if (result?['sale'] case final Map<String, dynamic> sale) {
      setState(() => _lastSale = sale);
      await showDialog<void>(
        context: context,
        builder: (_) => SaleReceiptDialog(
          sale: sale,
          afterCheckout: result?['already_paid'] != true,
        ),
      );
    }
    return result != null;
  }

  Future<void> _confirm({
    required String title,
    required String message,
    required String action,
    required String path,
    int? closedSession,
  }) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('رجوع'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    );
    if (confirm == true && mounted && await _mutate(path) && mounted) {
      if (closedSession != null) widget.onRemoveFromSale?.call(closedSession);
    }
  }

  Future<void> _edit([Map<String, dynamic>? station]) async {
    final input = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _StationEditor(station: station),
    );
    if (input == null || !mounted) return;
    await _mutate(
      station == null ? 'stations' : 'stations/${station['id']}',
      method: station == null ? 'POST' : 'PUT',
      body: input,
    );
  }

  Future<void> _start(
    Map<String, dynamic> station, {
    int? recordedMinutes,
    int? limitMinutes,
  }) async {
    final selected = _inSalePanel
        ? widget.tableId ?? 0
        : await _chooseDestination(
            title: recordedMinutes == null
                ? 'بدء جلسة ${station['name']}'
                : 'تسجيل مدة لعب • ${station['name']}',
            action: recordedMinutes == null ? 'ابدأ' : 'إضافة للحساب',
            stationTable: station['table'] as Map<String, dynamic>?,
          );
    if (selected == null || !mounted) return;
    await _mutate(
      'stations/${station['id']}/start',
      body: {
        'table_id': selected == 0 ? null : selected,
        if (recordedMinutes != null) 'duration_minutes': recordedMinutes,
        if (limitMinutes != null) 'limit_minutes': limitMinutes,
      },
      addRecordedToDirectSale: recordedMinutes != null && selected == 0,
    );
  }

  Future<int?> _chooseDestination({
    required String title,
    required String action,
    Map<String, dynamic>? stationTable,
  }) {
    final canUseTables = appPermissions.has('tables.edit');
    final tables = canUseTables
        ? widget.tables.where((table) => table['game_station_id'] == null)
        : const <Map<String, dynamic>>[];
    final ownTable = canUseTables ? stationTable : null;
    if (ownTable == null && tables.isEmpty) {
      return Future.value(0);
    }
    var tableId = (ownTable?['id'] as int?) ?? 0;
    return showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: DropdownButtonFormField<int>(
          initialValue: tableId,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'لحساب'),
          items: [
            if (ownTable != null)
              DropdownMenuItem(
                value: ownTable['id'] as int,
                child: Text('حساب الجهاز • ${ownTable['name']}'),
              ),
            const DropdownMenuItem(value: 0, child: Text('بيع مباشر')),
            for (final table in tables)
              DropdownMenuItem(
                value: table['id'] as int,
                child: Text('${table['name']}'),
              ),
          ],
          onChanged: (value) => tableId = value ?? 0,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('رجوع'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, tableId),
            child: Text(action),
          ),
        ],
      ),
    );
  }

  Future<void> _addToSale(
    Map<String, dynamic> session,
    Map<String, dynamic>? stationTable,
  ) async {
    if (widget.forDirectSale) {
      widget.onAddToSale?.call(session);
      return;
    }
    if (widget.tableId case final tableId?) {
      await _assignToTable(session, tableId);
      return;
    }
    final table = await _chooseDestination(
      title: 'إضافة لسلة البيع',
      action: 'إضافة',
      stationTable: stationTable,
    );
    if (table == null || !mounted) return;
    if (table == 0) {
      widget.onAddToSale?.call(session);
      return;
    }
    await _assignToTable(session, table);
  }

  Future<void> _assignToTable(Map<String, dynamic> session, int table) async {
    final name =
        widget.tables
            .where((item) => item['id'] == table)
            .firstOrNull?['name'] ??
        'الطاولة $table';
    if (await _mutate(
          'sessions/${session['id']}/assign-table',
          body: {'table_id': table},
        ) &&
        mounted) {
      widget.onRemoveFromSale?.call(session['id'] as int);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('انضافت الجلسة لحساب $name.')));
    }
  }

  Future<void> _chooseDuration(
    Map<String, dynamic> station, {
    required bool forTimer,
  }) async {
    final minutes = await showDialog<int>(
      context: context,
      builder: (_) => GameDurationDialog(
        stationName: '${station['name']}',
        forTimer: forTimer,
      ),
    );
    if (!mounted || minutes == null) return;
    await _start(
      station,
      recordedMinutes: forTimer ? null : minutes,
      limitMinutes: forTimer ? minutes : null,
    );
  }

  String _sessionDestination(
    Map<String, dynamic> session,
    Map<String, dynamic>? stationTable,
  ) {
    final tableId = session['table_id'];
    if (tableId == null) return 'بيع مباشر';
    final table = stationTable?['id'] == tableId
        ? stationTable
        : widget.tables.where((item) => item['id'] == tableId).firstOrNull;
    return 'تُحسب على ${table?['name'] ?? 'الطاولة $tableId'}';
  }

  Future<void> _cancelSession(Map<String, dynamic> session) => _confirm(
    title: 'إلغاء جلسة ${session['name']}؟',
    message: 'يُلغى مبلغ هذي الجلسة من الحساب.',
    action: 'إلغاء الجلسة',
    path: 'sessions/${session['id']}/cancel',
    closedSession: session['id'] as int,
  );

  Widget _finishedSessionRow(
    Map<String, dynamic> session,
    Map<String, dynamic>? stationTable, {
    required bool enabled,
    required bool canManage,
  }) {
    final tableId = session['table_id'];
    final canPay = tableId == null && !_inSalePanel;
    final canAdd =
        tableId == null &&
        (widget.tableId != null || widget.onAddToSale != null);
    final canCancel = canManage && (!_inSalePanel || tableId == widget.tableId);
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${session['minutes']} دقيقة',
                  style: theme.textTheme.titleSmall,
                ),
              ),
              Text(
                '${session['amount']} د.ع',
                style: theme.textTheme.titleSmall,
              ),
              if (canCancel)
                IconButton(
                  tooltip: 'إلغاء الجلسة',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: enabled ? () => _cancelSession(session) : null,
                ),
            ],
          ),
          Text(
            _sessionDestination(session, stationTable),
            style: theme.textTheme.bodySmall,
          ),
          if (canPay || canAdd)
            Wrap(
              spacing: 8,
              children: [
                if (canPay)
                  TextButton(
                    onPressed: enabled
                        ? () => _confirm(
                            title: 'تسديد جلسة ${session['name']}',
                            message:
                                'المبلغ المستلم نقداً ${session['amount']} د.ع.',
                            action: 'تأكيد الدفع',
                            path: 'sessions/${session['id']}/pay',
                            closedSession: session['id'] as int,
                          )
                        : null,
                    child: const Text('تسديد وطباعة وصل'),
                  ),
                if (canAdd)
                  OutlinedButton(
                    onPressed: enabled
                        ? () => _addToSale(session, stationTable)
                        : null,
                    child: Text(
                      widget.tableId == null
                          ? 'إضافة لسلة البيع'
                          : 'إضافة لحساب الطاولة',
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _stationCard(Map<String, dynamic> station) {
    final reportedSession = station['session'] as Map<String, dynamic>?;
    final session =
        reportedSession?['running'] == true ||
            reportedSession?['paused'] == true
        ? reportedSession
        : null;
    final finished =
        [
              if (session == null && reportedSession != null) reportedSession,
              ...List<Map<String, dynamic>>.from(
                station['finished_sessions'] as List? ?? [],
              ),
            ]
            .where(
              (item) =>
                  !_inSalePanel ||
                  item['table_id'] == widget.tableId ||
                  item['table_id'] == null,
            )
            .toList();
    final stationTable = station['table'] as Map<String, dynamic>?;
    final running = session?['running'] == true;
    final paused = session?['paused'] == true;
    final sinceRefresh = running ? _clock.elapsed.inSeconds : 0;
    final elapsed = session == null
        ? 0
        : (session['seconds'] as int) + sinceRefresh;
    final remaining = session?['remaining_seconds'] as int?;
    final remainingSeconds = remaining == null
        ? null
        : (remaining - sinceRefresh).clamp(0, remaining);
    final minutes = elapsed == 0 ? 1 : (elapsed + 59) ~/ 60;
    final amount = session == null
        ? 0
        : running
        ? ((session['hourly_rate'] as int) * minutes + 30) ~/ 60
        : session['amount'] as int;
    final canManage = appPermissions.has('games.manage');
    final enabled = !_working && _error == null;
    final sessionPath = 'sessions/${session?['id']}';
    final tableId = session?['table_id'];
    final belongsToPanel = !_inSalePanel || tableId == widget.tableId;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  station['game'] == 'billiards'
                      ? Icons.sports_rounded
                      : Icons.sports_esports,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${station['name']}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (session == null && canManage)
                  IconButton(
                    tooltip: 'تعديل المحطة',
                    onPressed: enabled ? () => _edit(station) : null,
                    icon: const Icon(Icons.edit_outlined),
                  ),
              ],
            ),
            Text(
              '${_gameLabels[station['game']]} • ${station['hourly_rate']} د.ع / ساعة',
            ),
            const SizedBox(height: 8),
            Text(
              session == null
                  ? 'متاحة'
                  : running
                  ? 'قيد اللعب'
                  : 'متوقفة مؤقتاً',
            ),
            if (session != null) ...[
              Text(_sessionDestination(session, stationTable)),
              Text(
                _formatClock(elapsed),
                textDirection: TextDirection.ltr,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              if (remainingSeconds != null)
                Text(
                  remainingSeconds == 0
                      ? 'انتهى وقت اللعب'
                      : 'الوقت المتبقي ${_formatClock(remainingSeconds)}',
                  textAlign: TextAlign.center,
                  style: remainingSeconds == 0
                      ? TextStyle(
                          color: Theme.of(context).colorScheme.error,
                          fontWeight: FontWeight.bold,
                        )
                      : null,
                ),
              Text('المبلغ الحالي  $amount د.ع', textAlign: TextAlign.center),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (stationTable != null && widget.onOpenStationTable != null)
                  FilledButton.tonalIcon(
                    onPressed: enabled
                        ? () => widget.onOpenStationTable!(stationTable)
                        : null,
                    icon: const Icon(Icons.shopping_bag_outlined),
                    label: const Text('فتح حساب الجهاز'),
                  ),
                if (session == null) ...[
                  FilledButton.icon(
                    onPressed: enabled ? () => _start(station) : null,
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('بدء الجلسة'),
                  ),
                  OutlinedButton.icon(
                    onPressed: enabled
                        ? () => _chooseDuration(station, forTimer: true)
                        : null,
                    icon: const Icon(Icons.timer_outlined),
                    label: const Text('بدء عدّاد بمدة'),
                  ),
                  OutlinedButton(
                    onPressed: enabled
                        ? () => _chooseDuration(station, forTimer: false)
                        : null,
                    child: const Text('تسجيل مدة لعب'),
                  ),
                ] else if (belongsToPanel) ...[
                  OutlinedButton.icon(
                    onPressed: enabled
                        ? () => _mutate(
                            '$sessionPath/${paused ? 'resume' : 'pause'}',
                          )
                        : null,
                    icon: Icon(paused ? Icons.play_arrow : Icons.pause),
                    label: Text(paused ? 'استئناف الجلسة' : 'إيقاف مؤقت'),
                  ),
                  FilledButton.icon(
                    onPressed: enabled
                        ? () => _mutate('$sessionPath/stop')
                        : null,
                    icon: const Icon(Icons.stop),
                    label: const Text('إنهاء الوقت'),
                  ),
                ],
                if (session != null && canManage && belongsToPanel)
                  TextButton(
                    onPressed: enabled ? () => _cancelSession(session) : null,
                    child: const Text('إلغاء'),
                  ),
              ],
            ),
            if (finished.isNotEmpty) ...[
              const SizedBox(height: 8),
              const Divider(height: 1),
              ExpansionTile(
                key: PageStorageKey('finished-games-${station['id']}'),
                initiallyExpanded: true,
                dense: true,
                tilePadding: EdgeInsets.zero,
                title: Text('الجلسات المنتهية (${finished.length})'),
                subtitle: Text(
                  'المجموع ${finished.fold<int>(0, (sum, item) => sum + (item['amount'] as int))} د.ع',
                ),
                expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var index = 0; index < finished.length; index++) ...[
                    if (index > 0) const Divider(height: 1),
                    _finishedSessionRow(
                      finished[index],
                      stationTable,
                      enabled: enabled,
                      canManage: canManage,
                    ),
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, space) {
        final columns = space.maxWidth >= 1050
            ? 3
            : space.maxWidth >= 680
            ? 2
            : 1;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (widget.stationId == null &&
                    appPermissions.has('games.manage'))
                  FilledButton.icon(
                    onPressed: _working || !_ready || _error != null
                        ? null
                        : () => _edit(),
                    icon: const Icon(Icons.add),
                    label: const Text('إضافة جهاز'),
                  ),
                IconButton(
                  tooltip: 'تحديث المحطات',
                  onPressed: _reading || _working ? null : () => _load(),
                  icon: const Icon(Icons.refresh),
                ),
                if (_lastSale case final sale?)
                  TextButton.icon(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (_) => SaleReceiptDialog(sale: sale),
                    ),
                    icon: const Icon(Icons.receipt_long_outlined),
                    label: const Text('آخر وصل جلسة'),
                  ),
              ],
            ),
            if (_working || (_reading && !_ready))
              const LinearProgressIndicator(),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (_ready && _visibleStations.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Text('بعد ماكو أجهزة بليستيشن أو طاولات بليارد مضافة.'),
              ),
            Wrap(
              children: [
                for (final station in [
                  ..._visibleStations.where(
                    (station) => station['session'] == null,
                  ),
                  ..._visibleStations.where(
                    (station) => station['session'] != null,
                  ),
                ])
                  SizedBox(
                    key: ValueKey('game-station-${station['id']}'),
                    width: (space.maxWidth - 32) / columns,
                    child: _stationCard(station),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}

String _formatClock(int seconds) => [
  seconds ~/ 3600,
  seconds ~/ 60 % 60,
  seconds % 60,
].map((part) => part.toString().padLeft(2, '0')).join(':');

class GameDurationDialog extends StatefulWidget {
  const GameDurationDialog({
    super.key,
    required this.stationName,
    this.forTimer = false,
    this.initialMinutes,
  });

  final String stationName;
  final bool forTimer;
  final int? initialMinutes;

  @override
  State<GameDurationDialog> createState() => _GameDurationDialogState();
}

class _GameDurationDialogState extends State<GameDurationDialog> {
  final _form = GlobalKey<FormState>();
  late final _hours = TextEditingController(
    text: widget.initialMinutes == null
        ? ''
        : '${widget.initialMinutes! ~/ 60}',
  );
  late final _minutes = TextEditingController(
    text: widget.initialMinutes == null ? '' : '${widget.initialMinutes! % 60}',
  );
  int get _total =>
      (_readInteger(_hours.text) ?? 0) * 60 +
      (_readInteger(_minutes.text) ?? 0);

  @override
  void dispose() {
    _hours.dispose();
    _minutes.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      '${widget.initialMinutes != null
          ? 'تعديل مدة اللعب'
          : widget.forTimer
          ? 'مدة العدّاد'
          : 'تسجيل مدة لعب'} • ${widget.stationName}',
    ),
    content: SingleChildScrollView(
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.forTimer)
              const Text(
                'يظهر تنبيه عند انتهاء المدة. اضغط «إنهاء الوقت» لإيقاف العدّاد.',
              ),
            ActionChip(
              label: const Text('ساعة واحدة'),
              onPressed: () {
                _hours.text = '1';
                _minutes.text = '0';
              },
            ),
            for (final field in [('الساعات', _hours), ('الدقائق', _minutes)])
              TextFormField(
                controller: field.$2,
                decoration: InputDecoration(labelText: field.$1),
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp('[0-9٠-٩۰-۹]')),
                  LengthLimitingTextInputFormatter(2),
                ],
                validator: (value) {
                  if (field.$2 == _minutes &&
                      (_readInteger(value ?? '') ?? 0) >= 60) {
                    return 'الدقائق من 0 إلى 59';
                  }
                  if (field.$2 == _hours && (_total < 1 || _total > 1440)) {
                    return 'أدخل مدة من دقيقة إلى 24 ساعة';
                  }
                  return null;
                },
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('رجوع'),
      ),
      FilledButton(
        onPressed: () {
          if (_form.currentState!.validate()) Navigator.pop(context, _total);
        },
        child: Text(
          widget.initialMinutes != null
              ? 'حفظ التعديل'
              : widget.forTimer
              ? 'متابعة'
              : 'إضافة للحساب',
        ),
      ),
    ],
  );
}

class _StationEditor extends StatefulWidget {
  const _StationEditor({required this.station});

  final Map<String, dynamic>? station;

  @override
  State<_StationEditor> createState() => _StationEditorState();
}

class _StationEditorState extends State<_StationEditor> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(
    text: widget.station?['name'] as String?,
  );
  late final _rate = TextEditingController(
    text: widget.station?['hourly_rate']?.toString(),
  );
  late String _game = (widget.station?['game'] as String?) ?? 'playstation';

  @override
  void dispose() {
    _name.dispose();
    _rate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.station == null ? 'إضافة محطة' : 'تعديل المحطة'),
    content: SingleChildScrollView(
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _name,
              decoration: const InputDecoration(
                labelText: 'اسم الجهاز أو الطاولة',
              ),
              maxLength: 50,
              validator: (name) =>
                  name!.trim().isEmpty ? 'أدخل اسم المحطة' : null,
            ),
            DropdownButtonFormField<String>(
              initialValue: _game,
              decoration: const InputDecoration(labelText: 'نوع اللعب'),
              items: [
                for (final entry in _gameLabels.entries)
                  DropdownMenuItem(value: entry.key, child: Text(entry.value)),
              ],
              onChanged: (game) => setState(() => _game = game!),
            ),
            TextFormField(
              controller: _rate,
              decoration: const InputDecoration(
                labelText: 'سعر الساعة بالدينار',
              ),
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp('[0-9٠-٩۰-۹]')),
              ],
              validator: (text) {
                final rate = _readInteger(text!);
                return rate == null || rate < 60 || rate > 100000000
                    ? 'أدخل سعراً من 60 إلى 100,000,000 د.ع'
                    : null;
              },
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('رجوع'),
      ),
      FilledButton(
        onPressed: () {
          if (!_form.currentState!.validate()) return;
          Navigator.pop(context, {
            'name': _name.text.trim(),
            'game': _game,
            'hourly_rate': _readInteger(_rate.text),
          });
        },
        child: const Text('حفظ'),
      ),
    ],
  );
}
