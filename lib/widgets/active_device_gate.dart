// Olympus Mont Systems LLC - ControlMiles
// lib/widgets/active_device_gate.dart
//
// "Your account is in use on another phone" (2026-12-15). Covers the app on the phone that
// is not the one in use, with two ways out: use the account here, or sign out. Like
// UpdateGate, the app underneath is kept, and it never covers a trip being recorded.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../logic/app_state.dart';
import '../services/active_device_service.dart';
import '../services/supabase_bootstrap.dart';
import '../tracking/tracking_controller.dart';

class ActiveDeviceGate extends StatefulWidget {
  final Widget child;

  /// Leaves the app for the sign-in screen (main.dart owns the navigator).
  final Future<void> Function() onSignOut;

  /// False in tests, which set ActiveDeviceService.blocked themselves.
  final bool checkOnStart;
  const ActiveDeviceGate({super.key, required this.child, required this.onSignOut, this.checkOnStart = true});

  @override
  State<ActiveDeviceGate> createState() => _ActiveDeviceGateState();
}

class _ActiveDeviceGateState extends State<ActiveDeviceGate> with WidgetsBindingObserver {
  StreamSubscription<AuthState>? _auth;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.checkOnStart) unawaited(_start());
  }

  Future<void> _start() async {
    try {
      await SupabaseBootstrap.ensure();
    } catch (_) {
      return; // Offline: the server still refuses a trip from the wrong phone.
    }
    if (!mounted) return;
    // Fires at once with the saved session, and again on every sign-in.
    _auth = Supabase.instance.client.auth.onAuthStateChange.listen((state) {
      if (state.event == AuthChangeEvent.initialSession || state.event == AuthChangeEvent.signedIn) {
        unawaited(ActiveDeviceService.check());
      } else if (state.event == AuthChangeEvent.signedOut) {
        ActiveDeviceService.blocked.value = null;
      }
    }, onError: (Object _) {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && widget.checkOnStart && SupabaseBootstrap.isReady) {
      unawaited(ActiveDeviceService.refresh());
    }
  }

  @override
  void dispose() {
    _auth?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ActiveDeviceStatus?>(
      valueListenable: ActiveDeviceService.blocked,
      builder: (context, status, _) {
        final show = status != null && TrackingController.currentState == TrackingState.idle;
        return Stack(
          fit: StackFit.expand,
          children: [
            Offstage(offstage: show, child: widget.child),
            if (show) OtherDeviceScreen(status: status, onSignOut: widget.onSignOut),
          ],
        );
      },
    );
  }
}

class OtherDeviceScreen extends StatefulWidget {
  final ActiveDeviceStatus status;
  final Future<void> Function() onSignOut;
  const OtherDeviceScreen({super.key, required this.status, required this.onSignOut});

  @override
  State<OtherDeviceScreen> createState() => _OtherDeviceScreenState();
}

class _OtherDeviceScreenState extends State<OtherDeviceScreen> {
  bool _busy = false;
  bool _failed = false;

  Future<void> _useHere() async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    final status = await ActiveDeviceService.check(takeOver: true);
    if (mounted) {
      setState(() {
        _busy = false;
        _failed = status == null;
      });
    }
  }

  Future<void> _signOut() async {
    setState(() => _busy = true);
    await widget.onSignOut();
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final tr = context.read<AppState>().tr;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final name = widget.status.otherDevice;
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.phonelink_lock_rounded, size: 56, color: scheme.primary),
                    const SizedBox(height: 20),
                    Text(
                      tr('other_device_title'),
                      textAlign: TextAlign.center,
                      style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    if (name != null && name.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(name, textAlign: TextAlign.center, style: text.titleMedium?.copyWith(color: scheme.primary)),
                    ],
                    const SizedBox(height: 12),
                    Text(tr('other_device_body'), textAlign: TextAlign.center, style: text.bodyLarge),
                    if (widget.status.tripElsewhere) ...[
                      const SizedBox(height: 12),
                      Text(
                        tr('other_device_trip'),
                        textAlign: TextAlign.center,
                        style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ],
                    const SizedBox(height: 28),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: _busy ? null : _useHere,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          child: Text(tr('other_device_use_here')),
                        ),
                      ),
                    ),
                    if (_failed)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Text(
                          tr('no_internet_connection_error'),
                          textAlign: TextAlign.center,
                          style: TextStyle(color: scheme.error),
                        ),
                      ),
                    const SizedBox(height: 8),
                    TextButton(onPressed: _busy ? null : _signOut, child: Text(tr('logout'))),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
