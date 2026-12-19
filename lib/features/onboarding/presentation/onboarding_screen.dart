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
                        const Center(
                          child: FluteLogoMark(size: 88, glowStrength: 0.65),
                        ),
                        const SizedBox(height: 18),
                        Text(
                          AppConfig.appName,
                          textAlign: TextAlign.center,
                          style: textTheme.headlineLarge?.copyWith(
                            fontWeight: FontWeight.w800,
                            letterSpacing: -1.2,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          AppConfig.appTagline,
                          textAlign: TextAlign.center,
                          style: textTheme.bodyLarge?.copyWith(
                            color: AuroraColors.mutedSlate,
                          ),
                        ),
                        const SizedBox(height: 30),
                        AuroraAccentButton(
                          label: 'Continue as Guest',
                          icon: Icons.headphones_rounded,
                          isLoading: false,
                          onPressed: isConnecting
                              ? null
                              : () => ref
                                    .read(authSessionProvider.notifier)
                                    .continueAsGuest(),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Instant access on this device — stream online songs, build unlimited playlists, and play local audio. No account needed.',
                          textAlign: TextAlign.center,
                          style: textTheme.bodySmall?.copyWith(height: 1.4),
                        ),
                        const SizedBox(height: 22),
                        AuroraGlassCard(
                          borderRadius: 20,
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              Row(
                                children: <Widget>[
                                  const Icon(
                                    Icons.account_circle_rounded,
                                    color: AuroraColors.crispLight,
                                    size: 24,
                                  ),
                                  const SizedBox(width: 10),
                                  const Expanded(
                                    child: Text(
                                      'Sign in with Google',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 16,
                                      ),
                                    ),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 9,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AuroraColors.studioIndigo
                                          .withValues(alpha: 0.28),
                                      borderRadius: BorderRadius.circular(99),
                                    ),
                                    child: const Text(
                                      'Personal Cloud',
                                      style: TextStyle(fontSize: 10),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'Private Google Drive Vault & Cloud Sync (Authorized personal Gmail only)',
                                style: textTheme.bodySmall?.copyWith(
                                  color: AuroraColors.mutedSlate,
                                  height: 1.35,
                                ),
                              ),
                              const SizedBox(height: 14),
                              AuroraGlassButton(
                                label: isConnecting
                                    ? 'Connecting…'
                                    : 'Continue with Google',
                                icon: Icons.cloud_outlined,
                                onPressed: isConnecting
                                    ? null
                                    : () => ref
                                          .read(authSessionProvider.notifier)
                                          .connectGoogleDrive(),
                              ),
                            ],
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
