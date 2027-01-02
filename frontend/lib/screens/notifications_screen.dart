import 'package:flutter/material.dart';

class PosNotification {
  const PosNotification({
    required this.id,
    required this.type,
    required this.stationName,
    required this.stationId,
    required this.occurredAt,
    required this.read,
    this.tableName,
    this.tableNumber,
  });

  factory PosNotification.fromJson(Map<String, dynamic> json) =>
      PosNotification(
        id: json['id'] as int,
        type: json['type'] as String,
        stationName: json['station_name'] as String? ?? '',
        stationId: json['station_id'] as int?,
        occurredAt: json['timestamp'] is int
            ? DateTime.fromMillisecondsSinceEpoch(
                (json['timestamp'] as int) * 1000,
              )
            : DateTime.tryParse('${json['timestamp'] ?? ''}')?.toLocal() ??
                  DateTime.now(),
        read: json['read'] == true,
        tableName: json['table_name'] as String?,
        tableNumber: json['table_number'] as int?,
      );

  final int id;
  final String type;
  final String stationName;
  final int? stationId;
  final DateTime occurredAt;
  final bool read;
  final String? tableName;
  final int? tableNumber;

  String get title => switch (type) {
    'game_time_expired' => 'انتهى وقت اللعب',
    'menu_order' => 'طلب جديد من المنيو',
    _ => 'إشعار',
  };

  String get description => type == 'menu_order'
      ? (tableNumber == null
            ? tableName ?? 'طلب من المنيو'
            : 'طاولة $tableNumber • ${tableName ?? ''}')
      : stationName;
}

class NotificationsScreen extends StatelessWidget {
  const NotificationsScreen({
    super.key,
    required this.feed,
    required this.onRefresh,
  });

  final ValueNotifier<(List<PosNotification>, String?)> feed;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.rtl,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('الإشعارات'),
        actions: [
          IconButton(
            tooltip: 'تحديث الإشعارات',
            onPressed: onRefresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ValueListenableBuilder(
        valueListenable: feed,
        builder: (context, value, _) {
          final (notifications, error) = value;
          if (notifications.isEmpty) {
            return Center(child: Text(error ?? 'ماكو إشعارات لحد الآن'));
          }
          final theme = Theme.of(context);
          final dates = MaterialLocalizations.of(context);
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    error,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              for (final notification in notifications)
                Card(
                  color: notification.read
                      ? null
                      : theme.colorScheme.secondaryContainer,
                  child: ListTile(
                    leading: Badge(
                      isLabelVisible: !notification.read,
                      child: Icon(
                        notification.type == 'menu_order'
                            ? Icons.receipt_long_outlined
                            : Icons.timer_outlined,
                      ),
                    ),
                    title: Text(
                      notification.title,
                      style: TextStyle(
                        fontWeight: notification.read ? null : FontWeight.bold,
                      ),
                    ),
                    subtitle: Text(
                      '${notification.description} • '
                      '${dates.formatShortDate(notification.occurredAt)} '
                      '${dates.formatTimeOfDay(TimeOfDay.fromDateTime(notification.occurredAt))}',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.pop(context, notification),
                  ),
                ),
            ],
          );
        },
      ),
    ),
  );
}
