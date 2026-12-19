class MengantarAddress {
  final Map<String, dynamic> data;
  MengantarAddress(Map raw) : data = Map<String, dynamic>.from(raw);
  String _text(String key) => data[key]?.toString().trim() ?? '';
  String get id => _text('_id');
  String get province => _text('PROVINCE_NAME');
  String get city => _text('CITY_NAME');
  String get district => _text('DISTRICT_NAME');
  String get village => _text('SUBDISTRICT_NAME');
  String get zip => _text('ZIP_CODE');
  String get label => '$village, $district, $city, $province';
  bool get valid => [id, province, city, district, village, zip].every((s) => s.isNotEmpty);
}

class MengantarCourier {
  final String code;
  final Map<String, dynamic> data;
  MengantarCourier(this.code, Map raw) : data = Map<String, dynamic>.from(raw);
  static const names = {'JNE':'JNE','JT':'J&T Express','SiCepat':'SiCepat Express','Sap':'SAP Express','iDexpress':'ID Express','lion':'Lion Parcel','anteraja':'AnterAja','pos':'Pos Indonesia','spx':'SPX Express'};
  static const _suffix = {'JNE':'JNE','JT':'JT','SiCepat':'Si','Sap':'Sap','iDexpress':'Id','lion':'Lion','anteraja':'Anteraja','spx':'Spx','pos':'Pos'};
  String get name => names[code] ?? code;
  int? _price(String key) {
    final n = num.tryParse(data[key]?.toString() ?? '');
    return n != null && n.isFinite && n >= 0 ? n.round() : null;
  }
  int? get normal => _price('price');
  int? get special => _price('estimatedSpecialPrice');
  String get eta => (data['estimatedDate'] ?? data['estimate_delivery'] ?? 'Estimasi belum tersedia').toString();
  bool supports(MengantarAddress address, {required bool cod}) {
    final suffix = _suffix[code];
    final regionFlag = address.data['unsupported$suffix'];
    final rateFlag = data['unsupported'];
    if (!names.containsKey(code) || special == null || normal == null ||
        rateFlag == true || regionFlag == true || data['unsupportedPickup'] == true ||
        data['unsupportedOriginSicepat'] == true ||
        address.data['closedSi'] == true && code == 'SiCepat') {
      return false;
    }
    // Tarif saja tidak membuktikan dukungan COD/non-COD jika flag tidak tersedia.
    if (rateFlag != false && regionFlag != false) return false;
    if (!cod) return true;
    final codRegion = address.data['unsupportedCod$suffix'];
    final codRate = data['unsupported_cod'];
    return codRegion != true && codRate != true && (codRegion == false || codRate == false);
  }
}
