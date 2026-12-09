import "dart:convert";
import "package:crypto/crypto.dart";
import "package:dio/dio.dart";

/// Generate HMAC-SHA256 signature
/// [key] The key string to use for the HMAC-SHA256 hash
/// [message] The message string to hash
/// Returns The HMAC-SHA256 signature as a hex string
String hmacSha256(String key, String message) {
  final hmac = Hmac(sha256, utf8.encode(key));
  final digest = hmac.convert(utf8.encode(message));
  return digest.toString();
}

/// Get Bilibili web ticket
/// [csrf] CSRF token, can be empty or null
/// Returns Promise of the ticket response in JSON format
Future<String> getBiliTicket(String? csrf) async {
  final ts = (DateTime.now().millisecondsSinceEpoch / 1000).floor();
  final hexSign = hmacSha256("XgwSnGZ1p", "ts$ts");
  const url =
      "https://api.bilibili.com/bapis/bilibili.api.ticket.v1.Ticket/GenWebTicket";

  final params = {
    "key_id": "ec02",
    "hexsign": hexSign,
    "context[ts]": ts.toString(),
    "csrf": csrf ?? "",
  };

  final dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 10),
  ));
  final response = await dio.post(
    url,
    queryParameters: params,
    options: Options(
      headers: {
        "User-Agent":
            "Mozilla/5.0 (X11; Linux x86_64; rv:109.0) Gecko/20100101 Firefox/115.0",
      },
    ),
  );

  final body =
      response.data is String ? jsonDecode(response.data) : response.data;
  final data = body is Map && body["code"] == 0 ? body["data"] : null;
  final ticket = data is Map ? data["ticket"] : null;
  if (ticket is String && ticket.isNotEmpty) return ticket;
  throw const FormatException("Bilibili ticket missing from response");
}
