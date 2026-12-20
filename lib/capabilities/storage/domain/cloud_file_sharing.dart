class CloudFileRecipient {
  final String email;
  final String label;
  const CloudFileRecipient({required this.email, required this.label});
}

class CloudFileShare {
  final String threadId;
  final String fileId;
  final String fileName;
  final Uri url;
  final List<CloudFileRecipient> recipients;
  const CloudFileShare(
      {required this.threadId,
      required this.fileId,
      required this.fileName,
      required this.url,
      required this.recipients});
}

abstract interface class CloudFileSharing {
  Future<CloudFileShare?> pick(String threadId);
  Future<Uri> grantReadAccess(CloudFileShare share);
}

abstract interface class CloudSharingProfile {
  Future<String?> loadEmail();
  Future<void> publishEmail(String? email);
}
