import 'package:bulk_sms/core/shell/app_shell.dart';
import 'package:bulk_sms/core/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

void main() {
  runApp(const ProviderScope(child: BulkSmsApp()));
}

/// Root widget for the Bulk SMS Android application.
class BulkSmsApp extends StatelessWidget {
  /// Creates a [BulkSmsApp].
  const BulkSmsApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Bulk SMS',
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      home: const AppShell(),
    );
  }
}
