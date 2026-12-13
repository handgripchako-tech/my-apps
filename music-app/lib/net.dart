import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// モバイル通信のときは通信しない（初期値ON）。Wi-Fi/有線のときだけ通信する。
class Net {
  static const _key = 'nomobile';
  static const blockedMsg = 'モバイル通信中は通信しない設定です';
  static bool block = true;

  /// 「今すぐ保存」の実行中は回線を問わない
  static bool Function() forced = () => false;

  static Future<void> init() async {
    try {
      block = (await SharedPreferences.getInstance()).getBool(_key) ?? true;
    } catch (_) {}
  }

  static Future<void> setBlock(bool v) async {
    block = v;
    try {
      await (await SharedPreferences.getInstance()).setBool(_key, v);
    } catch (_) {}
  }

  static Future<bool> allowed() async {
    if (!block || forced()) return true;
    try {
      final r = await Connectivity().checkConnectivity();
      return r.contains(ConnectivityResult.wifi) ||
          r.contains(ConnectivityResult.ethernet);
    } catch (_) {
      return false;
    }
  }
}

/// 送る前に回線を確かめる http クライアント。サーバー通信は全部これを通す。
class GateClient extends http.BaseClient {
  final http.Client _in = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (!await Net.allowed()) {
      // 本体を流し込み中のリクエストは、読み捨てて呼び出し側を止めない
      request.finalize().listen((_) {}, onError: (_) {});
      throw http.ClientException(Net.blockedMsg, request.url);
    }
    return _in.send(request);
  }

  @override
  void close() => _in.close();
}
