import 'package:airsub/src/network/lan_link.dart';
import 'package:flutter_test/flutter_test.dart';

class _NoGroups extends Fake implements GroupLinks {
  @override
  List<LanGroup> get list => const [];
  @override
  bool get connected => false;
}

/// Existing private-chat fixtures have no other conversations in the sidebar.
abstract class PrivateLink extends Fake implements LanLink {
  @override
  final GroupLinks groups = _NoGroups();
  @override
  List<PairedDevice> get pairedDevices => const [];
}
