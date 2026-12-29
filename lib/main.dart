import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kDebugMode, kIsWeb;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'capabilities/storage/storage.dart';
import 'capabilities/storage/domain/cloud_file_sharing.dart';
import 'capabilities/storage/infrastructure/supabase_cloud_sharing_profile.dart';
import 'capabilities/storage/infrastructure/google_drive_file_sharing.dart';
import 'capabilities/storage/infrastructure/google_drive_picker_stub.dart'
    if (dart.library.js_interop) 'capabilities/storage/infrastructure/google_drive_picker_web.dart'
    as drive_picker;
import 'config/app_config.dart';
import 'config/app_theme.dart';
import 'screens/start_screen.dart';
import 'screens/compare_screen.dart';
import 'screens/chat_screen.dart';
import 'screens/invitation_setup_screen.dart';
import 'screens/password_recovery_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/works_screen.dart';
import 'features/auth/auth.dart';
import 'features/billing/billing.dart';
import 'features/chat/chat.dart';
import 'features/organization/organization.dart';
import 'features/organization/infrastructure/supabase_enterprise_connection_service.dart';
import 'capabilities/storage/infrastructure/enterprise_cloud_storage.dart';
import 'features/print_proofing/print_proofing.dart';
import 'features/protocols/protocols.dart';
import 'features/production/production.dart';
import 'features/references/references.dart';
import 'services/sync_service.dart';
import 'services/browser_auth_url.dart';
import 'widgets/auth_page_backdrop.dart';
import 'widgets/workspace_photo_background.dart';
import 'widgets/xp_widgets.dart';

String? _startupAuthError;
bool _startupPasswordRecovery = false;
const _passwordRecoveryPendingKey = 'password_recovery_pending';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await CheckHistoryService.load();

  await Supabase.initialize(
    url: AppConfig.supabaseUrl,
    anonKey: AppConfig.supabaseAnonKey,
    authOptions: const FlutterAuthClientOptions(
      // Organization invitations are issued by the server and may be opened
      // in another browser, so there is no client-side PKCE verifier.
      authFlowType: AuthFlowType.implicit,
      detectSessionInUri: !kIsWeb,
    ),
  );
  await _recoverWebAuthCallback();

  SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);

  runApp(const PhotoCompareApp());
}

Future<void> _recoverWebAuthCallback() async {
  if (!kIsWeb) return;
  final preferences = await SharedPreferences.getInstance();
  final uri = Uri.base;
  final isRecovery = isPasswordRecoveryCallback(uri);
  if (isRecovery) {
    _startupPasswordRecovery = true;
    await preferences.setBool(_passwordRecoveryPendingKey, true);
  } else if (Supabase.instance.client.auth.currentSession != null &&
      (preferences.getBool(_passwordRecoveryPendingKey) ?? false)) {
    _startupPasswordRecovery = true;
  } else if (Supabase.instance.client.auth.currentSession == null) {
    await preferences.remove(_passwordRecoveryPendingKey);
  }
  final isCallback = hasAuthCallbackPayload(uri);
  if (!isCallback ||
      (Supabase.instance.client.auth.currentSession != null && !isRecovery)) {
    return;
  }
  try {
    final response = await Supabase.instance.client.auth.getSessionFromUrl(uri);
    if (response.redirectType == 'recovery') {
      _startupPasswordRecovery = true;
    }
  } catch (error) {
    _startupAuthError = error.toString();
    _startupPasswordRecovery = false;
    await preferences.remove(_passwordRecoveryPendingKey);
  }
}

class PhotoCompareApp extends StatelessWidget {
  const PhotoCompareApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Photo Compare',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.theme,
      home: const AuthGate(),
    );
  }
}

// Проверяет сессию и показывает нужный экран
class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  late bool _passwordRecovery;
  bool _guestMode = false;

  @override
  void initState() {
    super.initState();
    _passwordRecovery = _startupPasswordRecovery;
    // Слушаем изменения авторизации
    Supabase.instance.client.auth.onAuthStateChange.listen((data) {
      if (data.event == AuthChangeEvent.passwordRecovery) {
        _passwordRecovery = true;
        _startupPasswordRecovery = true;
      }
      if (mounted) setState(() {});
      // Запускаем/останавливаем синхронизацию при входе/выходе
      if (data.session != null) {
        SyncService().start();
      } else {
        SyncService().stop();
      }
    });
    // Если уже авторизован при запуске
    if (Supabase.instance.client.auth.currentSession != null) {
      SyncService().start();
    }
  }

  Future<void> _finishPasswordRecovery() async {
    _passwordRecovery = false;
    _startupPasswordRecovery = false;
    _startupAuthError = null;
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(_passwordRecoveryPendingKey);
    clearAuthCallbackUrl();
    await Supabase.instance.client.auth.signOut(scope: SignOutScope.local);
    if (mounted) setState(() {});
  }

  Future<void> _dismissAuthLinkError() async {
    _startupAuthError = null;
    _startupPasswordRecovery = false;
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(_passwordRecoveryPendingKey);
    clearAuthCallbackUrl();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final session = Supabase.instance.client.auth.currentSession;
    if (session == null && _startupAuthError != null) {
      return _AuthLinkError(
        error: _startupAuthError!,
        onReturnToLogin: _dismissAuthLinkError,
      );
    }
    if (session != null) {
      if (_passwordRecovery) {
        return PasswordRecoveryScreen(
          service: SupabasePasswordRecoveryService(
            Supabase.instance.client,
          ),
          onCompleted: _finishPasswordRecovery,
        );
      }
      final setupFlag = Supabase.instance.client.auth.currentUser
          ?.userMetadata?['organization_invite_setup'];
      if (setupFlag == true || setupFlag == 'true') {
        return InvitationSetupScreen(
          onCompleted: () {
            if (mounted) setState(() {});
          },
        );
      }
      return const MainShell();
    }
    if (_guestMode) {
      return GuestComparisonShell(
        onExit: () => setState(() => _guestMode = false),
      );
    }
    return StartScreen(
      onStartGuest: () => setState(() => _guestMode = true),
    );
  }
}

class GuestComparisonShell extends StatefulWidget {
  final VoidCallback onExit;

  const GuestComparisonShell({
    super.key,
    required this.onExit,
  });

  @override
  State<GuestComparisonShell> createState() => _GuestComparisonShellState();
}

class _GuestComparisonShellState extends State<GuestComparisonShell> {
  bool _settingsOpen = false;

