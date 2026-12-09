import 'dart:js_interop';

const _endpointKey = 'albion_api_endpoint';
const _pickerKey = 'albion_item_picker_filters';

@JS('localStorage')
external _Storage get _storage;

extension type _Storage(JSObject _) implements JSObject {
  external JSString? getItem(JSString key);
  external void setItem(JSString key, JSString value);
}

Future<String?> readEndpoint() async => _read(_endpointKey);
Future<bool> writeEndpoint(String value) => _write(_endpointKey, value);
String? readItemPickerFilters() => _read(_pickerKey);
Future<bool> writeItemPickerFilters(String value) => _write(_pickerKey, value);

String? _read(String key) {
  try {
    return _storage.getItem(key.toJS)?.toDart;
  } catch (_) {
    return null;
  }
}

Future<bool> _write(String key, String value) async {
  try {
    _storage.setItem(key.toJS, value.toJS);
    return true;
  } catch (_) {
    return false;
  }
}
