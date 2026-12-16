/// Device and trust secrets must stay on the selected secure origin.
bool secureSignaling(String url) {
  final uri = Uri.tryParse(url);
  return uri != null &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.hasQuery &&
      !uri.hasFragment &&
      (uri.scheme == 'wss' ||
          uri.scheme == 'ws' &&
              const ['127.0.0.1', '::1', 'localhost'].contains(uri.host));
}

bool sessionCredential(String value) =>
    RegExp(r'^QD[ILT]1-').hasMatch(value.trim());
