import 'package:flutter/material.dart';
import 'package:patrol/patrol.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sossoldi/main.dart' as app;

/// Starting the app inside the test process.
class AppRobot {
  AppRobot(this.$);

  final PatrolIntegrationTester $;

  /// Starts the app in English and refuses the notification prompt if Android
  /// shows it. Refusing keeps the app from opening the "Alarms & reminders"
  /// settings page, which it only asks for once notifications are allowed.
  Future<void> start() async {
    // Set app in english to be able to find the texts in the test.
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('app_locale', 'en');

    app.main();

    if (await $.platform.mobile.isPermissionDialogVisible(
      timeout: const Duration(seconds: 10),
    )) {
      await $.platform.mobile.denyPermission();
    }

    await $(MaterialApp).waitUntilExists(timeout: const Duration(seconds: 30));
  }
}
