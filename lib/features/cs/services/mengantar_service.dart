import 'package:dio/dio.dart';
import '../../../core/network/api_client.dart';
import '../models/mengantar_shipping.dart';

class MengantarService {
  const MengantarService();
  Future<dynamic> _get(String path, String token, Map<String, dynamic> query, CancelToken cancel) async {
    final response = await ApiClient.dio.get<dynamic>(path,
      queryParameters: query, cancelToken: cancel,
      options: Options(headers: {'Authorization': 'Bearer $token'}));
    final body = response.data;
    if (body is! Map || body['success'] != true) {
      throw const FormatException('Respons Mengantar tidak valid.');
    }
    return body['data'];
  }
  Future<List<MengantarAddress>> search(String keyword, String token, CancelToken cancel) async {
    final data = await _get('/mengantar/cari-alamat', token, {'keyword':keyword}, cancel);
    if (data is! List) throw const FormatException('Daftar wilayah tidak valid.');
    return data.whereType<Map>().map(MengantarAddress.new).where((a) => a.valid).toList();
  }
  Future<List<MengantarCourier>> rates(String id, double weight, String token, CancelToken cancel) async {
    final data = await _get('/mengantar/ekspedisi', token, {'destination_id':id,'weight':weight}, cancel);
    if (data is! Map) throw const FormatException('Daftar ekspedisi tidak valid.');
    final result = <MengantarCourier>[];
    for (final entry in data.entries) {
      final key = entry.key.toString();
      final code = key == 'SAP' ? 'Sap' : key;
      final raw = entry.value;
      if (MengantarCourier.names.containsKey(code) && raw is Map) result.add(MengantarCourier(code, raw));
    }
    result.sort((a,b) => (a.special ?? 0).compareTo(b.special ?? 0));
    return result;
  }
}