  @override
  Widget build(BuildContext context) {
    final entitlements = EntitlementSnapshot.forPlan(PlanTier.free);
    final access = OrganizationAccess.legacyPersonal();
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final panelWidth = (constraints.maxWidth - 24)
                .clamp(0.0, constraints.maxWidth)
                .toDouble();
            return Stack(
              children: [
                Positioned.fill(
                  child: CompareScreen(
                    entitlements: entitlements,
                    organizationAccess: access,
                    storageSettingsScope: const StorageSettingsScope.guest(),
                    onBackToWorks: widget.onExit,
                    backTooltip: 'На стартовый экран',
                    canOpenChat: false,
                    showStoredHistory: false,
                    onNavigate: (index) {
                      if (index == 3) {
                        setState(() => _settingsOpen = true);
                      } else if (index == 0 || index == 1) {
                        widget.onExit();
                      }
                    },
                  ),
                ),
                if (_settingsOpen)
                  Positioned(
                    top: 12,
                    right: 12,
                    bottom: 12,
                    width: panelWidth,
                    child: _WorkspaceSidePanel(
                      title: 'Настройки',
                      onClose: () => setState(() => _settingsOpen = false),
                      child: SettingsScreen(
                        entitlements: entitlements,
                        organizationAccess: access,
                        storageSettingsScope:
                            const StorageSettingsScope.guest(),
                        initialSection: 4,
                        onAccessChanged: () async {},
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _AuthLinkError extends StatelessWidget {
  final String error;
  final Future<void> Function() onReturnToLogin;

  const _AuthLinkError({
    required this.error,
    required this.onReturnToLogin,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF111827),
      body: AuthPageBackdrop(
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Container(
                width: 460,
                padding: const EdgeInsets.all(26),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(26),
                  border: Border.all(color: const Color(0x55FFFFFF)),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x66000000),
                      blurRadius: 42,
                      offset: Offset(0, 24),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Align(
                      alignment: Alignment.center,
                      child: AuthBrandMark(light: false),
                    ),
                    const SizedBox(height: 20),
                    const Icon(
                      Icons.link_off_rounded,
                      size: 48,
                      color: Color(0xFFDC2626),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'Ссылка не сработала',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    const SizedBox(height: 9),
                    const Text(
                      'Ссылка могла устареть или уже использоваться. '
                      'Вернитесь ко входу и запросите новое письмо или приглашение.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Color(0xFF64748B),
                        height: 1.45,
                      ),
                    ),
                    if (kDebugMode) ...[
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF1F5F9),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: SelectableText(
                          error,
                          style: const TextStyle(
                            fontSize: 11,
                            color: Color(0xFF64748B),
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 22),
                    SizedBox(
                      height: 48,
                      child: FilledButton.icon(
                        onPressed: onReturnToLogin,
                        icon: const Icon(Icons.arrow_back_rounded, size: 19),
                        label: const Text('Вернуться ко входу'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

enum _WorkspaceSidePanelKind { chat, settings }

enum _WorkspaceKind { personal, organization }

enum _AccountAction { personal, organization, account, signOut }

class _MainShellState extends State<MainShell> {
  _WorkspaceSidePanelKind? _sidePanel;
  int _settingsAccessRequest = 0;
  int _settingsInitialSection = 1;
  EntitlementSnapshot _entitlements = EntitlementSnapshot.legacyCompatible();
  OrganizationAccess _organizationAccess = OrganizationAccess.legacyPersonal();
  EntitlementSnapshot _personalEntitlements =
      EntitlementSnapshot.forPlan(PlanTier.free);
  EntitlementSnapshot? _organizationEntitlements;
  OrganizationAccess? _membershipAccess;
  _WorkspaceKind? _selectedWorkspace;
  bool _accessLoaded = false;
  AccountProfile? _accountProfile;
  bool _accountProfileResolved = false;
  CloudStorage? _supabaseCloudStorage;
  GoogleDriveCloudStorage? _googleDriveCloudStorage;
  CloudStorage? _settingsCloudStorage;
  ProtocolCloudRepository? _protocolCloudRepository;
  ChatRepository? _chatRepository;
  CheckUsageService? _checkUsageService;
  late final ProductionWorkflowService _workflowService;
  ProductionWorkSummary? _comparisonWork;
  ProductionWorkUnit? _comparisonUnit;
  bool _showComparison = false;
  CheckProtocol? _personalRetry;
  ProductionWorkView? _workRegisterView;
  bool _openCreateWorkOnMount = false;
  int _workRegisterRevision = 0;
  String? _requestedChatJobId;
  ChatThreadKind? _requestedChatKind;
  int _checkUsageRevision = 0;
  String? _handledInvitationId;

  @override
  void initState() {
    super.initState();
    _workflowService = SupabaseProductionWorkflowService(
      Supabase.instance.client,
    );
    _loadAccess();
  }

  Future<void> _loadAccess() async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession != null) {
      try {
        await client.auth.refreshSession();
      } catch (_) {
        // Keep cached access available when the session cannot refresh offline.
      }
    }
    await _ensureCurrentUserProfile(client);
    AccountProfile? accountProfile;
    try {
      accountProfile =
          await SupabaseAccountProfileService(client).loadCurrentProfile();
    } catch (_) {
      // Auth metadata remains a compatibility fallback during staged rollout.
    }
    final organizationService =
        SupabaseOrganizationAdministrationService(client);
    final pendingInvitation = await organizationService.currentInvitation();
    final entitlementService = SupabaseEntitlementService(client);
    final entitlements = await entitlementService.load();
    final personalEntitlements = await entitlementService.loadPersonal();
    final loadedAccess = await SupabaseOrganizationAccessService(client).load();
    if (!mounted) return;
    final membershipAccess =
        loadedAccess.organizationId == null ? null : loadedAccess;
    var selectedWorkspace = _selectedWorkspace;
    if (membershipAccess == null) {
      selectedWorkspace = _WorkspaceKind.personal;
    } else if (!_accessLoaded || _membershipAccess == null) {
      selectedWorkspace = null;
    }
    final effectiveAccess = selectedWorkspace == _WorkspaceKind.organization
        ? membershipAccess!
        : OrganizationAccess.personal();
    final effectiveEntitlements =
        selectedWorkspace == _WorkspaceKind.organization
            ? entitlements
            : personalEntitlements;
    final currentUser = client.auth.currentUser;
    CloudStorage? supabaseCloudStorage = currentUser == null
        ? null
        : SupabaseCloudStorage(
            client,
            ownerUserId: currentUser.id,
          );
    if (supabaseCloudStorage != null &&
        effectiveAccess.organizationId != null &&
        effectiveEntitlements.plan == PlanTier.enterprise) {
      final service = SupabaseEnterpriseConnectionService(client);
      final connections = await service.load(effectiveAccess.organizationId!);
      supabaseCloudStorage = EnterpriseCloudStorage(
          legacy: supabaseCloudStorage,
          service: service,
          organizationId: effectiveAccess.organizationId!,
          ownStorageEnabled:
              connections.any((c) => c.kind == 'storage' && c.enabled));
    }
    final googleDriveCloudStorage = currentUser == null
        ? null
        : GoogleDriveCloudStorage(
            clientId: AppConfig.googleOAuthClientId,
            ownerUserId: currentUser.id,
          );
    final storageScope = _storageScopeFor(effectiveAccess, currentUser?.id);
    final storageSettings = await StorageSettingsService.load(
      scope: storageScope,
    );
    if (!mounted) return;
    final settingsCloudStorage = effectiveAccess.organizationId != null
        ? supabaseCloudStorage
        : googleDriveCloudStorage;
    final protocolCloudRepository = currentUser == null
        ? null
        : effectiveAccess.organizationId != null && supabaseCloudStorage != null
            ? SupabaseProtocolCloudRepository(
                client,
                storage: supabaseCloudStorage,
                ownerUserId: currentUser.id,
                organizationId: effectiveAccess.organizationId,
              )
            : storageSettings.primaryLocation ==
                        AssetStorageLocation.googleDrive &&
                    googleDriveCloudStorage != null &&
                    effectiveEntitlements.allows(ProductCapability.cloudAssets)
                ? GoogleDriveProtocolCloudRepository(
                    storage: googleDriveCloudStorage,
                    ownerUserId: currentUser.id,
                  )
                : null;
    setState(() {
      _personalEntitlements = personalEntitlements;
      _organizationEntitlements =
          membershipAccess == null ? null : entitlements;
      _membershipAccess = membershipAccess;
      _selectedWorkspace = selectedWorkspace;
      _entitlements = effectiveEntitlements;
      _organizationAccess = effectiveAccess;
      _accessLoaded = true;
      _accountProfile = accountProfile;
      _accountProfileResolved = true;
      _supabaseCloudStorage = supabaseCloudStorage;
      _googleDriveCloudStorage = googleDriveCloudStorage;
      _settingsCloudStorage = settingsCloudStorage;
      _protocolCloudRepository = protocolCloudRepository;
      _chatRepository = currentUser == null
          ? null
          : SupabaseChatRepository(
              client,
              currentUserId: currentUser.id,
              storage: supabaseCloudStorage!,
              proGroups: effectiveAccess.organizationId == null &&
                  effectiveEntitlements.plan == PlanTier.pro,
            );
      _checkUsageService =
          currentUser == null ? null : SupabaseCheckUsageService(client);
    });
    _scheduleInvitationDialog(pendingInvitation, organizationService);
  }

  void _selectWorkspace(_WorkspaceKind workspace) {
    final membership = _membershipAccess;
    final organizationEntitlements = _organizationEntitlements;
    if (workspace == _WorkspaceKind.organization &&
        (membership == null || organizationEntitlements == null)) {
      return;
    }
    final access = workspace == _WorkspaceKind.organization
        ? membership!
        : OrganizationAccess.personal();
    final entitlements = workspace == _WorkspaceKind.organization
        ? organizationEntitlements!
        : _personalEntitlements;
    final user = Supabase.instance.client.auth.currentUser;
    var supabaseStorage = _supabaseCloudStorage;
    if (workspace == _WorkspaceKind.organization &&
        entitlements.plan == PlanTier.enterprise &&
        supabaseStorage != null &&
        supabaseStorage is! EnterpriseCloudStorage) {
      supabaseStorage = EnterpriseCloudStorage(
          legacy: supabaseStorage,
          service:
              SupabaseEnterpriseConnectionService(Supabase.instance.client),
          organizationId: access.organizationId!,
          ownStorageEnabled: false);
      _supabaseCloudStorage = supabaseStorage;
    }
    final googleDriveStorage = _googleDriveCloudStorage;
    setState(() {
      _selectedWorkspace = workspace;
      _organizationAccess = access;
      _entitlements = entitlements;
      if (user != null && supabaseStorage != null) {
        _chatRepository = SupabaseChatRepository(Supabase.instance.client,
            currentUserId: user.id,
            storage: supabaseStorage,
            proGroups: access.organizationId == null &&
                entitlements.plan == PlanTier.pro);
      }
      _showComparison = false;
      _comparisonWork = null;
      _comparisonUnit = null;
      _workRegisterView = null;
      _openCreateWorkOnMount = false;
      _sidePanel = null;
      _requestedChatJobId = null;
      _requestedChatKind = null;
      _settingsCloudStorage =
          access.organizationId == null ? googleDriveStorage : supabaseStorage;
      _protocolCloudRepository = user == null || supabaseStorage == null
          ? null
          : access.organizationId == null
              ? null
              : SupabaseProtocolCloudRepository(
                  Supabase.instance.client,
                  storage: supabaseStorage,
                  ownerUserId: user.id,
                  organizationId: access.organizationId,
                );
    });
    _refreshStorageForWorkspace();
  }

  StorageSettingsScope _storageScopeFor(
    OrganizationAccess access,
    String? userId,
  ) {
    final organizationId = access.organizationId;
    if (organizationId != null) {
      return StorageSettingsScope.organization(organizationId);
    }
    if (userId == null || userId.isEmpty) {
      return const StorageSettingsScope.guest();
    }
    return StorageSettingsScope.personal(userId);
  }

  Future<void> _refreshStorageForWorkspace() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;
    final access = _organizationAccess;
    final scope = _storageScopeFor(access, user.id);
    final settings = await StorageSettingsService.load(scope: scope);
    if (!mounted) return;
    final isOrganization = access.organizationId != null;
    CloudStorage? storage =
        isOrganization ? _supabaseCloudStorage : _googleDriveCloudStorage;
    if (isOrganization &&
        storage != null &&
        _entitlements.plan == PlanTier.enterprise) {
      final service =
          SupabaseEnterpriseConnectionService(Supabase.instance.client);
      final connections = await service.load(access.organizationId!);
      if (!mounted ||
          access.organizationId != _organizationAccess.organizationId) {
        return;
      }
      final legacy =
          storage is EnterpriseCloudStorage ? storage.legacy : storage;
      storage = EnterpriseCloudStorage(
          legacy: legacy,
          service: service,
          organizationId: access.organizationId!,
          ownStorageEnabled:
              connections.any((c) => c.kind == 'storage' && c.enabled));
      _supabaseCloudStorage = storage;
      _chatRepository = SupabaseChatRepository(Supabase.instance.client,
          currentUserId: user.id, storage: storage);
    }
    if (!mounted ||
        access.organizationId != _organizationAccess.organizationId) {
      return;
    }
    if (_supabaseCloudStorage != null) {
      _chatRepository = SupabaseChatRepository(Supabase.instance.client,
          currentUserId: user.id,
          storage: _supabaseCloudStorage!,
          proGroups: !isOrganization && _entitlements.plan == PlanTier.pro);
    }
    ProtocolCloudRepository? repository;
    if (isOrganization && storage != null) {
      repository = SupabaseProtocolCloudRepository(
        Supabase.instance.client,
        storage: storage,
        ownerUserId: user.id,
        organizationId: access.organizationId,
      );
    } else if (settings.primaryLocation == AssetStorageLocation.googleDrive &&
        _googleDriveCloudStorage != null) {
      repository = GoogleDriveProtocolCloudRepository(
        storage: _googleDriveCloudStorage!,
        ownerUserId: user.id,
      );
    }
    setState(() {
      _settingsCloudStorage = storage;
      _protocolCloudRepository = repository;
    });
  }

  Future<void> _requestWorkspaceChoice() async {
    if (_membershipAccess == null) return;
    if (_showComparison) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Сменить рабочее пространство?'),
          content: const Text(
            'Несохранённая проверка будет закрыта.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Отменить'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Продолжить'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() {
      _selectedWorkspace = null;
      _showComparison = false;
      _comparisonWork = null;
      _comparisonUnit = null;
      _workRegisterView = null;
      _sidePanel = null;
    });
  }

  void _openAccountSettings() {
    setState(() {
      _settingsInitialSection = 0;
      _settingsAccessRequest++;
      _sidePanel = _WorkspaceSidePanelKind.settings;
    });
  }

  void _handleAccountAction(_AccountAction action) {
    switch (action) {
      case _AccountAction.personal:
        _selectWorkspace(_WorkspaceKind.personal);
        return;
      case _AccountAction.organization:
        _selectWorkspace(_WorkspaceKind.organization);
        return;
      case _AccountAction.account:
        _openAccountSettings();
        return;
      case _AccountAction.signOut:
        _signOut();
        return;
    }
  }

  void _scheduleInvitationDialog(
    CurrentOrganizationInvitation? invitation,
    OrganizationAdministrationService service,
  ) {
    if (invitation == null || invitation.id == _handledInvitationId) return;
    _handledInvitationId = invitation.id;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final functions = invitation.functions.isEmpty
          ? ''
          : '\nФункции: ${invitation.functions.map((value) => value.label).join(', ')}';
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Приглашение в организацию'),
          content: Text(
            '${invitation.organizationName}\n'
            'Роль: ${invitation.role.label}$functions',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Позже'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Принять'),
            ),
          ],
        ),
      );
      if (accepted != true || !mounted) return;
      final applied = await service.acceptCurrentInvitation();
      if (!mounted) return;
      if (!applied) {
        xpDlg(
          context,
          'Приглашение',
          'Приглашение уже недоступно или срок действия закончился.',
        );
        return;
      }
      await _loadAccess();
    });
  }

  Future<void> _ensureCurrentUserProfile(SupabaseClient client) async {
    final user = client.auth.currentUser;
    if (user == null || user.email == null) return;
    final metadata = user.userMetadata ?? {};
    final nickname = (metadata['nickname'] as String?)?.trim().toLowerCase();
    if (nickname == null || nickname.isEmpty) return;
    try {
      final profile = await client
          .from('user_profiles')
          .select('user_id')
          .eq('user_id', user.id)
          .maybeSingle();
      if (profile != null) return;
      await client.from('user_profiles').insert({
        'user_id': user.id,
        'email': user.email!,
        'nickname': nickname,
        'display_name': (metadata['display_name'] as String?)?.trim() ?? '',
        'organization_name':
            (metadata['organization_name'] as String?)?.trim() ?? '',
      });
    } catch (_) {
      // Profile migration is optional during the staged rollout.
    }
  }

  void _onTab(int i) {
    if (i == 2 && !_entitlements.allows(ProductCapability.collaboration)) {
      xpDlg(
        context,
        'Нет доступа',
        'Чат и совместная работа не входят в текущий план.',
      );
      return;
    }
    setState(() {
      if (i == 0 || i == 1) {
        _showComparison = false;
        _sidePanel = null;
      } else if (i == 2) {
        _sidePanel = _sidePanel == _WorkspaceSidePanelKind.chat
            ? null
            : _WorkspaceSidePanelKind.chat;
      } else if (i == 3) {
        if (_sidePanel == _WorkspaceSidePanelKind.settings) {
          _sidePanel = null;
        } else {
          _settingsInitialSection = 1;
          _settingsAccessRequest++;
          _sidePanel = _WorkspaceSidePanelKind.settings;
        }
      }
    });
  }

  void _openWorkComparison(ProductionComparisonTarget target) {
    setState(() {
      _comparisonWork = target.work;
      _comparisonUnit = target.unit;
      _showComparison = true;
      _workRegisterView = null;
      _sidePanel = null;
    });
  }

  void _backToWorks() {
    setState(() => _showComparison = false);
  }

  void _startPersonalComparison() {
    setState(() {
      _personalRetry = null;
      _comparisonWork = null;
      _comparisonUnit = null;
      _showComparison = true;
      _workRegisterView = null;
      _sidePanel = null;
    });
  }

  Future<void> _openPersonalChecks() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;
    await showDialog<void>(
        context: context,
        builder: (_) => PersonalProtocolLibrary(
              repository: _protocolCloudRepository,
              ownerUserId: user.id,
              onRetry: (protocol) {
                setState(() {
                  _personalRetry = protocol;
                  _comparisonWork = null;
                  _comparisonUnit = null;
                  _showComparison = true;
                  _workRegisterView = null;
                  _sidePanel = null;
                });
              },
            ));
  }

  void _openWorkRegister(
    ProductionWorkView view, {
    bool createWork = false,
  }) {
    setState(() {
      _showComparison = false;
      _sidePanel = null;
      _workRegisterView = view;
      _openCreateWorkOnMount = createWork;
      _workRegisterRevision++;
    });
  }

  void _closeWorkRegister() {
    setState(() {
      _workRegisterView = null;
      _openCreateWorkOnMount = false;
    });
  }

  Future<void> _signOut() async {
    await Supabase.instance.client.auth.signOut(scope: SignOutScope.local);
  }

  void _openWorkChat(ProductionChatTarget target) {
    setState(() {
      _requestedChatJobId = target.work.jobId;
      _requestedChatKind = target.channel == ProductionChatChannel.internal
          ? ChatThreadKind.jobInternal
          : ChatThreadKind.jobCustomer;
      _sidePanel = _WorkspaceSidePanelKind.chat;
    });
  }

  String _topPlanLabel() {
    String shortDate(DateTime value) {
      final local = value.toLocal();
      String two(int number) => number.toString().padLeft(2, '0');
      return '${two(local.day)}.${two(local.month)}.${local.year}';
    }

    if (_entitlements.usesFallbackPlan) {
      return '${_entitlements.configuredPlan.label} истёк · '
          '${_entitlements.plan.label}';
    }
    final validUntil = _entitlements.validUntil;
    return validUntil == null
        ? _entitlements.plan.label
        : '${_entitlements.plan.label} · до ${shortDate(validUntil)}';
  }

  Widget _workspaceIdentity(String userLabel) {
    const textShadow = [
      Shadow(
        color: Color(0xE6000000),
        blurRadius: 8,
        offset: Offset(0, 2),
      ),
    ];
    return PopupMenuButton<_AccountAction>(
      key: const ValueKey('workspace-account-menu'),
      tooltip: 'Аккаунт и рабочее пространство',
      onSelected: _handleAccountAction,
      itemBuilder: (_) => [
        PopupMenuItem(
          value: _AccountAction.personal,
          child: ListTile(
            dense: true,
            leading: Icon(
              _selectedWorkspace == _WorkspaceKind.personal
                  ? Icons.check_circle_rounded
                  : Icons.person_outline_rounded,
            ),
            title: const Text('Личное пространство'),
            subtitle: Text(_personalEntitlements.plan.label),
          ),
        ),
        if (_membershipAccess != null)
          PopupMenuItem(
            value: _AccountAction.organization,
            child: ListTile(
              dense: true,
              leading: Icon(
                _selectedWorkspace == _WorkspaceKind.organization
                    ? Icons.check_circle_rounded
                    : Icons.apartment_rounded,
              ),
              title: Text(
                _membershipAccess!.organizationName ?? 'Организация',
              ),
              subtitle: Text(_membershipAccess!.role.label),
            ),
          ),
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: _AccountAction.account,
          child: ListTile(
            dense: true,
            leading: Icon(Icons.manage_accounts_outlined),
            title: Text('Настройки аккаунта'),
          ),
        ),
        const PopupMenuItem(
          value: _AccountAction.signOut,
          child: ListTile(
            dense: true,
            leading: Icon(Icons.logout_rounded),
            title: Text('Выйти из аккаунта'),
          ),
        ),
      ],
      child: Row(
        children: [
          const Icon(
            Icons.account_circle,
            size: 16,
            color: Color(0xFF7ED7DB),
            shadows: textShadow,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              userLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w900,
                color: Color(0xFFF5F9FA),
                shadows: textShadow,
              ),
            ),
          ),
          const SizedBox(width: 3),
          const Icon(
            Icons.expand_more_rounded,
            size: 16,
            color: Color(0xFFF5F9FA),
            shadows: textShadow,
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              _topPlanLabel(),
              key: const ValueKey('top-plan-status'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
                color: _entitlements.usesFallbackPlan
                    ? const Color(0xFFFFC96F)
                    : const Color(0xFF9DE2E5),
                shadows: textShadow,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = Supabase.instance.client.auth.currentUser;
    final email = user?.email ?? '';
    final metadata = user?.userMetadata ?? {};
    final displayName = !_accountProfileResolved
        ? 'Загрузка…'
        : _accountProfile?.displayName.trim() ??
            (metadata['display_name'] as String?)?.trim() ??
            '';
    final nickname = !_accountProfileResolved
        ? ''
        : _accountProfile?.nickname.trim() ??
            (metadata['nickname'] as String?)?.trim() ??
            '';
    final profileOrganizationName =
        (metadata['organization_name'] as String?)?.trim() ?? '';
    final organizationName = _organizationAccess.organizationId == null
        ? ''
        : _organizationAccess.organizationName ?? profileOrganizationName;
    final userLabel = !_accountProfileResolved
        ? 'Загрузка…'
        : nickname.isNotEmpty
            ? nickname
            : displayName.isNotEmpty
                ? displayName
                : 'Пользователь';
    if (!_accessLoaded) {
      return const Scaffold(
        body: _WorkspaceLoading(),
      );
    }
    final membershipAccess = _membershipAccess;
    if (_selectedWorkspace == null && membershipAccess != null) {
      return _WorkspaceChoice(
        userLabel: userLabel,
        personalPlan: _personalEntitlements.plan.label,
        organizationName: membershipAccess.organizationName ?? 'Организация',
        organizationRole: membershipAccess.role.label,
        organizationPlan:
            (_organizationEntitlements ?? _entitlements).plan.label,
        onPersonal: () => _selectWorkspace(_WorkspaceKind.personal),
        onOrganization: () => _selectWorkspace(_WorkspaceKind.organization),
        onSignOut: _signOut,
      );
    }
    final organizationId = _organizationAccess.organizationId;
    final canUseChat = _entitlements.allows(ProductCapability.collaboration) &&
        _chatRepository != null;
    final canCreateOrganizationWork =
        _organizationAccess.role == OrganizationRole.employee &&
            _organizationAccess.functions.contains(
              OrganizationMemberFunction.inspectionSpecialist,
            );
    final central = _showComparison
        ? CompareScreen(
            key: ValueKey(
              'comparison-${user?.id}-$organizationId-${_comparisonWork?.jobId ?? 'personal'}-${_personalRetry?.id ?? 'new'}',
            ),
            entitlements: _entitlements,
            organizationAccess: _organizationAccess,
            storageSettingsScope:
                _storageScopeFor(_organizationAccess, user?.id),
            historyOwnerId: user?.id ?? 'guest',
            printConditionService: organizationId != null
                ? SupabasePrintConditionService(Supabase.instance.client)
                : user != null && _entitlements.plan == PlanTier.pro
                    ? PersonalPrintConditionService(Supabase.instance.client,
                        ownerUserId: user.id)
                    : null,
            executorName: nickname.isNotEmpty ? nickname : displayName,
            personalRetry: organizationId == null ? _personalRetry : null,
            onOpenPersonalChecks:
                organizationId == null && _entitlements.plan != PlanTier.free
                    ? _openPersonalChecks
                    : null,
            initialJob: _comparisonWork == null
                ? null
                : ProductionJobContext(
                    jobId: _comparisonWork!.jobId,
                    jobNumber: _comparisonWork!.jobNumber,
                    customerId: _comparisonWork!.customerId,
                    customerName: _comparisonWork!.customerName,
                    customerConfirmed: _comparisonWork!.customerId != null,
                  ),
            onBackToWorks: _backToWorks,
            protocolCloudRepository: _protocolCloudRepository,
            jobReferenceRepository:
                organizationId == null || _supabaseCloudStorage == null
                    ? null
                    : SupabaseJobReferenceRepository(
                        Supabase.instance.client,
                        storage: _supabaseCloudStorage!,
                      ),
            checkUsageService: _checkUsageService,
            productionWorkflowService: _workflowService,
            inspectionUnit: _comparisonUnit,
            onNavigate: _onTab,
            canOpenChat: canUseChat,
            onCheckUsageChanged: () {
              if (mounted) setState(() => _checkUsageRevision++);
            },
          )
        : _organizationAccess.role == OrganizationRole.customer
            ? _CustomerWorkspace(
                onOpenChat: canUseChat
                    ? () => setState(
                          () => _sidePanel = _WorkspaceSidePanelKind.chat,
                        )
                    : null,
              )
            : organizationId == null
                ? _PersonalWorkspace(
                    onStartComparison: _startPersonalComparison,
                    onOpenChecks: _entitlements.plan != PlanTier.free
                        ? _openPersonalChecks
                        : null,
                  )
                : _OrganizationWorkspace(
                    canCreateWork: canCreateOrganizationWork,
                    onCreateWork: () => _openWorkRegister(
                      ProductionWorkView.active,
                      createWork: true,
                    ),
                    onContinue: () => _openWorkRegister(
                      ProductionWorkView.active,
                    ),
                    onArchive: () => _openWorkRegister(
                      ProductionWorkView.archived,
                    ),
                  );

    Widget? sidePanel;
    if (_sidePanel == _WorkspaceSidePanelKind.chat) {
      sidePanel = ChatScreen(
        key: ValueKey(
          'workspace-chat-${_requestedChatJobId ?? 'all'}-'
          '${_requestedChatKind?.name ?? 'all'}',
        ),
        currentUserId: user?.id ?? '',
        email: email,
        displayName: displayName,
        nickname: nickname,
        organizationName: organizationName,
        initialJobId: _requestedChatJobId,
        initialThreadKind: _requestedChatKind,
        canManageTeams:
            organizationId == null && _entitlements.plan == PlanTier.pro,
        proGroups: organizationId == null && _entitlements.plan == PlanTier.pro,
        canManageCustomerChatAccess:
            _organizationAccess.role == OrganizationRole.admin,
        showOrganizationService: organizationId != null &&
            _organizationAccess.role != OrganizationRole.customer &&
            _organizationAccess.role != OrganizationRole.personal,
        canShareInspectionAssets:
            _organizationAccess.role == OrganizationRole.owner ||
                _organizationAccess.role == OrganizationRole.admin ||
                _organizationAccess.functions.contains(
                  OrganizationMemberFunction.inspectionSpecialist,
                ),
        protocolCloudRepository: _protocolCloudRepository,
        chatRepository: _chatRepository,
        cloudFileSharing: organizationId == null &&
                user != null &&
                _googleDriveCloudStorage != null
            ? GoogleDriveFileSharing(
                storage: _googleDriveCloudStorage!,
                scope: StorageSettingsScope.personal(user.id),
                pickerConfigured: drive_picker.supportsGoogleDrivePicker &&
                    AppConfig.googlePickerApiKey.isNotEmpty &&
                    AppConfig.googleCloudProjectNumber.isNotEmpty,
                picker: (token) => drive_picker.pickGoogleDriveFile(
                    token: token,
                    apiKey: AppConfig.googlePickerApiKey,
                    appId: AppConfig.googleCloudProjectNumber),
                recipients: (threadId) async {
                  try {
                    final rows = await Supabase.instance.client.rpc(
                        'pro_file_recipients_v1',
                        params: {'target_group': threadId});
                    return (rows as List)
                        .map((row) => CloudFileRecipient(
                            email: row['email'] as String,
                            label: row['display_name'] as String))
                        .toList();
                  } on PostgrestException catch (error) {
                    if (error.message ==
                        'Recipients have not enabled cloud file sharing') {
                      throw StateError(
                          'Получателям нужно включить «Получать файлы в группах» в настройках хранения.');
                    }
                    throw StateError(
                        'Не удалось подтвердить участников чата. Обновите чат и повторите выбор файла.');
                  } catch (_) {
                    throw StateError(
                        'Не удалось подтвердить участников чата. Проверьте соединение и повторите.');
                  }
                })
            : null,
        onOpenStorage: () {
          setState(() {
            _settingsInitialSection = 11;
            _sidePanel = _WorkspaceSidePanelKind.settings;
          });
        },
      );
    } else if (_sidePanel == _WorkspaceSidePanelKind.settings) {
      sidePanel = SettingsScreen(
        key: ValueKey('settings-access-$_settingsAccessRequest'),
        entitlements: _entitlements,
        organizationAccess: _organizationAccess,
        storageSettingsScope: _storageScopeFor(_organizationAccess, user?.id),
        historyOwnerId: user?.id ?? 'guest',
        initialSection: _settingsInitialSection,
        cloudStorage: _settingsCloudStorage,
        cloudSharingProfile: organizationId == null &&
                user != null &&
                _entitlements.plan == PlanTier.pro
            ? SupabaseCloudSharingProfile(Supabase.instance.client,
                ownerUserId: user.id)
            : null,
        enterpriseConnectionService:
            SupabaseEnterpriseConnectionService(Supabase.instance.client),
        printConditionService: SupabasePrintConditionService(
          Supabase.instance.client,
        ),
        personalPrintConditionService: organizationId == null &&
                user != null &&
                _entitlements.plan == PlanTier.pro
            ? PersonalPrintConditionService(Supabase.instance.client,
                ownerUserId: user.id)
            : null,
        chatRepository: _chatRepository,
        checkUsageService: _checkUsageService,
        checkUsageRevision: _checkUsageRevision,
        onAccessChanged: _loadAccess,
        onChangeWorkspace:
            _membershipAccess == null ? null : _requestWorkspaceChoice,
        onSignOut: _signOut,
        onStorageChanged: _refreshStorageForWorkspace,
      );
    }

    final workRegisterView = _workRegisterView;
    final workRegister = organizationId == null || workRegisterView == null
        ? null
        : WorksScreen(
            key: ValueKey(
              'work-register-${workRegisterView.name}-'
              '$_workRegisterRevision',
            ),
            organizationId: organizationId,
            currentUserId: user?.id ?? '',
            organizationAccess: _organizationAccess,
            workflowService: _workflowService,
            customerDirectoryService: SupabaseCustomerDirectoryService(
              Supabase.instance.client,
            ),
            productionJobService: SupabaseProductionJobService(
              Supabase.instance.client,
            ),
            initialView: workRegisterView,
            openCreateOnMount: _openCreateWorkOnMount,
            overlayMode: true,
            onClose: _closeWorkRegister,
            onOpenComparison: _openWorkComparison,
            onOpenChat: _openWorkChat,
          );

    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final panelWidth = _sidePanel == _WorkspaceSidePanelKind.settings
                ? (constraints.maxWidth - 24)
                    .clamp(0.0, constraints.maxWidth)
                    .toDouble()
                : (constraints.maxWidth - 24).clamp(280.0, 620.0).toDouble();
            final overlayInset = constraints.maxWidth < 760 ? 10.0 : 28.0;
            return Stack(
              children: [
                Positioned.fill(child: central),
                if (!_showComparison && workRegister == null)
                  Positioned(
                    top: 10,
                    left: 12,
                    right: 112,
                    child: _workspaceIdentity(userLabel),
                  ),
                if (workRegister != null)
                  Positioned(
                    top: overlayInset,
                    left: overlayInset,
                    right: overlayInset,
                    bottom: overlayInset,
                    child: workRegister,
                  ),
                if (sidePanel == null &&
                    workRegister == null &&
                    !_showComparison)
                  Positioned(
                    top: 12,
                    right: 12,
                    child: _WorkspaceFloatingActions(
                      chatEnabled: canUseChat,
                      chatSelected: false,
                      settingsSelected: false,
                      onChat: canUseChat ? () => _onTab(2) : null,
                      onSettings: () => _onTab(3),
                    ),
                  ),
                if (sidePanel != null)
                  Positioned(
                    top: 12,
                    right: 12,
                    bottom: 12,
                    width: panelWidth,
                    child: _WorkspaceSidePanel(
                      title: _sidePanel == _WorkspaceSidePanelKind.chat
                          ? 'Чат'
                          : 'Настройки',
                      onClose: () => setState(() => _sidePanel = null),
                      child: sidePanel,
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _WorkspaceFloatingActions extends StatelessWidget {
  final bool chatEnabled;
  final bool chatSelected;
  final bool settingsSelected;
  final VoidCallback? onChat;
  final VoidCallback onSettings;

  const _WorkspaceFloatingActions({
    required this.chatEnabled,
    required this.chatSelected,
    required this.settingsSelected,
    required this.onChat,
    required this.onSettings,
  });

  @override
  Widget build(BuildContext context) {
    Widget action({
      required String tooltip,
      required IconData icon,
      required bool selected,
      required VoidCallback? onPressed,
      required Key key,
    }) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Material(
          color: selected ? const Color(0xF2D7E9EA) : const Color(0xEAF8FAFC),
          elevation: 6,
          shadowColor: const Color(0x55000000),
          shape: const CircleBorder(),
          child: IconButton(
            key: key,
            tooltip: tooltip,
            onPressed: onPressed,
            style: IconButton.styleFrom(
              foregroundColor:
                  selected ? const Color(0xFF195F64) : AppTheme.graphiteSoft,
              disabledForegroundColor: const Color(0xFFB7C0C4),
            ),
            icon: Icon(icon, size: 21),
          ),
        ),
      );
    }

    return KeyedSubtree(
      key: const ValueKey('workspace-floating-actions'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          action(
            key: const ValueKey('workspace-chat'),
            tooltip: chatEnabled ? 'Чат' : 'Чат доступен после входа',
            icon: Icons.chat_bubble_outline_rounded,
            selected: chatSelected,
            onPressed: chatEnabled ? onChat : null,
          ),
          action(
            key: const ValueKey('workspace-settings'),
            tooltip: 'Настройки',
            icon: Icons.tune_rounded,
            selected: settingsSelected,
            onPressed: onSettings,
          ),
        ],
      ),
    );
  }
}

class _WorkspaceSidePanel extends StatelessWidget {
  final String title;
  final VoidCallback onClose;
  final Widget child;

  const _WorkspaceSidePanel({
    required this.title,
    required this.onClose,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      elevation: 18,
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Container(
            height: 48,
            padding: const EdgeInsets.only(left: 16, right: 6),
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: AppTheme.line)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontWeight: FontWeight.w900,
                      color: AppTheme.graphite,
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('close-workspace-side-panel'),
                  tooltip: 'Закрыть',
                  onPressed: onClose,
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}

class _WorkspaceLoading extends StatelessWidget {
  const _WorkspaceLoading();

  @override
  Widget build(BuildContext context) {
    return const Stack(
      children: [
        Positioned.fill(child: WorkspacePhotoBackground()),
        Center(child: CircularProgressIndicator(color: Colors.white)),
      ],
    );
  }
}

class _WorkspaceChoice extends StatelessWidget {
  final String userLabel;
  final String personalPlan;
  final String organizationName;
  final String organizationRole;
  final String organizationPlan;
  final VoidCallback onPersonal;
  final VoidCallback onOrganization;
  final Future<void> Function() onSignOut;

  const _WorkspaceChoice({
    required this.userLabel,
    required this.personalPlan,
    required this.organizationName,
    required this.organizationRole,
    required this.organizationPlan,
    required this.onPersonal,
    required this.onOrganization,
    required this.onSignOut,
  });

  @override
  Widget build(BuildContext context) {
    Widget option({
      required Key key,
      required IconData icon,
      required String title,
      required String subtitle,
      required VoidCallback onPressed,
    }) {
      return SizedBox(
        width: 270,
        height: 126,
        child: FilledButton.tonal(
          key: key,
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.all(20),
            backgroundColor: const Color(0xECF8FAFC),
            foregroundColor: AppTheme.graphite,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: const BorderSide(color: Color(0xCCFFFFFF)),
            ),
          ),
          child: Row(
            children: [
              Icon(icon, size: 30, color: const Color(0xFF267982)),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.graphiteSoft,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.arrow_forward_rounded, size: 20),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      body: Stack(
        children: [
          const Positioned.fill(child: WorkspacePhotoBackground()),
          Positioned.fill(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      userLabel,
                      style: const TextStyle(
                        color: Color(0xFFB9EEF0),
                        fontSize: 13,
                        fontWeight: FontWeight.w900,
                        shadows: [
                          Shadow(color: Colors.black, blurRadius: 10),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Куда войти?',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 34,
                        fontWeight: FontWeight.w900,
                        shadows: [
                          Shadow(color: Colors.black, blurRadius: 16),
                        ],
                      ),
                    ),
                    const SizedBox(height: 22),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 14,
                      runSpacing: 14,
                      children: [
                        option(
                          key: const ValueKey('choose-personal-workspace'),
                          icon: Icons.person_outline_rounded,
                          title: 'Личное пространство',
                          subtitle: 'Тариф: $personalPlan',
                          onPressed: onPersonal,
                        ),
                        option(
                          key: const ValueKey('choose-organization-workspace'),
                          icon: Icons.apartment_rounded,
                          title: organizationName,
                          subtitle: '$organizationRole · $organizationPlan',
                          onPressed: onOrganization,
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextButton.icon(
                      key: const ValueKey('workspace-choice-sign-out'),
                      onPressed: onSignOut,
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white,
                      ),
                      icon: const Icon(Icons.logout_rounded, size: 18),
                      label: const Text('Выйти из аккаунта'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _OrganizationWorkspace extends StatelessWidget {
  final bool canCreateWork;
  final VoidCallback onCreateWork;
  final VoidCallback onContinue;
  final VoidCallback onArchive;

  const _OrganizationWorkspace({
    required this.canCreateWork,
    required this.onCreateWork,
    required this.onContinue,
    required this.onArchive,
  });

  @override
  Widget build(BuildContext context) {
    return _WorkspaceLaunchSurface(
      title: 'Проверка образцов',
      subtitle: 'Выберите работу и продолжайте сравнение.',
      actions: [
        if (canCreateWork)
          FilledButton.icon(
            key: const ValueKey('workspace-create-work'),
            onPressed: onCreateWork,
            icon: const Icon(Icons.add_rounded),
            label: const Text('Новая работа'),
          ),
        FilledButton.tonalIcon(
          key: const ValueKey('workspace-continue-work'),
          onPressed: onContinue,
          icon: const Icon(Icons.fact_check_outlined),
          label: const Text('Проверка'),
        ),
        OutlinedButton.icon(
          key: const ValueKey('workspace-open-archive'),
          onPressed: onArchive,
          icon: const Icon(Icons.archive_outlined),
          label: const Text('Архив'),
          style: OutlinedButton.styleFrom(
            backgroundColor: const Color(0xEAF8FAFC),
            foregroundColor: AppTheme.graphite,
            side: const BorderSide(color: Color(0xCCFFFFFF)),
          ),
        ),
      ],
    );
  }
}

class _PersonalWorkspace extends StatelessWidget {
  final VoidCallback onStartComparison;
  final VoidCallback? onOpenChecks;

  const _PersonalWorkspace(
      {required this.onStartComparison, this.onOpenChecks});

  @override
  Widget build(BuildContext context) {
    return _WorkspaceLaunchSurface(
      title: 'Сравните эталон и образец',
      subtitle: 'Базовая проверка без номера работы и заказчика.',
      actions: [
        FilledButton.icon(
          key: const ValueKey('start-personal-comparison'),
          onPressed: onStartComparison,
          icon: const Icon(Icons.compare_rounded),
          label: const Text('Начать сравнение'),
        ),
        if (onOpenChecks != null)
          OutlinedButton.icon(
              onPressed: onOpenChecks,
              icon: const Icon(Icons.folder_open),
              label: const Text('Проверки и архив')),
      ],
    );
  }
}

class _WorkspaceLaunchSurface extends StatelessWidget {
  final String title;
  final String subtitle;
  final List<Widget> actions;

  const _WorkspaceLaunchSurface({
    required this.title,
    required this.subtitle,
    required this.actions,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        const Positioned.fill(child: WorkspacePhotoBackground()),
        Positioned.fill(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 48),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 38,
                      height: 1.08,
                      fontWeight: FontWeight.w900,
                      shadows: [
                        Shadow(
                          color: Color(0xCC000000),
                          blurRadius: 18,
                          offset: Offset(0, 5),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    subtitle,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Color(0xFFF1F5F9),
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      shadows: [
                        Shadow(color: Color(0xCC000000), blurRadius: 12),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 10,
                    runSpacing: 10,
                    children: actions,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _CustomerWorkspace extends StatelessWidget {
  final VoidCallback? onOpenChat;

  const _CustomerWorkspace({this.onOpenChat});

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        const Positioned.fill(child: WorkspacePhotoBackground()),
        Positioned.fill(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Container(
                constraints: const BoxConstraints(maxWidth: 620),
                padding: const EdgeInsets.all(28),
                decoration: BoxDecoration(
                  color: const Color(0xEAF8FAFC),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: const Color(0xAAFFFFFF)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.forum_outlined,
                      size: 42,
                      color: AppTheme.blue,
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Связь с исполнителем',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                        color: AppTheme.graphite,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Вам видны только те файлы и результаты, '
                      'которые команда отправила в чат.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: AppTheme.graphiteSoft,
                        height: 1.4,
                      ),
                    ),
                    if (onOpenChat != null) ...[
                      const SizedBox(height: 20),
                      FilledButton.icon(
                        key: const ValueKey('customer-open-chat'),
                        onPressed: onOpenChat,
                        icon: const Icon(Icons.chat_bubble_outline_rounded),
                        label: const Text('Открыть чат'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
