import 'package:flutter_test/flutter_test.dart';
import 'package:opal/main.dart' show clearRemovedEmailSync;
import 'package:opal/services/pal/device_token_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _password = 'email.appPassword';
const _token = 'pal_device_token';

/// Behaves like the iOS keychain: `delete` only matches items saved with the
/// store's current accessibility, while `write` replaces an older one.
class _FakeKeychain implements TokenSecureStore {
  _FakeKeychain({this.deleteFails = false});

  bool deleteFails;
  final Map<String, String> items = {};
  final Set<String> olderAccessibility = {};
  int calls = 0;

  @override
  Future<String?> read(String key) async {
    calls++;
    return items[key];
  }

  @override
  Future<void> write(String key, String value) async {
    calls++;
    olderAccessibility.remove(key);
    items[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    calls++;
    if (deleteFails) throw StateError('keychain locked');
    if (!olderAccessibility.contains(key)) items.remove(key);
  }
}

void main() {
  Future<SharedPreferences> connectedPrefs() async {
    SharedPreferences.setMockInitialValues({
      'email.account': '{"address":"a@example.com"}',
      'settings.email.syncCadenceMinutes': 30,
      'settings.email.importNotifications': true,
      'settings.email.autoCategorize': false,
      'settings.currency': 'VND',
    });
    return SharedPreferences.getInstance();
  }

  _FakeKeychain connectedKeychain({bool deleteFails = false}) =>
      _FakeKeychain(deleteFails: deleteFails)
        ..items[_password] = 'app-password'
        ..items[_token] = 'token';

  test('removes the email credentials and nothing else', () async {
    final prefs = await connectedPrefs();
    final keychain = connectedKeychain();

    await clearRemovedEmailSync(prefs, keychain);

    expect(keychain.items, {_token: 'token'});
    expect(prefs.getKeys().where((k) => k.contains('email.')), isEmpty);
    expect(prefs.getString('settings.currency'), 'VND');
  });

  test('removes a password saved under an older keychain accessibility', () async {
    final keychain = connectedKeychain()..olderAccessibility.add(_password);

    await clearRemovedEmailSync(await connectedPrefs(), keychain);

    expect(keychain.items, {_token: 'token'});
  });

  test('a later launch makes no keychain call', () async {
    final prefs = await connectedPrefs();
    final keychain = connectedKeychain();
    await clearRemovedEmailSync(prefs, keychain);
    keychain.calls = 0;

    await clearRemovedEmailSync(prefs, keychain);

    expect(keychain.calls, 0);
  });

  test('a failing keychain does not throw, and the next launch retries', () async {
    final prefs = await connectedPrefs();
    final keychain = connectedKeychain(deleteFails: true);

    await clearRemovedEmailSync(prefs, keychain);
    keychain.deleteFails = false;
    await clearRemovedEmailSync(prefs, keychain);

    expect(keychain.items, {_token: 'token'});
  });
}
