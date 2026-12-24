import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../cloud_providers/cloud_storage_provider.dart';
import '../../../core/config/app_config.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/flute_logo_mark.dart';
import '../../../core/widgets/aurora_glass.dart';
import 'auth_session_provider.dart';

/// Guest and personal Google Drive access selection.
class OnboardingScreen extends ConsumerWidget {
  const OnboardingScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AsyncValue<Object?> sessionState = ref.watch(authSessionProvider);
    final bool isConnecting = sessionState.isLoading;
    final String? errorMessage = _extractErrorMessage(sessionState);
    final TextTheme textTheme = Theme.of(context).textTheme;

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: AuroraScaffoldBackground(
        child: SafeArea(
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) =>
                SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 24, 24, 28),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: (constraints.maxHeight - 52).clamp(0, 2000),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        const Center(child: FluteLogoMark(size: 84)),
                        const SizedBox(height: 18),
                        Text(
                          AppConfig.appName,
                          textAlign: TextAlign.center,
                          style: textTheme.headlineLarge?.copyWith(
                            fontSize: 30,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.8,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          AppConfig.appTagline,
                          textAlign: TextAlign.center,
                          style: textTheme.bodyLarge?.copyWith(
                            color: AuroraColors.coolGrey,
                          ),
                        ),
                        const SizedBox(height: 32),
                        AuroraAccentButton(
                          label: isConnecting
                              ? 'Connecting…'
                              : 'Continue with Google',
                          icon: Icons.cloud_outlined,
                          isLoading: isConnecting,
                          onPressed: isConnecting
                              ? null
                              : () => ref
                                    .read(authSessionProvider.notifier)
                                    .connectGoogleDrive(),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Private Google Drive Vault — sync favorites, playlists, and saved tracks across devices.',
                          textAlign: TextAlign.center,
                          style: textTheme.bodySmall?.copyWith(
                            color: AuroraColors.coolGrey,
                            height: 1.35,
                          ),
                        ),
                        const SizedBox(height: 18),
                        AuroraGlassButton(
                          label: 'Continue as Guest',
                          icon: Icons.headphones_rounded,
                          onPressed: isConnecting
                              ? null
                              : () => ref
                                    .read(authSessionProvider.notifier)
                                    .continueAsGuest(),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Stream online songs, save playlists on this device, and play local audio without an account.',
                          textAlign: TextAlign.center,
                          style: textTheme.bodySmall?.copyWith(
                            color: AuroraColors.tertiaryGrey,
                            height: 1.35,
                          ),
                        ),
                        if (errorMessage != null) ...<Widget>[
                          const SizedBox(height: 14),
                          AuroraGlassCard(
                            borderRadius: 16,
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              children: <Widget>[
                                Text(
                                  errorMessage,
                                  textAlign: TextAlign.center,
                                  style: textTheme.bodySmall,
                                ),
                                const SizedBox(height: 8),
                                TextButton(
                                  onPressed: isConnecting
                                      ? null
                                      : () => ref
                                            .read(authSessionProvider.notifier)
                                            .continueAsGuest(),
                                  child: const Text(
                                    'Continue as Guest instead',
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
          ),
        ),
      ),
    );
  }

  String? _extractErrorMessage(AsyncValue<Object?> state) {
    if (!state.hasError) return null;
    final Object? error = state.error;
    if (error is CloudStorageException) return error.message;
    return error?.toString();
  }
}
