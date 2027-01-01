import 'package:flutter/material.dart';

import '../../state/seller_push_controller.dart';

class SellerPushSettingsPanel extends StatelessWidget {
  const SellerPushSettingsPanel({super.key, required this.controller});
  final SellerPushController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final status = controller.status;
      final String description;
      final String? action;
      final VoidCallback? onPressed;
      switch (status) {
        case SellerPushStatus.checking:
          description = 'Memeriksa kesiapan notifikasi perangkat…';
          action = null;
          onPressed = null;
        case SellerPushStatus.unavailable:
          description = 'Notifikasi perangkat belum tersedia. Notifikasi dalam aplikasi tetap berjalan.';
          action = controller.locallySupported ? 'Periksa lagi' : null;
          onPressed = controller.locallySupported ? controller.refresh : null;
        case SellerPushStatus.active:
          description = 'Pembaruan toko dapat muncul meskipun aplikasi tidak sedang dibuka.';
          action = 'Nonaktifkan';
          onPressed = controller.disable;
        case SellerPushStatus.permissionDenied:
          description = 'Izin notifikasi belum diberikan. Jika dialog tidak muncul, izinkan Nalaro Seller di pengaturan Android.';
          action = 'Coba izinkan';
          onPressed = controller.enable;
        case SellerPushStatus.retry:
          description = 'Notifikasi perangkat belum dapat disinkronkan. Periksa koneksi lalu coba lagi.';
          action = 'Coba lagi';
          onPressed = controller.optedIn ? controller.refresh : controller.enable;
        case SellerPushStatus.available:
          description = 'Dapatkan pemberitahuan pesanan dan operasional toko tanpa harus membuka aplikasi.';
          action = 'Aktifkan';
          onPressed = controller.enable;
      }
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Icon(status == SellerPushStatus.active
                    ? Icons.notifications_active_outlined
                    : Icons.notifications_outlined),
                const SizedBox(width: 8),
                Expanded(child: Text('Notifikasi perangkat',
                    style: Theme.of(context).textTheme.titleMedium)),
              ]),
              const SizedBox(height: 8),
              Text(description, style: Theme.of(context).textTheme.bodySmall),
              if (status == SellerPushStatus.checking) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(),
              ],
              if (action != null)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(onPressed: onPressed, child: Text(action)),
                ),
            ],
          ),
        ),
      );
    },
  );
}
