import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/database/app_database.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/flute_logo_mark.dart';
import '../../../core/widgets/aurora_glass.dart';
import 'auth_session_provider.dart';
import 'connected_main_shell.dart';
import 'onboarding_screen.dart';

/// Root router switching between splash, [OnboardingScreen], and
/// [ConnectedMainShell] based on [authSessionProvider].
class FluteRootShell extends ConsumerWidget {
  /// Creates an [FluteRootShell].
  const FluteRootShell({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AsyncValue<CloudAccount?> session = ref.watch(authSessionProvider);
    final CloudAccount? account = session.value;

    if (account != null) {
      return ConnectedMainShell(account: account);
    }

    if (session.isLoading && !session.hasError) {
      return const Scaffold(
        resizeToAvoidBottomInset: false,
        body: AuroraScaffoldBackground(
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                FluteLogoMark(size: 84),
                SizedBox(height: 18),
                SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: AuroraColors.electricMintCyan,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return const OnboardingScreen();
  }
}
