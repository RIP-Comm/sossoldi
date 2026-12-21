import 'dart:io';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;

import '../../providers/settings_provider.dart';

class NotificationService {
  static final FlutterLocalNotificationsPlugin notificationsPlugin =
      FlutterLocalNotificationsPlugin();

  static const AndroidNotificationChannel channel = AndroidNotificationChannel(
    'sossoldi#reminder', // id del canale
    'Reminder', // nome del canale
    importance: Importance.high,
  );

  Future<void> initializeNotifications() async {
    var initializeSettingsAndroid = const AndroidInitializationSettings(
      '@mipmap/ic_launcher',
    );
    final initializeSettingsIOS = const DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );
    var initializationSettings = InitializationSettings(
      android: initializeSettingsAndroid,
      iOS: initializeSettingsIOS,
      linux: const LinuxInitializationSettings(defaultActionName: 'Open'),
    );
    await notificationsPlugin.initialize(settings: initializationSettings);
    await notificationsPlugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(channel);
  }

  static const _permissionsAskedKey = 'notification_permissions_asked';

  static AndroidFlutterLocalNotificationsPlugin? get _android =>
      notificationsPlugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();

  Future<void> requestPermissionsOnFirstStart(SharedPreferences prefs) async {
    if (prefs.getBool(_permissionsAskedKey) ?? false) return;
    await prefs.setBool(_permissionsAskedKey, true);
    await requestNotificationPermissions();
  }

  Future<bool> requestNotificationPermissions() async {
    if (Platform.isIOS) {
      return await notificationsPlugin
              .resolvePlatformSpecificImplementation<
                IOSFlutterLocalNotificationsPlugin
              >()
              ?.requestPermissions(alert: true, badge: true, sound: true) ??
          false;
    }
    if (!Platform.isAndroid) return true;

    var notificationsEnabled =
        await _android?.areNotificationsEnabled() ?? false;
    if (!notificationsEnabled) {
      notificationsEnabled =
          await _android?.requestNotificationsPermission() ?? false;
    }
    if (!notificationsEnabled) return false;
    if (await _android?.canScheduleExactNotifications() ?? false) return true;
    return await _android?.requestExactAlarmsPermission() ?? false;
  }

  static Future<bool> hasReminderPermissions() async {
    if (!Platform.isAndroid) return true;
    return (await _android?.areNotificationsEnabled() ?? false) &&
        (await _android?.canScheduleExactNotifications() ?? false);
  }

  static Future<void> turnOffReminderIfNotAllowed(
    SharedPreferences prefs,
  ) async {
    if (!(prefs.getBool('transaction-reminder') ?? false)) return;
    if (await hasReminderPermissions()) return;
    await prefs.remove('transaction-reminder');
    await prefs.remove('transaction-reminder-cadence');
    await cancelNotification();
  }

  static Future<void> scheduleNotification({
    required String title,
    required String body,
    int id = 0,
    NotificationReminderType recurrence = NotificationReminderType.daily,
  }) async {
    NotificationDetails notificationDetails = const NotificationDetails(
      android: AndroidNotificationDetails(
        'sossoldi#reminder',
        'reminder',
        importance: Importance.high,
        priority: Priority.high,
      ),
      iOS: DarwinNotificationDetails(),
    );

    // Get today's date
    final DateTime now = DateTime.now();
    DateTime scheduledDate;
    DateTimeComponents matchDateTimeComponents = DateTimeComponents.time;

    if (recurrence == NotificationReminderType.daily) {
      // Check if current time is past 21:00
      if (now.hour < 21) {
        // Schedule for today at 21:00
        scheduledDate = DateTime(now.year, now.month, now.day, 21, 0);
      } else {
        // Schedule for tomorrow at 21:00
        scheduledDate = DateTime(now.year, now.month, now.day + 1, 21, 0);
      }
    } else if (recurrence == NotificationReminderType.weekly) {
      // Find the nearest Sunday
      int daysUntilSunday = (DateTime.sunday - now.weekday) % 7;
      if (daysUntilSunday == 0 && now.hour >= 21) {
        // If today is Sunday and it's past 21:00, schedule for next Sunday
        daysUntilSunday = 7;
      }
      scheduledDate = DateTime(
        now.year,
        now.month,
        now.day + daysUntilSunday,
        21,
        0,
      );
      matchDateTimeComponents = DateTimeComponents.dayOfWeekAndTime;
    } else {
      // Find the nearest first of the next month
      if (now.day == 1 && now.hour < 21) {
        // If today is the first and it's before 21:00, schedule for today
        scheduledDate = DateTime(now.year, now.month, now.day, 21, 0);
      } else {
        // Schedule for the first of the next month
        scheduledDate = DateTime(now.year, now.month + 1, 1, 21, 0);
      }
      matchDateTimeComponents = DateTimeComponents.dayOfMonthAndTime;
    }

    // ? Uncomment the following line to test the notification after 10 seconds
    // scheduledDate = now.add(const Duration(seconds: 10));

    await notificationsPlugin.zonedSchedule(
      id: id,
      title: title,
      body: body,
      scheduledDate: tz.TZDateTime.from(scheduledDate, tz.local),
      notificationDetails: notificationDetails,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      matchDateTimeComponents: matchDateTimeComponents,
    );
  }

  static Future<void> cancelNotification({int id = 0}) async {
    await notificationsPlugin.cancel(id: id);
  }
}
