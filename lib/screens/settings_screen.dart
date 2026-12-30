import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../capabilities/storage/storage.dart';
import '../capabilities/storage/domain/cloud_file_sharing.dart';
import '../config/app_theme.dart';
import '../config/app_config.dart';
import '../features/auth/auth.dart';
import '../features/billing/billing.dart';
import '../features/capture/capture.dart';
import '../features/chat/chat.dart';
import '../features/color_analysis/color_analysis.dart';
import '../features/organization/organization.dart';
import '../features/organization/domain/enterprise_connection.dart';
import '../features/organization/presentation/enterprise_connections_panel.dart';
import '../features/production/production.dart';
import '../features/print_proofing/print_proofing.dart';
import '../features/print_proofing/presentation/print_condition_draft_dialog.dart';
import '../services/calibration_settings_service.dart';
import '../features/protocols/protocols.dart';
import '../services/compare_settings_service.dart';
import '../services/ocr_service.dart';
import '../widgets/auth_text_field.dart';
import '../widgets/xp_widgets.dart';
import 'camera_calibration_screen.dart';

enum _TeamDraftAction { invite, clear }

enum _TeamAction { edit, resendInvitation, cancelInvitation, remove }

enum _CustomerDraftAction {
  save,
  invite,
  saveWithoutRepresentative,
  clear,
}

enum _CustomerAction {
  edit,
  editRepresentative,
  addRepresentative,
  linkExistingRepresentative,
  resendInvitation,
  cancelInvitation,
  openJobs,
  archive,
  restore,
}

enum _OrganizationWorkspace { members, chatTeams, customers }

enum _PrintConditionAction { archive, restore, deletePermanently }

class SettingsScreen extends StatefulWidget {
  final EntitlementSnapshot entitlements;
  final OrganizationAccess organizationAccess;
  final Future<void> Function() onAccessChanged;
  final int initialSection;
  final OrganizationAdministrationService? organizationAdministrationService;
  final CustomerDirectoryService? customerDirectoryService;
  final AccountProfileService? accountProfileService;
  final CloudStorage? cloudStorage;
  final CloudSharingProfile? cloudSharingProfile;
  final EnterpriseConnectionService? enterpriseConnectionService;
  final StorageSettingsScope? storageSettingsScope;
  final PaymentService? paymentService;
  final CheckUsageService? checkUsageService;
  final PrintConditionService? printConditionService;
  final PrintConditionService? personalPrintConditionService;
  final ChatRepository? chatRepository;
  final int checkUsageRevision;
  final String historyOwnerId;
  final Future<void> Function()? onChangeWorkspace;
  final Future<void> Function()? onSignOut;
  final Future<void> Function()? onStorageChanged;

