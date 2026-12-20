import 'package:supabase_flutter/supabase_flutter.dart';
import '../domain/cloud_file_sharing.dart';

class SupabaseCloudSharingProfile implements CloudSharingProfile {
  final SupabaseClient client;
  final String ownerUserId;
  SupabaseCloudSharingProfile(this.client, {required this.ownerUserId});
  void _requireOwner() {
    if (client.auth.currentUser?.id != ownerUserId) {
      throw StateError('Учётная запись изменилась. Откройте настройки заново.');
    }
  }

  @override
  Future<String?> loadEmail() async {
    _requireOwner();
    return await client.rpc('personal_cloud_share_email_v1') as String?;
  }

  @override
  Future<void> publishEmail(String? email) async {
    _requireOwner();
    await client.rpc('set_personal_cloud_share_email_v1',
        params: {'published_email': email});
  }
}
