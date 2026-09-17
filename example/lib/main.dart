import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:omron_plugin/omron_plugin.dart';

void main() {
  runApp(const OmronExampleApp());
}

class OmronExampleApp extends StatelessWidget {
  const OmronExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(home: OmronStatusPage());
  }
}

class OmronStatusPage extends StatefulWidget {
  const OmronStatusPage({super.key});

  @override
  State<OmronStatusPage> createState() => _OmronStatusPageState();
}

class _OmronStatusPageState extends State<OmronStatusPage> {
  final plugin = OmronPlugin();
  StreamSubscription<OmronEvent>? eventsSubscription;
  Map<String, Object?> status = const {};
  String lastEvent = 'No device event received.';

  @override
  void initState() {
    super.initState();
    eventsSubscription = plugin.events.listen((event) {
      if (!mounted) {
        return;
      }
      setState(() {
        lastEvent = '${event.type}: ${event.payload}';
      });
    });
  }

  @override
  void dispose() {
    eventsSubscription?.cancel();
    super.dispose();
  }

  Future<void> refreshStatus() async {
    try {
      final nextStatus = await plugin.getStatus();
      if (!mounted) {
        return;
      }
      setState(() => status = nextStatus);
    } on PlatformException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => lastEvent = '${error.code}: ${error.message}');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('OMRON Plugin')),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Configure the app at runtime with OmronRegistrationConfig. '
              'No app key or secret is embedded in this example.',
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: refreshStatus,
              child: const Text('Refresh SDK status'),
            ),
            const SizedBox(height: 16),
            Text('Status: $status'),
            const SizedBox(height: 16),
            Text('Latest event: $lastEvent'),
          ],
        ),
      ),
    );
  }
}
