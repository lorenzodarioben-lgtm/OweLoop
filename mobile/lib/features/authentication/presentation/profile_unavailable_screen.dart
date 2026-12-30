import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/authentication_providers.dart';
import '../state/authentication_state.dart';
import 'auth_screen_layout.dart';

/// Shown when the signed-in account's profile could not be loaded. It is
/// not profile setup: nothing here writes the profile.
class ProfileUnavailableScreen extends ConsumerWidget {
  const ProfileUnavailableScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(authenticationControllerProvider);
    final state = controller.state;

    // A tap can arrive after the session changed and before the next frame.
    // The state object is the session's identity here, because
    // authenticatedSession is null until a profile has loaded.
    VoidCallback bound(Future<void> Function() action) => () {
      if (state.status == AuthenticationStatus.profileUnavailable &&
          identical(ref.read(authenticationControllerProvider).state, state)) {
        unawaited(action());
      }
    };

    return AuthScreenLayout(
      title: 'We could not load your profile',
      subtitle:
          'You are still signed in. Check your connection, then try again.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (state.errorMessage case final message?) ...[
            AuthenticationMessage(message: message),
            const SizedBox(height: 24),
          ],
          AuthenticationSubmitButton(
            label: 'Try again',
            isLoading: state.isSubmitting,
            onPressed: bound(controller.retryProfileLoad),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              onPressed: state.isSubmitting ? null : bound(controller.signOut),
              child: const Text('Sign out'),
            ),
          ),
        ],
      ),
    );
  }
}
