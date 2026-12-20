/// Центральный конфиг — все настройки здесь.
/// TODO: в продакшне перенести секреты в .env файл
library;

class AppConfig {
  // Supabase
  static const String supabaseUrl = 'https://lwlsmtagdqqhudiibhwk.supabase.co';
  static const String supabaseAnonKey =
      'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Imx3bHNtdGFnZHFxaHVkaWliaHdrIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzY3NTM3NzgsImV4cCI6MjA5MjMyOTc3OH0.JQDHsKTxGiCbO_vnVmgm6rOTUcN5Wmpup8OlnZtABOA';

  // Сервер (REST API — не Supabase)
  static const String baseUrl = '';

  // Google Drive is optional and must use a public OAuth Web Client ID.
  // Example build flag:
  // --dart-define=GOOGLE_OAUTH_CLIENT_ID=...apps.googleusercontent.com
  static const String googleOAuthClientId = String.fromEnvironment(
    'GOOGLE_OAUTH_CLIENT_ID',
  );

  static const googlePickerApiKey =
      String.fromEnvironment('GOOGLE_PICKER_API_KEY');
  static const googleCloudProjectNumber =
      String.fromEnvironment('GOOGLE_CLOUD_PROJECT_NUMBER');

  // AI
  static const String aiApiKey = '';
  static const String aiModel = 'claude-sonnet-4-20250514';

  // Фото
  static const String dbName = 'photo_compare.db';
  static const int imageQuality = 92;
  static const int maxImageSize = 2048;
  static const int comparisonIter = 3;

  // Физический размер печати — основа для нативного разрешения (70 л/см)
  // Меняется под конкретный формат: этикетка, A5, A4 и т.д.
  static const double printWidthMm = 100.0; // ширина в мм (дефолт: 10×10 см)
  static const double printHeightMm = 100.0; // высота в мм
  static const double canonicalPixelsPerMm = 14.0;

  // Lab-пирамида: параметры сравнения (настраиваемые для обучения ИИ)
  static const double compareWL = 0.5; // вес яркости L* в формуле ΔE
  static const double compareWLayer0 = 0.5; // вес уровня 0 (1 зона)
  static const double compareWLayer1 = 1.5; // вес уровня 1 (9 зон)
  static const double compareWLayer2 = 2.0; // вес уровня 2 (81 зона)
  static const double compareWLayer3 = 1.0; // вес уровня 3 (729 зон)
  static const double compareDeScale = 2.0; // ΔE → score: 100 − ΔE×deScale

  // Фичи
  static const bool featureAI = false;
  static const bool featureAuth = true; // ← включено
  static const bool featurePayments = false;
  static const bool featureServerSync = true; // Supabase sync включён
}
