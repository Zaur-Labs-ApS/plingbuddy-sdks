import 'dart:convert';
import 'package:http/http.dart' as http;

String? getUUIDFromResponse(http.Response response) {
  final Map decodedResponse = jsonDecode(utf8.decode(response.bodyBytes)) as Map;
  if (decodedResponse.containsKey("uuid")) {
    return decodedResponse["uuid"];
  }
  return null;
}