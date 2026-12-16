/// A requested role is not a grant. Discard old acknowledgements on switches.
enum SessionRole { control, view, file, preview }

class SessionAccess {
  SessionAccess(this.requested, {this.locked = false});
  final bool locked;
  SessionRole requested;
  SessionRole? granted;
  bool denied = false;
  bool? negotiated;
  bool get input => granted == SessionRole.control;
  bool get files => input || granted == SessionRole.file;
  String get capabilities => 'qd-session-role qd-role-${requested.name}';

  void hostCapabilities(String caps) {
    negotiated = caps.split(' ').contains('qd-session-role');
    if (negotiated == false) {
      // A legacy peer cannot enforce a restricted invitation.
      denied = locked;
      granted = locked ? null : requested;
    }
  }

  bool request(SessionRole role) {
    if (locked || requested == SessionRole.file || negotiated == null || role == requested) return false;
    requested = role;
    granted = negotiated! ? null : requested;
    denied = false;
    return true;
  }

  void acknowledge(String role) {
    if (negotiated == false) return;
    if (role == 'denied') {
      denied = true;
      granted = null;
    } else if (requested.name == role) {
      granted = requested;
      denied = false;
    }
  }
}

/// Android hosts have no file service. Keep the negotiated role per peer.
class HostRole {
  HostRole({this.ceiling});
  final SessionRole? ceiling;
  bool _configured = false;
  bool _negotiated = false;
  bool input = false;

  String? configure(String caps) {
    if (_configured) return null;
    _configured = true;
    final tokens = caps.split(' ');
    _negotiated = tokens.contains('qd-session-role');
    if (!_negotiated) {
      input = ceiling == null;
      return input ? null : 'denied';
    }
    final roles = tokens.where((token) => token.startsWith('qd-role-'));
    return change(roles.length == 1 ? roles.single.substring(8) : '');
  }

  String change(String role) {
    input = _negotiated && role == 'control' &&
        (ceiling == null || ceiling == SessionRole.control);
    return _negotiated && (input || role == 'view' || role == 'preview')
        ? role
        : 'denied';
  }
}
