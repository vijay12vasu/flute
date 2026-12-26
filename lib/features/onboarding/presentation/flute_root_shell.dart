import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/database/app_database.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/flute_logo_mark.dart';
import 'auth_session_provider.dart';
import 'connected_main_shell.dart';
import 'onboarding_screen.dart';

/// Root router switching cleanly between startup mark, [OnboardingScreen], and
/// [ConnectedMainShell] based on [authSessionProvider].
class FluteRootShell extends ConsumerWidget {
  /// Creates an [FluteRootShell].
  const FluteRootShell({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AsyncValue<CloudAccount?> session = ref.watch(authSessionProvider);
    final CloudAccount? account = session.value;

    final Widget child;
    if (account != null) {
      child = KeyedSubtree(
        key: ValueKey<String>('shell_${account.id}_${account.cloudType.name}'),
        child: ConnectedMainShell(account: account),
      );
    } else if (session.isLoading && !session.hasError) {
      child = const Scaffold(
        key: ValueKey<String>('root_splash'),
        backgroundColor: AuroraColors.studioCanvas,
        resizeToAvoidBottomInset: false,
        body: Center(child: FluteLogoMark(size: 84)),
      );
    } else {
      child = const KeyedSubtree(
        key: ValueKey<String>('onboarding'),
        child: OnboardingScreen(),
      );
    }

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 220),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeOutCubic,
      child: child,
    );
  }
}
