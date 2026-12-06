import 'dart:js_interop';

const key = 'albion_api_endpoint';

@JS('localStorage')
external _Storage get _storage;

extension type _Storage(JSObject _) implements JSObject {
  external JSString? getItem(JSString key);
  external void setItem(JSString key, JSString value);
}

Future<String?> readEndpoint() async {
  try {
    return _storage.getItem(key.toJS)?.toDart;
  } catch (_) {
    return null;
  }
}

Future<bool> writeEndpoint(String value) async {
  try {
    _storage.setItem(key.toJS, value.toJS);
    return true;
  } catch (_) {
    return false;
  }
}
