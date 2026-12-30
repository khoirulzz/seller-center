import 'dart:math';

import 'seller_models.dart';

const maxVariantGroups = 4;
const maxVariantSkus = 500;

String newVariantId() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 15) | 64;
  bytes[8] = (bytes[8] & 63) | 128;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

String variantCombinationKey(List<String> ids) => (ids.toList()..sort()).join(',');
String variantCombinationLabel(List<VariantGroup> groups, List<String> ids) =>
    groups.isEmpty ? 'Standar' : groups.map((g) => g.options.firstWhere((o) => ids.contains(o.id)).label).join(' / ');

List<List<String>> variantCombinations(List<VariantGroup> groups) {
  if (groups.length > maxVariantGroups) throw const FormatException('Maksimal 4 kelompok varian.');
  final groupIds = <String>{}, names = <String>{}, optionIds = <String>{};
  var rows = <List<String>>[[]];
  for (final group in groups) {
    if (!groupIds.add(group.id) || group.name.trim().isEmpty ||
        !names.add(group.name.trim().toLowerCase()) || group.options.isEmpty) {
      throw const FormatException('Nama kelompok harus unik dan memiliki pilihan.');
    }
    final labels = <String>{};
    for (final option in group.options) {
      if (!optionIds.add(option.id) || option.label.trim().isEmpty ||
          !labels.add(option.label.trim().toLowerCase())) {
        throw const FormatException('Pilihan pada kelompok harus unik dan tidak kosong.');
      }
    }
    if (rows.length * group.options.length > maxVariantSkus) {
      throw const FormatException('Maksimal 500 kombinasi SKU.');
    }
    rows = [for (final row in rows) for (final option in group.options) [...row, option.id]];
  }
  return rows;
}

/// Matches the web reconciliation contract: stable IDs first; when dimensions
/// change only one compatible row may inherit each previous SKU and stock.
List<ProductVariant> reconcileVariantGroups(List<VariantGroup> previous,
    List<ProductVariant> oldRows, List<VariantGroup> next, {bool regenerate = false}) {
  final combinations = variantCombinations(next);
  final previousById = {for (final group in previous) group.id: group};
  final previousOptions = previous.expand((g) => g.options).map((o) => o.id).toSet();
  final used = <ProductVariant>{};
  final rows = <ProductVariant>[];
  for (final ids in combinations) {
    final exact = oldRows.where((r) => !used.contains(r) &&
        variantCombinationKey(r.optionIds ?? []) == variantCombinationKey(ids)).firstOrNull;
    final candidates = oldRows.where((row) => next.every((group) {
      final oldGroup = previousById[group.id];
      final oldOption = oldGroup?.options.where((o) => (row.optionIds ?? []).contains(o.id)).firstOrNull;
      return oldOption == null || ids.contains(oldOption.id);
    })).toList();
    final match = exact ?? candidates.where((r) => !used.contains(r)).firstOrNull;
    final label = variantCombinationLabel(next, ids);
    if (match != null) {
      used.add(match);
      rows.add(match.copyWith(optionIds: ids, optionLabel: label));
    } else {
      final projectsToExisting = next.every((group) => !previousById.containsKey(group.id) ||
          group.options.any((o) => ids.contains(o.id) && previousOptions.contains(o.id)));
      if (!regenerate && previous.isNotEmpty && projectsToExisting && candidates.isEmpty) continue;
      rows.add(ProductVariant(sku: 'SKU-${newVariantId().substring(0, 12)}',
          optionLabel: label, stockQty: 0, optionIds: ids));
    }
  }
  return rows;
}

/// Existing legacy rows retain their SKU IDs and inventory during conversion.
({List<VariantGroup> groups, List<ProductVariant> rows}) convertLegacyVariants(List<ProductVariant> variants) {
  if (variants.length <= 1) {
    return (groups: [], rows: variants.map((v) => v.copyWith(optionIds: const [])).toList());
  }
  final seen = <String>{};
  final options = <VariantOption>[];
  for (final variant in variants) {
    var label = variant.optionLabel;
    if (!seen.add(label.toLowerCase())) {
      label = '${label.length > 75 ? label.substring(0, 75) : label} · ${variant.sku}';
      while (!seen.add(label.toLowerCase())) {
        label = '${label.substring(0, min(label.length, 145))} ${newVariantId().substring(0, 4)}';
      }
    }
    if (label.length > 160) label = label.substring(0, 160);
    options.add(VariantOption(id: newVariantId(), label: label, imageUrl: variant.imageUrl));
  }
  return (groups: [VariantGroup(id: newVariantId(), name: 'Pilihan produk', options: options)],
      rows: [for (var i = 0; i < variants.length; i++) variants[i].copyWith(optionIds: [options[i].id], optionLabel: options[i].label)]);
}
