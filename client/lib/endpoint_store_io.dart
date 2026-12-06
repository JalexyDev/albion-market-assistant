import 'dart:io';

File? endpointFile() {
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
  return File('$parent/AlbionMarketAssistant/endpoint.txt');
}

Future<String?> readEndpoint() async {
  try {
    return await endpointFile()?.readAsString();
  } on FileSystemException {
    return null;
  }
}

Future<bool> writeEndpoint(String value) async {
  final file = endpointFile();
  if (file == null) return false;
  try {
    await file.parent.create(recursive: true);
    await file.writeAsString(value, flush: true);
    return true;
  } on FileSystemException {
    return false;
  }
}
