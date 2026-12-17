import 'dart:async';

import 'package:flutter/material.dart';

import '../account/account_service.dart';
import '../api/signaling_api.dart';
import '../l10n/app_strings.dart';
import '../protocol/session_access.dart';

String roleLabel(SessionRole role) => L10n.t(switch (role) {
      SessionRole.control => 'access.manual',
      SessionRole.file => 'access.files',
      _ => 'access.viewer',
    });

String shortDate(DateTime date) => date.toLocal().toString().substring(0, 16);

String accessErrorCode(Object error) => switch (error) {
    SignalingApiException(statusCode: 503) ||
    AccountException(statusCode: 503) => 'SERVICE_UNAVAILABLE',
    SignalingApiException e => e.code,
    AccountException e => e.code,
    _ => '',
  };

bool isPresenceError(Object error) => const {
  'HOST_OFFLINE',
  'SERVICE_UNAVAILABLE',
  'PRESENCE_UNAVAILABLE',
}.contains(accessErrorCode(error));

String accessError(Object error) {
  return L10n.t(switch (accessErrorCode(error)) {
    'SERVICE_UNAVAILABLE' || 'PRESENCE_UNAVAILABLE' => 'connect.unavailable',
    'DEVICE_NOT_FOUND' => 'connect.errDeviceNotFound',
    'HOST_OFFLINE' => 'connect.errHostOffline',
    'INVALID_CODE' => 'connect.errInvalidCode',
    'REQUEST_EXPIRED' => 'access.expired',
    'REQUEST_DENIED' => 'access.denied',
    'REQUEST_BUSY' => 'access.busy',
    'ACCESS_UNSUPPORTED' => 'access.unsupported',
    'REQUESTS_DISABLED' || 'ACCESS_CODE_DISABLED' => 'access.policy',
    'TRUST_INVALID' => 'access.invalidTrust',
    'TLS_REQUIRED' => 'access.secure',
    'SECURE_STORAGE' => 'access.storage',
    'FORBIDDEN' || 'UNAUTHORIZED' => 'access.credential',
    'TOO_MANY_ATTEMPTS' || 'RATE_LIMITED' => 'connect.errTooManyAttempts',
    _ => error is TimeoutException
        ? 'connect.verifyTimeout'
        : 'account.actionFailed',
  });
}

class ReviewHeading extends StatelessWidget {
  final String title;
  final int seconds;
  const ReviewHeading({super.key, required this.title, required this.seconds});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(children: [
      Expanded(
          child: Text(title,
              style: theme.textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w600))),
      const SizedBox(width: 8),
      Text('${seconds}s',
          style: theme.textTheme.labelLarge?.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
              color: theme.colorScheme.primary)),
    ]);
  }
}

class TrustDuration extends StatelessWidget {
  final int days, maximum;
  final ValueChanged<int?>? onChanged;
  const TrustDuration(
      {super.key,
      required this.days,
      this.maximum = 30,
      required this.onChanged});
  @override
  Widget build(BuildContext context) => DropdownButtonFormField<int>(
        initialValue: days,
        isExpanded: true,
        decoration: const InputDecoration(prefixIcon: Icon(Icons.schedule)),
        items: [
          for (final n in const [0, 1, 7, 30])
            if (n <= maximum)
              DropdownMenuItem(
                  value: n,
                  child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(n == 0
                          ? L10n.t('access.once')
                          : L10n.t('access.days', {'n': n})))),
        ],
        onChanged: onChanged,
      );
}
