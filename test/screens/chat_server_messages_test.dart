import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_compare/features/chat/chat.dart';
import 'package:photo_compare/capabilities/storage/domain/cloud_file_sharing.dart';
import 'package:photo_compare/screens/chat_screen.dart';

void main() {
  testWidgets('chat loads server threads and sends a message', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = MockChatRepository(
      currentUserId: 'user-1',
      currentNickname: 'printer_ivan',
      currentDisplayName: 'Иван',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatScreen(
            currentUserId: 'user-1',
            email: 'ivan@example.com',
            displayName: 'Иван',
            nickname: 'printer_ivan',
            organizationName: 'Vesna',
            chatRepository: repository,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Личные заметки'), findsWidgets);
    expect(
      find.byKey(const ValueKey('chat-section-service')),
      findsNothing,
    );
    await tester.enterText(
      find.byKey(const ValueKey('chat-message-input')),
      'Проверка готова',
    );
    await tester.tap(find.byKey(const ValueKey('chat-send-button')));
    await tester.pumpAndSettle();

    expect(find.text('Проверка готова'), findsOneWidget);
    final threads = await repository.listThreads();
    final messages = await repository.listMessages(threads.single.id);
    expect(messages.single.text, 'Проверка готова');
  });

  testWidgets('administrator connects the customer from the work chat header',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = MockChatRepository(
      currentUserId: 'manager-1',
      currentNickname: 'manager_anna',
      currentDisplayName: 'Анна',
      threads: [
        ChatThread(
          id: 'job-customer-154',
          title: 'Работа № 154',
          kind: ChatThreadKind.jobCustomer,
          organizationId: 'organization-1',
          jobId: 'job-154',
          customerName: 'ООО Ромашка',
          customerShared: false,
          canManageCustomerAccess: true,
          updatedAt: DateTime.utc(2026, 10, 3, 12),
        ),
        ChatThread(
          id: 'job-internal-154',
          title: 'Работа № 154 · производство',
          kind: ChatThreadKind.jobInternal,
          organizationId: 'organization-1',
          jobId: 'job-154',
          customerName: 'ООО Ромашка',
          customerShared: false,
          canManageCustomerAccess: true,
          updatedAt: DateTime.utc(2026, 10, 3, 11),
        ),
      ],
      customerShareCandidates: [
        const CustomerShareCandidate(
          jobId: 'job-154',
          jobNumber: '154',
          customerName: 'ООО Ромашка',
          customerShared: false,
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatScreen(
            currentUserId: 'manager-1',
            email: 'anna@example.com',
            displayName: 'Анна',
            nickname: 'manager_anna',
            organizationName: 'Vesna',
            canManageCustomerChatAccess: true,
            chatRepository: repository,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('current-customer-access-toggle')),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('confirm-customer-access-change')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(
      find.text('Заказчик подключён'),
      findsOneWidget,
    );
    expect(
      (await repository.listCustomerShareCandidates()).single.customerShared,
      isTrue,
    );
  });

  testWidgets('job participant sends an ordinary attachment', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = MockChatRepository(
      currentUserId: 'customer-1',
      currentNickname: 'customer_sergey',
      currentDisplayName: 'Сергей',
      threads: [
        ChatThread(
          id: 'job-chat-2',
          title: 'Работа № VESNA-ISOLATION-TEST-002',
          kind: ChatThreadKind.jobCustomer,
          organizationId: 'organization-1',
          jobId: 'job-2',
          updatedAt: DateTime.utc(2026, 9, 12),
          customerShared: true,
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatScreen(
            currentUserId: 'customer-1',
            email: 'sergey@example.com',
            displayName: 'Сергей',
            nickname: 'customer_sergey',
            organizationName: 'Vesna',
            chatRepository: repository,
            attachmentPicker: () async => ChatAttachmentUpload(
              fileName: 'sample.png',
              mimeType: 'image/png',
              bytes: Uint8List.fromList([1, 2, 3]),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('chat-message-input')),
      'Новый образец',
    );
    await tester.tap(find.byKey(const ValueKey('chat-attach-button')));
    await tester.pumpAndSettle();
    final attachmentAction =
        find.byKey(const ValueKey('chat-file-attachment-action'));
    await tester.ensureVisible(attachmentAction);
    await tester.pumpAndSettle();
    await tester.tap(attachmentAction);
    await tester.pumpAndSettle();

    expect(find.text('Новый образец'), findsOneWidget);
    expect(find.text('sample.png'), findsOneWidget);
    expect(find.text('3 Б'), findsOneWidget);
    final messages = await repository.listMessages('job-chat-2');
    expect(messages.single.attachment?.fileName, 'sample.png');
  });

  testWidgets('administrator writes in the organization service chat',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = MockChatRepository(
      currentUserId: 'admin-1',
      currentNickname: 'admin_anna',
      currentDisplayName: 'Анна',
      threads: [
        ChatThread(
          id: 'service-chat-1',
          title: 'Служебные уведомления',
          kind: ChatThreadKind.service,
          organizationId: 'organization-1',
          updatedAt: DateTime.utc(2026, 10, 3),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatScreen(
            currentUserId: 'admin-1',
            email: 'anna@example.com',
            displayName: 'Анна',
            nickname: 'admin_anna',
            organizationName: 'Vesna',
            showOrganizationService: true,
            chatRepository: repository,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('chat-message-input')), findsOneWidget);
    expect(find.text('служебный чат организации'), findsWidgets);
    await tester.enterText(
      find.byKey(const ValueKey('chat-message-input')),
      'Проверка смены',
    );
    await tester.tap(find.byKey(const ValueKey('chat-send-button')));
    await tester.pumpAndSettle();
    expect(find.text('Проверка смены'), findsOneWidget);
  });

  testWidgets('organization staff sees service section before events',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = MockChatRepository(
      currentUserId: 'employee-1',
      currentNickname: 'employee_masha',
      currentDisplayName: 'Маша',
      threads: [
        ChatThread(
          id: 'personal-1',
          title: 'Личные заметки',
          kind: ChatThreadKind.personal,
          updatedAt: DateTime.utc(2026, 10, 3, 12),
        ),
        ChatThread(
          id: 'service-chat-1',
          title: 'Служебные',
          kind: ChatThreadKind.service,
          organizationId: 'organization-1',
          updatedAt: DateTime.utc(2026, 10, 3, 11),
        ),
      ],
      messages: const {
        'personal-1': [],
        'service-chat-1': [],
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatScreen(
            currentUserId: 'employee-1',
            email: 'masha@example.com',
            displayName: 'Маша',
            nickname: 'employee_masha',
            organizationName: 'Vesna',
            showOrganizationService: true,
            chatRepository: repository,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('chat-section-service')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('chat-section-service')));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('chat-message-input')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-attach-button')), findsOneWidget);
  });

  testWidgets('chat filters active unread archive and searches all jobs',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = MockChatRepository(
      currentUserId: 'admin-1',
      currentNickname: 'admin_anna',
      currentDisplayName: 'Анна',
      threads: [
        ChatThread(
          id: 'personal-1',
          title: 'Личные заметки',
          kind: ChatThreadKind.personal,
          updatedAt: DateTime.utc(2026, 10, 3, 12),
        ),
        ChatThread(
          id: 'job-active',
          title: 'Работа № VESNA-ACTIVE-001',
          kind: ChatThreadKind.jobCustomer,
          organizationId: 'organization-1',
          jobId: 'job-active',
          jobStatus: 'active',
          customerName: 'Альфа',
          updatedAt: DateTime.utc(2026, 10, 3, 11),
        ),
        ChatThread(
          id: 'job-unread',
          title: 'Работа № VESNA-UNREAD-002',
          kind: ChatThreadKind.jobCustomer,
          organizationId: 'organization-1',
          jobId: 'job-unread',
          jobStatus: 'active',
          jobFlowState: 'blocked',
          customerName: 'Бета',
          unreadCount: 4,
          updatedAt: DateTime.utc(2026, 10, 3, 10),
        ),
        ChatThread(
          id: 'job-archive',
          title: 'Работа № VESNA-ARCHIVE-003',
          kind: ChatThreadKind.jobCustomer,
          organizationId: 'organization-1',
          jobId: 'job-archive',
          jobStatus: 'completed',
          customerName: 'Гамма',
          updatedAt: DateTime.utc(2026, 10, 2),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatScreen(
            currentUserId: 'admin-1',
            email: 'anna@example.com',
            displayName: 'Анна',
            nickname: 'admin_anna',
            organizationName: 'Vesna',
            chatRepository: repository,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('chat-section-works')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Работа № VESNA-ACTIVE-001'), findsWidgets);
    expect(find.text('Работа № VESNA-UNREAD-002'), findsNothing);
    expect(find.text('Работа № VESNA-ARCHIVE-003'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('chat-filter-unread')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Работа № VESNA-UNREAD-002'), findsWidgets);
    expect(find.text('Работа № VESNA-ACTIVE-001'), findsNothing);
    expect(find.text('Работа № VESNA-ARCHIVE-003'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('chat-filter-archive')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Работа № VESNA-ARCHIVE-003'), findsWidgets);
    expect(find.textContaining('выполнена · Гамма'), findsWidgets);

    await tester.enterText(
      find.byKey(const ValueKey('chat-search')),
      'Альфа',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Работа № VESNA-ACTIVE-001'), findsWidgets);
    expect(find.text('Работа № VESNA-ARCHIVE-003'), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('chat-search')),
      'VESNA-ARCHIVE-003',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Работа № VESNA-ARCHIVE-003'), findsWidgets);
  });

  testWidgets('chat list refreshes when another thread changes',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = MockChatRepository(
      currentUserId: 'admin-1',
      threads: [
        ChatThread(
          id: 'personal-1',
          title: 'Личные заметки',
          kind: ChatThreadKind.personal,
          updatedAt: DateTime.utc(2026, 10, 3),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatScreen(
            currentUserId: 'admin-1',
            email: 'anna@example.com',
            displayName: 'Анна',
            nickname: 'admin_anna',
            organizationName: 'Vesna',
            chatRepository: repository,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('chat-section-works')));
    await tester.pumpAndSettle();

    repository.threads.add(
      ChatThread(
        id: 'job-live',
        title: 'Работа № VESNA-LIVE-004',
        kind: ChatThreadKind.jobCustomer,
        organizationId: 'organization-1',
        jobId: 'job-live',
        jobStatus: 'active',
        unreadCount: 1,
        updatedAt: DateTime.utc(2026, 10, 3, 13),
      ),
    );
    repository.notifyThreadChanged();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Работа № VESNA-LIVE-004'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-only-unread')), findsOneWidget);
  });

  testWidgets('personal search opens a direct dialog', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = MockChatRepository(
      currentUserId: 'admin-1',
      contacts: const [
        ChatContact(
          userId: 'employee-1',
          displayName: 'Маша',
          nickname: 'masha_check',
          roleLabel: 'Сотрудник',
          canAddToTeam: true,
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatScreen(
            currentUserId: 'admin-1',
            email: 'anna@example.com',
            displayName: 'Анна',
            nickname: 'admin_anna',
            organizationName: 'Vesna',
            chatRepository: repository,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('chat-search')),
      'Маша',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('chat-contact-employee-1')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Маша'), findsWidgets);
    expect(
      (await repository.listThreads())
          .singleWhere((thread) => thread.kind == ChatThreadKind.direct)
          .title,
      'Маша',
    );
  });

  testWidgets('work list opens one combined conversation with audiences',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = MockChatRepository(
      currentUserId: 'admin-1',
      threads: [
        ChatThread(
          id: 'personal-1',
          title: 'Личные заметки',
          kind: ChatThreadKind.personal,
          updatedAt: DateTime.utc(2026, 10, 3, 12),
        ),
        ChatThread(
          id: 'job-customer-1',
          title: 'Работа № VESNA-001',
          kind: ChatThreadKind.jobCustomer,
          organizationId: 'organization-1',
          jobId: 'job-1',
          customerName: 'Альфа',
          updatedAt: DateTime.utc(2026, 10, 3, 11),
        ),
        ChatThread(
          id: 'job-internal-1',
          title: 'Работа № VESNA-001 · производство',
          kind: ChatThreadKind.jobInternal,
          organizationId: 'organization-1',
          jobId: 'job-1',
          customerName: 'Альфа',
          updatedAt: DateTime.utc(2026, 10, 3, 10),
        ),
      ],
      messages: {
        'job-customer-1': [
          ChatMessage(
            id: 'customer-message-1',
            threadId: 'job-customer-1',
            senderId: 'admin-1',
            senderNickname: 'admin_anna',
            senderDisplayName: 'Анна',
            kind: ChatMessageKind.text,
            text: 'Видно заказчику',
            createdAt: DateTime.utc(2026, 10, 3, 10, 30),
          ),
        ],
        'job-internal-1': [
          ChatMessage(
            id: 'internal-message-1',
            // The live backend may return a legacy/shared group id here.
            // The audience must follow the channel that loaded the message.
            threadId: 'legacy-shared-job-thread',
            senderId: 'employee-1',
            senderNickname: 'employee_masha',
            senderDisplayName: 'Маша',
            kind: ChatMessageKind.text,
            text: 'Внутренняя запись',
            createdAt: DateTime.utc(2026, 10, 3, 10),
          ),
        ],
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatScreen(
            currentUserId: 'admin-1',
            email: 'anna@example.com',
            displayName: 'Анна',
            nickname: 'admin_anna',
            organizationName: 'Vesna',
            chatRepository: repository,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-section-works')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.byKey(const ValueKey('open-work-chat-job-1')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('work-chat-group-job-1')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('work-chat-channel-job-customer-1')),
        findsNothing);
    expect(find.text('Внутренняя запись'), findsOneWidget);
    expect(find.text('Видно заказчику'), findsOneWidget);
    expect(find.text('Заказчику'), findsWidgets);
    expect(find.text('Команде'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Видно заказчику')).dx,
      greaterThan(tester.getTopLeft(find.text('Внутренняя запись')).dx),
    );

    await tester.tap(
      find.byKey(const ValueKey('work-audience-customer')),
    );
    await tester.enterText(
      find.byKey(const ValueKey('chat-message-input')),
      'Новое заказчику',
    );
    await tester.tap(find.byKey(const ValueKey('chat-send-button')));
    await tester.pumpAndSettle();

    final customerMessages = await repository.listMessages('job-customer-1');
    expect(customerMessages.last.text, 'Новое заказчику');
    expect(
      await repository.listMessages('job-internal-1'),
      hasLength(1),
    );
  });

  testWidgets('compact customer work chat does not overflow', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = MockChatRepository(
      currentUserId: 'customer-1',
      currentNickname: 'vesna_customer_test2',
      currentDisplayName: 'Ира',
      threads: [
        ChatThread(
          id: 'personal-1',
          title: 'Личные заметки',
          kind: ChatThreadKind.personal,
          updatedAt: DateTime.utc(2026, 10, 18, 18),
        ),
        ChatThread(
          id: 'job-customer-1',
          title: 'Работа № VESNA-CHAT-TEST-001',
          kind: ChatThreadKind.jobCustomer,
          organizationId: 'organization-1',
          jobId: 'job-1',
          jobStatus: 'active',
          customerName: 'VESNA-CLIENT-TEST',
          customerShared: true,
          updatedAt: DateTime.utc(2026, 10, 18, 17, 53),
        ),
      ],
      messages: {
        'job-customer-1': [
          ChatMessage(
            id: 'customer-message-1',
            threadId: 'job-customer-1',
            senderId: 'admin-1',
            senderNickname: 'vesna_admin_test',
            senderDisplayName: 'Анна Администратор',
            kind: ChatMessageKind.text,
            text: 'ЗАКАЗЧИКУ-ТЕСТ-01',
            createdAt: DateTime.utc(2026, 10, 18, 17, 53),
          ),
        ],
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatScreen(
            currentUserId: 'customer-1',
            email: 'customer@example.com',
            displayName: 'Ира',
            nickname: 'vesna_customer_test2',
            organizationName: 'vesna-test',
            chatRepository: repository,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-section-works')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.byKey(const ValueKey('open-work-chat-job-1')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('ЗАКАЗЧИКУ-ТЕСТ-01'), findsOneWidget);
    expect(find.byKey(const ValueKey('work-audience-customer')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Pro users create an equal group by searching a nickname',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository =
        MockChatRepository(currentUserId: 'pro-a', contacts: const [
      ChatContact(
          userId: 'pro-b',
          displayName: 'Ира',
          nickname: 'ira_pro',
          roleLabel: 'Участник Pro',
          canAddToTeam: true),
    ]);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ChatScreen(
      currentUserId: 'pro-a',
      email: 'a@example.com',
      displayName: 'Маша',
      nickname: 'masha_pro',
      organizationName: '',
      chatRepository: repository,
      canManageTeams: true,
      proGroups: true,
    ))));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-section-teams')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('create-chat-team')));
    await tester.pumpAndSettle();
    expect(find.text('Новая группа Pro'), findsOneWidget);
    await tester.enterText(
        find.byKey(const ValueKey('chat-team-name')), 'Наш Pro');
    await tester.enterText(
        find.byKey(const ValueKey('pro-group-member-search')), 'ira');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CheckboxListTile).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('save-chat-team')));
    await tester.pumpAndSettle();
    final group = repository.threads.where((t) => t.title == 'Наш Pro').single;
    expect(group.kind, ChatThreadKind.team);
    expect(group.canManage, isTrue);
    expect(repository.teamMembers[group.id]!.single.userId, 'pro-b');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Pro shares an author storage link without uploading the file',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = MockChatRepository(currentUserId: 'pro-a', threads: [
      ChatThread(
          id: 'pro-group',
          title: 'Pro',
          kind: ChatThreadKind.team,
          updatedAt: DateTime.now(),
          canManage: true),
    ]);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ChatScreen(
      currentUserId: 'pro-a',
      email: 'a@example.com',
      displayName: 'Маша',
      nickname: 'masha_pro',
      organizationName: '',
      chatRepository: repository,
      canManageTeams: true,
      proGroups: true,
    ))));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Прикрепить'));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey('chat-author-file-link-action')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('author-file-url')),
        'https://drive.google.com/file/d/author-file/view');
    await tester.tap(find.byKey(const ValueKey('send-author-file-link')));
    await tester.pumpAndSettle();
    expect(repository.messages['pro-group']!.single.text,
        'https://drive.google.com/file/d/author-file/view');
    expect(find.byKey(const ValueKey('open-author-file-link')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final mode in ['cancel', 'send', 'deny']) {
    testWidgets('Pro cloud file consent and failure: $mode', (tester) async {
      final confirm = mode != 'cancel';
      final sent = mode == 'send';
      await tester.binding.setSurfaceSize(const Size(1100, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final files = _CloudFiles(fail: mode == 'deny');
      final repository = MockChatRepository(currentUserId: 'pro-a', threads: [
        ChatThread(
            id: 'group',
            title: 'Pro',
            kind: ChatThreadKind.team,
            updatedAt: DateTime.now(),
            canManage: true),
      ]);
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: ChatScreen(
                  currentUserId: 'pro-a',
                  email: 'a@example.invalid',
                  displayName: 'Pro тест',
                  nickname: 'pro_test_1',
                  organizationName: '',
                  proGroups: true,
                  canManageTeams: true,
                  chatRepository: repository,
                  cloudFileSharing: files))));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Прикрепить'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat-cloud-file-action')));
      await tester.pumpAndSettle();
      expect(find.text('Облачный файл.pdf'), findsOneWidget);
      expect(files.grants, 0);
      expect(repository.messages['group'] ?? [], isEmpty);
      await tester.tap(confirm
          ? find.byKey(const ValueKey('confirm-cloud-file-share'))
          : find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(files.grants, confirm ? 1 : 0);
      expect(repository.messages['group'] ?? [], hasLength(sent ? 1 : 0));
      if (sent) {
        expect(repository.messages['group']!.single.text,
            'https://drive.google.com/file/d/test-file/view');
      }
      if (mode == 'deny') {
        expect(find.text('Не удалось отправить файл'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('team management is absent from the conversation screen',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1024, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = MockChatRepository(
      currentUserId: 'admin-1',
      contacts: const [
        ChatContact(
          userId: 'employee-1',
          displayName: 'Маша',
          nickname: 'masha_check',
          roleLabel: 'Сотрудник',
          canAddToTeam: true,
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatScreen(
            currentUserId: 'admin-1',
            email: 'anna@example.com',
            displayName: 'Анна',
            nickname: 'admin_anna',
            organizationName: 'Vesna',
            chatRepository: repository,
            canManageTeams: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-section-teams')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('create-chat-team')), findsNothing);
    expect(
        repository.threads
            .where((thread) => thread.kind == ChatThreadKind.team),
        isEmpty);
  });

  for (final width in [600.0, 1100.0]) {
    testWidgets('Pro group actions fit the card at width $width',
        (tester) async {
      await tester.binding.setSurfaceSize(Size(width, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final repository = MockChatRepository(currentUserId: 'pro-a', threads: [
        ChatThread(
            id: 'pro-layout',
            title: 'Группа проверки Pro',
            kind: ChatThreadKind.team,
            updatedAt: DateTime.utc(2026, 12, 13, 12),
            canManage: true),
      ]);
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: ChatScreen(
        currentUserId: 'pro-a',
        email: 'pro@example.invalid',
        displayName: 'Pro тест',
        nickname: 'pro_test_1',
        organizationName: '',
        chatRepository: repository,
        canManageTeams: true,
        proGroups: true,
      ))));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat-section-teams')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('chat-team-menu-pro-layout')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Изменить'));
      await tester.pumpAndSettle();
      expect(find.text('Изменить группу Pro'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('compact team navigation gives thread cards enough height',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(600, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = MockChatRepository(
      currentUserId: 'employee-1',
      threads: [
        ChatThread(
          id: 'personal-1',
          title: 'Личные заметки',
          kind: ChatThreadKind.personal,
          updatedAt: DateTime.utc(2026, 10, 18, 12),
        ),
        ChatThread(
          id: 'organization-1',
          title: 'vesna-test',
          kind: ChatThreadKind.organization,
          organizationId: 'organization-1',
          updatedAt: DateTime.utc(2026, 10, 18, 11),
        ),
        ChatThread(
          id: 'team-1',
          title: 'Смена Катя 01',
          kind: ChatThreadKind.team,
          organizationId: 'organization-1',
          updatedAt: DateTime.utc(2026, 10, 18, 10),
        ),
        ChatThread(
          id: 'job-1',
          title: 'Работа № VESNA-001',
          kind: ChatThreadKind.jobInternal,
          organizationId: 'organization-1',
          jobId: 'job-1',
          jobStatus: 'active',
          customerName: 'Альфа',
          updatedAt: DateTime.utc(2026, 10, 18, 9),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatScreen(
            currentUserId: 'employee-1',
            email: 'katya@example.com',
            displayName: 'Катя',
            nickname: 'vesna_personal_test',
            organizationName: 'vesna-test',
            chatRepository: repository,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-section-teams')));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('vesna-test'), findsWidgets);
    expect(find.text('Смена Катя 01'), findsOneWidget);
    expect(
      tester
          .getSize(
            find.byKey(const ValueKey('chat-thread-organization-1')),
          )
          .height,
      inInclusiveRange(76, 82),
    );
    expect(
      tester
          .getSize(
            find.byKey(const ValueKey('chat-thread-organization-1')),
          )
          .width,
      252,
    );
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('chat-section-works')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      tester.getSize(find.byKey(const ValueKey('chat-only-unread'))),
      const Size.square(28),
    );
    expect(tester.takeException(), isNull);
  });
}

class _CloudFiles implements CloudFileSharing {
  int grants = 0;
  final bool fail;
  _CloudFiles({this.fail = false});
  @override
  Future<CloudFileShare?> pick(String threadId) async => CloudFileShare(
          threadId: threadId,
          fileId: 'test-file',
          fileName: 'Облачный файл.pdf',
          url: Uri.parse('https://drive.google.com/file/d/test-file/view'),
          recipients: const [
            CloudFileRecipient(email: 'peer@example.invalid', label: 'Коллега')
          ]);
  @override
  Future<Uri> grantReadAccess(CloudFileShare share) async {
    grants++;
    if (fail) {
      throw StateError('Доступ не предоставлен');
    }
    return share.url;
  }
}
