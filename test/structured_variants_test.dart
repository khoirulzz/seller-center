import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nalaro_seller_center/data/services/seller_api_service.dart';
import 'package:nalaro_seller_center/data/repositories/seller_repository.dart';
import 'package:nalaro_seller_center/domain/models/seller_models.dart';
import 'package:nalaro_seller_center/domain/models/variant_matrix.dart';

class PageRepository extends SellerRepository {
  PageRepository(this.product);
  final Product product;
  final calls = <String>[];
  @override
  Future<ProductPage> fetchProductPage(String storeId, {int page=1,String query='',String category='',String status='all',String stock='all'}) async {
    calls.add('$query:$page');
    if (query.isNotEmpty) return const ProductPage(products:[]);
    if (page == 1) return ProductPage(products:[Product.fromJson({'id':'other','slug':'other','name':'Other'})],hasMore:true);
    return ProductPage(products:[product]);
  }
}

void main() {
  const red = VariantOption(id: 'red', label: 'Merah');
  const blue = VariantOption(id: 'blue', label: 'Biru');
  const color = VariantGroup(id: 'color', name: 'Warna', options: [red, blue]);
  const small = VariantOption(id: 'small', label: 'S');
  const large = VariantOption(id: 'large', label: 'L');
  const size = VariantGroup(id: 'size', name: 'Ukuran', options: [small, large]);
  final raw = <String,dynamic>{
    'id': 'p', 'slug': 'dress', 'name': 'Dress', 'category': 'Fashion',
    'price_idr': 100000, 'variant_groups': [color.toJson()],
    'variants': [{'id':'sku-id','sku':'MERAH','option_label':'Merah','option_ids':['red'],
      'stock_qty':10,'reserved_qty':3,'image_url':'/api/media/shop/variant.jpg'}],
  };

  test('structured product preserves group and option IDs and omits unchanged stock', () {
    final p = Product.fromJson(raw);
    final json = p.toPayloadJson();
    expect(json['variant_groups'], [color.toJson()]);
    final sku = (json['variants'] as List).single as Map;
    expect(sku['option_ids'], ['red']);
    expect(sku['id'], 'sku-id');
    expect(sku.containsKey('stock_qty'), false);
    expect(sku.containsKey('expected_stock'), false);
    final changed = p.variants.single.copyWith(stockQty: 12);
    final payload = changed.toPayloadJson();
    expect(payload['stock_qty'], 12);
    expect(payload['expected_stock'], 10);
    expect(payload['option_ids'], ['red']);
    expect(ProductVariant.fromJson({...changed.toJson(), 'reserved_qty':3}).expectedStock, 10);
  });

  test('legacy and zero-group products preserve distinct payload semantics', () {
    final legacy = Product.fromJson({...raw, 'variant_groups':null, 'variants':[
      {'id':'old','sku':'UTAMA','option_label':'Standar','stock_qty':5}]});
    expect(legacy.toPayloadJson().containsKey('variant_groups'), false);
    final row = legacy.variants.single.copyWith(stockQty: 8).toPayloadJson();
    expect(row['expected_stock'], 5);
    expect(row.containsKey('option_ids'), false);
    final converted = convertLegacyVariants(legacy.variants);
    final structured = legacy.copyWith(variantGroups: converted.groups, variants: converted.rows);
    expect(structured.toPayloadJson()['variant_groups'], <Object>[]);
    expect((structured.toPayloadJson()['variants'] as List).single['option_ids'], <String>[]);
  });

  test('one named legacy variant keeps its option, long duplicates stay unique', () {
    final one = convertLegacyVariants([const ProductVariant(id:'a', sku:'MERAH-M', optionLabel:'Merah / M', stockQty:5)]);
    expect(one.groups.single.options.single.label, 'Merah / M');
    expect(one.rows.single.id, 'a');
    expect(one.rows.single.stockQty, 5);
    final common = List.filled(165, 'X').join();
    final variants = [for (var i=0;i<3;i++) ProductVariant(id:'id-$i',sku:'sku-$i',optionLabel:'$common$i',stockQty:i)];
    final converted = convertLegacyVariants(variants);
    final labels = converted.groups.single.options.map((o) => o.label).toList();
    expect(labels.toSet().length,3);
    expect(labels.every((l) => l.length <=160),true);
    expect(converted.rows.map((v) => v.id),variants.map((v) => v.id));
    expect(variantCombinations(converted.groups).length,3);
  });

  test('structural revision excludes inventory but detects stale variant changes', () {
    final original = Product.fromJson(raw);
    final stock = original.copyWith(variants:[original.variants.single.copyWith(stockQty: 8)]);
    final renamed = original.copyWith(variants:[original.variants.single.copyWith(sku:'NEW')]);
    expect(variantStructureRevision(stock),variantStructureRevision(original));
    expect(variantStructureRevision(renamed),isNot(variantStructureRevision(original)));
  });

  test('adding group preserves stock once and excluded choices remain absent', () {
    final p = Product.fromJson(raw);
    final rows = reconcileVariantGroups([color], p.variants, [color,size]);
    expect(rows.length, 2);
    expect(rows.where((v) => v.id == 'sku-id').length, 1);
    expect(rows.fold<int>(0, (sum, v) => sum + v.stockQty), 10);
    expect(rows.every((v) => v.optionIds!.contains('red')), true);
    final restored = reconcileVariantGroups([color,size], rows,[color,size],regenerate:true);
    expect(restored.length, 4);
    expect(restored.fold<int>(0, (sum, v) => sum + v.stockQty), 10);
  });

  test('enforces 500 combinations, four groups, unique labels', () {
    final many = VariantGroup(id: 'many', name:'Many', options: List.generate(251,(i)=>VariantOption(id:'m$i',label:'$i')));
    expect(() => variantCombinations([many,size]), throwsFormatException);
    expect(() => variantCombinations([color,size,color,size,color]), throwsFormatException);
    expect(() => variantCombinations([const VariantGroup(id:'x',name:'X',options:[
      VariantOption(id:'a',label:'Same'), VariantOption(id:'b',label:'same')])]), throwsFormatException);
    final id = newVariantId();
    expect(id, matches(RegExp(r'^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$')));
  });

  test('resumed inventory draft rebases untouched rows but keeps intentional stock revision', () {
    final old = Product.fromJson(raw).variants.single;
    final live = old.copyWith(stockQty:8,reservedQty:5,expectedStock:8);
    final untouched = rebaseDraftVariantInventory([old],[live]).single;
    expect(untouched.stockQty,8);
    expect(untouched.reservedQty,5);
    expect(untouched.toPayloadJson().containsKey('stock_qty'),false);
    final edited = rebaseDraftVariantInventory([old.copyWith(stockQty:12)],[live]).single;
    expect(edited.stockQty,12);
    expect(edited.reservedQty,5);
    expect(edited.toPayloadJson()['expected_stock'],10);
  });

  test('detail lookup uses hint and exact ID across paginated fallback', () async {
    final p = Product.fromJson(raw);
    final repository = PageRepository(p);
    final result = await repository.fetchProductById('shop','p',query:'old-sku');
    expect(result!.id,'p');
    expect(repository.calls,['old-sku:1',':1',':2']);
  });

  test('retired product rows never return in an editor payload', () {
    final p = Product.fromJson({...raw, 'variants':[
      ...(raw['variants'] as List<dynamic>),
      {'id':'old','sku':'RETIRED','retired_at':'2026-12-20','stock_qty':9},
    ]});
    expect(p.variants.length,1);
    expect(p.variants.single.id,'sku-id');
  });

  test('inventory history uses server search and paging', () async {
    final api = SellerApiService(httpClient:MockClient((request) async {
      expect(request.url.path,'/api/merchant/stores/shop/inventory');
      expect(request.url.queryParameters,{'page':'2','q':'merah'});
      return http.Response('{"hasMore":true,"movements":[{"id":"m1","quantity_delta":3}]}',200);
    }));
    final result = await api.fetchInventoryPage(bearerToken:'token',storeId:'shop',page:2,query:'merah');
    expect(result.hasMore,true);
    expect(result.movements.single.quantityDelta,3);
  });

  test('API sends filtered page and stock-safe structured PUT', () async {
    final requests = <http.Request>[];
    final api = SellerApiService(baseUrl:'https://nalaro.store', httpClient:MockClient((request) async {
      requests.add(request);
      if (request.method == 'GET') return http.Response(jsonEncode({
        'products':[raw],'hasMore':true,'low_stock_threshold':9,
        'categories':[{'category':'Fashion','category_icon':'kaos'}],
      }), 200);
      return http.Response('{"id":"p"}',200);
    }));
    final result = await api.fetchProductPage(bearerToken:'token',storeId:'shop',page:2,query:'merah',category:'Fashion',stock:'low');
    expect(result.hasMore,true);
    expect(result.lowStockThreshold,9);
    expect(result.categories,['Fashion']);
    expect(requests.first.url.queryParameters, {'page':'2','q':'merah','category':'Fashion','status':'all','stock':'low'});
    final product = result.products.single;
    await api.saveProduct(bearerToken:'token',storeId:'shop',product: product.copyWith(variants:[product.variants.single.copyWith(stockQty:12)]),isUpdate:true);
    final sent = jsonDecode(requests.last.body) as Map;
    expect(requests.last.url.path,'/api/merchant/stores/shop/products/p');
    expect(sent['variant_groups'],[color.toJson()]);
    expect((sent['variants'] as List).single['expected_stock'],10);
  });
}
