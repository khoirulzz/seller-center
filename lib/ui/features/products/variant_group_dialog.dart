import 'package:flutter/material.dart';
import '../../../domain/models/seller_models.dart';
import '../../../domain/models/variant_matrix.dart';

class VariantGroupDialog extends StatefulWidget {
  const VariantGroupDialog({super.key, required this.groups, required this.upload});
  final List<VariantGroup> groups;
  final Future<String?> Function() upload;
  @override
  State<VariantGroupDialog> createState() => _VariantGroupDialogState();
}

class _VariantGroupDialogState extends State<VariantGroupDialog> {
  late List<VariantGroup> groups = [...widget.groups];
  String? error;
  bool uploading = false;
  void replaceGroup(int i, VariantGroup group) => setState(() { groups[i] = group; error = null; });
  void replaceOption(int i, int j, VariantOption option) {
    final group = groups[i];
    final options = [...group.options]..[j] = option;
    replaceGroup(i, VariantGroup(id: group.id, name: group.name, options: options));
  }
  void apply() {
    try {
      final cleaned = groups.map((g) => VariantGroup(id: g.id, name: g.name.trim(),
          options: g.options.map((o) => VariantOption(id: o.id, label: o.label.trim(), imageUrl: o.imageUrl)).toList())).toList();
      variantCombinations(cleaned);
      Navigator.pop(context, cleaned);
    } catch (e) {
      setState(() => error = e is FormatException ? e.message : 'Periksa kelompok dan pilihan.');
    }
  }
  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
    title: const Text('Kelompok varian'),
    scrollable: true,
    content: SizedBox(width: 420, child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Maksimal 4 kelompok dan 500 kombinasi. Tanpa kelompok berarti satu SKU.'),
        for (var i = 0; i < groups.length; i++) ...[
          const Divider(),
          Row(children: [
            Expanded(child: TextFormField(key: ValueKey(groups[i].id),
              initialValue: groups[i].name, maxLength: 60, enabled: !uploading,
              decoration: const InputDecoration(labelText: 'Nama kelompok', counterText: ''),
              onChanged: (name) => replaceGroup(i, VariantGroup(id: groups[i].id, name: name, options: groups[i].options)))),
            IconButton(tooltip: 'Hapus kelompok', onPressed: uploading ? null : () => setState(() => groups.removeAt(i)), icon: const Icon(Icons.delete_outline)),
          ]),
          for (var j = 0; j < groups[i].options.length; j++) ...[
            Row(children: [
              Expanded(child: TextFormField(key: ValueKey(groups[i].options[j].id),
                initialValue: groups[i].options[j].label, maxLength: 160, enabled: !uploading,
                decoration: const InputDecoration(labelText: 'Nama pilihan', counterText: ''),
                onChanged: (label) => replaceOption(i, j, VariantOption(id: groups[i].options[j].id, label: label, imageUrl: groups[i].options[j].imageUrl)))),
              IconButton(tooltip: 'Hapus pilihan', icon: const Icon(Icons.close), onPressed: uploading || groups[i].options.length <= 1 ? null : () {
                final group = groups[i];
                replaceGroup(i, VariantGroup(id: group.id, name: group.name, options: [...group.options]..removeAt(j)));
              }),
            ]),
            Wrap(children: [
              TextButton.icon(
                onPressed: uploading ? null : () async {
                  setState(() { uploading = true; error = null; });
                  try {
                    final url = await widget.upload();
                    if (mounted && url != null) {
                      final option = groups[i].options[j];
                      replaceOption(i, j, VariantOption(id: option.id, label: option.label, imageUrl: url));
                    }
                  } catch (_) {
                    if (mounted) setState(() => error = 'Foto belum berhasil diunggah.');
                  } finally {
                    if (mounted) setState(() => uploading = false);
                  }
                },
                icon: const Icon(Icons.image_outlined),
                label: Text(groups[i].options[j].imageUrl == null ? 'Unggah foto pilihan' : 'Ganti foto pilihan'),
              ),
              if (groups[i].options[j].imageUrl != null)
                TextButton(onPressed: uploading ? null : () {
                  final option = groups[i].options[j];
                  replaceOption(i, j, VariantOption(id: option.id, label: option.label));
                }, child: const Text('Hapus foto')),
            ]),
          ],
          TextButton.icon(icon: const Icon(Icons.add), label: const Text('Tambah pilihan'),
            onPressed: uploading || groups[i].options.length >= maxVariantSkus ? null : () {
              final group = groups[i];
              replaceGroup(i, VariantGroup(id: group.id, name: group.name,
                  options: [...group.options, VariantOption(id: newVariantId(), label: '')]));
            }),
        ],
        OutlinedButton.icon(icon: const Icon(Icons.add), label: const Text('Tambah kelompok'),
          onPressed: uploading || groups.length >= maxVariantGroups ? null : () => setState(() => groups.add(
            VariantGroup(id: newVariantId(), name: '', options: [VariantOption(id: newVariantId(), label: '')])))),
        if (uploading) const LinearProgressIndicator(),
        if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
      ],
    )),
    actions: [
      TextButton(onPressed: uploading ? null : () => Navigator.pop(context), child: const Text('Batal')),
      FilledButton(onPressed: uploading ? null : apply, child: const Text('Buat kombinasi')),
    ],
  );
}