  const SettingsScreen({
    super.key,
    required this.entitlements,
    required this.organizationAccess,
    required this.onAccessChanged,
    this.initialSection = 1,
    this.organizationAdministrationService,
    this.customerDirectoryService,
    this.accountProfileService,
    this.cloudStorage,
    this.cloudSharingProfile,
    this.enterpriseConnectionService,
    this.storageSettingsScope,
    this.paymentService,
    this.checkUsageService,
    this.printConditionService,
    this.personalPrintConditionService,
    this.chatRepository,
    this.checkUsageRevision = 0,
    this.historyOwnerId = 'guest',
    this.onChangeWorkspace,
    this.onSignOut,
    this.onStorageChanged,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  int _section = 1;
  String? _cloudShareEmail;
  final _cameraScreenKey = GlobalKey<CameraCalibrationScreenState>();
  bool _notify = true;
  final String _cameraMode = 'Встроенная камера ноутбука';
  final String _captureResolution = '3840 x 2160';
  CalibrationPointSettings _calibrationSettings =
      CalibrationPointSettings.defaults;
  CompareSettings _compareSettings = CompareSettings.defaults;
  ColorMeasurementSettings _colorMeasurementSettings =
      ColorMeasurementSettings.defaults;
  CameraCaptureSettings _cameraCaptureSettings = CameraCaptureSettings.defaults;
  StorageSettings _storageSettings = StorageSettings.defaults;
  CloudConnection _cloudConnection = CloudConnection.disconnected;
  bool _cloudConnectionChecking = false;
  final _organizationNameCtrl = TextEditingController();
  final _accountNicknameCtrl = TextEditingController();
  final _accountDisplayNameCtrl = TextEditingController();
  final _memberEmailCtrl = TextEditingController();
  final _memberNicknameCtrl = TextEditingController();
  final _memberDisplayNameCtrl = TextEditingController();
  final _customerCodeCtrl = TextEditingController();
  final _customerNameCtrl = TextEditingController();
  final _customerRepresentativeEmailCtrl = TextEditingController();
  final _customerRepresentativeNicknameCtrl = TextEditingController();
  final _customerRepresentativeDisplayNameCtrl = TextEditingController();
  final _billingEmailCtrl = TextEditingController();
  final _billingLegalNameCtrl = TextEditingController();
  final _billingCountryCtrl = TextEditingController();
  final _billingTaxIdCtrl = TextEditingController();
  final _billingAddressCtrl = TextEditingController();
  List<OrganizationParticipant> _organizationParticipants = const [];
  List<OrganizationCustomer> _organizationCustomers = const [];
  List<ChatThread> _organizationChatTeams = const [];
  List<ChatContact> _organizationChatContacts = const [];
  List<OrganizationCustomerRequest> _customerRequests = const [];
  OrganizationRole _selectedMemberRole = OrganizationRole.employee;
  Set<OrganizationMemberFunction> _selectedMemberFunctions = {
    OrganizationMemberFunction.inspectionSpecialist,
  };
  bool _organizationBusy = false;
  bool _chatTeamsBusy = false;
  bool _accountProfileLoading = false;
  bool _accountProfileSaving = false;
  bool _accountProfileLoaded = false;
  bool _accountProfileDirty = false;
  AccountProfile? _accountProfile;
  bool _customerBusy = false;
  bool _customerDirectoryAvailable = true;
  String? _customerDirectoryError;
  String? _customerRequestsError;
  String? _editingCustomerId;
  bool _customerDraftForRepresentative = false;
  String? _customerRequestBeingCreatedId;
  String? _selectedCustomerManagerId;
  String? _selectedCustomerUserId;
  bool _showArchivedCustomers = false;
  _OrganizationWorkspace _organizationWorkspace =
      _OrganizationWorkspace.members;
  BillingScope _billingScope = BillingScope.personal;
  PlanTier _billingPlan = PlanTier.pro;
  BillingPeriod _billingPeriod = BillingPeriod.month;
  BillingQuote? _billingQuote;
  bool _billingLoading = false;
  bool _billingProfileSaving = false;
  bool _billingActivating = false;
  String? _billingError;
  CheckUsageSnapshot? _checkUsage;
  bool _checkUsageLoading = false;
  String? _checkUsageError;
  List<PrintCondition> _printConditions = const [];
  bool _printConditionsLoading = false;
  int _printConditionsRequest = 0;
  bool _canManagePrintConditions = false;
  bool _canAdministerPrintConditions = false;
  bool _showArchivedPrintConditions = false;
  String? _printConditionsError;

  StorageSettingsScope get _storageScope {
    final explicit = widget.storageSettingsScope;
    if (explicit != null) return explicit;
    final organizationId = widget.organizationAccess.organizationId;
    if (organizationId != null && organizationId.isNotEmpty) {
      return StorageSettingsScope.organization(organizationId);
    }
    if (widget.historyOwnerId != 'guest' &&
        widget.historyOwnerId.trim().isNotEmpty) {
      return StorageSettingsScope.personal(widget.historyOwnerId);
    }
    return const StorageSettingsScope.guest();
  }

  static const _sections = {
    0: _SettingsSection('Аккаунт', 'профиль пользователя'),
    1: _SettingsSection('Доступ', 'план, роль и лимиты'),
    2: _SettingsSection('Тариф и оплата', 'срок, сумма и реквизиты'),
    3: _SettingsSection('Организация', 'команда и заказчики'),
    4: _SettingsSection('Камера', 'профили рабочих мест'),
    5: _SettingsSection('Калибровка', 'точки, лупа и магнит'),
    6: _SettingsSection('Цвет', 'CMYK точки и Delta E'),
    7: _SettingsSection('Условия печати', 'машина, материал и профиль'),
    9: _SettingsSection('Штрихкоды', 'EAN, QR, DataMatrix'),
    10: _SettingsSection('Проверка', 'уровни анализа'),
    11: _SettingsSection('Хранение', 'история и облако'),
  };

  // Keep the original section indices stable for callers and for save/reset.
  static const _groups = [
    _SettingsGroup('Аккаунт и доступ', [0, 1, 2]),
    _SettingsGroup('Организация', [3]),
    _SettingsGroup('Камера и калибровка', [4, 5]),
    _SettingsGroup('Контроль печати', [6, 7, 9, 10]),
    _SettingsGroup('Хранение', [11]),
  ];

  int get _activeGroup =>
      _groups.indexWhere((group) => group.sections.contains(_section));

  @override
  void initState() {
    super.initState();
    // A legacy link to densities now opens the single print profile editor.
    final initialSection =
        widget.initialSection == 8 ? 7 : widget.initialSection;
    if (_sections.containsKey(initialSection)) {
      _section = initialSection;
    }
    _loadCalibrationSettings();
    _loadCompareSettings();
    _loadColorMeasurementSettings();
    _loadCameraCaptureSettings();
    _loadStorageSettings();
    _loadCloudConnection();
    _loadCheckUsage();
    _billingScope = _defaultBillingScope();
    if (_section == 2) _loadBillingData();
    if (_section == 7) _loadPrintConditions();
  }

  @override
  void dispose() {
    _organizationNameCtrl.dispose();
    _accountNicknameCtrl.dispose();
    _accountDisplayNameCtrl.dispose();
    _memberEmailCtrl.dispose();
    _memberNicknameCtrl.dispose();
    _memberDisplayNameCtrl.dispose();
    _customerCodeCtrl.dispose();
    _customerNameCtrl.dispose();
    _customerRepresentativeEmailCtrl.dispose();
    _customerRepresentativeNicknameCtrl.dispose();
    _customerRepresentativeDisplayNameCtrl.dispose();
    _billingEmailCtrl.dispose();
    _billingLegalNameCtrl.dispose();
    _billingCountryCtrl.dispose();
    _billingTaxIdCtrl.dispose();
    _billingAddressCtrl.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.historyOwnerId != widget.historyOwnerId ||
        oldWidget.entitlements.plan != widget.entitlements.plan ||
        oldWidget.organizationAccess.organizationId !=
            widget.organizationAccess.organizationId ||
        oldWidget.organizationAccess.role != widget.organizationAccess.role) {
      _printConditionsRequest++;
      _printConditions = const [];
      _canManagePrintConditions = false;
      _canAdministerPrintConditions = false;
      _printConditionsLoading = false;
      _printConditionsError = null;
      _showArchivedPrintConditions = false;
      if (_section == 7) _loadPrintConditions();
    }
    if (oldWidget.organizationAccess.role != widget.organizationAccess.role) {
      final assignable = OrganizationAdministrationPolicy.assignableRoles(
        widget.organizationAccess.role,
      );
      if (assignable.isNotEmpty && !assignable.contains(_selectedMemberRole)) {
        _selectedMemberRole = assignable.first;
      }
    }
    if (oldWidget.cloudStorage != widget.cloudStorage) {
      _loadCloudConnection();
    }
    if (oldWidget.checkUsageService != widget.checkUsageService ||
        oldWidget.checkUsageRevision != widget.checkUsageRevision) {
      _loadCheckUsage();
    }
    if (oldWidget.organizationAccess.organizationId !=
            widget.organizationAccess.organizationId ||
        oldWidget.organizationAccess.role != widget.organizationAccess.role) {
      _loadStorageSettings();
      final nextScope = _defaultBillingScope();
      if (_billingScope != nextScope &&
          !_canUseOrganizationBilling(_billingScope)) {
        _billingScope = nextScope;
        _billingQuote = null;
      }
    }
  }

  Future<void> _loadCheckUsage() async {
    final service = widget.checkUsageService;
    if (service == null) return;
    setState(() {
      _checkUsageLoading = true;
      _checkUsageError = null;
    });
    try {
      final usage = await service.load();
      if (!mounted) return;
      setState(() => _checkUsage = usage);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _checkUsage = null;
        _checkUsageError = 'не удалось получить';
      });
    } finally {
      if (mounted) setState(() => _checkUsageLoading = false);
    }
  }

  OrganizationAdministrationService get _organizationService =>
      widget.organizationAdministrationService ??
      SupabaseOrganizationAdministrationService(Supabase.instance.client);

  CustomerDirectoryService get _customerService =>
      widget.customerDirectoryService ??
      SupabaseCustomerDirectoryService(Supabase.instance.client);

  AccountProfileService get _accountService =>
      widget.accountProfileService ??
      SupabaseAccountProfileService(Supabase.instance.client);

  PaymentService get _paymentService =>
      widget.paymentService ?? SupabasePaymentService(Supabase.instance.client);

  Future<void> _loadAccountProfile({bool force = false}) async {
    if (_accountProfileLoading || (_accountProfileLoaded && !force)) return;
    setState(() => _accountProfileLoading = true);
    try {
      final profile = await _accountService.loadCurrentProfile();
      if (!mounted) return;
      setState(() {
        _accountProfile = profile;
        _accountProfileLoaded = true;
        _accountProfileDirty = false;
        _accountNicknameCtrl.text = profile.nickname;
        _accountDisplayNameCtrl.text = profile.displayName;
      });
    } catch (error) {
      if (!mounted) return;
      xpDlg(
        context,
        'Профиль недоступен',
        error is AccountProfileException
            ? error.message
            : 'Не удалось загрузить профиль. Проверьте подключение к Supabase.',
      );
    } finally {
      if (mounted) setState(() => _accountProfileLoading = false);
    }
  }

  Future<void> _saveAccountProfile() async {
    final nickname = _accountNicknameCtrl.text.trim().toLowerCase();
    final displayName = _accountDisplayNameCtrl.text.trim();
    if (!RegExp(r'^[a-z0-9_]{3,24}$').hasMatch(nickname)) {
      xpDlg(
        context,
        'Проверьте ник',
        'Ник: 3–24 символа, только латиница, цифры и подчёркивание.',
      );
      return;
    }
    if (displayName.length > 80) {
      xpDlg(
        context,
        'Проверьте имя',
        'Имя должно содержать не более 80 символов.',
      );
      return;
    }

    setState(() => _accountProfileSaving = true);
    try {
      final profile = await _accountService.saveCurrentProfile(
        nickname: nickname,
        displayName: displayName,
      );
      if (!mounted) return;
      setState(() {
        _accountProfile = profile;
        _accountProfileLoaded = true;
        _accountProfileDirty = false;
        _accountNicknameCtrl.text = profile.nickname;
        _accountDisplayNameCtrl.text = profile.displayName;
      });
      await widget.onAccessChanged();
      if (!mounted) return;
      xpDlg(
        context,
        'Профиль сохранён',
        'Ник ${profile.nickname} будет использоваться в организации, протоколах и чате.',
      );
    } catch (error) {
      if (!mounted) return;
      xpDlg(
        context,
        'Не удалось сохранить профиль',
        error is AccountProfileException
            ? error.message
            : 'Проверьте подключение к Supabase и повторите.',
      );
    } finally {
      if (mounted) setState(() => _accountProfileSaving = false);
    }
  }

  Future<void> _changePassword() async {
    final changed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ChangePasswordDialog(
        accountService: _accountService,
      ),
    );

    if (changed == true && mounted) {
      xpDlg(
        context,
        'Пароль изменён',
        'Новый пароль сохранён. Текущий вход остаётся активным.',
      );
    }
  }

  Future<void> _loadCalibrationSettings() async {
    final settings = await CalibrationSettingsService.load();
    if (mounted) setState(() => _calibrationSettings = settings);
  }

  Future<void> _loadCompareSettings() async {
    final settings = await CompareSettingsService.load();
    if (mounted) setState(() => _compareSettings = settings);
  }

  Future<void> _loadColorMeasurementSettings() async {
    final settings = await ColorMeasurementSettingsService.load();
    if (mounted) setState(() => _colorMeasurementSettings = settings);
  }

  Future<void> _loadCameraCaptureSettings() async {
    final settings = await CameraCaptureSettingsService.load();
    if (mounted) setState(() => _cameraCaptureSettings = settings);
  }

  Future<void> _loadStorageSettings() async {
    final settings = await StorageSettingsService.load(scope: _storageScope);
    if (mounted) setState(() => _storageSettings = settings);
  }

  Future<void> _loadCloudConnection() async {
    if (widget.cloudSharingProfile != null) {
      try {
        final email = await widget.cloudSharingProfile!.loadEmail();
        if (mounted) setState(() => _cloudShareEmail = email);
      } catch (_) {
        /* Archive connection remains independent of group sharing. */
      }
    }
    final storage = widget.cloudStorage;
    if (storage == null) {
      if (mounted) {
        setState(() => _cloudConnection = CloudConnection.disconnected);
      }
      return;
    }
    final connection = await storage.connection();
    if (mounted) {
      setState(() {
        _cloudConnection = connection;
        if (_storageScope.type == StorageWorkspaceType.organization) {
          final connected =
              connection.state == CloudConnectionState.connected &&
                  storage.location == AssetStorageLocation.organizationDrive;
          if (!connected &&
              connection.state == CloudConnectionState.connected) {
            _cloudConnection = CloudConnection.disconnected;
          }
          // Connection availability is independent of the chosen destination.
          // Preserve the choice when the server is temporarily unreachable.
        }
      });
    }
  }

  Future<void> _checkCloudConnection() async {
    final storage = widget.cloudStorage;
    if (storage == null || _cloudConnectionChecking) return;
    setState(() => _cloudConnectionChecking = true);
    var connection = await storage.connect();
    if (!mounted) return;
    if (_storageScope.type == StorageWorkspaceType.organization &&
        storage.location != AssetStorageLocation.organizationDrive) {
      connection = CloudConnection.disconnected;
    }
    setState(() {
      _cloudConnection = connection;
      _cloudConnectionChecking = false;
      if (connection.state == CloudConnectionState.connected) {
        _storageSettings = _storageSettings.copyWith(
          primaryLocation: storage.location,
          syncProtocolMetadata: true,
          syncPreviews: true,
          syncOriginals: true,
        );
      }
    });
    if (connection.state == CloudConnectionState.connected) {
      await _saveStoragePreferences();
      await widget.onStorageChanged?.call();
      if (!mounted) return;
      if (storage.location == AssetStorageLocation.googleDrive &&
          widget.cloudSharingProfile != null &&
          (connection.accountLabel?.contains('@') ?? false)) {
        await _configureCloudSharing();
        return;
      }
      final providerName = storage.location == AssetStorageLocation.googleDrive
          ? 'Google Drive'
          : storage.location == AssetStorageLocation.organizationDrive
              ? 'Сервер предприятия'
              : 'Supabase Storage';
      xpDlg(
        context,
        'Облако доступно',
        '$providerName подключён для '
            '${connection.accountLabel ?? 'текущего пользователя'}. '
            'Подключение сохранено. Новые проверки будут сохраняться в нём. '
            'В чате можно выбирать файлы из этого облака.',
      );
    } else {
      xpDlg(
        context,
        'Облако недоступно',
        connection.errorMessage ?? 'Не удалось открыть приватное хранилище.',
      );
    }
  }

  Future<void> _configureCloudSharing() async {
    final profile = widget.cloudSharingProfile;
    final email = _cloudConnection.accountLabel;
    if (profile == null || email == null || !email.contains('@')) return;
    final allow = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
              title: const Text('Google Drive подключён'),
              content: Text(
                  '$email\n\nРазрешить получать файлы в группах через этот Google-аккаунт? Его адрес будет виден участникам ваших групп для предоставления доступа. Для получения файлов будет использоваться этот адрес.'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(dialogContext, false),
                    child: const Text('Только хранение')),
                FilledButton(
                    key: const ValueKey('enable-cloud-group-files'),
                    onPressed: () => Navigator.pop(dialogContext, true),
                    child: const Text('Получать файлы в группах'))
              ],
            ));
    if (!mounted || allow == null) return;
    try {
      await profile.publishEmail(allow ? email : null);
      if (mounted) setState(() => _cloudShareEmail = allow ? email : null);
    } catch (_) {
      if (mounted) {
        await xpDlg(context, 'Не удалось сохранить доступ',
            'Хранилище подключено. Настройку получения файлов повторите позже.');
      }
    }
  }

  Future<void> _disableCloudSharing() async {
    try {
      await widget.cloudSharingProfile?.publishEmail(null);
      if (mounted) setState(() => _cloudShareEmail = null);
    } catch (_) {
      if (mounted) {
        await xpDlg(context, 'Не удалось выключить получение файлов',
            'Проверьте соединение и повторите.');
      }
    }
  }

  Future<void> _disconnectCloudConnection() async {
    final storage = widget.cloudStorage;
    if (storage == null || _cloudConnectionChecking) return;
    setState(() => _cloudConnectionChecking = true);
    try {
      await widget.cloudSharingProfile?.publishEmail(null);
      await storage.disconnect();
      if (!mounted) return;
      setState(() {
        _cloudConnection = CloudConnection.disconnected;
        _cloudShareEmail = null;
        _storageSettings = StorageSettings.defaultsFor(_storageScope);
      });
      await _saveStoragePreferences();
      await widget.onStorageChanged?.call();
    } catch (_) {
      if (mounted) {
        await xpDlg(context, 'Не удалось отключить',
            'Проверьте соединение и повторите.');
      }
    } finally {
      if (mounted) setState(() => _cloudConnectionChecking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (_, constraints) {
      final compact = constraints.maxWidth < 900;
      if (compact) {
        return Column(children: [
          _groupStrip(),
          Expanded(child: _groupBody()),
        ]);
      }
      return Row(children: [
        SizedBox(width: 252, child: _groupSidebar()),
        Expanded(child: _groupBody()),
      ]);
    });
  }

  Widget _groupSidebar() {
    return Container(
      key: const ValueKey('settings-groups-desktop'),
      decoration: const BoxDecoration(
        color: AppTheme.surfaceMuted,
        border: Border(right: BorderSide(color: AppTheme.line)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(14, 14, 14, 8),
          child: Text('Разделы',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900)),
        ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.all(8),
            itemCount: _groups.length,
            separatorBuilder: (_, __) => const SizedBox(height: 7),
            itemBuilder: (_, i) => _groupTile(i),
          ),
        ),
      ]),
    );
  }

  Widget _groupStrip() {
    return Container(
      key: const ValueKey('settings-groups-mobile'),
      color: AppTheme.surfaceMuted,
      padding: const EdgeInsets.all(8),
      child: LayoutBuilder(builder: (_, constraints) {
        final columns = constraints.maxWidth >= 600
            ? 5
            : constraints.maxWidth >= 460
                ? 3
                : 2;
        const gap = 6.0;
        final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (var i = 0; i < _groups.length; i++)
              SizedBox(width: width, child: _groupTile(i, compact: true)),
          ],
        );
      }),
    );
  }

  Widget _groupTile(int index, {bool compact = false}) {
    final group = _groups[index];
    final selected = _activeGroup == index;
    return Semantics(
      key: ValueKey('settings-group-$index'),
      selected: selected,
      button: true,
      child: InkWell(
        onTap: () => _selectSection(selected ? _section : group.sections.first),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          constraints: BoxConstraints(minHeight: compact ? 46 : 52),
          alignment: compact ? Alignment.center : Alignment.centerLeft,
          padding:
              EdgeInsets.symmetric(horizontal: compact ? 8 : 12, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? AppTheme.surface : const Color(0xFFE8EDEF),
            border: Border.all(color: selected ? AppTheme.blue : AppTheme.line),
            borderRadius: BorderRadius.circular(14),
            boxShadow: selected ? AppTheme.shadowSubtle : null,
          ),
          child: Text(group.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: compact ? TextAlign.center : TextAlign.start,
              style:
                  const TextStyle(fontSize: 12, fontWeight: FontWeight.w900)),
        ),
      ),
    );
  }

  Future<void> _selectSection(int index) async {
    if (_section == 4 && index != 4) {
      final canLeave =
          await _cameraScreenKey.currentState?.confirmLeave() ?? true;
      if (!canLeave || !mounted) return;
    }
    setState(() => _section = index);
    if (index == 0) {
      _loadAccountProfile();
    } else if (index == 1) {
      _loadCheckUsage();
    } else if (index == 2) {
      _loadBillingData();
    } else if (index == 3) {
      _loadOrganizationMembers();
      _loadCustomerDirectory();
      _loadOrganizationChatTeams();
    } else if (index == 7) {
      _loadPrintConditions();
    }
  }

  Widget _groupBody() {
    final group = _groups[_activeGroup];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (group.sections.length > 1)
          Container(
            decoration: const BoxDecoration(
              color: AppTheme.surface,
              border: Border(bottom: BorderSide(color: AppTheme.line)),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Wrap(
              key: const ValueKey('settings-internal-tabs'),
              spacing: 6,
              runSpacing: 0,
              children: [
                for (final index in group.sections)
                  Tooltip(
                    message: _sections[index]!.subtitle,
                    child: ChoiceChip(
                      key: ValueKey('settings-tab-$index'),
                      label: Text(_sections[index]!.title),
                      selected: _section == index,
                      showCheckmark: false,
                      selectedColor: AppTheme.surfaceMuted,
                      side: BorderSide(
                          color: _section == index
                              ? AppTheme.blue
                              : AppTheme.line),
                      onSelected: (_) => _selectSection(index),
                    ),
                  ),
              ],
            ),
          ),
        Expanded(child: _sectionBody()),
      ],
    );
  }

  Widget _sectionBody() {
    if (_section == 4) {
      return CameraCalibrationScreen(
        key: _cameraScreenKey,
        captureSettings: _cameraCaptureSettings,
        cameraName: _cameraMode,
        resolution: _captureResolution,
        onClose: () => setState(() => _section = 1),
      );
    }
    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_section == 0) _accountSection(),
                if (_section == 1) _accessSection(),
                if (_section == 2) _billingSection(),
                if (_section == 3) _organizationSection(),
                if (_section == 5) _calibrationSection(),
                if (_section == 6) _colorSection(),
                if (_section == 7) _printConditionsSection(),
                if (_section == 9) _barcodeSection(),
                if (_section == 10) _inspectionSection(),
                if (_section == 11) _storageSection(),
              ],
            ),
          ),
        ),
        if (_section > 3 && _section != 7)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
            decoration: const BoxDecoration(
              color: AppTheme.surface,
              border: Border(
                top: BorderSide(color: AppTheme.line),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (_canResetSection) ...[
                  XpBtn(label: 'Сбросить', onPressed: _resetSettings),
                  const SizedBox(width: 8),
                ],
                XpBtn(
                  label: 'Сохранить',
                  primary: true,
                  onPressed: () => _saveSettings(),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _accountSection() {
    final email = _accountProfile?.email ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _settingsPanel(
          title: 'Аккаунт и организация',
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _infoRow('Email', email.isEmpty ? 'не указан' : email),
            const SizedBox(height: 8),
            TextField(
              controller: _accountNicknameCtrl,
              enabled: !_accountProfileLoading && !_accountProfileSaving,
              autocorrect: false,
              enableSuggestions: false,
              onChanged: (_) => setState(() => _accountProfileDirty = true),
              decoration: const InputDecoration(
                labelText: 'Ник',
                hintText: 'например printer_ivan',
                helperText: '3–24 символа: латиница, цифры и подчёркивание',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _accountDisplayNameCtrl,
              enabled: !_accountProfileLoading && !_accountProfileSaving,
              onChanged: (_) => setState(() => _accountProfileDirty = true),
              decoration: const InputDecoration(
                labelText: 'Имя',
                hintText: 'необязательно',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            if (widget.entitlements.usesOrganizationPlan)
              _infoRow('Личный план', widget.entitlements.personalPlan.label),
            _infoRow(
              widget.entitlements.usesOrganizationPlan
                  ? 'Рабочий план'
                  : 'План',
              widget.entitlements.plan.label,
            ),
            _infoRow(
                'Роль',
                widget.organizationAccess.organizationId == null &&
                        widget.entitlements.plan == PlanTier.pro
                    ? 'Пользователь Pro'
                    : widget.organizationAccess.role.label),
            _infoRow(
              'Организация',
              widget.organizationAccess.organizationName ??
                  'личное пространство',
            ),
            if (widget.organizationAccess.organizationId != null)
              _infoRow(
                'ID организации',
                widget.organizationAccess.organizationId!,
              ),
            const SizedBox(height: 16),
            LayoutBuilder(
              builder: (context, constraints) {
                final save = FilledButton.icon(
                  key: const ValueKey('save-account-profile'),
                  onPressed: _accountProfileLoading ||
                          _accountProfileSaving ||
                          !_accountProfileDirty
                      ? null
                      : _saveAccountProfile,
                  icon: _accountProfileSaving
                      ? const SizedBox.square(
                          dimension: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.save_outlined),
                  label: Text(
                    _accountProfileSaving
                        ? 'Сохранение…'
                        : 'Сохранить изменения',
                  ),
                );
                final password = OutlinedButton.icon(
                  key: const ValueKey('open-password-change'),
                  onPressed: _changePassword,
                  icon: const Icon(Icons.lock_reset),
                  label: const Text('Изменить пароль'),
                );
                final signOut = OutlinedButton.icon(
                  key: const ValueKey('sign-out-account'),
                  onPressed: widget.onSignOut,
                  icon: const Icon(Icons.logout_rounded),
                  label: const Text('Выйти'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF9F2D27),
                    side: const BorderSide(color: Color(0xFFD9AAA6)),
                  ),
                );
                final changeWorkspace = OutlinedButton.icon(
                  key: const ValueKey('change-workspace'),
                  onPressed: widget.onChangeWorkspace,
                  icon: const Icon(Icons.swap_horiz_rounded),
                  label: const Text('Сменить пространство'),
                );
                final actions = <Widget>[
                  save,
                  password,
                  if (widget.onChangeWorkspace != null) changeWorkspace,
                  if (widget.onSignOut != null) signOut,
                ];
                if (constraints.maxWidth < 520) {
                  return Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: actions,
                  );
                }
                return Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: actions,
                );
              },
            ),
          ]),
        ),
      ],
    );
  }

  Widget _accessSection() {
    final checksLimit = widget.entitlements.limit(UsageLimit.checksPerDay);
    final referencesLimit =
        widget.entitlements.limit(UsageLimit.savedReferences);
    final seatsLimit = widget.entitlements.limit(UsageLimit.organizationSeats);
    final customerSeatsLimit =
        widget.entitlements.limit(UsageLimit.customerRepresentativeSeats);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _settingsPanel(
        title: 'Текущий доступ',
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _infoRow('Источник', _accessSourceLabel()),
          _infoRow(
            'Область тарифа',
            widget.entitlements.usesOrganizationPlan
                ? 'организация'
                : 'личный профиль',
          ),
          if (widget.entitlements.usesOrganizationPlan)
            _infoRow('Личный план', widget.entitlements.personalPlan.label),
          _infoRow(
            widget.entitlements.usesOrganizationPlan ? 'Рабочий план' : 'План',
            widget.entitlements.plan.label,
          ),
          if (widget.entitlements.usesFallbackPlan)
            _infoRow(
              'Тариф по подписке',
              widget.entitlements.configuredPlan.label,
            ),
          _infoRow('Статус', _accessStatusLabel()),
          if (widget.entitlements.usesFallbackPlan) ...[
            const SizedBox(height: 8),
            _notePanel(
              'Платный тариф неактивен. До его продления '
              'применяются возможности тарифа «Старт».',
            ),
          ],
          _infoRow('Роль', widget.organizationAccess.role.label),
          _infoRow(
            'Организация',
            widget.organizationAccess.organizationName ?? 'личное пространство',
          ),
          _infoRow('Область роли', widget.organizationAccess.role.scopeLabel),
          _infoRow(
            'Проверок/день',
            checksLimit == null ? 'без ограничения' : '$checksLimit',
          ),
          if (widget.checkUsageService != null)
            _infoRow('Использовано сегодня', _checkUsageLabel()),
          _infoRow(
            'Эталонов',
            referencesLimit == null ? 'без ограничения' : '$referencesLimit',
          ),
          if (widget.organizationAccess.organizationId != null) ...[
            _infoRow(
              'Мест в команде',
              seatsLimit == null ? 'без ограничения' : '$seatsLimit',
            ),
            _infoRow(
              'Представителей заказчиков',
              customerSeatsLimit == null
                  ? 'без ограничения'
                  : '$customerSeatsLimit',
            ),
          ],
          if (_canManageBilling)
            XpBtn(
              label: 'Открыть тариф и оплату',
              primary: true,
              onPressed: () {
                setState(() => _section = 2);
                _loadBillingData();
              },
            )
          else
            _notePanel(
              'Оплатой рабочего тарифа управляет владелец организации.',
            ),
        ]),
      ),
      const SizedBox(height: 10),
      _settingsPanel(
        title: 'Возможности плана',
        child: _table(
          headers: const ['Возможность', 'План'],
          rows: ProductCapability.values
              .map((capability) => [
                    _capabilityLabel(capability),
                    widget.entitlements.allows(capability)
                        ? 'Разрешено планом'
                        : 'Не входит',
                  ])
              .toList(),
        ),
      ),
      const SizedBox(height: 10),
      _settingsPanel(
        title: 'Права роли',
        child: _table(
          headers: const ['Действие', 'Разрешение'],
          rows: OrganizationPermission.values
              .map((permission) => [
                    _permissionLabel(permission),
                    widget.organizationAccess.allows(permission)
                        ? 'Разрешено'
                        : 'Запрещено',
                  ])
              .toList(),
        ),
      ),
      const SizedBox(height: 10),
      _settingsPanel(
        title: 'Функции в конкретной работе',
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _table(
            headers: const ['Функция', 'Рабочие действия'],
            rows: JobFunction.values
                .map((function) => [
                      function.label,
                      _jobFunctionDescription(function),
                    ])
                .toList(),
          ),
          const SizedBox(height: 8),
          _notePanel(
            'Функция не является ролью организации. Сотруднику можно назначить несколько функций отдельно в каждой работе. Заказчик получает только просмотр, согласование и чат своей работы.',
          ),
        ]),
      ),
    ]);
  }

  BillingScope _defaultBillingScope() {
    return widget.organizationAccess.role == OrganizationRole.owner &&
            widget.organizationAccess.organizationId != null
        ? BillingScope.organization
        : BillingScope.personal;
  }

  bool _canUseOrganizationBilling(BillingScope scope) {
    if (scope == BillingScope.personal) return true;
    return widget.organizationAccess.role == OrganizationRole.owner &&
        widget.organizationAccess.organizationId != null;
  }

  bool get _canManageBilling =>
      widget.organizationAccess.allows(OrganizationPermission.manageBilling);

  String? get _billingOrganizationId =>
      _billingScope == BillingScope.organization
          ? widget.organizationAccess.organizationId
          : null;

  Future<void> _loadBillingData() async {
    if (_billingLoading || !_canManageBilling) return;
    if (!_canUseOrganizationBilling(_billingScope)) {
      _billingScope = BillingScope.personal;
    }
    final requestedScope = _billingScope;
    final requestedOrganization = _billingOrganizationId;
    setState(() {
      _billingLoading = true;
      _billingError = null;
    });
    try {
      final quote = await _paymentService.quote(
        plan: _billingPlan,
        period: _billingPeriod,
      );
      final profile = await _paymentService.loadProfile(
        scope: requestedScope,
        organizationId: requestedOrganization,
      );
      if (!mounted || requestedScope != _billingScope) return;
      setState(() {
        _billingQuote = quote;
        _billingEmailCtrl.text = profile.billingEmail;
        _billingLegalNameCtrl.text = profile.legalName;
        _billingCountryCtrl.text = profile.countryCode;
        _billingTaxIdCtrl.text = profile.taxId;
        _billingAddressCtrl.text = profile.billingAddress;
      });
    } catch (error) {
      if (!mounted || requestedScope != _billingScope) return;
      setState(() {
        _billingQuote = null;
        _billingError = _billingErrorMessage(error);
      });
    } finally {
      if (mounted && requestedScope == _billingScope) {
        setState(() => _billingLoading = false);
      }
    }
  }

  Future<void> _reloadBillingQuote() async {
    final requestedPlan = _billingPlan;
    final requestedPeriod = _billingPeriod;
    setState(() {
      _billingLoading = true;
      _billingQuote = null;
      _billingError = null;
    });
    try {
      final quote = await _paymentService.quote(
        plan: requestedPlan,
        period: requestedPeriod,
      );
      if (!mounted ||
          requestedPlan != _billingPlan ||
          requestedPeriod != _billingPeriod) {
        return;
      }
      setState(() => _billingQuote = quote);
    } catch (error) {
      if (!mounted) return;
      setState(() => _billingError = _billingErrorMessage(error));
    } finally {
      if (mounted &&
          requestedPlan == _billingPlan &&
          requestedPeriod == _billingPeriod) {
        setState(() => _billingLoading = false);
      }
    }
  }

  Future<void> _changeBillingScope(BillingScope scope) async {
    if (!_canUseOrganizationBilling(scope) || scope == _billingScope) return;
    setState(() {
      _billingScope = scope;
      _billingQuote = null;
      _billingError = null;
    });
    await _loadBillingData();
  }

  Future<void> _saveBillingProfile() async {
    final email = _billingEmailCtrl.text.trim().toLowerCase();
    final country = _billingCountryCtrl.text.trim().toUpperCase();
    if (email.isNotEmpty &&
        !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      xpDlg(context, 'Реквизиты', 'Введите корректный email для счетов.');
      return;
    }
    if (country.isNotEmpty && !RegExp(r'^[A-Z]{2}$').hasMatch(country)) {
      xpDlg(context, 'Реквизиты',
          'Код страны: две латинские буквы, например DE.');
      return;
    }

    setState(() => _billingProfileSaving = true);
    try {
      await _paymentService.saveProfile(
        scope: _billingScope,
        organizationId: _billingOrganizationId,
        profile: BillingProfile(
          billingEmail: email,
          legalName: _billingLegalNameCtrl.text.trim(),
          countryCode: country,
          taxId: _billingTaxIdCtrl.text.trim(),
          billingAddress: _billingAddressCtrl.text.trim(),
        ),
      );
      if (mounted) {
        xpDlg(
          context,
          'Реквизиты сохранены',
          'Данные для будущих счетов сохранены. Данные банковской карты Trimatrix не хранит.',
        );
      }
    } catch (error) {
      if (mounted) {
        xpDlg(context, 'Реквизиты не сохранены', _billingErrorMessage(error));
      }
    } finally {
      if (mounted) setState(() => _billingProfileSaving = false);
    }
  }

  Future<void> _activateTestSubscription() async {
    final quote = _billingQuote;
    if (quote == null || _billingActivating) return;
    final confirmed = await xpConfirm(
      context,
      'Тестовая активация',
      'Активировать ${quote.plan.label} на ${quote.period.label.toLowerCase()} '
          'за ${quote.formattedAmount}? Реальное списание не выполняется.',
    );
    if (!confirmed || !mounted) return;
    setState(() => _billingActivating = true);
    try {
      final activation = await _paymentService.activateTestSubscription(
        scope: _billingScope,
        organizationId: _billingOrganizationId,
        quote: quote,
      );
      await widget.onAccessChanged();
      if (!mounted) return;
      xpDlg(
        context,
        'Тариф активирован',
        '${activation.plan.label} активен до ${_shortDate(activation.validUntil)}. '
            'Операция тестовая, без списания денег.',
      );
    } catch (error) {
      if (mounted) {
        xpDlg(context, 'Тариф не активирован', _billingErrorMessage(error));
      }
    } finally {
      if (mounted) setState(() => _billingActivating = false);
    }
  }

  Widget _billingSection() {
    if (!_canManageBilling) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _settingsPanel(
            title: 'Текущий тариф',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _infoRow('Рабочий тариф', widget.entitlements.plan.label),
                _infoRow('Статус', _accessStatusLabel()),
                if (widget.entitlements.usesOrganizationPlan)
                  _infoRow(
                    'Личный тариф',
                    widget.entitlements.personalPlan.label,
                  ),
                const SizedBox(height: 8),
                _notePanel(
                  'Тарифом и оплатой организации управляет только владелец. '
                  'Для вашей роли этот раздел доступен только для просмотра.',
                ),
              ],
            ),
          ),
        ],
      );
    }
    final organizationBillingAvailable =
        _canUseOrganizationBilling(BillingScope.organization);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _settingsPanel(
        title: 'Текущий тариф',
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _infoRow(
            widget.entitlements.usesOrganizationPlan
                ? 'Рабочий тариф'
                : 'Личный тариф',
            widget.entitlements.plan.label,
          ),
          _infoRow('Статус', _accessStatusLabel()),
          if (widget.entitlements.usesOrganizationPlan)
            _infoRow('Личный тариф', widget.entitlements.personalPlan.label),
        ]),
      ),
      const SizedBox(height: 10),
      _settingsPanel(
        title: 'Выбор подписки',
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _notePanel(
            'Сейчас работает тестовый платёжный режим. '
            'Сумма приходит с сервера, деньги не списываются. '
            'Перед подключением реальной оплаты тестовый режим будет отключён.',
          ),
          const SizedBox(height: 12),
          _optionChips(
            label: 'Кому принадлежит тариф',
            value: _billingScope.label,
            values: [
              BillingScope.personal.label,
              if (organizationBillingAvailable) BillingScope.organization.label,
            ],
            onSelect: (value) => _changeBillingScope(
              BillingScope.values.firstWhere((scope) => scope.label == value),
            ),
          ),
          if (widget.organizationAccess.role == OrganizationRole.admin)
            _notePanel(
              'Тарифом организации управляет только владелец. '
              'Здесь администратор может управлять только личной подпиской.',
            ),
          const SizedBox(height: 8),
          _optionChips(
            label: 'Тариф',
            value: _billingPlan.label,
            values: const [PlanTier.pro, PlanTier.enterprise]
                .map((plan) => plan.label)
                .toList(),
            onSelect: (value) {
              setState(() {
                _billingPlan =
                    PlanTier.values.firstWhere((plan) => plan.label == value);
              });
              _reloadBillingQuote();
            },
          ),
          _optionChips(
            label: 'Срок',
            value: _billingPeriod.label,
            values: BillingPeriod.values.map((period) => period.label).toList(),
            onSelect: (value) {
              setState(() {
                _billingPeriod = BillingPeriod.values
                    .firstWhere((period) => period.label == value);
              });
              _reloadBillingQuote();
            },
          ),
          if (_billingLoading)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(12),
                child: CircularProgressIndicator(),
              ),
            )
          else if (_billingError != null) ...[
            _notePanel(_billingError!),
            const SizedBox(height: 8),
            XpBtn(label: 'Повторить', onPressed: _loadBillingData),
          ] else if (_billingQuote case final quote?) ...[
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFFEAF6FC),
                border: Border.all(color: const Color(0xFF8FC6DF)),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${quote.plan.label} · ${quote.period.label}',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        quote.testMode
                            ? 'Тестовая активация'
                            : 'Сумма к оплате',
                        style: const TextStyle(
                          fontSize: 10,
                          color: Colors.black54,
                        ),
                      ),
                    ],
                  ),
                ),
                Text(
                  quote.formattedAmount,
                  key: const ValueKey('billing-quote-amount'),
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                    color: AppTheme.blueDark,
                  ),
                ),
              ]),
            ),
            const SizedBox(height: 10),
            XpBtn(
              label: _billingActivating
                  ? 'Активация…'
                  : 'Активировать тестовую подписку',
              primary: true,
              onPressed: _billingActivating ? null : _activateTestSubscription,
            ),
          ],
        ]),
      ),
      const SizedBox(height: 10),
      _settingsPanel(
        title: 'Реквизиты для счетов',
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text(
            'Здесь хранятся только данные плательщика. '
            'Номер карты, CVV и другие платёжные секреты в приложение не вводятся.',
            style: TextStyle(fontSize: 11, height: 1.35),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _billingTextField(
                controller: _billingEmailCtrl,
                label: 'Email для счетов',
                keyboardType: TextInputType.emailAddress,
              ),
              _billingTextField(
                controller: _billingLegalNameCtrl,
                label: 'Имя / название организации',
              ),
              _billingTextField(
                controller: _billingCountryCtrl,
                label: 'Код страны',
                width: 180,
              ),
              _billingTextField(
                controller: _billingTaxIdCtrl,
                label: 'Налоговый номер',
              ),
              _billingTextField(
                controller: _billingAddressCtrl,
                label: 'Адрес для счёта',
                width: 470,
              ),
            ],
          ),
          const SizedBox(height: 10),
          XpBtn(
            label:
                _billingProfileSaving ? 'Сохранение…' : 'Сохранить реквизиты',
            onPressed: _billingProfileSaving ? null : _saveBillingProfile,
          ),
        ]),
      ),
    ]);
  }

  Widget _billingTextField({
    required TextEditingController controller,
    required String label,
    TextInputType? keyboardType,
    double width = 280,
  }) {
    return SizedBox(
      width: width,
      child: TextField(
        controller: controller,
        keyboardType: keyboardType,
        enabled: !_billingLoading && !_billingProfileSaving,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
        ),
      ),
    );
  }

  String _checkUsageLabel() {
    if (_checkUsageLoading) return 'загрузка…';
    if (_checkUsageError != null) return _checkUsageError!;
    final usage = _checkUsage;
    if (usage == null) return 'нет данных';
    if (usage.limit == null) return '${usage.used} · без ограничения';
    return '${usage.used} из ${usage.limit}';
  }

  String _billingErrorMessage(Object error) {
    final text = error.toString();
    if (text.contains('billing_quote_v1') ||
        text.contains('current_billing_profile_v1') ||
        text.contains('PGRST202')) {
      return 'Тестовый платёжный модуль ещё не подключён. '
          'В Supabase нужно выполнить миграцию 019.';
    }
    if (text.contains('Organization billing access required')) {
      return 'Тариф организации может менять только владелец.';
    }
    if (text.contains('Test payments are disabled')) {
      return 'Тестовые платежи отключены на сервере.';
    }
    return text;
  }

  Widget _organizationSection() {
    final access = widget.organizationAccess;
    final canAdminister = access.role == OrganizationRole.owner ||
        access.role == OrganizationRole.admin;
    if (access.role == OrganizationRole.personal) {
      if (widget.entitlements.plan == PlanTier.pro) {
        return _settingsPanel(
          title: 'Группы Pro',
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _notePanel(
                'Работайте самостоятельно или создайте группу в «Чат → Группы». У всех участников одинаковые права и собственный Pro.'),
            const SizedBox(height: 8),
            const Text(
                'Каждый хранит свои файлы и оплачивает свои AI-запросы. Корпоративные роли в группе не назначаются.'),
          ]),
        );
      }
      final planAllowsOrganization =
          widget.entitlements.plan == PlanTier.enterprise;
      return _settingsPanel(
        title: 'Создание организации',
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _infoRow('Текущий режим', 'личное пространство'),
          _infoRow('План', widget.entitlements.plan.label),
          _notePanel(
            'Название из регистрации является частью профиля и не даёт прав. После создания организации текущий пользователь становится её единственным владельцем.',
          ),
          const SizedBox(height: 10),
          const Text(
            'Название организации',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 4),
          XpInput(
            placeholder: 'Типография или организация',
            controller: _organizationNameCtrl,
          ),
          const SizedBox(height: 8),
          XpBtn(
            label: _organizationBusy ? 'Создаём...' : 'Создать организацию',
            primary: true,
            onPressed: !planAllowsOrganization || _organizationBusy
                ? null
                : _createOrganization,
          ),
          if (!planAllowsOrganization) ...[
            const SizedBox(height: 8),
            _notePanel(
                'Организация с назначенными ролями доступна в Enterprise.'),
          ],
        ]),
      );
    }

    if (!canAdminister) {
      return _settingsPanel(
        title: 'Моя организация',
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _infoRow('ID', access.organizationId ?? 'не определён'),
          _infoRow('Название', access.organizationName ?? 'не указано'),
          _infoRow('Роль', access.role.label),
          _infoRow('Область', access.role.scopeLabel),
          _notePanel(
            'Роль назначает владелец или администратор. Пользователь не может повысить собственные права.',
          ),
        ]),
      );
    }

    final activeTeamParticipants = _organizationParticipants
        .where(
          (participant) =>
              !participant.isPending &&
              participant.role != OrganizationRole.customer,
        )
        .length;
    final pendingTeamParticipants = _organizationParticipants
        .where(
          (participant) =>
              participant.isPending &&
              participant.role != OrganizationRole.customer,
        )
        .length;
    final activeCustomerParticipants = _organizationParticipants
        .where(
          (participant) =>
              !participant.isPending &&
              participant.role == OrganizationRole.customer,
        )
        .length;
    final pendingCustomerParticipants = _organizationParticipants
        .where(
          (participant) =>
              participant.isPending &&
              participant.role == OrganizationRole.customer,
        )
        .length;
    final teamSeatLimit =
        widget.entitlements.limit(UsageLimit.organizationSeats);
    final customerSeatLimit =
        widget.entitlements.limit(UsageLimit.customerRepresentativeSeats);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _settingsPanel(
        title: 'Организация',
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _infoRow('Название', access.organizationName ?? 'не указано'),
          _infoRow('ID', access.organizationId ?? 'не определён'),
          _infoRow('Моя роль', access.role.label),
          _infoRow(
            'Команда',
            teamSeatLimit == null
                ? '$activeTeamParticipants активно, $pendingTeamParticipants ожидают'
                : '$activeTeamParticipants активно, $pendingTeamParticipants ожидают из $teamSeatLimit',
          ),
          _infoRow(
            'Представители',
            customerSeatLimit == null
                ? '$activeCustomerParticipants активно, $pendingCustomerParticipants ожидают'
                : '$activeCustomerParticipants активно, $pendingCustomerParticipants ожидают из $customerSeatLimit',
          ),
          _notePanel(
            access.role == OrganizationRole.owner
                ? 'Владелец назначает администратора, сотрудников и заказчиков. Передача владения будет отдельной защищённой операцией.'
                : 'Администратор назначает сотрудников и заказчиков, но не может назначать администраторов или менять владельца.',
          ),
        ]),
      ),
      const SizedBox(height: 10),
      _organizationWorkspaceSelector(),
      const SizedBox(height: 10),
      if (_organizationWorkspace == _OrganizationWorkspace.members)
        _teamWorkspace(access)
      else if (_organizationWorkspace == _OrganizationWorkspace.chatTeams)
        _chatTeamsWorkspace()
      else
        _customersWorkspace(access),
    ]);
  }

  Widget _organizationWorkspaceSelector() {
    return SegmentedButton<_OrganizationWorkspace>(
      key: const ValueKey('organization-workspace-selector'),
      segments: [
        const ButtonSegment(
          value: _OrganizationWorkspace.members,
          icon: Icon(Icons.badge_outlined),
          label: Text('Сотрудники'),
        ),
        if (widget.organizationAccess.role == OrganizationRole.admin)
          const ButtonSegment(
            value: _OrganizationWorkspace.chatTeams,
            icon: Icon(Icons.groups_2_outlined),
            label: Text('Команды чата'),
          ),
        const ButtonSegment(
          value: _OrganizationWorkspace.customers,
          icon: Icon(Icons.business_outlined),
          label: Text('Заказчики'),
        ),
      ],
      selected: {_organizationWorkspace},
      showSelectedIcon: false,
      onSelectionChanged: (selection) {
        setState(() {
          _organizationWorkspace = selection.first;
        });
      },
    );
  }

  Widget _teamWorkspace(OrganizationAccess access) {
    final teamParticipants = _organizationParticipants
        .where((participant) => participant.role != OrganizationRole.customer)
        .toList();
    final assignableRoles = OrganizationAdministrationPolicy.assignableRoles(
      access.role,
    ).where((role) => role != OrganizationRole.customer).toList();
    return _settingsPanel(
      title: 'Команда',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _notePanel(
            'Заполните первую строку и выберите действие в меню ⋮. '
            'Приглашение одновременно создаёт участника команды.',
          ),
          const SizedBox(height: 8),
          _teamTable(teamParticipants, assignableRoles, access.role),
        ],
      ),
    );
  }

  Widget _customersWorkspace(OrganizationAccess access) {
    return _customerDirectoryPanel();
  }

  Widget _chatTeamsWorkspace() {
    return _settingsPanel(
      title: 'Команды чата',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _notePanel(
            'Здесь администратор создаёт команды и отмечает '
            'сотрудников. В самом чате остаётся только общение.',
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              key: const ValueKey('settings-create-chat-team'),
              onPressed: _chatTeamsBusy ? null : () => _editChatTeam(),
              icon: const Icon(Icons.group_add_outlined),
              label: const Text('Создать команду'),
            ),
          ),
          const SizedBox(height: 10),
          if (_chatTeamsBusy && _organizationChatTeams.isEmpty)
            const Center(child: CircularProgressIndicator())
          else if (_organizationChatTeams.isEmpty)
            const Text(
              'Команд пока нет.',
              style: TextStyle(color: AppTheme.graphiteSoft),
            )
          else
            ..._organizationChatTeams.map(
              (team) => Card(
                margin: const EdgeInsets.only(bottom: 7),
                child: ListTile(
                  leading: Icon(
                    team.isArchivedTeam
                        ? Icons.inventory_2_outlined
                        : Icons.groups_2_outlined,
                  ),
                  title: Text(team.title,
                      style: const TextStyle(fontWeight: FontWeight.w800)),
                  subtitle: Text(
                      team.isArchivedTeam ? 'в архиве' : 'активная команда'),
                  trailing: PopupMenuButton<String>(
                    onSelected: (action) {
                      if (action == 'edit') _editChatTeam(team: team);
                      if (action == 'archive') _archiveChatTeam(team);
                      if (action == 'restore') _restoreChatTeam(team);
                    },
                    itemBuilder: (_) => team.isArchivedTeam
                        ? const [
                            PopupMenuItem(
                              value: 'restore',
                              child: Text('Восстановить'),
                            ),
                          ]
                        : const [
                            PopupMenuItem(
                              value: 'edit',
                              child: Text('Изменить состав'),
                            ),
                            PopupMenuItem(
                              value: 'archive',
                              child: Text('Переместить в архив'),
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

  Future<void> _loadOrganizationChatTeams() async {
    final repository = widget.chatRepository;
    if (repository == null ||
        widget.organizationAccess.role != OrganizationRole.admin ||
        _chatTeamsBusy) {
      return;
    }
    setState(() => _chatTeamsBusy = true);
    try {
      final results = await Future.wait<Object>([
        repository.listThreads(),
        repository.searchContacts('', limit: 100),
      ]);
      if (!mounted) return;
      final threads = results[0] as List<ChatThread>;
      setState(() {
        _organizationChatTeams = threads
            .where((thread) => thread.kind == ChatThreadKind.team)
            .toList();
        _organizationChatContacts = results[1] as List<ChatContact>;
      });
    } catch (error) {
      if (mounted) {
        xpDlg(context, 'Команды недоступны', '$error');
      }
    } finally {
      if (mounted) setState(() => _chatTeamsBusy = false);
    }
  }

  Future<void> _editChatTeam({ChatThread? team}) async {
    final repository = widget.chatRepository;
    if (repository == null) return;
    if (_organizationChatContacts.isEmpty) await _loadOrganizationChatTeams();
    if (!mounted) return;
    var name = team?.title ?? '';
    final selected = <String>{};
    if (team != null) {
      final members = await repository.listTeamMembers(team.id);
      selected.addAll(members.map((member) => member.userId));
    }
    if (!mounted) return;
    String? validation;
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(team == null ? 'Новая команда' : 'Состав команды'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextFormField(
                  key: const ValueKey('settings-chat-team-name'),
                  initialValue: name,
                  autofocus: team == null,
                  decoration: const InputDecoration(labelText: 'Название'),
                  onChanged: (value) => name = value,
                ),
                const SizedBox(height: 8),
                ..._organizationChatContacts
                    .where((contact) => contact.canAddToTeam)
                    .map(
                      (contact) => CheckboxListTile(
                        key: ValueKey(
                            'settings-chat-team-member-${contact.userId}'),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: selected.contains(contact.userId),
                        title: Text(contact.label),
                        subtitle: Text(contact.subtitle),
                        onChanged: (checked) => setDialogState(() {
                          checked == true
                              ? selected.add(contact.userId)
                              : selected.remove(contact.userId);
                        }),
                      ),
                    ),
                if (validation != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(validation!,
                        style: const TextStyle(color: Color(0xFFA82820))),
                  ),
              ]),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              key: const ValueKey('settings-save-chat-team'),
              onPressed: () {
                if (name.trim().length < 2) {
                  setDialogState(() => validation = 'Укажите название.');
                  return;
                }
                if (selected.isEmpty) {
                  setDialogState(
                      () => validation = 'Отметьте хотя бы одного сотрудника.');
                  return;
                }
                Navigator.pop(dialogContext, true);
              },
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );
    if (saved != true) return;
    setState(() => _chatTeamsBusy = true);
    try {
      if (team == null) {
        await repository.createTeam(
          name: name.trim(),
          memberUserIds: selected.toList(),
        );
      } else {
        await repository.updateTeam(
          threadId: team.id,
          name: name.trim(),
          memberUserIds: selected.toList(),
        );
      }
    } finally {
      if (mounted) setState(() => _chatTeamsBusy = false);
    }
    await _loadOrganizationChatTeams();
  }

  Future<void> _archiveChatTeam(ChatThread team) async {
    final repository = widget.chatRepository;
    if (repository == null) return;
    await repository.archiveTeam(team.id);
    await _loadOrganizationChatTeams();
  }

  Future<void> _restoreChatTeam(ChatThread team) async {
    final repository = widget.chatRepository;
    if (repository == null) return;
    await repository.restoreTeam(team.id);
    await _loadOrganizationChatTeams();
  }

  Widget _teamTable(
    List<OrganizationParticipant> participants,
    List<OrganizationRole> assignableRoles,
    OrganizationRole actorRole,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final tableWidth =
            constraints.maxWidth < 980 ? 980.0 : constraints.maxWidth;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: tableWidth,
            child: Container(
              decoration: BoxDecoration(
                color: Colors.white,
                border: Border.all(color: const Color(0xFFC9E2F0)),
                borderRadius: BorderRadius.circular(8),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  Container(
                    decoration: const BoxDecoration(
                      color: Color(0xFFEAF6FC),
                      border: Border(
                        bottom: BorderSide(color: Color(0xFFC9E2F0)),
                      ),
                    ),
                    child: Row(
                      children: [
                        _customerTableCell('Email', flex: 2, header: true),
                        _customerTableCell('Ник', flex: 1, header: true),
                        _customerTableCell('Имя', flex: 2, header: true),
                        _customerTableCell('Роль', flex: 1, header: true),
                        _customerTableCell('Функции', flex: 2, header: true),
                        _customerTableCell('Статус', flex: 1, header: true),
                        const SizedBox(width: 48),
                      ],
                    ),
                  ),
                  Container(
                    key: const ValueKey('team-draft-row'),
                    decoration: const BoxDecoration(
                      color: Color(0xFFF2FAFE),
                      border: Border(
                        bottom: BorderSide(color: Color(0xFFC9E2F0)),
                      ),
                    ),
                    child: Row(
                      children: [
                        _organizationTableInput(
                          controller: _memberEmailCtrl,
                          hint: 'email',
                          flex: 2,
                        ),
                        _organizationTableInput(
                          controller: _memberNicknameCtrl,
                          hint: 'ник',
                          flex: 1,
                        ),
                        _organizationTableInput(
                          controller: _memberDisplayNameCtrl,
                          hint: 'имя',
                          flex: 2,
                        ),
                        _organizationTableRoleDropdown(
                          roles: assignableRoles,
                        ),
                        _organizationTableFunctionSelector(),
                        _customerTableCell('новый', flex: 1, draft: true),
                        SizedBox(
                          width: 48,
                          height: 56,
                          child: PopupMenuButton<_TeamDraftAction>(
                            key: const ValueKey('team-draft-actions'),
                            tooltip: 'Действия с новым сотрудником',
                            enabled: !_organizationBusy,
                            icon: const Icon(Icons.more_vert),
                            onSelected: (action) {
                              switch (action) {
                                case _TeamDraftAction.invite:
                                  _inviteOrganizationMember();
                                case _TeamDraftAction.clear:
                                  _clearMemberDraft();
                              }
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem(
                                value: _TeamDraftAction.invite,
                                child: Text('Пригласить сотрудника'),
                              ),
                              PopupMenuItem(
                                value: _TeamDraftAction.clear,
                                child: Text('Очистить строку'),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  ...participants.asMap().entries.map(
                        (entry) => _teamParticipantRow(
                          entry.value,
                          entry.key,
                          assignableRoles,
                          actorRole,
                        ),
                      ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _organizationTableInput({
    required TextEditingController controller,
    required String hint,
    required int flex,
    bool enabled = true,
  }) {
    return Expanded(
      flex: flex,
      child: Container(
        height: 56,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
        decoration: const BoxDecoration(
          border: Border(right: BorderSide(color: Color(0xFFC9E2F0))),
        ),
        child: SizedBox(
          height: 42,
          child: TextField(
            controller: controller,
            enabled: enabled && !_organizationBusy,
            textAlignVertical: TextAlignVertical.center,
            style: const TextStyle(fontSize: 11, height: 1.2),
            decoration: _organizationGridInputDecoration(hintText: hint),
          ),
        ),
      ),
    );
  }

  Widget _organizationTableRoleDropdown({
    required List<OrganizationRole> roles,
  }) {
    final selected =
        roles.contains(_selectedMemberRole) ? _selectedMemberRole : roles.first;
    return Expanded(
      child: Container(
        height: 56,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
        decoration: const BoxDecoration(
          border: Border(right: BorderSide(color: Color(0xFFC9E2F0))),
        ),
        child: SizedBox(
          height: 42,
          child: DropdownButtonFormField<OrganizationRole>(
            key: ValueKey('team-draft-role-${selected.name}'),
            initialValue: selected,
            isExpanded: true,
            style: const TextStyle(
              fontSize: 11,
              height: 1.2,
              color: Colors.black,
            ),
            decoration: _organizationGridInputDecoration(),
            items: roles
                .map(
                  (role) => DropdownMenuItem(
                    value: role,
                    child: Text(role.label, overflow: TextOverflow.ellipsis),
                  ),
                )
                .toList(),
            onChanged: _organizationBusy
                ? null
                : (role) => setState(() => _selectedMemberRole = role!),
          ),
        ),
      ),
    );
  }

  Widget _organizationTableFunctionSelector() {
    final enabled = _selectedMemberRole == OrganizationRole.employee;
    final label = !enabled
        ? '-'
        : _selectedMemberFunctions.isEmpty
            ? 'не выбраны'
            : _selectedMemberFunctions
                .map((function) => function.label)
                .join(', ');
    return Expanded(
      flex: 2,
      child: Container(
        height: 56,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
        decoration: const BoxDecoration(
          border: Border(right: BorderSide(color: Color(0xFFC9E2F0))),
        ),
        child: PopupMenuButton<OrganizationMemberFunction>(
          key: const ValueKey('team-draft-functions'),
          enabled: enabled && !_organizationBusy,
          tooltip: 'Функции сотрудника',
          onSelected: (function) {
            setState(() {
              final next = Set<OrganizationMemberFunction>.from(
                _selectedMemberFunctions,
              );
              next.contains(function)
                  ? next.remove(function)
                  : next.add(function);
              _selectedMemberFunctions = next;
            });
          },
          itemBuilder: (_) => OrganizationMemberFunction.values
              .map(
                (function) => CheckedPopupMenuItem(
                  value: function,
                  checked: _selectedMemberFunctions.contains(function),
                  child: Text(function.label),
                ),
              )
              .toList(),
          child: SizedBox(
            height: 42,
            child: InputDecorator(
              decoration: _organizationGridInputDecoration(),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, height: 1.2),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  InputDecoration _organizationGridInputDecoration({String? hintText}) {
    const borderColor = Color(0xFFACC9D9);
    const radius = BorderRadius.all(Radius.circular(6));
    return InputDecoration(
      hintText: hintText,
      hintStyle: const TextStyle(color: Color(0xFF78909C), fontSize: 11),
      isDense: true,
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
      border: const OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: borderColor),
      ),
      enabledBorder: const OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: borderColor),
      ),
      focusedBorder: const OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: Color(0xFF2D8EB9), width: 1.5),
      ),
    );
  }

  Widget _teamParticipantRow(
    OrganizationParticipant participant,
    int index,
    List<OrganizationRole> assignableRoles,
    OrganizationRole actorRole,
  ) {
    final functions = participant.functions.isEmpty
        ? '-'
        : participant.functions.map((function) => function.label).join(', ');
    final status = participant.isPending
        ? participant.emailSent
            ? 'приглашён'
            : 'ошибка email'
        : participant.role == OrganizationRole.owner
            ? 'владелец'
            : 'активен';
    final canManage = participant.role != OrganizationRole.owner &&
        !(actorRole == OrganizationRole.admin &&
            participant.role == OrganizationRole.admin);
    return Container(
      key: ValueKey('team-row-${participant.id}'),
      decoration: BoxDecoration(
        color: index.isEven ? Colors.white : const Color(0xFFF8FCFF),
        border: const Border(
          bottom: BorderSide(color: Color(0xFFE2EEF4)),
        ),
      ),
      child: Row(
        children: [
          _customerTableCell(participant.email, flex: 2),
          _customerTableCell(participant.nickname, flex: 1, bold: true),
          _customerTableCell(
            participant.displayName.isEmpty
                ? 'не указано'
                : participant.displayName,
            flex: 2,
          ),
          _customerTableCell(participant.role.label, flex: 1),
          _customerTableCell(functions, flex: 2),
          _customerTableCell(status, flex: 1),
          SizedBox(
            width: 48,
            child: PopupMenuButton<_TeamAction>(
              tooltip: 'Действия с участником',
              enabled: canManage && !_organizationBusy,
              icon: const Icon(Icons.more_vert),
              onSelected: (action) => _handleTeamAction(
                action,
                participant,
                assignableRoles,
              ),
              itemBuilder: (_) => participant.isPending
                  ? const [
                      PopupMenuItem(
                        value: _TeamAction.resendInvitation,
                        child: Text('Повторить приглашение'),
                      ),
                      PopupMenuItem(
                        value: _TeamAction.cancelInvitation,
                        child: Text('Отменить приглашение'),
                      ),
                    ]
                  : const [
                      PopupMenuItem(
                        value: _TeamAction.edit,
                        child: Text('Изменить роль и функции'),
                      ),
                      PopupMenuItem(
                        value: _TeamAction.remove,
                        child: Text('Удалить из организации'),
                      ),
                    ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _customerDirectoryPanel() {
    final managerCandidates = _organizationParticipants
        .where(
          (participant) =>
              !participant.isPending &&
              participant.userId != null &&
              participant.role != OrganizationRole.customer,
        )
        .toList();
    return _settingsPanel(
      title: 'Заказчики',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!_customerDirectoryAvailable)
            _notePanel(
              _customerDirectoryError ??
                  'Справочник заказчиков недоступен на сервере.',
            )
          else ...[
            if (_customerRequestsError != null) ...[
              _notePanel(
                'Справочник работает, но заявки «Заказчик не найден» '
                'временно недоступны: $_customerRequestsError',
              ),
              const SizedBox(height: 8),
            ],
            _notePanel(
              'Первая строка создаёт нового заказчика. Чтобы добавить человека '
              'к существующему заказчику, нажмите «Добавить представителя» в '
              'его строке или выберите это действие в меню ⋮. Код присвоится '
              'автоматически.',
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Показать архив'),
                  const SizedBox(width: 6),
                  Switch.adaptive(
                    key: const ValueKey('show-archived-customers'),
                    value: _showArchivedCustomers,
                    onChanged: _customerBusy
                        ? null
                        : (value) {
                            setState(() => _showArchivedCustomers = value);
                            _loadCustomerDirectory();
                          },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            _customerDirectoryTable(managerCandidates),
            if (_customerRequests.isNotEmpty) ...[
              const SizedBox(height: 14),
              const Text(
                'Заказчик не найден',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 6),
              ..._customerRequests.map(_customerRequestRow),
            ],
          ],
        ],
      ),
    );
  }

  Widget _participantDropdown({
    required String label,
    required String? value,
    required List<OrganizationParticipant> participants,
    required ValueChanged<String?> onChanged,
  }) {
    final participantsByUserId = <String, OrganizationParticipant>{};
    for (final participant in participants) {
      final userId = participant.userId;
      if (userId != null && userId.isNotEmpty) {
        participantsByUserId.putIfAbsent(userId, () => participant);
      }
    }
    final selectedValue =
        value != null && participantsByUserId.containsKey(value) ? value : '';

    return DropdownButtonFormField<String>(
      key: label == 'Ответственный'
          ? const ValueKey('customer-responsible-select')
          : ValueKey('$label-$selectedValue'),
      initialValue: selectedValue,
      isExpanded: true,
      style: const TextStyle(fontSize: 11, height: 1.2, color: Colors.black),
      decoration: _organizationGridInputDecoration(hintText: label),
      items: [
        const DropdownMenuItem<String>(
          value: '',
          child: Text('Не выбран'),
        ),
        ...participantsByUserId.values.map(
          (participant) => DropdownMenuItem<String>(
            value: participant.userId!,
            child: Text(
              participant.nickname.isEmpty
                  ? participant.displayName
                  : participant.nickname,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ],
      onChanged: _customerBusy
          ? null
          : (selected) => onChanged(
                selected == null || selected.isEmpty ? null : selected,
              ),
    );
  }

  Widget _customerDirectoryTable(
    List<OrganizationParticipant> managerCandidates,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final tableWidth =
            constraints.maxWidth < 1160 ? 1160.0 : constraints.maxWidth;
        final rows = <({
          OrganizationCustomer customer,
          OrganizationCustomerRepresentative? representative,
        })>[];
        for (final customer in _organizationCustomers) {
          final representatives = customer.allRepresentatives;
          if (representatives.isEmpty) {
            rows.add((customer: customer, representative: null));
          } else {
            for (final representative in representatives) {
              rows.add((customer: customer, representative: representative));
            }
          }
        }
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: tableWidth,
            child: Container(
              decoration: BoxDecoration(
                color: Colors.white,
                border: Border.all(color: const Color(0xFFC9E2F0)),
                borderRadius: BorderRadius.circular(8),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(children: [
                Container(
                  decoration: const BoxDecoration(
                    color: Color(0xFFEAF6FC),
                    border: Border(
                      bottom: BorderSide(color: Color(0xFFC9E2F0)),
                    ),
                  ),
                  child: Row(children: [
                    _customerTableCell('Заказчик', flex: 2, header: true),
                    _customerTableCell(
                      'Ответственный сотрудник',
                      flex: 2,
                      header: true,
                    ),
                    _customerTableCell('Почта', flex: 2, header: true),
                    _customerTableCell('Ник', flex: 1, header: true),
                    _customerTableCell('Имя', flex: 2, header: true),
                    _customerTableCell('Статус', flex: 1, header: true),
                    const SizedBox(width: 48),
                  ]),
                ),
                _customerDraftRow(managerCandidates),
                ...rows.asMap().entries.map(
                      (entry) => _customerDirectoryRow(
                        entry.value.customer,
                        entry.value.representative,
                        entry.key,
                      ),
                    ),
              ]),
            ),
          ),
        );
      },
    );
  }

  Widget _customerDraftRow(
    List<OrganizationParticipant> managerCandidates,
  ) {
    final representativeMode =
        _editingCustomerId != null && _customerDraftForRepresentative;
    final selectedManager = managerCandidates
        .where(
            (participant) => participant.userId == _selectedCustomerManagerId)
        .firstOrNull;
    return Container(
      key: const ValueKey('customer-draft-row'),
      decoration: const BoxDecoration(
        color: Color(0xFFF2FAFE),
        border: Border(bottom: BorderSide(color: Color(0xFFC9E2F0))),
      ),
      child: Row(
        children: [
          if (representativeMode)
            _customerTableCell(
              '${_customerNameCtrl.text}\n${_customerCodeCtrl.text}',
              flex: 2,
              bold: true,
              draft: true,
            )
          else
            _organizationTableInput(
              controller: _customerNameCtrl,
              hint: 'название нового заказчика',
              flex: 2,
              enabled: !_customerBusy,
            ),
          if (representativeMode)
            _customerTableCell(
              selectedManager == null
                  ? 'не назначен'
                  : _participantLabel(selectedManager),
              flex: 2,
              draft: true,
            )
          else
            Expanded(
              flex: 2,
              child: Container(
                height: 56,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
                decoration: const BoxDecoration(
                  border: Border(right: BorderSide(color: Color(0xFFC9E2F0))),
                ),
                child: _participantDropdown(
                  label: 'Ответственный',
                  value: _selectedCustomerManagerId,
                  participants: managerCandidates,
                  onChanged: (value) =>
                      setState(() => _selectedCustomerManagerId = value),
                ),
              ),
            ),
          _organizationTableInput(
            controller: _customerRepresentativeEmailCtrl,
            hint: 'почта',
            flex: 2,
            enabled: !_customerBusy,
          ),
          _organizationTableInput(
            controller: _customerRepresentativeNicknameCtrl,
            hint: 'ник',
            flex: 1,
            enabled: !_customerBusy,
          ),
          _organizationTableInput(
            controller: _customerRepresentativeDisplayNameCtrl,
            hint: 'имя',
            flex: 2,
            enabled: !_customerBusy,
          ),
          _customerTableCell(
            _editingCustomerId == null
                ? 'новый заказчик'
                : representativeMode
                    ? 'новый представитель'
                    : 'изменение',
            flex: 1,
            draft: true,
          ),
          SizedBox(
            width: 48,
            height: 56,
            child: PopupMenuButton<_CustomerDraftAction>(
              key: const ValueKey('customer-draft-actions'),
              tooltip: 'Действия с новой строкой заказчика',
              enabled: !_customerBusy,
              icon: const Icon(Icons.more_vert),
              onSelected: (action) {
                switch (action) {
                  case _CustomerDraftAction.save:
                  case _CustomerDraftAction.saveWithoutRepresentative:
                    _saveCustomer(inviteRepresentative: false);
                  case _CustomerDraftAction.invite:
                    _saveCustomer(inviteRepresentative: true);
                  case _CustomerDraftAction.clear:
                    _clearCustomerForm();
                }
              },
              itemBuilder: (_) => [
                if (_editingCustomerId != null &&
                    !_customerDraftForRepresentative)
                  const PopupMenuItem(
                    value: _CustomerDraftAction.save,
                    child: Text('Сохранить изменения'),
                  )
                else ...[
                  const PopupMenuItem(
                    value: _CustomerDraftAction.invite,
                    child: Text('Пригласить представителя'),
                  ),
                  if (_editingCustomerId == null)
                    const PopupMenuItem(
                      value: _CustomerDraftAction.saveWithoutRepresentative,
                      child: Text('Сохранить без представителя'),
                    ),
                ],
                const PopupMenuItem(
                  value: _CustomerDraftAction.clear,
                  child: Text('Очистить строку'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _customerDirectoryRow(
    OrganizationCustomer customer,
    OrganizationCustomerRepresentative? representative,
    int index,
  ) {
    final status = !customer.active
        ? 'в архиве'
        : representative == null
            ? 'без представителя'
            : representative.pending
                ? representative.emailSent
                    ? 'ожидает регистрации'
                    : 'ошибка email'
                : 'активен';
    final hasExistingCustomerUser = _organizationParticipants.any(
      (participant) =>
          !participant.isPending &&
          participant.userId != null &&
          participant.role == OrganizationRole.customer,
    );
    return Container(
      key: ValueKey(
        'customer-row-${customer.id}-${representative?.id ?? 'empty'}',
      ),
      decoration: BoxDecoration(
        color: index.isEven ? Colors.white : const Color(0xFFF8FCFF),
        border: const Border(
          bottom: BorderSide(color: Color(0xFFE2EEF4)),
        ),
      ),
      child: Row(children: [
        _customerTableCell(
          '${customer.name}\n${customer.code}',
          flex: 2,
          bold: true,
        ),
        _customerTableCell(
          customer.primaryManagerNickname.isEmpty
              ? 'не назначен'
              : customer.primaryManagerNickname,
          flex: 2,
        ),
        if (representative == null && customer.active)
          _customerAddRepresentativeCell(customer)
        else
          _customerTableCell(representative?.email ?? '—', flex: 2),
        _customerTableCell(representative?.nickname ?? '—', flex: 1),
        _customerTableCell(representative?.displayName ?? '—', flex: 2),
        _customerTableCell(status, flex: 1),
        SizedBox(
          width: 48,
          child: PopupMenuButton<_CustomerAction>(
            key: ValueKey('customer-actions-${customer.id}'),
            tooltip: 'Действия с заказчиком',
            enabled: !_customerBusy,
            icon: const Icon(Icons.more_vert),
            onSelected: (action) =>
                _handleCustomerAction(action, customer, representative),
            itemBuilder: (_) => [
              if (customer.active) ...[
                const PopupMenuItem(
                  value: _CustomerAction.edit,
                  child: Text('Изменить заказчика'),
                ),
                if (representative != null)
                  const PopupMenuItem(
                    value: _CustomerAction.editRepresentative,
                    child: Text('Изменить представителя'),
                  ),
                const PopupMenuItem(
                  value: _CustomerAction.addRepresentative,
                  child: Text('Добавить представителя'),
                ),
                if (hasExistingCustomerUser)
                  const PopupMenuItem(
                    value: _CustomerAction.linkExistingRepresentative,
                    child: Text('Выбрать зарегистрированного'),
                  ),
                if (representative?.pending == true) ...[
                  const PopupMenuItem(
                    value: _CustomerAction.resendInvitation,
                    child: Text('Повторить приглашение'),
                  ),
                  const PopupMenuItem(
                    value: _CustomerAction.cancelInvitation,
                    child: Text('Отменить приглашение'),
                  ),
                ],
              ],
              const PopupMenuItem(
                value: _CustomerAction.openJobs,
                child: Text('Открыть работы'),
              ),
              if (customer.active)
                const PopupMenuItem(
                  value: _CustomerAction.archive,
                  child: Text(
                    'В архив',
                    style: TextStyle(color: Color(0xFFB42318)),
                  ),
                )
              else
                const PopupMenuItem(
                  value: _CustomerAction.restore,
                  child: Text('Восстановить из архива'),
                ),
            ],
          ),
        ),
      ]),
    );
  }

  Widget _customerTableCell(
    String text, {
    required int flex,
    bool header = false,
    bool bold = false,
    bool draft = false,
  }) {
    return Expanded(
      flex: flex,
      child: Container(
        height: header ? 40 : (draft ? 56 : 48),
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: const BoxDecoration(
          border: Border(right: BorderSide(color: Color(0xFFC9E2F0))),
        ),
        child: Text(
          text,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: header ? 10 : 11,
            height: 1.2,
            fontWeight: header || bold ? FontWeight.w900 : FontWeight.normal,
          ),
        ),
      ),
    );
  }

  Widget _customerAddRepresentativeCell(OrganizationCustomer customer) {
    return Expanded(
      flex: 2,
      child: Container(
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: const BoxDecoration(
          border: Border(right: BorderSide(color: Color(0xFFC9E2F0))),
        ),
        child: TextButton.icon(
          key: ValueKey('add-representative-${customer.id}'),
          onPressed: _customerBusy
              ? null
              : () => _prepareCustomerRepresentative(customer),
          icon: const Icon(Icons.person_add_alt_1_outlined, size: 16),
          label: const Text('Добавить представителя'),
        ),
      ),
    );
  }

  Widget _customerRequestRow(OrganizationCustomerRequest request) {
    final existingCustomer = _matchingCustomerForRequest(request);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF8E8),
        border: Border.all(color: const Color(0xFFE5C878)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${request.requestedName} · работа ${request.workNumber.isEmpty ? 'не указана' : request.workNumber}',
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: XpBtn(
              key: ValueKey('resolve-customer-request-${request.id}'),
              label: existingCustomer == null
                  ? 'Заполнить данные'
                  : 'Связать с созданным',
              primary: true,
              onPressed: _customerBusy
                  ? null
                  : () => _createOrLinkCustomerRequest(
                        request,
                        existingCustomer: existingCustomer,
                      ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _createOrganization() async {
    final name = _organizationNameCtrl.text.trim();
    if (name.length < 2) {
      xpDlg(context, 'Организация', 'Введите название организации.');
      return;
    }
    setState(() => _organizationBusy = true);
    try {
      await _organizationService.createOrganization(name: name);
      await widget.onAccessChanged();
      if (mounted) {
        xpDlg(
          context,
          'Организация создана',
          'Вы назначены владельцем. Теперь можно находить пользователей по нику.',
        );
      }
    } catch (error) {
      if (mounted) {
        xpDlg(context, 'Не удалось создать организацию', _accessError(error));
      }
    } finally {
      if (mounted) setState(() => _organizationBusy = false);
    }
  }

  Future<void> _loadOrganizationMembers() async {
    final access = widget.organizationAccess;
    final organizationId = access.organizationId;
    if (organizationId == null ||
        (access.role != OrganizationRole.owner &&
            access.role != OrganizationRole.admin) ||
        _organizationBusy) {
      return;
    }
    setState(() => _organizationBusy = true);
    try {
      final participants =
          await _organizationService.listParticipants(organizationId);
      if (mounted) {
        setState(() => _organizationParticipants = participants);
      }
    } catch (error) {
      if (mounted) {
        xpDlg(context, 'Участники недоступны', _accessError(error));
      }
    } finally {
      if (mounted) setState(() => _organizationBusy = false);
    }
  }

  Future<void> _loadCustomerDirectory() async {
    final access = widget.organizationAccess;
    final organizationId = access.organizationId;
    if (organizationId == null ||
        (access.role != OrganizationRole.owner &&
            access.role != OrganizationRole.admin) ||
        _customerBusy) {
      return;
    }
    setState(() => _customerBusy = true);
    try {
      final customers = await _customerService.listCustomers(
        organizationId,
        includeArchived: _showArchivedCustomers,
      );
      var requests = const <OrganizationCustomerRequest>[];
      String? requestsError;
      try {
        requests = await _customerService.listPendingRequests(organizationId);
      } catch (error) {
        requestsError = _customerError(error);
      }
      if (!mounted) return;
      setState(() {
        _organizationCustomers = customers;
        _customerRequests = requests;
        _customerDirectoryAvailable = true;
        _customerDirectoryError = null;
        _customerRequestsError = requestsError;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _customerDirectoryAvailable = false;
        _customerDirectoryError =
            'Справочник заказчиков недоступен: ${_customerError(error)}';
      });
    } finally {
      if (mounted) setState(() => _customerBusy = false);
    }
  }

  Future<void> _saveCustomer({required bool inviteRepresentative}) async {
    final organizationId = widget.organizationAccess.organizationId;
    final requestedCode = _customerCodeCtrl.text.trim();
    final name = _customerNameCtrl.text.trim();
    final representativeEmail =
        _customerRepresentativeEmailCtrl.text.trim().toLowerCase();
    final representativeNickname =
        _customerRepresentativeNicknameCtrl.text.trim().toLowerCase();
    final representativeDisplayName =
        _customerRepresentativeDisplayNameCtrl.text.trim();
    if (organizationId == null) return;
    if (name.length < 2) {
      xpDlg(context, 'Заказчик', 'Введите название заказчика.');
      return;
    }
    if (inviteRepresentative) {
      if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
          .hasMatch(representativeEmail)) {
        xpDlg(context, 'Представитель', 'Введите корректный email.');
        return;
      }
      if (!RegExp(r'^[a-z0-9_]{3,24}$').hasMatch(representativeNickname)) {
        xpDlg(
          context,
          'Представитель',
          'Ник: 3–24 символа, латиница, цифры и подчёркивание.',
        );
        return;
      }
      if (representativeDisplayName.isEmpty) {
        xpDlg(context, 'Представитель', 'Введите имя представителя.');
        return;
      }
      final seatLimit = widget.entitlements.limit(
        UsageLimit.customerRepresentativeSeats,
      );
      final usedSeats = _organizationParticipants
          .where((participant) => participant.role == OrganizationRole.customer)
          .length;
      if (seatLimit != null && usedSeats >= seatLimit) {
        xpDlg(
          context,
          'Нет свободных мест для представителей',
          'Использовано $usedSeats из $seatLimit мест представителей заказчиков. '
              'Введённые данные оставлены в строке. Освободите место или '
              'измените тариф и повторите приглашение.',
        );
        return;
      }
    }

    final existingCustomer = _existingCustomerForDraft(name);
    final targetCustomerId = existingCustomer?.id ?? _editingCustomerId;
    final managerUserId =
        _selectedCustomerManagerId ?? existingCustomer?.primaryManagerUserId;

    setState(() => _customerBusy = true);
    try {
      Future<String> save(String code) => _customerService.saveCustomer(
            organizationId: organizationId,
            code: code,
            name: name,
            managerUserId: managerUserId,
            customerUserId: _selectedCustomerUserId,
            customerId: targetCustomerId,
          );

      late final String customerId;
      if (inviteRepresentative &&
          (existingCustomer != null ||
              (_customerDraftForRepresentative && targetCustomerId != null))) {
        // Adding another representative must not rewrite the customer. Older
        // server versions replaced customer links during such an update.
        customerId = targetCustomerId!;
      } else {
        try {
          customerId = await save(existingCustomer?.code ?? requestedCode);
        } catch (error) {
          final needsLegacyCode = targetCustomerId == null &&
              requestedCode.isEmpty &&
              error.toString().toLowerCase().contains('customer code');
          if (!needsLegacyCode) rethrow;
          customerId = await save(_nextCustomerCode());
        }
      }
      if (_customerRequestBeingCreatedId != null) {
        await _customerService.resolveRequest(
          requestId: _customerRequestBeingCreatedId!,
          customerId: customerId,
        );
      }
      Object? invitationError;
      if (inviteRepresentative) {
        try {
          await _organizationService.inviteMember(
            organizationId: organizationId,
            email: representativeEmail,
            nickname: representativeNickname,
            displayName: representativeDisplayName,
            role: OrganizationRole.customer,
            functions: const {},
            customerId: customerId,
          );
        } catch (error) {
          invitationError = error;
        }
      }
      final invitationWasSaved = _invitationWasSaved(invitationError);
      if (invitationError == null || invitationWasSaved) {
        _clearCustomerForm(notify: false);
      }
      final customers = await _customerService.listCustomers(
        organizationId,
        includeArchived: _showArchivedCustomers,
      );
      var requests = const <OrganizationCustomerRequest>[];
      String? requestsError;
      try {
        requests = await _customerService.listPendingRequests(organizationId);
      } catch (error) {
        requestsError = _customerError(error);
      }
      if (!mounted) return;
      final retainedCustomer =
          customers.where((customer) => customer.id == customerId).firstOrNull;
      setState(() {
        _organizationCustomers = customers;
        _customerRequests = requests;
        _customerDirectoryAvailable = true;
        _customerDirectoryError = null;
        _customerRequestsError = requestsError;
        if (invitationError != null && !invitationWasSaved) {
          _editingCustomerId = customerId;
          _customerDraftForRepresentative = true;
          _customerRequestBeingCreatedId = null;
          _selectedCustomerUserId = null;
          if (retainedCustomer != null) {
            _customerCodeCtrl.text = retainedCustomer.code;
            _customerNameCtrl.text = retainedCustomer.name;
            _selectedCustomerManagerId = retainedCustomer.primaryManagerUserId;
          }
        }
      });
      if (invitationError != null && mounted) {
        if (invitationWasSaved) {
          xpDlg(
            context,
            'Приглашение сохранено, письмо не отправлено',
            _accessError(invitationError),
          );
        } else {
          xpDlg(
            context,
            'Приглашение не отправлено',
            '${_accessError(invitationError)}\n\n'
                'Введённые данные оставлены в строке. Исправьте причину и повторите приглашение.',
          );
        }
      }
    } catch (error) {
      if (mounted) {
        xpDlg(context, 'Заказчик не сохранён', _customerError(error));
      }
    } finally {
      if (mounted) setState(() => _customerBusy = false);
    }
  }

  bool _invitationWasSaved(Object? error) =>
      error is OrganizationInvitationException &&
      error.code == 'delivery_failed';

  String _nextCustomerCode() {
    var largest = 0;
    final pattern = RegExp(r'^C-(\d+)$', caseSensitive: false);
    for (final customer in _organizationCustomers) {
      final match = pattern.firstMatch(customer.code.trim());
      final number = int.tryParse(match?.group(1) ?? '');
      if (number != null && number > largest) largest = number;
    }
    return 'C-${(largest + 1).toString().padLeft(4, '0')}';
  }

  OrganizationCustomer? _existingCustomerForDraft(String rawName) {
    for (final customer in _organizationCustomers) {
      if (customer.id == _editingCustomerId) return customer;
    }
    if (_editingCustomerId != null) return null;

    final normalized = rawName.trim().toLowerCase();
    final displayPattern = RegExp(
      r'^(c-\d+)\s*[·•—–-]\s*(.+)$',
      caseSensitive: false,
    );
    final displayMatch = displayPattern.firstMatch(normalized);
    for (final customer in _organizationCustomers) {
      if (customer.name.trim().toLowerCase() == normalized ||
          customer.displayLabel.trim().toLowerCase() == normalized) {
        return customer;
      }
      if (displayMatch != null &&
          customer.code.toLowerCase() == displayMatch.group(1) &&
          customer.name.trim().toLowerCase() == displayMatch.group(2)?.trim()) {
        return customer;
      }
    }
    return null;
  }

  void _editCustomer(OrganizationCustomer customer) {
    final managerIds = _organizationParticipants
        .where(
          (participant) =>
              !participant.isPending &&
              participant.role != OrganizationRole.customer,
        )
        .map((participant) => participant.userId)
        .whereType<String>()
        .toSet();
    setState(() {
      _editingCustomerId = customer.id;
      _customerDraftForRepresentative = false;
      _customerRequestBeingCreatedId = null;
      _customerCodeCtrl.text = customer.code;
      _customerNameCtrl.text = customer.name;
      _customerRepresentativeEmailCtrl.clear();
      _customerRepresentativeNicknameCtrl.clear();
      _customerRepresentativeDisplayNameCtrl.clear();
      _selectedCustomerManagerId =
          managerIds.contains(customer.primaryManagerUserId)
              ? customer.primaryManagerUserId
              : null;
      _selectedCustomerUserId = null;
    });
  }

  void _prepareCustomerRepresentative(OrganizationCustomer customer) {
    setState(() {
      _editingCustomerId = customer.id;
      _customerDraftForRepresentative = true;
      _customerRequestBeingCreatedId = null;
      _customerCodeCtrl.text = customer.code;
      _customerNameCtrl.text = customer.name;
      _customerRepresentativeEmailCtrl.clear();
      _customerRepresentativeNicknameCtrl.clear();
      _customerRepresentativeDisplayNameCtrl.clear();
      _selectedCustomerManagerId = customer.primaryManagerUserId;
      _selectedCustomerUserId = null;
    });
  }

  void _clearCustomerForm({bool notify = true}) {
    void clear() {
      _editingCustomerId = null;
      _customerDraftForRepresentative = false;
      _customerRequestBeingCreatedId = null;
      _customerCodeCtrl.clear();
      _customerNameCtrl.clear();
      _customerRepresentativeEmailCtrl.clear();
      _customerRepresentativeNicknameCtrl.clear();
      _customerRepresentativeDisplayNameCtrl.clear();
      _selectedCustomerManagerId = null;
      _selectedCustomerUserId = null;
    }

    if (notify && mounted) {
      setState(clear);
    } else {
      clear();
    }
  }

  Future<void> _confirmArchiveCustomer(
    OrganizationCustomer customer,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Переместить заказчика в архив?'),
        content: Text(
          '${customer.code} · ${customer.name}\n\n'
          'Новые работы больше не смогут выбирать этого заказчика.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFB42318),
            ),
            child: const Text('В архив'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _archiveCustomer(customer);
    }
  }

  Future<void> _archiveCustomer(OrganizationCustomer customer) async {
    setState(() => _customerBusy = true);
    try {
      await _customerService.archiveCustomer(customer.id);
      final organizationId = widget.organizationAccess.organizationId;
      if (organizationId != null) {
        final customers = await _customerService.listCustomers(
          organizationId,
          includeArchived: _showArchivedCustomers,
        );
        if (mounted) setState(() => _organizationCustomers = customers);
      }
    } catch (error) {
      if (mounted) {
        xpDlg(context, 'Заказчик не архивирован', _customerError(error));
      }
    } finally {
      if (mounted) setState(() => _customerBusy = false);
    }
  }

  OrganizationCustomer? _matchingCustomerForRequest(
    OrganizationCustomerRequest request,
  ) {
    final requestedName = request.requestedName.trim().toLowerCase();
    return _organizationCustomers
        .where(
          (customer) =>
              customer.active &&
              (customer.name.trim().toLowerCase() == requestedName ||
                  customer.code.trim().toLowerCase() == requestedName),
        )
        .firstOrNull;
  }

  Future<void> _createOrLinkCustomerRequest(
    OrganizationCustomerRequest request, {
    required OrganizationCustomer? existingCustomer,
  }) async {
    if (existingCustomer == null) {
      final requesterCanBeResponsible = _organizationParticipants.any(
        (participant) =>
            !participant.isPending &&
            participant.userId == request.requestedByUserId &&
            participant.role != OrganizationRole.customer,
      );
      setState(() {
        _editingCustomerId = null;
        _customerDraftForRepresentative = false;
        _customerRequestBeingCreatedId = request.id;
        _customerCodeCtrl.clear();
        _customerNameCtrl.text = request.requestedName;
        _selectedCustomerManagerId =
            requesterCanBeResponsible ? request.requestedByUserId : null;
        _selectedCustomerUserId = null;
        _customerRepresentativeEmailCtrl.clear();
        _customerRepresentativeNicknameCtrl.clear();
        _customerRepresentativeDisplayNameCtrl.clear();
      });
      xpDlg(
        context,
        'Данные заявки заполнены',
        'При необходимости добавьте почту, ник и имя представителя. Затем '
            'выберите нужное действие в меню ⋮. Работа свяжется автоматически.',
      );
      return;
    }

    setState(() => _customerBusy = true);
    try {
      await _customerService.resolveRequest(
        requestId: request.id,
        customerId: existingCustomer.id,
      );
      if (mounted) {
        setState(() {
          _customerRequests = _customerRequests
              .where((item) => item.id != request.id)
              .toList(growable: false);
        });
      }
    } catch (error) {
      if (mounted) {
        xpDlg(context, 'Заявка не связана', _customerError(error));
      }
    } finally {
      if (mounted) setState(() => _customerBusy = false);
    }
  }

  String _customerError(Object error) {
    final text = error.toString();
    if (text.contains('customer_representative_invalid_display_name')) {
      return 'Имя представителя должно содержать 2–120 символов.';
    }
    if (text.contains('customer_representative_invalid_email')) {
      return 'Введите корректный email.';
    }
    if (text.contains('customer_representative_invalid_nickname')) {
      return 'Ник: 3–24 символа, латиница, цифры и подчёркивание.';
    }
    if (text.contains('customer_representative_nickname_conflict') ||
        text.contains('customer_representative_invitation_conflict')) {
      return 'Этот email или ник уже используется.';
    }
    if (text.contains('customer_representative_access_denied')) {
      return 'Недостаточно прав для изменения представителя.';
    }
    if (text.contains('update_customer_representative_v1') ||
        text.contains('PGRST202')) {
      return 'Редактирование представителей ещё не подключено. '
          'Нужна миграция 026.';
    }
    if (text.contains('organization_customers') ||
        text.contains('list_organization_customers_v1') ||
        text.contains('PGRST202')) {
      return 'Справочник заказчиков ещё не подключён. Нужна миграция 012.';
    }
    if (text.toLowerCase().contains('duplicate') || text.contains('23505')) {
      return 'Такой код заказчика уже используется.';
    }
    return text;
  }

  void _clearMemberDraft() {
    setState(() {
      _memberEmailCtrl.clear();
      _memberNicknameCtrl.clear();
      _memberDisplayNameCtrl.clear();
      _selectedMemberRole = OrganizationRole.employee;
      _selectedMemberFunctions = {
        OrganizationMemberFunction.inspectionSpecialist,
      };
    });
  }

  Future<void> _handleTeamAction(
    _TeamAction action,
    OrganizationParticipant participant,
    List<OrganizationRole> assignableRoles,
  ) async {
    switch (action) {
      case _TeamAction.edit:
        await _editTeamParticipant(participant, assignableRoles);
      case _TeamAction.resendInvitation:
        await _resendTeamInvitation(participant);
      case _TeamAction.cancelInvitation:
        await _cancelOrganizationInvitation(participant);
      case _TeamAction.remove:
        await _confirmRemoveTeamParticipant(participant);
    }
  }

  Future<void> _resendTeamInvitation(
    OrganizationParticipant participant,
  ) async {
    final organizationId = widget.organizationAccess.organizationId;
    if (organizationId == null) return;
    setState(() => _organizationBusy = true);
    try {
      await _organizationService.inviteMember(
        organizationId: organizationId,
        email: participant.email,
        nickname: participant.nickname,
        displayName: participant.displayName,
        role: participant.role,
        functions: participant.functions,
      );
      final participants =
          await _organizationService.listParticipants(organizationId);
      if (!mounted) return;
      setState(() => _organizationParticipants = participants);
      xpDlg(
        context,
        'Приглашение отправлено',
        'Письмо для ${_participantLabel(participant)} отправлено повторно.',
      );
    } catch (error) {
      if (mounted) {
        xpDlg(context, 'Приглашение не отправлено', _accessError(error));
      }
    } finally {
      if (mounted) setState(() => _organizationBusy = false);
    }
  }

  Future<void> _editTeamParticipant(
    OrganizationParticipant participant,
    List<OrganizationRole> assignableRoles,
  ) async {
    var selectedRole = participant.role;
    var selectedFunctions = Set<OrganizationMemberFunction>.from(
      participant.functions,
    );
    final result = await showDialog<
        ({
          OrganizationRole role,
          Set<OrganizationMemberFunction> functions,
        })>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('Изменить ${_participantLabel(participant)}'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<OrganizationRole>(
                  key: const ValueKey('team-edit-role'),
                  initialValue: selectedRole,
                  decoration: const InputDecoration(
                    labelText: 'Роль',
                    border: OutlineInputBorder(),
                  ),
                  items: assignableRoles
                      .map(
                        (role) => DropdownMenuItem(
                          value: role,
                          child: Text(role.label),
                        ),
                      )
                      .toList(),
                  onChanged: (role) => setDialogState(
                    () => selectedRole = role!,
                  ),
                ),
                if (selectedRole == OrganizationRole.employee) ...[
                  const SizedBox(height: 10),
                  const Text(
                    'Функции',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                  ...OrganizationMemberFunction.values.map(
                    (function) => CheckboxListTile(
                      value: selectedFunctions.contains(function),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: Text(function.label),
                      onChanged: (checked) => setDialogState(() {
                        final next = Set<OrganizationMemberFunction>.from(
                          selectedFunctions,
                        );
                        checked == true
                            ? next.add(function)
                            : next.remove(function);
                        selectedFunctions = next;
                      }),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Отменить'),
            ),
            FilledButton(
              key: const ValueKey('team-edit-save'),
              onPressed: () => Navigator.pop(
                dialogContext,
                (
                  role: selectedRole,
                  functions: selectedRole == OrganizationRole.employee
                      ? selectedFunctions
                      : <OrganizationMemberFunction>{},
                ),
              ),
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );
    if (result == null || participant.userId == null) return;

    final organizationId = widget.organizationAccess.organizationId;
    if (organizationId == null) return;
    setState(() => _organizationBusy = true);
    try {
      await _organizationService.updateMember(
        organizationId: organizationId,
        userId: participant.userId!,
        role: result.role,
        functions: result.functions,
      );
      final participants =
          await _organizationService.listParticipants(organizationId);
      if (!mounted) return;
      setState(() => _organizationParticipants = participants);
    } catch (error) {
      if (mounted) {
        xpDlg(context, 'Участник не изменён', _accessError(error));
      }
    } finally {
      if (mounted) setState(() => _organizationBusy = false);
    }
  }

  Future<void> _confirmRemoveTeamParticipant(
    OrganizationParticipant participant,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить из организации?'),
        content: Text(
          '${_participantLabel(participant)} потеряет рабочие права. '
          'Его личный аккаунт не удаляется.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отменить'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true || participant.userId == null) return;
    final organizationId = widget.organizationAccess.organizationId;
    if (organizationId == null) return;

    setState(() => _organizationBusy = true);
    try {
      await _organizationService.removeMember(
        organizationId: organizationId,
        userId: participant.userId!,
      );
      final participants =
          await _organizationService.listParticipants(organizationId);
      if (!mounted) return;
      setState(() => _organizationParticipants = participants);
    } catch (error) {
      if (mounted) {
        xpDlg(context, 'Участник не удалён', _accessError(error));
      }
    } finally {
      if (mounted) setState(() => _organizationBusy = false);
    }
  }

  Future<void> _handleCustomerAction(
    _CustomerAction action,
    OrganizationCustomer customer,
    OrganizationCustomerRepresentative? representative,
  ) async {
    switch (action) {
      case _CustomerAction.edit:
        _editCustomer(customer);
      case _CustomerAction.editRepresentative:
        if (representative != null) {
          await _editCustomerRepresentative(customer, representative);
        }
      case _CustomerAction.addRepresentative:
        _prepareCustomerRepresentative(customer);
      case _CustomerAction.linkExistingRepresentative:
        await _linkExistingCustomerRepresentative(customer);
      case _CustomerAction.resendInvitation:
        if (representative != null) {
          await _resendCustomerInvitation(customer, representative);
        }
      case _CustomerAction.cancelInvitation:
        if (representative != null) {
          await _cancelCustomerInvitation(representative);
        }
      case _CustomerAction.openJobs:
        await _openCustomerJobs(customer);
      case _CustomerAction.archive:
        await _confirmArchiveCustomer(customer);
      case _CustomerAction.restore:
        await _restoreCustomer(customer);
    }
  }

  Future<void> _editCustomerRepresentative(
    OrganizationCustomer customer,
    OrganizationCustomerRepresentative representative,
  ) async {
    final organizationId = widget.organizationAccess.organizationId;
    if (organizationId == null) return;
    final formKey = GlobalKey<FormState>();
    var email = representative.email;
    var nickname = representative.nickname;
    var displayName = representative.displayName;
    final result =
        await showDialog<({String email, String nickname, String displayName})>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text(
          'Изменить представителя',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
        ),
        content: SizedBox(
          width: 480,
          child: Form(
            key: formKey,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextFormField(
                initialValue: email,
                enabled: representative.pending,
                decoration: const InputDecoration(
                  labelText: 'Email',
                  border: OutlineInputBorder(),
                ),
                validator: (value) {
                  if (!representative.pending) return null;
                  return RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
                          .hasMatch(value?.trim() ?? '')
                      ? null
                      : 'Введите корректный email';
                },
                onChanged: (value) => email = value,
              ),
              const SizedBox(height: 10),
              TextFormField(
                initialValue: nickname,
                enabled: representative.pending,
                decoration: const InputDecoration(
                  labelText: 'Ник',
                  border: OutlineInputBorder(),
                ),
                validator: (value) {
                  if (!representative.pending) return null;
                  return RegExp(r'^[a-z0-9_]{3,24}$')
                          .hasMatch(value?.trim().toLowerCase() ?? '')
                      ? null
                      : '3–24 символа: латиница, цифры, _';
                },
                onChanged: (value) => nickname = value,
              ),
              const SizedBox(height: 10),
              TextFormField(
                key: const ValueKey('customer-representative-display-name'),
                initialValue: displayName,
                decoration: const InputDecoration(
                  labelText: 'Имя',
                  border: OutlineInputBorder(),
                ),
                validator: (value) {
                  final length = value?.trim().length ?? 0;
                  return length >= 2 && length <= 120
                      ? null
                      : 'От 2 до 120 символов';
                },
                onChanged: (value) => displayName = value,
              ),
              if (!representative.pending) ...[
                const SizedBox(height: 10),
                const Text(
                  'Email и ник активного аккаунта меняет '
                  'сам представитель в разделе «Аккаунт».',
                  style: TextStyle(fontSize: 12, color: Colors.black54),
                ),
              ],
            ]),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Отменить'),
          ),
          FilledButton(
            onPressed: () {
              if (formKey.currentState?.validate() != true) return;
              Navigator.pop(
                dialogContext,
                (
                  email: email.trim().toLowerCase(),
                  nickname: nickname.trim().toLowerCase(),
                  displayName: displayName.trim(),
                ),
              );
            },
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    if (result == null || !mounted) return;

    setState(() => _customerBusy = true);
    try {
      await _customerService.updateRepresentative(
        customerId: customer.id,
        userId: representative.userId,
        invitationId: representative.invitationId,
        email: result.email,
        nickname: result.nickname,
        displayName: result.displayName,
      );
      Object? deliveryError;
      if (representative.pending) {
        try {
          await _organizationService.inviteMember(
            organizationId: organizationId,
            email: result.email,
            nickname: result.nickname,
            displayName: result.displayName,
            role: OrganizationRole.customer,
            functions: const {},
            customerId: customer.id,
          );
        } catch (error) {
          deliveryError = error;
        }
      }
      final customers = await _customerService.listCustomers(
        organizationId,
        includeArchived: _showArchivedCustomers,
      );
      final participants =
          await _organizationService.listParticipants(organizationId);
      if (!mounted) return;
      setState(() {
        _organizationCustomers = customers;
        _organizationParticipants = participants;
      });
      if (deliveryError != null) {
        xpDlg(
          context,
          'Данные сохранены, письмо не отправлено',
          _accessError(deliveryError),
        );
      }
    } catch (error) {
      if (mounted) {
        xpDlg(
          context,
          'Представитель не изменён',
          _customerError(error),
        );
      }
    } finally {
      if (mounted) setState(() => _customerBusy = false);
    }
  }

  Future<void> _linkExistingCustomerRepresentative(
    OrganizationCustomer customer,
  ) async {
    final linkedUserIds = customer.allRepresentatives
        .map((representative) => representative.userId)
        .whereType<String>()
        .toSet();
    final candidates = _organizationParticipants
        .where(
          (participant) =>
              !participant.isPending &&
              participant.userId != null &&
              participant.role == OrganizationRole.customer &&
              !linkedUserIds.contains(participant.userId),
        )
        .toList();
    if (candidates.isEmpty) {
      xpDlg(
        context,
        'Представители',
        'Нет других зарегистрированных представителей для подключения.',
      );
      return;
    }

    String? selectedUserId = candidates.first.userId;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('Представитель: ${customer.name}'),
          content: SizedBox(
            width: 440,
            child: DropdownButtonFormField<String>(
              initialValue: selectedUserId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Зарегистрированный заказчик',
                border: OutlineInputBorder(),
              ),
              items: candidates
                  .map(
                    (participant) => DropdownMenuItem(
                      value: participant.userId,
                      child: Text(
                        participant.nickname.isNotEmpty
                            ? participant.nickname
                            : participant.displayName,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (value) =>
                  setDialogState(() => selectedUserId = value),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Отменить'),
            ),
            FilledButton(
              onPressed: selectedUserId == null
                  ? null
                  : () => Navigator.pop(dialogContext, true),
              child: const Text('Подключить'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || selectedUserId == null || !mounted) return;

    final organizationId = widget.organizationAccess.organizationId;
    if (organizationId == null) return;
    setState(() => _customerBusy = true);
    try {
      await _customerService.saveCustomer(
        organizationId: organizationId,
        code: customer.code,
        name: customer.name,
        managerUserId: customer.primaryManagerUserId,
        customerUserId: selectedUserId,
        customerId: customer.id,
      );
      final customers = await _customerService.listCustomers(
        organizationId,
        includeArchived: _showArchivedCustomers,
      );
      if (mounted) setState(() => _organizationCustomers = customers);
    } catch (error) {
      if (mounted) {
        xpDlg(
          context,
          'Представитель не подключён',
          _customerError(error),
        );
      }
    } finally {
      if (mounted) setState(() => _customerBusy = false);
    }
  }

  Future<void> _restoreCustomer(OrganizationCustomer customer) async {
    setState(() => _customerBusy = true);
    try {
      await _customerService.restoreCustomer(customer.id);
      final organizationId = widget.organizationAccess.organizationId;
      if (organizationId != null) {
        final customers = await _customerService.listCustomers(
          organizationId,
          includeArchived: _showArchivedCustomers,
        );
        if (mounted) setState(() => _organizationCustomers = customers);
      }
    } catch (error) {
      if (mounted) {
        xpDlg(
          context,
          'Заказчик не восстановлен',
          _customerError(error),
        );
      }
    } finally {
      if (mounted) setState(() => _customerBusy = false);
    }
  }

  Future<void> _resendCustomerInvitation(
    OrganizationCustomer customer,
    OrganizationCustomerRepresentative representative,
  ) async {
    final organizationId = widget.organizationAccess.organizationId;
    if (organizationId == null || !representative.pending) return;
    setState(() => _customerBusy = true);
    try {
      await _organizationService.inviteMember(
        organizationId: organizationId,
        email: representative.email,
        nickname: representative.nickname,
        displayName: representative.displayName,
        role: OrganizationRole.customer,
        functions: const {},
        customerId: customer.id,
      );
      final customers = await _customerService.listCustomers(
        organizationId,
        includeArchived: _showArchivedCustomers,
      );
      final participants =
          await _organizationService.listParticipants(organizationId);
      if (!mounted) return;
      setState(() {
        _organizationCustomers = customers;
        _organizationParticipants = participants;
      });
      xpDlg(
        context,
        'Приглашение отправлено',
        'Письмо для ${representative.nickname} отправлено повторно.',
      );
    } catch (error) {
      if (mounted) {
        xpDlg(context, 'Приглашение не отправлено', _accessError(error));
      }
    } finally {
      if (mounted) setState(() => _customerBusy = false);
    }
  }

  Future<void> _cancelCustomerInvitation(
    OrganizationCustomerRepresentative representative,
  ) async {
    final invitationId = representative.invitationId;
    final organizationId = widget.organizationAccess.organizationId;
    if (invitationId == null || organizationId == null) return;
    setState(() => _customerBusy = true);
    try {
      await _organizationService.cancelInvitation(invitationId);
      final customers = await _customerService.listCustomers(
        organizationId,
        includeArchived: _showArchivedCustomers,
      );
      final participants =
          await _organizationService.listParticipants(organizationId);
      if (!mounted) return;
      setState(() {
        _organizationCustomers = customers;
        _organizationParticipants = participants;
      });
    } catch (error) {
      if (mounted) {
        xpDlg(context, 'Приглашение не отменено', _accessError(error));
      }
    } finally {
      if (mounted) setState(() => _customerBusy = false);
    }
  }

  Future<void> _openCustomerJobs(OrganizationCustomer customer) async {
    setState(() => _customerBusy = true);
    try {
      final jobs = await _customerService.listCustomerJobs(customer.id);
      if (!mounted) return;
      if (jobs.isEmpty) {
        xpDlg(
          context,
          'Работы: ${customer.name}',
          'Работы заказчика пока отсутствуют.',
        );
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('Работы: ${customer.name}'),
          content: SizedBox(
            width: 560,
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: jobs.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (_, index) {
                final job = jobs[index];
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(job.number),
                  subtitle: Text(
                    '${_customerJobStatusLabel(job.status)} · '
                    '${_shortDate(job.updatedAt)}',
                  ),
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Закрыть'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) {
        xpDlg(context, 'Работы недоступны', _customerError(error));
      }
    } finally {
      if (mounted) setState(() => _customerBusy = false);
    }
  }

  String _customerJobStatusLabel(String status) {
    switch (status) {
      case 'completed':
        return 'завершена';
      case 'archived':
        return 'в архиве';
      default:
        return 'активна';
    }
  }

  String _shortDate(DateTime value) {
    final local = value.toLocal();
    String two(int number) => number.toString().padLeft(2, '0');
    return '${two(local.day)}.${two(local.month)}.${local.year}';
  }

  Future<void> _inviteOrganizationMember() async {
    final organizationId = widget.organizationAccess.organizationId;
    final email = _memberEmailCtrl.text.trim().toLowerCase();
    final nickname = _memberNicknameCtrl.text.trim().toLowerCase();
    final displayName = _memberDisplayNameCtrl.text.trim();
    final invitationRole = _selectedMemberRole;
    if (organizationId == null) return;
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      xpDlg(context, 'Приглашение', 'Введите корректный email.');
      return;
    }
    if (!RegExp(r'^[a-z0-9_]{3,24}$').hasMatch(nickname)) {
      xpDlg(
        context,
        'Приглашение',
        'Ник: 3-24 символа, латиница, цифры и подчёркивание.',
      );
      return;
    }
    if (displayName.isEmpty) {
      xpDlg(context, 'Приглашение', 'Введите имя пользователя.');
      return;
    }

    setState(() => _organizationBusy = true);
    try {
      final result = await _organizationService.inviteMember(
        organizationId: organizationId,
        email: email,
        nickname: nickname,
        displayName: displayName,
        role: invitationRole,
        functions: invitationRole == OrganizationRole.employee
            ? _selectedMemberFunctions
            : const {},
      );
      final participants =
          await _organizationService.listParticipants(organizationId);
      if (!mounted) return;
      setState(() {
        _organizationParticipants = participants;
        _clearMemberDraftWithoutNotify();
      });
      xpDlg(
        context,
        'Приглашение отправлено',
        '${result.email}\nНик: ${result.nickname}\nРоль: ${invitationRole.label}',
      );
    } catch (error) {
      if (mounted) {
        xpDlg(context, 'Приглашение не отправлено', _accessError(error));
      }
    } finally {
      if (mounted) setState(() => _organizationBusy = false);
    }
  }

  void _clearMemberDraftWithoutNotify() {
    _memberEmailCtrl.clear();
    _memberNicknameCtrl.clear();
    _memberDisplayNameCtrl.clear();
    _selectedMemberRole = OrganizationRole.employee;
    _selectedMemberFunctions = {
      OrganizationMemberFunction.inspectionSpecialist,
    };
  }

  Future<void> _cancelOrganizationInvitation(
    OrganizationParticipant participant,
  ) async {
    setState(() => _organizationBusy = true);
    try {
      await _organizationService.cancelInvitation(participant.id);
      final organizationId = widget.organizationAccess.organizationId;
      if (organizationId != null) {
        final participants =
            await _organizationService.listParticipants(organizationId);
        if (mounted) {
          setState(() => _organizationParticipants = participants);
        }
      }
    } catch (error) {
      if (mounted) {
        xpDlg(context, 'Приглашение не отменено', _accessError(error));
      }
    } finally {
      if (mounted) setState(() => _organizationBusy = false);
    }
  }

  String _participantLabel(OrganizationParticipant participant) {
    if (participant.nickname.trim().isNotEmpty) {
      return participant.nickname.trim();
    }
    if (participant.displayName.trim().isNotEmpty) {
      return participant.displayName.trim();
    }
    return participant.email.trim();
  }

  String _accessError(Object error) {
    if (error is OrganizationInvitationException) {
      switch (error.code) {
        case 'nickname_conflict':
          return 'Этот ник уже принадлежит другому аккаунту. Проверьте email или выберите другой ник.';
        case 'email_conflict':
          return 'Для этого email уже есть приглашение в другую организацию.';
        case 'already_member':
          return 'Этот пользователь уже состоит в организации.';
        case 'seat_limit':
          return 'Достигнут лимит внутренних участников текущего плана.';
        case 'customer_seat_limit':
          return 'Достигнут лимит представителей заказчиков текущего плана.';
        case 'access_denied':
          return 'Недостаточно прав для управления участниками.';
        case 'invalid_email':
          return 'Введите корректный email.';
        case 'invalid_nickname':
          return 'Ник: 3-24 символа, латиница, цифры и подчёркивание.';
        case 'delivery_failed':
          return 'Приглашение сохранено, но письмо не отправлено. Повторите отправку позже.';
        case 'server_not_ready':
          return 'Сервер приглашений ещё не обновлён.';
        default:
          return error.message;
      }
    }
    final text = error.toString();
    if (text.contains('current_organization_access_v2') ||
        text.contains('create_organization_v2') ||
        text.contains('PGRST202')) {
      return 'Серверная схема организации ещё не подключена. Сначала проверьте миграцию 006 на staging.';
    }
    if (text.contains('invite-organization-member') ||
        text.contains('organization_invitations') ||
        text.contains('list_organization_participants_v1')) {
      return 'Приглашения ещё не подключены на сервере. Нужны миграция 010 и Edge Function приглашений.';
    }
    if (text.contains('seat limit')) {
      return 'Достигнут лимит участников текущего плана.';
    }
    return text;
  }

  String _accessSourceLabel() {
    if (widget.entitlements.legacyFallback) {
      return 'переходный доступ';
    }
    return 'серверные права Supabase';
  }

  String _accessStatusLabel() {
    if (widget.entitlements.legacyFallback) return 'переходный';
    final validUntil = widget.entitlements.validUntil;
    final date = validUntil == null ? null : _shortDate(validUntil);
    if (widget.entitlements.subscriptionExpired) {
      return 'истёк ${date ?? ''}'.trim();
    }
    switch (widget.entitlements.subscriptionStatus) {
      case 'trialing':
        return date == null ? 'пробный период' : 'пробный период до $date';
      case 'grace':
        return date == null ? 'льготный период' : 'льготный период до $date';
      case 'paused':
        return 'приостановлен';
      case 'cancelled':
        return 'отменён';
      case 'active':
      case '':
        return date == null ? 'активен' : 'активен до $date';
      default:
        return 'неактивен';
    }
  }

  String _capabilityLabel(ProductCapability capability) {
    switch (capability) {
      case ProductCapability.runInspection:
        return 'Запуск сравнения';
      case ProductCapability.exactDeltaE:
        return 'Точная Delta E';
      case ProductCapability.ocr:
        return 'OCR / вычитка текста';
      case ProductCapability.barcode:
        return 'Штрихкоды и QR';
      case ProductCapability.aiAnalysis:
        return 'AI-анализ';
      case ProductCapability.protocolHistory:
        return 'Протоколы проверок';
      case ProductCapability.multipleReferences:
        return 'Несколько эталонов';
      case ProductCapability.cloudSync:
        return 'Синхронизация данных';
      case ProductCapability.cloudAssets:
        return 'Облачные изображения';
      case ProductCapability.pdfReports:
        return 'PDF-отчёты';
      case ProductCapability.collaboration:
        return 'Чат и совместная работа';
    }
  }

  String _permissionLabel(OrganizationPermission permission) {
    switch (permission) {
      case OrganizationPermission.runInspection:
        return 'Проводить проверки';
      case OrganizationPermission.manageReferences:
        return 'Управлять эталонами';
      case OrganizationPermission.viewProtocols:
        return 'Смотреть протоколы';
      case OrganizationPermission.addComments:
        return 'Комментировать';
      case OrganizationPermission.manageJobs:
        return 'Управлять работами';
      case OrganizationPermission.manageSettings:
        return 'Менять рабочие настройки';
      case OrganizationPermission.manageMembers:
        return 'Управлять участниками';
      case OrganizationPermission.manageBilling:
        return 'Управлять оплатой';
      case OrganizationPermission.manageOrganization:
        return 'Владение организацией';
    }
  }

  String _jobFunctionDescription(JobFunction function) {
    switch (function) {
      case JobFunction.manager:
        return 'заказ, участники и связь с заказчиком';
      case JobFunction.designer:
        return 'макеты, версии и исправления';
      case JobFunction.inspectionSpecialist:
        return 'эталон, образцы, сравнение и протокол';
    }
  }

  Widget _calibrationSection() {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _settingsPanel(
        title: 'Калибровочные точки и лупа',
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _toggleRow(
            'Лупа при постановке точки',
            'первый клик открывает увеличенный фрагмент, второй ставит точку',
            _calibrationSettings.loupeEnabled,
            (v) => setState(() {
              _calibrationSettings =
                  _calibrationSettings.copyWith(loupeEnabled: v);
            }),
          ),
          _optionChips(
            label: 'Увеличение лупы по умолчанию',
            value: '${_calibrationSettings.loupeZoom.toStringAsFixed(0)}x',
            values: const ['4x', '8x', '12x'],
            onSelect: (v) {
              final zoom = double.parse(v.replaceAll('x', ''));
              setState(() {
                _calibrationSettings =
                    _calibrationSettings.copyWith(loupeZoom: zoom);
              });
            },
          ),
          _sliderRow(
            title: 'Сила ч/б магнита',
            subtitle: 'автоподтяжка к резкой границе в быстром режиме без лупы',
            value: _calibrationSettings.magnetMaxShiftPx,
            min: 0,
            max: 8,
            divisions: 8,
            suffix: 'px',
            onChanged: (v) => setState(() {
              _calibrationSettings =
                  _calibrationSettings.copyWith(magnetMaxShiftPx: v);
            }),
          ),
          const SizedBox(height: 6),
          _infoRow(
            'Рекомендация',
            _calibrationSettings.loupeEnabled
                ? 'лупа: выбранная вручную точка не сдвигается'
                : _calibrationSettings.magnetMaxShiftPx <= 0.1
                    ? 'ручная точка без автоподтяжки'
                    : 'без лупы удобно 1-2 px; больше 4 px может уводить точку',
          ),
        ]),
      ),
      const SizedBox(height: 10),
      _notePanel(
        'Для контрольного теста одним и тем же файлом используйте одинаковые пары точек и порядок: точка 1 на эталоне должна быть той же точкой 1 на образце.',
      ),
    ]);
  }

  Widget _colorSection() {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _settingsPanel(
        title: 'Профиль цветового измерения',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _optionChips(
              label: 'Формула Delta E',
              value: _colorMeasurementSettings.deltaEFormula.label,
              values: DeltaEFormula.values.map((value) => value.label).toList(),
              onSelect: (value) => setState(() {
                _colorMeasurementSettings = _colorMeasurementSettings.copyWith(
                  deltaEFormula: DeltaEFormula.values.firstWhere(
                    (formula) => formula.label == value,
                  ),
                );
              }),
            ),
            _optionChips(
              label: 'Апертура точки',
              value: _colorMeasurementSettings.aperture.label,
              values: MeasurementAperture.values
                  .map((value) => value.label)
                  .toList(),
              onSelect: (value) => setState(() {
                _colorMeasurementSettings = _colorMeasurementSettings.copyWith(
                  aperture: MeasurementAperture.values.firstWhere(
                    (aperture) => aperture.label == value,
                  ),
                );
              }),
            ),
            _infoRow(
              'Применение',
              '${_colorMeasurementSettings.deltaEFormula.shortLabel} применяется к карте и точке; апертура ${_colorMeasurementSettings.aperture.label} усредняет круглую область точки',
            ),
          ],
        ),
      ),
      const SizedBox(height: 10),
      _settingsPanel(
        title: 'Цветовая карта',
        child: Column(children: [
          _sliderRow(
            title: 'Допуск контура Delta E',
            subtitle:
                'подавляет ореолы по краям текста и штрихов в цветовой карте; ЧБ геометрия остается строгой',
            value: _compareSettings.deltaEdgeTolerancePx.toDouble(),
            min: 0,
            max: 6,
            divisions: 6,
            suffix: 'px',
            onChanged: (v) => setState(() {
              _compareSettings = _compareSettings.copyWith(
                deltaEdgeTolerancePx: v.round(),
              );
            }),
          ),
          _infoRow(
            'Режим',
            _compareSettings.deltaEdgeTolerancePx == 0
                ? 'строгий Delta E без слияния контуров'
                : 'Delta E сливает совпадающие контуры; смещение и потерю штрихов показывает ЧБ геометрия',
          ),
        ]),
      ),
    ]);
  }

  bool get _personalPrintConditions =>
      widget.organizationAccess.organizationId == null;

  bool get _personalPrintConditionsAllowed =>
      _personalPrintConditions &&
      widget.entitlements.plan == PlanTier.pro &&
      widget.historyOwnerId != 'guest' &&
      widget.historyOwnerId.trim().isNotEmpty;

  String? get _printConditionWorkspaceId => _personalPrintConditions
      ? (_personalPrintConditionsAllowed ? widget.historyOwnerId : null)
      : widget.organizationAccess.organizationId;

  PrintConditionService? get _printConditionService => _personalPrintConditions
      ? (_personalPrintConditionsAllowed
          ? widget.personalPrintConditionService
          : null)
      : widget.printConditionService;

  Future<void> _loadPrintConditions() async {
    final request = ++_printConditionsRequest;
    final workspaceId = _printConditionWorkspaceId;
    final service = _printConditionService;
    if (workspaceId == null || service == null) {
      if (mounted) {
        setState(() {
          _printConditions = const [];
          _printConditionsLoading = false;
          _canManagePrintConditions = false;
          _canAdministerPrintConditions = false;
          _printConditionsError = workspaceId == null
              ? null
              : 'Сервис условий печати не подключён.';
        });
      }
      return;
    }
    if (widget.organizationAccess.role == OrganizationRole.customer) return;
    setState(() {
      _printConditionsLoading = true;
      _printConditionsError = null;
    });
    try {
      final results = await Future.wait<Object>([
        service.canManageConditions(workspaceId),
        service.canAdministerConditions(workspaceId),
        service.listConditions(workspaceId, includeArchived: true),
      ]);
      if (!mounted || request != _printConditionsRequest) return;
      setState(() {
        _canManagePrintConditions = results[0] as bool;
        _canAdministerPrintConditions = results[1] as bool;
        _printConditions = results[2] as List<PrintCondition>;
      });
    } catch (_) {
      if (!mounted || request != _printConditionsRequest) return;
      setState(() {
        _printConditions = const [];
        _canManagePrintConditions = false;
        _canAdministerPrintConditions = false;
        _printConditionsError = _personalPrintConditions
            ? 'Не удалось загрузить личные профили. Проверьте подключение и повторите.'
            : 'Хранилище условий печати пока недоступно. Проверьте подключение и миграции 027–028.';
      });
    } finally {
      if (mounted && request == _printConditionsRequest) {
        setState(() => _printConditionsLoading = false);
      }
    }
  }

  Future<PrintConditionDraft?> _printConditionDraftDialog({
    required PrintConditionSource source,
    PrintCondition? existing,
  }) =>
      showDialog<PrintConditionDraft>(
        context: context,
        builder: (_) =>
            PrintConditionDraftDialog(source: source, existing: existing),
      );

  Future<void> _editPrintCondition(PrintCondition condition) async {
    final service = _printConditionService;
    final personal = _personalPrintConditions;
    final workspaceId = _printConditionWorkspaceId;
    bool current() =>
        mounted &&
        workspaceId == _printConditionWorkspaceId &&
        personal == _personalPrintConditions;
    if (service == null ||
        workspaceId == null ||
        !_canManagePrintConditions ||
        condition.status != PrintConditionStatus.draft ||
        condition.usedInJobs ||
        (personal ? condition.ownerUserId : condition.organizationId) !=
            workspaceId) {
      return;
    }
    final draft = await _printConditionDraftDialog(
        source: condition.source, existing: condition);
    if (draft == null || !current() || !_canManagePrintConditions) return;
    setState(() => _printConditionsLoading = true);
    try {
      await service.updateDraft(
          workspaceId: workspaceId, conditionId: condition.id, draft: draft);
      if (current()) await _loadPrintConditions();
    } catch (_) {
      if (mounted && current()) {
        await xpDlg(context, 'Профиль не сохранён',
            'Проверьте соединение и права доступа, затем повторите.');
      }
    } finally {
      if (current()) setState(() => _printConditionsLoading = false);
    }
  }

  Future<void> _createQuickPrintCondition() async {
    final workspaceId = _printConditionWorkspaceId;
    final personal = _personalPrintConditions;
    final service = _printConditionService;
    bool current() =>
        mounted &&
        workspaceId == _printConditionWorkspaceId &&
        personal == _personalPrintConditions;
    if (workspaceId == null || service == null || !_canManagePrintConditions) {
      return;
    }
    final draft = await _printConditionDraftDialog(
      source: PrintConditionSource.quickCamera,
    );
    if (draft == null || !current() || !_canManagePrintConditions) return;
    setState(() => _printConditionsLoading = true);
    try {
      await service.createQuickDraft(
        workspaceId: workspaceId,
        draft: draft,
      );
      if (!mounted || !current()) return;
      await _loadPrintConditions();
      if (mounted && current()) {
        await xpDlg(
          context,
          'Черновик создан',
          'Следующий этап — распечатать шкалу, снять её откалиброванной камерой и проверить контрольные поля.',
        );
      }
    } catch (_) {
      if (mounted && current()) {
        await xpDlg(
          context,
          'Черновик не создан',
          personal
              ? 'Не удалось сохранить личный профиль. Проверьте соединение и повторите.'
              : 'Операция доступна сотруднику с функцией специалиста проверки. Проверьте миграцию 027.',
        );
      }
    } finally {
      if (current()) setState(() => _printConditionsLoading = false);
    }
  }

  Future<void> _importIccPrintCondition() async {
    final workspaceId = _printConditionWorkspaceId;
    final personal = _personalPrintConditions;
    final service = _printConditionService;
    bool current() =>
        mounted &&
        workspaceId == _printConditionWorkspaceId &&
        personal == _personalPrintConditions;
    if (workspaceId == null || service == null || !_canManagePrintConditions) {
      return;
    }
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['icc', 'icm'],
    );
    if (file == null || !mounted || !current()) return;
    final bytes = await file.readAsBytes();
    if (!mounted || !current()) return;
    if (bytes.isEmpty) {
      await xpDlg(context, 'ICC не прочитан', 'Выбранный файл пуст.');
      return;
    }
    final inspection = IccProfileInspector.inspect(bytes, fileName: file.name);
    if (!inspection.accepted) {
      await xpDlg(
        context,
        'ICC не подходит',
        inspection.problems.join('\n'),
      );
      return;
    }
    final draft = await _printConditionDraftDialog(
      source: PrintConditionSource.iccImport,
    );
    if (draft == null || !current() || !_canManagePrintConditions) return;
    setState(() => _printConditionsLoading = true);
    try {
      await service.createIccDraft(
        workspaceId: workspaceId,
        draft: draft,
        fileName: file.name,
        bytes: bytes,
        inspection: inspection,
      );
      if (!mounted || !current()) return;
      await _loadPrintConditions();
      if (mounted && current()) {
        await xpDlg(
          context,
          'ICC загружен',
          personal
              ? 'Личный ICC сохранён как черновик. Проверка отпечатка и применение к расчёту пока не подключены.'
              : 'Профиль сохранён как черновик. Перед публикацией специалист проверяет условие печати и контрольный отпечаток.',
        );
      }
    } catch (_) {
      if (mounted && current()) {
        await xpDlg(
          context,
          'ICC не загружен',
          personal
              ? 'Не удалось сохранить личный ICC. Проверьте соединение и повторите.'
              : 'Не удалось сохранить профиль организации. Проверьте права специалиста и миграцию 027.',
        );
      }
    } finally {
      if (current()) setState(() => _printConditionsLoading = false);
    }
  }

  Future<void> _confirmPrintConditionAction(
    PrintCondition condition,
    _PrintConditionAction action,
  ) async {
    final title = switch (action) {
      _PrintConditionAction.archive => 'Удалить профиль?',
      _PrintConditionAction.restore => 'Восстановить профиль?',
      _PrintConditionAction.deletePermanently => 'Удалить профиль навсегда?',
    };
    final message = switch (action) {
      _PrintConditionAction.archive => _personalPrintConditions
          ? '«${condition.displayName}» будет перемещён в личный архив. Его можно восстановить.'
          : '«${condition.displayName}» исчезнет из активного списка и новых работ. '
              'История сохранится, а специалист сможет восстановить профиль из архива. '
              'Администратор получит служебное уведомление.',
      _PrintConditionAction.restore =>
        '«${condition.displayName}» вернётся в активный список с прежним статусом.',
      _PrintConditionAction.deletePermanently =>
        '«${condition.displayName}» будет удалён без возможности восстановления. '
            'Это разрешено только для профиля, который никогда не использовался в работе.',
    };
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: action == _PrintConditionAction.deletePermanently
                ? FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFB42318),
                  )
                : null,
            child: Text(switch (action) {
              _PrintConditionAction.archive => 'В архив',
              _PrintConditionAction.restore => 'Восстановить',
              _PrintConditionAction.deletePermanently => 'Удалить навсегда',
            }),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _runPrintConditionAction(condition, action);
    }
  }

  Future<void> _runPrintConditionAction(
    PrintCondition condition,
    _PrintConditionAction action,
  ) async {
    final service = _printConditionService;
    final personal = _personalPrintConditions;
    final workspaceId = _printConditionWorkspaceId;
    bool current() =>
        mounted &&
        workspaceId == _printConditionWorkspaceId &&
        personal == _personalPrintConditions;
    if (service == null ||
        workspaceId == null ||
        (personal ? condition.ownerUserId : condition.organizationId) !=
            workspaceId ||
        (action == _PrintConditionAction.deletePermanently
            ? !_canAdministerPrintConditions
            : !_canManagePrintConditions)) {
      return;
    }
    setState(() => _printConditionsLoading = true);
    try {
      switch (action) {
        case _PrintConditionAction.archive:
          await service.archiveCondition(condition.id);
          break;
        case _PrintConditionAction.restore:
          await service.restoreCondition(condition.id);
          break;
        case _PrintConditionAction.deletePermanently:
          await service.deleteConditionPermanently(condition.id,
              workspaceId: workspaceId);
          break;
      }
      if (current()) await _loadPrintConditions();
    } catch (_) {
      if (!mounted || !current()) return;
      final message = switch (action) {
        _PrintConditionAction.archive =>
          'Профиль может убрать в архив только сотрудник с функцией специалиста проверки.',
        _PrintConditionAction.restore =>
          'Не удалось вернуть профиль из архива. Проверьте права специалиста.',
        _PrintConditionAction.deletePermanently => condition.usedInJobs
            ? 'Профиль уже использовался в работе и должен остаться в истории.'
            : 'Окончательное удаление доступно администратору только для неиспользованного архивного профиля.',
      };
      await xpDlg(
          context,
          'Действие не выполнено',
          personal
              ? 'Не удалось изменить личный профиль. Проверьте подключение и повторите.'
              : message);
    } finally {
      if (current()) setState(() => _printConditionsLoading = false);
    }
  }

  Widget _printConditionsSection() {
    if (widget.organizationAccess.role == OrganizationRole.customer) {
      return _settingsPanel(
        title: 'Условия печати',
        child: const Text(
          'Профили машины и материала создаёт производственная команда. '
          'Представитель использует только условия, назначенные его работе.',
          style: TextStyle(fontSize: 12, height: 1.45),
        ),
      );
    }
    if (_personalPrintConditions && !_personalPrintConditionsAllowed) {
      return _settingsPanel(
        title: 'Условия печати',
        child: const Text(
            'Личные профили печати доступны в тарифе Pro после входа в аккаунт.'),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _settingsPanel(
          title: 'Условия печати',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _personalPrintConditions
                    ? 'Личные профили машины, красок и материала сохраняются в приватном хранилище аккаунта. Черновики не применяются к расчёту до проверки.'
                    : 'Профиль всегда относится к конкретной машине, краскам и материалу. '
                        'Заказчику показываются только опубликованные условия, назначенные его работе.',
                style: const TextStyle(fontSize: 11, height: 1.4),
              ),
              const SizedBox(height: 12),
              if (_canManagePrintConditions)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('create-quick-print-condition'),
                      onPressed: _printConditionsLoading
                          ? null
                          : _createQuickPrintCondition,
                      icon: const Icon(Icons.camera_alt_outlined, size: 18),
                      label: const Text('Ручной профиль'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('import-icc-print-condition'),
                      onPressed: _printConditionsLoading
                          ? null
                          : _importIccPrintCondition,
                      icon: const Icon(Icons.upload_file, size: 18),
                      label: const Text('Загрузить ICC/ICM'),
                    ),
                  ],
                )
              else if (!_personalPrintConditions)
                _notePanel(
                  _canAdministerPrintConditions
                      ? 'Профили создаёт и обслуживает специалист проверки. Администратор может окончательно удалить из архива только неиспользованный профиль.'
                      : 'Просмотр доступен, но создавать, подтверждать и архивировать профиль может только специалист проверки.',
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (_printConditionsLoading)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: CircularProgressIndicator(),
            ),
          )
        else if (_printConditionsError != null)
          _settingsPanel(
            title: 'Профили недоступны',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _printConditionsError!,
                  style: const TextStyle(fontSize: 11, height: 1.4),
                ),
                const SizedBox(height: 8),
                XpBtn(label: 'Повторить', onPressed: _loadPrintConditions),
              ],
            ),
          )
        else if (_printConditions.isEmpty)
          _settingsPanel(
            title: 'Профилей пока нет',
            child: const Text(
              'Создайте ручной профиль или загрузите профессиональный выходной ICC/ICM.',
              style: TextStyle(fontSize: 11, height: 1.4),
            ),
          )
        else ...[
          if (_canManagePrintConditions || _canAdministerPrintConditions) ...[
            _printConditionListSwitch(),
            const SizedBox(height: 10),
          ],
          if (_visiblePrintConditions.isEmpty)
            _settingsPanel(
              title: _showArchivedPrintConditions
                  ? 'Архив пуст'
                  : 'Активных профилей нет',
              child: Text(
                _showArchivedPrintConditions
                    ? (_personalPrintConditions
                        ? 'Ваши архивные профили появятся здесь.'
                        : 'Удалённые специалистом профили появятся здесь.')
                    : 'Откройте архив или создайте новый профиль.',
                style: const TextStyle(fontSize: 11, height: 1.4),
              ),
            )
          else
            ..._visiblePrintConditions.map(_printConditionCard),
        ],
      ],
    );
  }

  List<PrintCondition> get _visiblePrintConditions => _printConditions
      .where(
        (condition) =>
            (condition.status == PrintConditionStatus.archived) ==
            _showArchivedPrintConditions,
      )
      .toList(growable: false);

  Widget _printConditionListSwitch() {
    final activeCount = _printConditions
        .where((condition) => condition.status != PrintConditionStatus.archived)
        .length;
    final archivedCount = _printConditions
        .where((condition) => condition.status == PrintConditionStatus.archived)
        .length;
    return _settingsPanel(
      title: 'Список профилей',
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton(
              key: const ValueKey('active-print-conditions'),
              onPressed: _showArchivedPrintConditions
                  ? () => setState(() => _showArchivedPrintConditions = false)
                  : null,
              child: Text('Активные · $activeCount'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton(
              key: const ValueKey('archived-print-conditions'),
              onPressed: _showArchivedPrintConditions
                  ? null
                  : () => setState(() => _showArchivedPrintConditions = true),
              child: Text('Архив · $archivedCount'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _printConditionCard(PrintCondition condition) {
    final white = condition.mediaWhitePoint;
    final parameters = condition.parameters;
    final measuredWhite = parameters.materialWhitePoint;
    final evidence = condition.source == PrintConditionSource.iccImport
        ? condition.iccEvidence == null
            ? 'ICC ещё не прикреплён'
            : 'ICC ${condition.iccEvidence!.version} · ${condition.iccEvidence!.dataColorSpace.trim()}'
        : condition.quickEvidence == null
            ? 'ручные параметры, без подтверждения измерениями'
            : 'ΔE ср. ${condition.quickEvidence!.averageDeltaE?.toStringAsFixed(1) ?? '—'} · max ${condition.quickEvidence!.maximumDeltaE?.toStringAsFixed(1) ?? '—'}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: _settingsPanel(
        title: condition.displayName,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _infoRow(
                'Источник',
                condition.source == PrintConditionSource.quickCamera &&
                        condition.quickEvidence == null
                    ? 'Ручной профиль'
                    : condition.source.label),
            _infoRow('Статус', condition.status.label),
            _infoRow('Машина', condition.machineName),
            _infoRow('Материал', condition.materialName),
            _infoRow('Краски', condition.inkSet),
            if (parameters.method != null)
              _infoRow('Способ печати', parameters.method!.label),
            if (parameters.materialType != null)
              _infoRow('Тип материала', parameters.materialType!.label),
            if (parameters.channels.values.any((row) => !row.isEmpty))
              _infoRow('Цели CMYK', 'Заданы в профиле'),
            if (parameters.visualWhitePercent != null)
              _infoRow('White · визуально',
                  '${parameters.visualWhitePercent!.round()}%'),
            if (measuredWhite != null)
              _infoRow('Белая точка материала',
                  'L* ${measuredWhite.l} · a* ${measuredWhite.a} · b* ${measuredWhite.b}'),
            if (parameters.whitePointMeasurementCondition != null)
              _infoRow('Условия измерения',
                  parameters.whitePointMeasurementCondition!),
            if (parameters.paperWhiteness != null)
              _infoRow('Белизна бумаги', '${parameters.paperWhiteness}'),
            _infoRow('Данные', evidence),
            if (white != null)
              _infoRow(
                'Точка белого',
                'L* ${white.l.toStringAsFixed(1)} · a* ${white.a.toStringAsFixed(1)} · b* ${white.b.toStringAsFixed(1)}',
              ),
            if (!_personalPrintConditions)
              _infoRow(
                'Заказчикам',
                condition.customerSelectable
                    ? 'доступен после назначения работе'
                    : 'не опубликован',
              ),
            if (condition.status == PrintConditionStatus.archived &&
                condition.usedInJobs)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Профиль использовался в работе — его можно восстановить, но нельзя удалить из истории.',
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.4,
                    color: Colors.black54,
                  ),
                ),
              ),
            if (_printConditionActions(condition).isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _printConditionActions(condition),
              ),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _printConditionActions(PrintCondition condition) {
    if (condition.status != PrintConditionStatus.archived) {
      if (!_canManagePrintConditions) return const [];
      return [
        if (condition.status == PrintConditionStatus.draft &&
            !condition.usedInJobs)
          OutlinedButton.icon(
            key: ValueKey('edit-print-condition-${condition.id}'),
            onPressed: _printConditionsLoading
                ? null
                : () => _editPrintCondition(condition),
            icon: const Icon(Icons.edit_outlined, size: 18),
            label: const Text('Редактировать'),
          ),
        OutlinedButton.icon(
          key: ValueKey('archive-print-condition-${condition.id}'),
          onPressed: _printConditionsLoading
              ? null
              : () => _confirmPrintConditionAction(
                    condition,
                    _PrintConditionAction.archive,
                  ),
          icon: const Icon(Icons.archive_outlined, size: 18),
          label: const Text('Удалить профиль'),
        ),
      ];
    }

    final actions = <Widget>[];
    if (_canManagePrintConditions) {
      actions.add(
        OutlinedButton.icon(
          key: ValueKey('restore-print-condition-${condition.id}'),
          onPressed: _printConditionsLoading
              ? null
              : () => _confirmPrintConditionAction(
                    condition,
                    _PrintConditionAction.restore,
                  ),
          icon: const Icon(Icons.restore, size: 18),
          label: const Text('Восстановить'),
        ),
      );
    }
    if (_canAdministerPrintConditions && !condition.usedInJobs) {
      actions.add(
        OutlinedButton.icon(
          key: ValueKey('delete-print-condition-${condition.id}'),
          onPressed: _printConditionsLoading
              ? null
              : () => _confirmPrintConditionAction(
                    condition,
                    _PrintConditionAction.deletePermanently,
                  ),
          style: OutlinedButton.styleFrom(
            foregroundColor: const Color(0xFFB42318),
          ),
          icon: const Icon(Icons.delete_forever_outlined, size: 18),
          label: const Text('Удалить навсегда'),
        ),
      );
    }
    return actions;
  }

  Widget _barcodeSection() {
    return _settingsPanel(
      title: 'Штрихкоды и маркировка',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _toggleRow(
          'Сверять значение кода',
          'При включённом анализе штрихкодов сравнивать прочитанные значения с эталоном.',
          _compareSettings.barcodeValueMatch,
          (v) => setState(() => _compareSettings =
              _compareSettings.copyWith(barcodeValueMatch: v)),
        ),
      ]),
    );
  }

  Widget _inspectionSection() {
    return _settingsPanel(
      title: 'Режим сравнения',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _toggleRow(
            'Быстрая проверка',
            'Сокращает время расчёта. Результат предварительный; мелкие дефекты могут быть пропущены.',
            _compareSettings.fastComparisonEnabled,
            (value) => setState(() {
              _compareSettings = _compareSettings.copyWith(
                fastComparisonEnabled: value,
              );
            }),
          ),
          const SizedBox(height: 8),
          const Text(
            'Выключено — полное сравнение каждого пикселя. Включено — сравнение через пиксель. Изменение применяется к следующим проверкам после сохранения.',
            style: TextStyle(fontSize: 12, height: 1.4),
          ),
          if (!widget.entitlements.allows(ProductCapability.exactDeltaE)) ...[
            const SizedBox(height: 8),
            const Text(
              'Полное попиксельное сравнение недоступно в текущем тарифе.',
              style: TextStyle(fontSize: 12, color: Colors.black54),
            ),
          ],
          const SizedBox(height: 16),
          _toggleRow(
            'Триматрикс',
            'Включено — зонный расчёт Триматрикс. Выключено — попиксельное сравнение.',
            _compareSettings.trimatrixEnabled,
            (value) => setState(() {
              _compareSettings =
                  _compareSettings.copyWith(trimatrixEnabled: value);
            }),
          ),
          if (_compareSettings.trimatrixEnabled)
            const Text(
              'Работает Триматрикс. Настройка быстрой проверки не применяется.',
              style: TextStyle(fontSize: 12, color: Colors.black54),
            ),
          const SizedBox(height: 16),
          _toggleRow(
            'Цветопроба PDF',
            'Показывать загрузку PDF в меню эталона и цветопробу в меню образца.',
            _compareSettings.pdfProofEnabled,
            (value) => setState(() {
              _compareSettings =
                  _compareSettings.copyWith(pdfProofEnabled: value);
            }),
          ),
          const SizedBox(height: 16),
          _toggleRow(
            'Анализ штрихкодов',
            'Распознавание EAN, QR, DataMatrix, Code 128. Сверка значений — по настройке в разделе «Штрихкоды».',
            _compareSettings.barcodeEnabled,
            (value) => setState(() {
              _compareSettings =
                  _compareSettings.copyWith(barcodeEnabled: value);
            }),
          ),
          if (OcrService.isAllowed(widget.entitlements)) ...[
            const SizedBox(height: 16),
            _toggleRow(
              'Распознавание и сверка текста (OCR)',
              OcrService.isAvailable
                  ? 'Сравнивать распознанные слова и числа эталона и образца.'
                  : 'На этой платформе OCR пока недоступен. Настройка сохраняется.',
              _compareSettings.ocrEnabled,
              (value) => setState(() {
                _compareSettings = _compareSettings.copyWith(ocrEnabled: value);
              }),
            ),
          ],
        ],
      ),
    );
  }

  Widget _storageSection() {
    final scope = _storageScope;
    final isGuest = scope.type == StorageWorkspaceType.guest;
    final isPersonal = scope.type == StorageWorkspaceType.personal;
    final isOrganization = scope.type == StorageWorkspaceType.organization;
    final cloudStorage = widget.cloudStorage;
    final isGoogleProvider =
        cloudStorage?.location == AssetStorageLocation.googleDrive;
    final googleConfigured = cloudStorage is GoogleDriveCloudStorage
        ? cloudStorage.configured
        : isGoogleProvider;
    final cloudAllowed = isPersonal
        ? googleConfigured &&
            widget.entitlements.allows(ProductCapability.cloudAssets)
        : widget.entitlements.allows(ProductCapability.cloudAssets);
    final cloudConnected =
        _cloudConnection.state == CloudConnectionState.connected;
    final cloudSelected =
        _storageSettings.primaryLocation != AssetStorageLocation.device;
    final cloudStatus = switch (_cloudConnection.state) {
      CloudConnectionState.connected =>
        'Подключено: ${_cloudConnection.accountLabel ?? 'текущий пользователь'}',
      CloudConnectionState.error =>
        _cloudConnection.errorMessage ?? 'Не подключено.',
      CloudConnectionState.disconnected => 'Подключение ещё не проверено.',
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _settingsPanel(
        title: 'Место хранения изображений',
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (isGuest || isPersonal || isOrganization)
            _storageLocationOption(
              location: AssetStorageLocation.device,
              icon: Icons.computer_outlined,
              title: 'На этом устройстве',
              subtitle: isGuest
                  ? 'Гостевая проверка не отправляет файлы в облако.'
                  : isOrganization
                      ? 'Архивы остаются на устройстве.'
                      : 'Файлы и история остаются только в этом браузере.',
              available: true,
            ),
          if (isPersonal &&
              !widget.entitlements.allows(ProductCapability.cloudAssets))
            _notePanel(
                'В тарифе «Старт» файлы хранятся на устройстве. Личный облачный архив доступен в Pro.'),
          if (isPersonal)
            _storageLocationOption(
              location: AssetStorageLocation.googleDrive,
              icon: Icons.add_to_drive_outlined,
              title: 'Google Drive',
              subtitle: googleConfigured
                  ? '$cloudStatus Файлы попадут в личную папку Trimatrix.'
                  : 'Google Drive ещё не настроен в этой установке Trimatrix.',
              available: cloudAllowed && cloudConnected,
            ),
          if (isPersonal &&
              widget.entitlements.allows(ProductCapability.cloudAssets)) ...[
            _notePanel(cloudConnected &&
                    _storageSettings.primaryLocation ==
                        AssetStorageLocation.googleDrive
                ? 'Чат использует подключённый Google Drive: скрепка → «Выбрать из моего облака». После выбора подтвердите доступ получателям — ссылка сформируется автоматически.'
                : 'Подключите своё облако здесь. Затем в чате можно будет выбирать файлы и отправлять ссылки без копирования.'),
            if (googleConfigured &&
                (AppConfig.googlePickerApiKey.isEmpty ||
                    AppConfig.googleCloudProjectNumber.isEmpty))
              _notePanel(
                  'Облачный архив доступен. Выбор файлов из чата ещё не настроен в этой установке.'),
            if (widget.cloudSharingProfile != null) ...[
              _infoRow('Получение файлов в группах',
                  _cloudShareEmail ?? 'выключено'),
              if (_cloudShareEmail != null)
                TextButton(
                    onPressed: _disableCloudSharing,
                    child: const Text('Выключить получение файлов'))
              else if (cloudConnected &&
                  (_cloudConnection.accountLabel?.contains('@') ?? false))
                TextButton(
                    onPressed: _configureCloudSharing,
                    child: const Text('Получать файлы в группах')),
            ],
            _notePanel(
                'На iPhone можно пользоваться Google Drive. Постоянное подключение iCloud и создание ссылок iCloud в этой браузерной версии пока не реализованы.'),
          ],
          if (isOrganization)
            _storageLocationOption(
                location: AssetStorageLocation.organizationDrive,
                icon: Icons.dns_outlined,
                title: 'Сервер организации',
                subtitle: 'Подключение управляется организацией. $cloudStatus',
                available: cloudAllowed &&
                    (cloudConnected ||
                        _storageSettings.primaryLocation ==
                            AssetStorageLocation.organizationDrive)),
          if (isOrganization &&
              widget.entitlements.plan == PlanTier.enterprise &&
              widget.enterpriseConnectionService != null &&
              (widget.organizationAccess.role == OrganizationRole.owner ||
                  widget.organizationAccess.role == OrganizationRole.admin))
            EnterpriseConnectionsPanel(
                key: ValueKey(widget.organizationAccess.organizationId),
                organizationId: widget.organizationAccess.organizationId!,
                service: widget.enterpriseConnectionService!,
                onChanged: widget.onAccessChanged),
          const SizedBox(height: 4),
          _notePanel(
            isGuest
                ? 'Без входа в аккаунт Trimatrix не загружает изображения и протоколы в сеть.'
                : isOrganization
                    ? 'Архив отправляется только после сохранения и только в выбранное хранилище. Старые файлы остаются доступны.'
                    : 'Файлы сохраняются в вашем хранилище. Группа Pro не получает доступ к личному архиву: в чат вы передаёте только выбранные ссылки.',
          ),
          if (!isGuest) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: [
              XpBtn(
                key: const ValueKey('check-supabase-storage'),
                label: _cloudConnectionChecking
                    ? 'Проверяем...'
                    : cloudConnected
                        ? 'Проверить подключение'
                        : isPersonal
                            ? 'Подключить Google Drive'
                            : 'Проверить сервер организации',
                icon: isPersonal
                    ? Icons.add_to_drive_outlined
                    : Icons.cloud_done_outlined,
                primary: cloudConnected,
                onPressed: cloudAllowed &&
                        cloudStorage != null &&
                        !_cloudConnectionChecking
                    ? _checkCloudConnection
                    : null,
              ),
              if (isPersonal && cloudConnected)
                XpBtn(
                  key: const ValueKey('disconnect-google-drive'),
                  label: 'Отключить',
                  icon: Icons.link_off_outlined,
                  onPressed: _disconnectCloudConnection,
                ),
            ]),
          ],
        ]),
      ),
      const SizedBox(height: 10),
      _settingsPanel(
        title: 'Политика данных',
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _infoRow(
            'Оригиналы',
            cloudSelected
                ? 'эталон и образец сохраняются с протоколом'
                : 'остаются на устройстве',
          ),
          _infoRow(
            'Протокол',
            cloudSelected
                ? 'локально + приватная облачная копия'
                : isOrganization
                    ? 'проверки с исходниками хранятся локально'
                    : 'последняя проверка хранится локально',
          ),
          _infoRow(
            'Превью и карты',
            cloudSelected
                ? isPersonal
                    ? 'полная карта отличий в Google Drive'
                    : 'карта отличий до 1280 px в выбранном хранилище'
                : 'облачная отправка выключена',
          ),
          _infoRow('Права доступа', 'план + роль + доступ к работе'),
          if (!isGuest)
            _infoRow(
              isPersonal ? 'Google Drive' : 'Сервер предприятия',
              cloudConnected ? 'подключено' : 'не подключено',
            ),
        ]),
      ),
      const SizedBox(height: 10),
      _settingsPanel(
        title: 'Локальные данные и уведомления',
        child: Column(children: [
          KeyedSubtree(
            key: const ValueKey('archive-auto-save'),
            child: _toggleRow(
                'Автосохранение проверок',
                isOrganization
                    ? 'Настройка владельца на этом устройстве'
                    : 'Сохранять полный архив автоматически после сравнения',
                _storageSettings.autoSave,
                (value) => setState(() => _storageSettings =
                    _storageSettings.copyWith(autoSave: value)),
                locked: isGuest ||
                    (isOrganization &&
                        widget.organizationAccess.role !=
                            OrganizationRole.owner)),
          ),
          _toggleRow(
            'Уведомления чата',
            'сообщения группы организации',
            _notify,
            (v) => setState(() => _notify = v),
          ),
        ]),
      ),
      const SizedBox(height: 10),
      _lastCheckHistoryGroup(),
    ]);
  }

  Widget _storageLocationOption({
    required AssetStorageLocation location,
    required IconData icon,
    required String title,
    required String subtitle,
    bool available = false,
    String? unavailableMessage,
  }) {
    final selected = _storageSettings.primaryLocation == location;
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: InkWell(
        onTap: available
            ? () => setState(() {
                  final cloudSelected = location != AssetStorageLocation.device;
                  _storageSettings = _storageSettings.copyWith(
                    primaryLocation: location,
                    syncProtocolMetadata: cloudSelected,
                    syncPreviews: cloudSelected,
                    syncOriginals: cloudSelected,
                  );
                })
            : () => xpDlg(
                  context,
                  'Хранилище не подключено',
                  unavailableMessage ??
                      'Сейчас данные никуда не отправляются. '
                          'Сначала подключите хранилище.',
                ),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: selected && available
                ? const Color(0xFFEAF6FC)
                : const Color(0xFFF8FCFF),
            border: Border.all(
              color: selected && available
                  ? AppTheme.blue
                  : const Color(0xFFC9E2F0),
            ),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(children: [
            Icon(
              icon,
              size: 22,
              color: available ? AppTheme.blueDark : Colors.blueGrey,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontSize: 10,
                      height: 1.3,
                      color: Colors.black54,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              selected && available
                  ? Icons.check_circle
                  : Icons.link_off_outlined,
              size: 18,
              color: selected && available ? AppTheme.blue : Colors.grey,
            ),
          ]),
        ),
      ),
    );
  }

  Widget _table(
      {required List<String> headers, required List<List<String>> rows}) {
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: const Color(0xFFC9E2F0)),
        borderRadius: BorderRadius.circular(10),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        Container(
          color: const Color(0xFFEAF6FC),
          child: Row(
            children: headers
                .map((h) =>
                    _tableCell(h, bold: true, flex: h == headers.last ? 2 : 1))
                .toList(),
          ),
        ),
        ...rows.asMap().entries.map((entry) {
          final i = entry.key;
          final row = entry.value;
          return Container(
            color: i.isEven ? Colors.white : const Color(0xFFF8FCFF),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: row
                  .asMap()
                  .entries
                  .map((c) => _tableCell(c.value,
                      flex: c.key == row.length - 1 ? 2 : 1))
                  .toList(),
            ),
          );
        }),
      ]),
    );
  }

  Widget _tableCell(String text, {bool bold = false, int flex = 1}) {
    return Expanded(
      flex: flex,
      child: Container(
        constraints: const BoxConstraints(minHeight: 34),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        decoration: const BoxDecoration(
          border: Border(right: BorderSide(color: Color(0xFFC9E2F0))),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 10,
            height: 1.25,
            fontWeight: bold ? FontWeight.w900 : FontWeight.normal,
          ),
        ),
      ),
    );
  }

  Widget _settingsPanel({required String title, required Widget child}) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: const Color(0xFFC9E2F0)),
        borderRadius: BorderRadius.circular(14),
        boxShadow: AppTheme.shadowSubtle,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(
          title,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900),
        ),
        const SizedBox(height: 10),
        child,
      ]),
    );
  }

  Widget _notePanel(String text) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFAE6),
        border: Border.all(color: const Color(0xFFE8C65C)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(text, style: const TextStyle(fontSize: 11, height: 1.35)),
    );
  }

  Widget _optionChips({
    required String label,
    required String value,
    required List<String> values,
    required ValueChanged<String> onSelect,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: values.map((v) {
            final selected = v == value;
            return InkWell(
              onTap: () => onSelect(v),
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color: selected ? AppTheme.blue : const Color(0xFFF8FCFF),
                  border: Border.all(
                    color:
                        selected ? AppTheme.blueDark : const Color(0xFFC9E2F0),
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  v,
                  style: TextStyle(
                    fontSize: 10,
                    color: selected ? Colors.white : Colors.black87,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ]),
    );
  }

  Widget _toggleRow(
    String title,
    String subtitle,
    bool value,
    ValueChanged<bool> onChanged, {
    bool locked = false,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 7),
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FCFF),
        border: Border.all(color: const Color(0xFFC9E2F0)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(children: [
        Switch(
          value: value,
          onChanged: locked ? null : onChanged,
          activeThumbColor: AppTheme.blue,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        const SizedBox(width: 6),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title,
                style:
                    const TextStyle(fontSize: 11, fontWeight: FontWeight.w900)),
            Text(
              subtitle,
              style: const TextStyle(
                  fontSize: 10, height: 1.3, color: Colors.black54),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _sliderRow({
    required String title,
    required String subtitle,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required String suffix,
    required ValueChanged<double> onChanged,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 7),
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FCFF),
        border: Border.all(color: const Color(0xFFC9E2F0)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Text(
              title,
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w900),
            ),
          ),
          Text(
            '${value.toStringAsFixed(0)} $suffix',
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w900),
          ),
        ]),
        const SizedBox(height: 2),
        Text(
          subtitle,
          style:
              const TextStyle(fontSize: 10, height: 1.3, color: Colors.black54),
        ),
        Slider(
          value: value,
          min: min,
          max: max,
          divisions: divisions,
          activeColor: AppTheme.blue,
          onChanged: onChanged,
        ),
      ]),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          width: 130,
          child: Text(label,
              style: const TextStyle(fontSize: 10, color: Colors.black54)),
        ),
        Expanded(
          child: Text(
            value,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
          ),
        ),
      ]),
    );
  }

  Future<void> _saveStoragePreferences() async {
    final scope = _storageScope;
    var settings = _storageSettings;
    if (scope.type == StorageWorkspaceType.organization &&
        widget.organizationAccess.role != OrganizationRole.owner) {
      final stored = await StorageSettingsService.load(scope: scope);
      settings = settings.copyWith(autoSave: stored.autoSave);
    }
    await StorageSettingsService.save(settings, scope: scope);
  }

  Future<void> _saveSettings() async {
    try {
      await CalibrationSettingsService.save(_calibrationSettings);
      await CompareSettingsService.save(_compareSettings);
      await ColorMeasurementSettingsService.save(_colorMeasurementSettings);
      await CameraCaptureSettingsService.save(_cameraCaptureSettings);
      await _saveStoragePreferences();
      await widget.onStorageChanged?.call();
      if (!mounted) return;
      final location = _storageSettings.primaryLocation;
      final cloudSelected = location != AssetStorageLocation.device;
      final provider = location == AssetStorageLocation.googleDrive
          ? 'Google Drive'
          : 'Сервер организации';
      xpDlg(
        context,
        'Настройки сохранены',
        cloudSelected
            ? 'Новые протоколы, эталоны, образцы и результаты: $provider. '
                'Это выбор места хранения, а не подтверждение отправки файлов. '
                'Состояние отправки показано в столбце «Хранение» проверки.'
            : 'Настройки применены локально. Изображения и протоколы остаются на устройстве.',
      );
    } catch (e) {
      if (mounted) await xpDlg(context, 'Настройки не сохранены', e.toString());
    }
  }

  bool get _canResetSection =>
      _section == 5 ||
      _section == 6 ||
      _section == 10 ||
      (_section == 11 && _storageScope.type != StorageWorkspaceType.guest);

  Future<void> _resetSettings() async {
    if (!_canResetSection) return;
    final section = _section;
    final scope = _storageScope;
    final ok = await xpConfirm(context, 'Сбросить?',
        'Вернуть базовые настройки раздела «${_sections[section]!.title}»? Остальные разделы не изменятся.');
    if (!ok ||
        !mounted ||
        _section != section ||
        _storageScope.preferencePrefix != scope.preferencePrefix) {
      return;
    }
    try {
      switch (section) {
        case 5:
          await CalibrationSettingsService.reset();
          if (mounted) {
            setState(
                () => _calibrationSettings = CalibrationPointSettings.defaults);
          }
        case 6:
          await ColorMeasurementSettingsService.reset();
          await CompareSettingsService.resetColorSettings();
          if (mounted) {
            setState(() {
              _colorMeasurementSettings = ColorMeasurementSettings.defaults;
              _compareSettings = _compareSettings.copyWith(
                  deltaEdgeTolerancePx:
                      CompareSettings.defaults.deltaEdgeTolerancePx);
            });
          }
        case 10:
          final resetOcr = OcrService.isAllowed(widget.entitlements);
          await CompareSettingsService.resetInspectionSettings(
              resetOcr: resetOcr);
          if (mounted) {
            setState(() {
              _compareSettings = _compareSettings.copyWith(
                fastComparisonEnabled:
                    CompareSettings.defaults.fastComparisonEnabled,
                trimatrixEnabled: CompareSettings.defaults.trimatrixEnabled,
                pdfProofEnabled: CompareSettings.defaults.pdfProofEnabled,
                barcodeEnabled: CompareSettings.defaults.barcodeEnabled,
                ocrEnabled:
                    resetOcr ? CompareSettings.defaults.ocrEnabled : null,
              );
            });
          }
        case 11:
          if (scope.type == StorageWorkspaceType.organization &&
              widget.organizationAccess.role != OrganizationRole.owner) {
            final stored = await StorageSettingsService.load(scope: scope);
            await StorageSettingsService.save(
                StorageSettings.defaults.copyWith(autoSave: stored.autoSave),
                scope: scope);
          } else {
            await StorageSettingsService.reset(scope: scope);
          }
          if (!mounted ||
              _storageScope.preferencePrefix != scope.preferencePrefix) {
            return;
          }
          final resetStorage = await StorageSettingsService.load(scope: scope);
          if (!mounted) return;
          setState(() {
            _notify = true;
            _storageSettings = resetStorage;
          });
          await widget.onStorageChanged?.call();
      }
    } catch (error) {
      if (mounted) {
        await xpDlg(context, 'Настройки не сброшены', error.toString());
      }
    }
  }

  Widget _lastCheckHistoryGroup() {
    return ValueListenableBuilder<List<CheckProtocol>>(
      valueListenable: CheckHistoryService.checks,
      builder: (context, _, child) {
        final scopedChecks = CheckHistoryService.forScope(
          ownerUserId: widget.historyOwnerId,
          organizationId: widget.organizationAccess.organizationId,
        );
        final protocol = scopedChecks.isEmpty ? null : scopedChecks.first;
        final pendingUpload = protocol != null &&
            (protocol.archiveUploadPending ||
                protocol.isDraft ||
                protocol.organizationUploadPending ||
                (protocol.localSummary && protocol.cloudLocation.isEmpty));
        return _settingsPanel(
          title: 'История проверок',
          child: protocol == null
              ? const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    'Последней проверки пока нет. Выполните сравнение, и здесь появится таблица этапов.',
                    style: TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _protocolSummary(protocol),
                    const SizedBox(height: 10),
                    _protocolStageTable(protocol),
                    const SizedBox(height: 8),
                    Row(children: [
                      const Spacer(),
                      XpBtn(
                        label: pendingUpload
                            ? 'Ожидает отправки'
                            : 'Удалить проверку',
                        danger: true,
                        onPressed: pendingUpload
                            ? null
                            : () async {
                                final ok = await xpConfirm(
                                  context,
                                  'Удалить проверку?',
                                  'Удалить только показанный локальный протокол? Остальная история сохранится.',
                                );
                                if (!ok ||
                                    !mounted ||
                                    widget.historyOwnerId !=
                                        protocol.ownerUserId ||
                                    (widget.organizationAccess.organizationId
                                                ?.trim() ??
                                            '') !=
                                        protocol.organizationId) {
                                  return;
                                }
                                try {
                                  await CheckHistoryService.deleteProtocol(
                                    protocolId: protocol.id,
                                    ownerUserId: widget.historyOwnerId,
                                    organizationId: widget
                                        .organizationAccess.organizationId,
                                  );
                                } catch (error) {
                                  if (mounted) {
                                    await xpDlg(
                                        this.context,
                                        'Проверка не удалена',
                                        error.toString());
                                  }
                                }
                              },
                      ),
                    ]),
                  ],
                ),
        );
      },
    );
  }

  Widget _protocolSummary(CheckProtocol p) {
    final date =
        '${p.createdAt.day.toString().padLeft(2, '0')}.${p.createdAt.month.toString().padLeft(2, '0')}.${p.createdAt.year} '
        '${p.createdAt.hour.toString().padLeft(2, '0')}:${p.createdAt.minute.toString().padLeft(2, '0')}';
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFF7F8F5),
        border: Border.all(color: AppTheme.border),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SimBadge(value: p.score, fontSize: 12),
          _summaryText('Вердикт', p.verdict),
          _summaryText('Дата', date),
          _summaryText('Размер', '${p.refSize} -> ${p.cmpSize}'),
          _summaryText('Delta E', p.deltaEFormula),
          _summaryText('Освещение камеры', p.captureLighting),
          _summaryText('Фильтр камеры', p.captureFilter),
          _summaryText('Апертура', '${p.apertureMm.toStringAsFixed(0)} мм'),
          _summaryText('Lab ID', p.labId),
          _summaryText(
            'Lab match',
            p.labMatch == null ? '-' : '${p.labMatch!.toStringAsFixed(1)}%',
          ),
        ],
      ),
    );
  }

  Widget _summaryText(String label, String value) {
    return RichText(
      text: TextSpan(
        style: const TextStyle(fontSize: 11, color: Colors.black87),
        children: [
          TextSpan(
              text: '$label: ',
              style: const TextStyle(fontWeight: FontWeight.bold)),
          TextSpan(text: value),
        ],
      ),
    );
  }

  Widget _protocolStageTable(CheckProtocol p) {
    return _table(
      headers: const ['Этап', 'Статус', 'Метрика', 'Комментарий'],
      rows:
          p.stages.map((s) => [s.name, s.status, s.metric, s.comment]).toList(),
    );
  }
}

