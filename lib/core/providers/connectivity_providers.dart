import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/connectivity_service.dart';
import '../../online_music/shared_http_client.dart';

/// Immutable UI connectivity banner state.
@immutable
class ConnectivityState {
  /// Creates a [ConnectivityState].
  const ConnectivityState({
    this.isOnline = true,
    this.bannerDismissed = false,
    this.isChecking = false,
  });

  final bool isOnline;
  final bool bannerDismissed;
  final bool isChecking;

  /// Whether the subtle offline banner should be shown.
  bool get showOfflineBanner => !isOnline && !bannerDismissed;

  ConnectivityState copyWith({
    bool? isOnline,
    bool? bannerDismissed,
    bool? isChecking,
  }) {
    return ConnectivityState(
      isOnline: isOnline ?? this.isOnline,
      bannerDismissed: bannerDismissed ?? this.bannerDismissed,
      isChecking: isChecking ?? this.isChecking,
    );
  }
}

/// Provides the active [ConnectivityService].
final Provider<ConnectivityService> connectivityServiceProvider =
    Provider<ConnectivityService>((Ref ref) {
      final DnsConnectivityService service = DnsConnectivityService();
      ref.onDispose(service.dispose);
      return service;
    });

/// Manages online/offline reachability and dismissible banner state.
class ConnectivityController extends Notifier<ConnectivityState> {
  @override
  ConnectivityState build() {
    final ConnectivityService service = ref.watch(connectivityServiceProvider);
    final StreamSubscription<bool> sub = service.onStatusChanged.listen((
      bool online,
    ) {
      if (state.isOnline != online) {
        SharedHttpClientPool.instance.reset();
      }
      state = state.copyWith(
        isOnline: online,
        bannerDismissed: online ? false : state.bannerDismissed,
      );
    });
    ref.onDispose(sub.cancel);
    return const ConnectivityState();
  }

  /// Actively probes connectivity and returns the updated online status.
  Future<bool> checkNow() async {
    final bool previous = state.isOnline;
    state = state.copyWith(isChecking: true);
    final bool online = await ref
        .read(connectivityServiceProvider)
        .checkOnline();
    if (previous != online) {
      SharedHttpClientPool.instance.reset();
    }
    state = state.copyWith(
      isOnline: online,
      isChecking: false,
      bannerDismissed: online ? false : state.bannerDismissed,
    );
    return online;
  }

  /// Marks the app offline immediately (for example after a socket failure).
  void markOffline() {
    state = state.copyWith(isOnline: false, bannerDismissed: false);
  }

  /// Dismisses the offline banner until connectivity transitions again.
  void dismissBanner() {
    state = state.copyWith(bannerDismissed: true);
  }
}

/// Provides reactive [ConnectivityState] and retry/dismiss controls.
final NotifierProvider<ConnectivityController, ConnectivityState>
connectivityControllerProvider =
    NotifierProvider<ConnectivityController, ConnectivityState>(
      ConnectivityController.new,
    );
