import 'dart:io';

File? _settingsFile(String name) {
  String? parent;
  if (Platform.isWindows) {
    parent = Platform.environment['LOCALAPPDATA'];
  } else if (Platform.isAndroid) {
    parent = Directory.systemTemp.parent.path;
  } else if (Platform.isIOS) {
    final container = Directory.systemTemp.parent.path;
    parent = '$container/Library/Application Support';
  }
  if (parent == null || parent.isEmpty) return null;
  return File('$parent/AlbionMarketAssistant/$name.txt');
}

Future<String?> readEndpoint() => _read('endpoint');
Future<bool> writeEndpoint(String value) => _write('endpoint', value);
String? readItemPickerFilters() {
  try {
    return _settingsFile('item-picker-filters')?.readAsStringSync();
  } on FileSystemException {
    return null;
  }
}

Future<bool> writeItemPickerFilters(String value) =>
    _write('item-picker-filters', value);

Future<String?> _read(String name) async {
  try {
    return await _settingsFile(name)?.readAsString();
  } on FileSystemException {
    return null;
  }
}

Future<bool> _write(String name, String value) async {
  final file = _settingsFile(name);
  if (file == null) return false;
  try {
    await file.parent.create(recursive: true);
    await file.writeAsString(value, flush: true);
    return true;
  } on FileSystemException {
    return false;
  }
}