class _ChangePasswordDialog extends StatefulWidget {
  final AccountProfileService accountService;

  const _ChangePasswordDialog({required this.accountService});

  @override
  State<_ChangePasswordDialog> createState() => _ChangePasswordDialogState();
}

class _ChangePasswordDialogState extends State<_ChangePasswordDialog> {
  final _currentPasswordController = TextEditingController();
  final _newPasswordController = TextEditingController();
  final _confirmationController = TextEditingController();
  bool _saving = false;
  String? _errorText;

  bool get _confirmationStarted => _confirmationController.text.isNotEmpty;
  bool get _passwordsMatch =>
      _newPasswordController.text.isNotEmpty &&
      _newPasswordController.text == _confirmationController.text;

  void _passwordEdited(String _) {
    if (!mounted || _saving) return;
    setState(() => _errorText = null);
  }

  @override
  void dispose() {
    _currentPasswordController.dispose();
    _newPasswordController.dispose();
    _confirmationController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final currentPassword = _currentPasswordController.text;
    final newPassword = _newPasswordController.text;
    final confirmation = _confirmationController.text;
    String? validationError;
    if (currentPassword.isEmpty) {
      validationError = 'Введите текущий пароль.';
    } else if (newPassword.length < 8) {
      validationError = 'Новый пароль должен содержать минимум 8 символов.';
    } else if (newPassword == currentPassword) {
      validationError = 'Новый пароль должен отличаться от текущего.';
    } else if (newPassword != confirmation) {
      validationError = 'Новые пароли не совпадают.';
    }
    if (validationError != null) {
      setState(() => _errorText = validationError);
      return;
    }

    setState(() {
      _saving = true;
      _errorText = null;
    });
    try {
      await widget.accountService.changePassword(
        currentPassword: currentPassword,
        newPassword: newPassword,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _errorText = error is AccountProfileException
            ? error.message
            : 'Не удалось изменить пароль. Проверьте подключение и повторите.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Изменить пароль'),
      content: SizedBox(
        width: 440,
        child: AutofillGroup(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Сначала подтвердите текущий пароль, затем задайте новый.',
                style: TextStyle(fontSize: 13, color: Colors.black54),
              ),
              const SizedBox(height: 14),
              AuthTextField(
                label: 'Текущий пароль',
                hint: 'Введите текущий пароль',
                controller: _currentPasswordController,
                icon: Icons.lock_outline,
                password: true,
                enabled: !_saving,
                textInputAction: TextInputAction.next,
                autofillHints: const [AutofillHints.password],
                onChanged: _passwordEdited,
              ),
              const SizedBox(height: 10),
              AuthTextField(
                label: 'Новый пароль',
                hint: 'Минимум 8 символов',
                controller: _newPasswordController,
                icon: Icons.password_outlined,
                password: true,
                enabled: !_saving,
                textInputAction: TextInputAction.next,
                autofillHints: const [AutofillHints.newPassword],
                onChanged: _passwordEdited,
              ),
              const SizedBox(height: 10),
              AuthTextField(
                label: 'Повторите новый пароль',
                hint: 'Введите новый пароль ещё раз',
                controller: _confirmationController,
                icon: Icons.password_outlined,
                password: true,
                enabled: !_saving,
                textInputAction: TextInputAction.done,
                autofillHints: const [AutofillHints.newPassword],
                onChanged: _passwordEdited,
                onSubmitted: (_) {
                  if (!_saving) _submit();
                },
              ),
              if (_confirmationStarted && _errorText == null) ...[
                const SizedBox(height: 10),
                Text(
                  _passwordsMatch
                      ? 'Пароли совпадают.'
                      : 'Пароли пока не совпадают.',
                  key: const ValueKey('password-match-status'),
                  style: TextStyle(
                    color: _passwordsMatch
                        ? const Color(0xFF15803D)
                        : const Color(0xFFB45309),
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
              if (_errorText != null) ...[
                const SizedBox(height: 12),
                Text(
                  _errorText!,
                  key: const ValueKey('password-change-error'),
                  style: const TextStyle(
                    color: Color(0xFFB91C1C),
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('Отменить'),
        ),
        FilledButton(
          key: const ValueKey('password-change-submit'),
          onPressed: _saving ? null : _submit,
          child: Text(_saving ? 'Сохранение…' : 'Сохранить пароль'),
        ),
      ],
    );
  }
}

class _SettingsSection {
  final String title;
  final String subtitle;
  const _SettingsSection(this.title, this.subtitle);
}

class _SettingsGroup {
  final String title;
  final List<int> sections;
  const _SettingsGroup(this.title, this.sections);
}
