class SharedFileLink {
  final Uri uri;
  const SharedFileLink._(this.uri);

  static SharedFileLink? tryParse(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        value.contains('\n') ||
        value.contains('\r')) {
      return null;
    }
    return SharedFileLink._(uri);
  }
}
