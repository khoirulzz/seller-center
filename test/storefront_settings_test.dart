import 'package:flutter_test/flutter_test.dart';
import 'package:nalaro_seller_center/domain/models/seller_models.dart';

void main() {
  const savedBanner = {
    'image': '/api/media/store/banners/one.webp',
    'title': 'Koleksi terbaru',
    'label': 'Baru',
    'category': 'Batik',
  };

  test('legacy settings do not overwrite unavailable new fields', () {
    final settings = StoreSettings.fromJson({
      'hero_image_url': 'https://store.nalaro.digital/api/media/store/hero.jpg',
      'logo_url': 'https://example.org/logo.jpg',
    }).copyWith(storeName: 'Toko lama');
    final json = settings.toJson();
    expect(json.containsKey('theme_key'), isFalse);
    expect(json.containsKey('theme_options'), isFalse);
    expect(json.containsKey('banners'), isFalse);
    expect(json['hero_image_url'],
        'https://store.nalaro.digital/api/media/store/hero.jpg');
    expect(json['logo_url'], 'https://example.org/logo.jpg');
  });

  test('six theme wire values and photo presets match the web contract', () {
    expect(StoreTheme.values.map((theme) => theme.name).toList(),
        ['atelier', 'rona', 'petik', 'pesta', 'sumbu', 'ruang']);
    expect(StoreTheme.values.map((theme) => theme.label).toList(),
        ['Kawung', 'Rona', 'Petik', 'Pesta', 'Sumbu', 'Ruang']);
    for (final theme in StoreTheme.values) {
      final json = StoreSettings.fromJson({}).copyWith(
        theme: theme,
        themeOptions: theme.preset,
        accent: theme.accent,
      ).toJson();
      expect(json['theme_key'], theme.name);
      expect(json['theme_options'], {
        'photo': theme.photo.name,
        'compact': theme.compact,
        'pattern': theme.pattern,
      });
      expect(StoreSettings.fromJson(json).theme, theme);
    }
  });

  test('partial saved theme settings preserve false and omissions', () {
    final settings = StoreSettings.fromJson({
      'theme_key': 'rona',
      'theme_options': {'pattern': false},
      'banners': [savedBanner],
    }).copyWith(contactPhone: '0812345678');
    expect(settings.toJson()['theme_options'], {'pattern': false});
    expect(settings.toJson()['banners'], [savedBanner]);
    expect(settings.themeOptions?.photo, isNull);
  });

  test('banner order, replacement, and explicit empty list round trip', () {
    const second = StoreBanner(
        title: 'Produk pilihan', image: '/api/media/store/next.jpg');
    final settings = StoreSettings.fromJson({
      'hero_image_url': '/api/media/store/hero.jpg',
      'banners': [savedBanner, second.toJson()],
    });
    final updated = settings.copyWith(banners: [
      second,
      settings.banners!.first.copyWith(image: '/api/media/store/updated.webp'),
    ]);
    final json = updated.toJson();
    expect((json['banners'] as List).first['title'], 'Produk pilihan');
    expect((json['banners'] as List).last['image'],
        '/api/media/store/updated.webp');
    expect(StoreSettings.fromJson(json).banners!.last.label, 'Baru');
    expect(json['hero_image_url'], '/api/media/store/hero.jpg');
    expect(updated.copyWith(banners: []).toJson()['banners'], isEmpty);
  });
}
