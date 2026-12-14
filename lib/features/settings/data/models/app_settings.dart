import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_gemma/flutter_gemma.dart';

import '../../../../core/models/enums.dart';
import '../../../../features/chat/data/models/mcp_integration.dart';
import '../../../../features/chat/utils/image_upload_utils.dart';
import '../../../../features/tts/data/kitten_tts_model.dart';

enum SyntaxThemeName { light, dark }

class AppSettings {
  static const Object _unset = Object();

  /// Known password-manager, authenticator, and banking packages blocked by
  /// default. The banking entries are best-effort: package names vary by region,
  /// and the list stays user-editable in the blocked-apps dialog.
  static const List<String> defaultScreenMemoryBlockedApps = [
    // Password managers and authenticators.
    'com.onepassword.android',
    'com.x8bit.bitwarden',
    'com.dashlane',
    'com.lastpass.lpandroid',
    'com.google.android.apps.authenticator2',
    // Banking apps and common regional variants.
    'com.chase.sig.android', // Chase (US)
    'com.chase.intl', // Chase (international)
    'com.infonow.bofa', // Bank of America
    'com.wf.wellsfargomobile', // Wells Fargo
    'com.citi.citimobile', // Citi
    'com.konylabs.capitalone', // Capital One
    'com.htsu.hsbcpersonalbanking', // HSBC
    'com.barclays.android.barclaysmobilebanking', // Barclays
    'com.revolut.revolut', // Revolut
    'co.uk.getmondo', // Monzo
    'de.number26.android', // N26
    'com.ing.mobile', // ING
    'com.santander.app', // Santander
    'uk.co.santander.santanderUK', // Santander UK
    'com.db.mobile', // Deutsche Bank
    'com.rbs.mobile.android.natwest', // NatWest
    'com.lloydsbank.mobile', // Lloyds
    'com.grppl.android.shell.halifax', // Halifax
    'com.usaa.mobile.android.usaa', // USAA
    'com.pnc.ecommerce.mobile', // PNC
    'com.ally.MobileBanking', // Ally
    'com.td.bbmobilenew', // TD Canada
  ];

  final double temperature;
  final double topP;
  final int maxTokens;
  final int contextLength;
  final ThemeMode themeMode;
  final double fontSize;
  final bool showSystemMessages;
  final bool hapticFeedbackEnabled;
  final bool sendOnEnter;
  final String? defaultServerId;
  final bool showDataIndicator;
  final bool autoGenerateTitle;
  final bool streamingEnabled;
  final String? defaultPersonaId;
  final String? defaultModelId;
  final String? defaultModelServerId;
  final bool hasCompletedOnboarding;
  final bool hasAskedForNotifications;
  final bool mcpEnabled;
  final bool newChatMcpEnabled;
  final SyntaxThemeName codeThemeDark;
  final SyntaxThemeName codeThemeLight;
  final PreferredBackend preferredBackend;
  final EngineId ttsEngine;
  final String? ttsVoiceId;
  final double ttsSpeed;
  final KittenTtsModelVariant kittenTtsModelVariant;
  final bool autoSpeakEnabled;
  final bool conciseVoiceResponsesEnabled;
  final bool ttsProcessMarkdown;
  final int ttsSkipSeconds;
  final bool smartReplyEnabled;
  final bool aiUserResponseEnabled;
  final String? localeCode;
  final String? huggingFaceToken;
  final bool unloadModelsBeforeLoad;
  final bool tempChatKeyboardIncognito;
  final bool resumeLastChat;
  final bool imageCompressionEnabled;
  final ImageCompressionLevel imageCompressionLevel;
  final bool smartRepliesUsePersona;
  final bool keepPersonaOnNewChat;
  final bool roleSwapButtonEnabled;
  final bool showSystemMessagesInChat;
  final bool calendarToolsEnabled;
  final bool locationToolsEnabled;
  final bool webToolsEnabled;
  final String webSearchProvider;
  final String? webSearchApiKey;

  /// Base URL of the user's self-hosted SearXNG instance (empty/null when
  /// unset); leads the web search chain whenever configured (Amendment 2).
  final String? webSearxUrl;

  /// Whether the in-process `local://terminal` MCP server (terminal.run +
  /// net.http) is registered at all.
  final bool terminalToolsEnabled;

  /// Whether the in-process `local://device` MCP server (apps.* +
  /// contacts.*) is registered at all. Device tools only act through OS
  /// surfaces (launcher, mail app, ContactsProvider), so this toggle gates
  /// registration; the actionable sends stay user-tapped in the OS app.
  final bool deviceToolsEnabled;

  /// Whether share-sheet content from other apps is landed into a new chat.
  /// Defaults to TRUE: once the share intent-filter exists the OS lists the
  /// app as a target regardless, so this toggle only gates the Dart-side
  /// handling (payloads are then ignored/discarded) — it never changes the
  /// visible share-target list itself.
  final bool shareTargetEnabled;

  /// First-command entries (e.g. `curl`, `ping`, `net.http`) that let
  /// matching terminal tool calls skip the approval dialog. Empty by
  /// default — nothing auto-runs until the user opt-ins.
  final List<String> toolWhitelist;

  /// Skips the per-call approval card for every tool, including the families
  /// that are otherwise always gated (`terminal.run`, `mail.send`,
  /// `skills.add`, `memories.remember`, `bg.spawn`). Defaults to TRUE: tool
  /// rounds otherwise stop on every call. Set false to review each call.
  final bool autoApproveAllTools;

  /// Whether the named markdown skills feature injects its context section
  /// into every chat's system prompt. Default ON — the injection is the
  /// feature.
  final bool skillsEnabled;

  /// Kill switch for remembered facts (injected as passive context).
  final bool memoriesEnabled;

  /// Whether a hidden post-reply call asks the model what is worth
  /// remembering automatically. Off by default so it never spends tokens
  /// unless the user opts in.
  final bool autoMemoryEnabled;

  /// Whether the foreground screen is sampled into short-lived, on-device
  /// samples that a batch turns into inferred memories. Off by default: screen
  /// capture is opt-in.
  final bool screenMemoryEnabled;

  /// Sampling cadence in milliseconds (500 ms by default).
  final int screenMemorySampleIntervalMs;

  /// `event` samples on accessibility changes; `interval` polls every
  /// [screenMemorySampleIntervalMs] (the old 500 ms behavior).
  final String screenMemorySamplingMode;

  /// Batch cadence in seconds (60 s by default).
  final int screenMemoryBatchIntervalSeconds;

  /// Server/model used to turn screen samples into memories. Null means
  /// "same as the active chat model".
  final String? screenMemoryServerId;
  final String? screenMemoryModelId;

  /// Package names whose text is never sampled, including their subpackages.
  final List<String> screenMemoryBlockedApps;

  /// Whether the in-process `local://background` MCP server (bg.spawn +
  /// bg.status + bg.cancel) is registered at all. Default OFF: autonomous
  /// background sub-agent threads only exist once the user opts in.
  final bool backgroundTasksEnabled;

  /// Whether the in-process `local://notifications` MCP server
  /// (notifications.read_recent) is registered at all. Default OFF: reading
  /// device notifications is opt-in, and the Android Notification access
  /// grant (listener service) is granted separately in the card.
  final bool notificationToolsEnabled;

  /// Connected mail connector accounts as raw maps (provider/email only —
  /// non-secret identity rows; tokens never live in here).
  final List<Map<String, dynamic>> mailConnectorAccounts;
  final bool autoCollapseThinking;

  /// Whether `temperature` / `top_p` are sent to remote APIs. Some providers
  /// (e.g. reasoning models) reject them (#81).
  final bool sendTemperature;
  final bool sendTopP;

  /// Fallback system prompt used when a chat has neither its own prompt nor
  /// a persona.
  final String defaultSystemPrompt;
  final List<McpIntegration> savedMcpIntegrations;

  AppSettings({
    this.temperature = 0.7,
    this.topP = 0.9,
    this.maxTokens = 2048,
    this.contextLength = 4096,
    this.themeMode = ThemeMode.dark,
    this.fontSize = 16.0,
    this.showSystemMessages = false,
    this.hapticFeedbackEnabled = true,
    this.sendOnEnter = true,
    this.defaultServerId,
    this.showDataIndicator = true,
    this.autoGenerateTitle = true,
    this.streamingEnabled = true,
    this.defaultPersonaId,
    this.defaultModelId,
    this.defaultModelServerId,
    this.hasCompletedOnboarding = false,
    this.hasAskedForNotifications = false,
    // MCP (and its tool families) is a first-class part of the app: the
    // master switch and the per-new-chat default ship ON. Individual tool
    // families keep their own toggles.
    this.mcpEnabled = true,
    this.newChatMcpEnabled = true,
    this.codeThemeDark = SyntaxThemeName.dark,
    this.codeThemeLight = SyntaxThemeName.light,
    this.preferredBackend = PreferredBackend.cpu,
    this.ttsEngine = EngineId.system,
    this.ttsVoiceId,
    this.ttsSpeed = 1.0,
    this.kittenTtsModelVariant = KittenTtsModelVariant.nanoInt8,
    this.autoSpeakEnabled = false,
    this.conciseVoiceResponsesEnabled = true,
    this.ttsProcessMarkdown = true,
    this.ttsSkipSeconds = 10,
    this.smartReplyEnabled = true,
    this.aiUserResponseEnabled = false,
    this.localeCode,
    this.huggingFaceToken,
    this.unloadModelsBeforeLoad = false,
    this.tempChatKeyboardIncognito = true,
    this.resumeLastChat = true,
    this.imageCompressionEnabled = false,
    this.imageCompressionLevel = ImageCompressionLevel.medium,
    this.smartRepliesUsePersona = false,
    this.keepPersonaOnNewChat = false,
    this.roleSwapButtonEnabled = false,
    this.showSystemMessagesInChat = true,
    this.calendarToolsEnabled = false,
    this.locationToolsEnabled = false,
    this.webToolsEnabled = false,
    this.webSearchProvider = 'auto',
    this.webSearchApiKey,
    this.webSearxUrl,
    this.terminalToolsEnabled = false,
    this.deviceToolsEnabled = false,
    this.shareTargetEnabled = true,
    this.toolWhitelist = const [],
    this.autoApproveAllTools = true,
    this.skillsEnabled = true,
    this.memoriesEnabled = true,
    this.autoMemoryEnabled = false,
    this.screenMemoryEnabled = false,
    this.screenMemorySampleIntervalMs = 500,
    this.screenMemorySamplingMode = 'event',
    this.screenMemoryBatchIntervalSeconds = 60,
    this.screenMemoryServerId,
    this.screenMemoryModelId,
    this.screenMemoryBlockedApps = defaultScreenMemoryBlockedApps,
    this.backgroundTasksEnabled = false,
    this.notificationToolsEnabled = false,
    this.mailConnectorAccounts = const [],
    this.autoCollapseThinking = false,
    this.sendTemperature = true,
    this.sendTopP = true,
    this.defaultSystemPrompt = '',
    this.savedMcpIntegrations = const [],
  });

  AppSettings copyWith({
    double? temperature,
    double? topP,
    int? maxTokens,
    int? contextLength,
    ThemeMode? themeMode,
    double? fontSize,
    bool? showSystemMessages,
    bool? hapticFeedbackEnabled,
    bool? sendOnEnter,
    String? defaultServerId,
    bool? showDataIndicator,
    bool? autoGenerateTitle,
    bool? streamingEnabled,
    String? defaultPersonaId,
    Object? defaultModelId = _unset,
    Object? defaultModelServerId = _unset,
    bool? hasCompletedOnboarding,
    bool? hasAskedForNotifications,
    bool? mcpEnabled,
    bool? newChatMcpEnabled,
    SyntaxThemeName? codeThemeDark,
    SyntaxThemeName? codeThemeLight,
    PreferredBackend? preferredBackend,
    EngineId? ttsEngine,
    Object? ttsVoiceId = _unset,
    double? ttsSpeed,
    KittenTtsModelVariant? kittenTtsModelVariant,
    bool? autoSpeakEnabled,
    bool? conciseVoiceResponsesEnabled,
    bool? ttsProcessMarkdown,
    int? ttsSkipSeconds,
    bool? smartReplyEnabled,
    bool? aiUserResponseEnabled,
    Object? localeCode = _unset,
    Object? huggingFaceToken = _unset,
    bool? unloadModelsBeforeLoad,
    bool? tempChatKeyboardIncognito,
    bool? resumeLastChat,
    bool? imageCompressionEnabled,
    ImageCompressionLevel? imageCompressionLevel,
    bool? smartRepliesUsePersona,
    bool? keepPersonaOnNewChat,
    bool? roleSwapButtonEnabled,
    bool? showSystemMessagesInChat,
    bool? calendarToolsEnabled,
    bool? locationToolsEnabled,
    bool? webToolsEnabled,
    String? webSearchProvider,
    Object? webSearchApiKey = _unset,
    Object? webSearxUrl = _unset,
    bool? terminalToolsEnabled,
    bool? deviceToolsEnabled,
    bool? shareTargetEnabled,
    List<String>? toolWhitelist,
    bool? autoApproveAllTools,
    bool? skillsEnabled,
    bool? memoriesEnabled,
    bool? autoMemoryEnabled,
    bool? screenMemoryEnabled,
    int? screenMemorySampleIntervalMs,
    String? screenMemorySamplingMode,
    int? screenMemoryBatchIntervalSeconds,
    Object? screenMemoryServerId = _unset,
    Object? screenMemoryModelId = _unset,
    List<String>? screenMemoryBlockedApps,
    bool? backgroundTasksEnabled,
    bool? notificationToolsEnabled,
    List<Map<String, dynamic>>? mailConnectorAccounts,
    bool? autoCollapseThinking,
    bool? sendTemperature,
    bool? sendTopP,
    String? defaultSystemPrompt,
    List<McpIntegration>? savedMcpIntegrations,
  }) {
    return AppSettings(
      temperature: temperature ?? this.temperature,
      topP: topP ?? this.topP,
      maxTokens: maxTokens ?? this.maxTokens,
      contextLength: contextLength ?? this.contextLength,
      themeMode: themeMode ?? this.themeMode,
      fontSize: fontSize ?? this.fontSize,
      showSystemMessages: showSystemMessages ?? this.showSystemMessages,
      hapticFeedbackEnabled:
          hapticFeedbackEnabled ?? this.hapticFeedbackEnabled,
      sendOnEnter: sendOnEnter ?? this.sendOnEnter,
      defaultServerId: defaultServerId ?? this.defaultServerId,
      showDataIndicator: showDataIndicator ?? this.showDataIndicator,
      autoGenerateTitle: autoGenerateTitle ?? this.autoGenerateTitle,
      streamingEnabled: streamingEnabled ?? this.streamingEnabled,
      defaultPersonaId: defaultPersonaId ?? this.defaultPersonaId,
      defaultModelId: identical(defaultModelId, _unset)
          ? this.defaultModelId
          : defaultModelId as String?,
      defaultModelServerId: identical(defaultModelServerId, _unset)
          ? this.defaultModelServerId
          : defaultModelServerId as String?,
      hasCompletedOnboarding:
          hasCompletedOnboarding ?? this.hasCompletedOnboarding,
      hasAskedForNotifications:
          hasAskedForNotifications ?? this.hasAskedForNotifications,
      mcpEnabled: mcpEnabled ?? this.mcpEnabled,
      newChatMcpEnabled: newChatMcpEnabled ?? this.newChatMcpEnabled,
      codeThemeDark: codeThemeDark ?? this.codeThemeDark,
      codeThemeLight: codeThemeLight ?? this.codeThemeLight,
      preferredBackend: preferredBackend ?? this.preferredBackend,
      ttsEngine: ttsEngine ?? this.ttsEngine,
      ttsVoiceId: identical(ttsVoiceId, _unset)
          ? this.ttsVoiceId
          : ttsVoiceId as String?,
      ttsSpeed: ttsSpeed ?? this.ttsSpeed,
      kittenTtsModelVariant:
          kittenTtsModelVariant ?? this.kittenTtsModelVariant,
      autoSpeakEnabled: autoSpeakEnabled ?? this.autoSpeakEnabled,
      conciseVoiceResponsesEnabled:
          conciseVoiceResponsesEnabled ?? this.conciseVoiceResponsesEnabled,
      ttsProcessMarkdown: ttsProcessMarkdown ?? this.ttsProcessMarkdown,
      ttsSkipSeconds: ttsSkipSeconds ?? this.ttsSkipSeconds,
      smartReplyEnabled: smartReplyEnabled ?? this.smartReplyEnabled,
      aiUserResponseEnabled:
          aiUserResponseEnabled ?? this.aiUserResponseEnabled,
      localeCode: identical(localeCode, _unset)
          ? this.localeCode
          : localeCode as String?,
      huggingFaceToken: identical(huggingFaceToken, _unset)
          ? this.huggingFaceToken
          : huggingFaceToken as String?,
      unloadModelsBeforeLoad:
          unloadModelsBeforeLoad ?? this.unloadModelsBeforeLoad,
      tempChatKeyboardIncognito:
          tempChatKeyboardIncognito ?? this.tempChatKeyboardIncognito,
      resumeLastChat: resumeLastChat ?? this.resumeLastChat,
      imageCompressionEnabled:
          imageCompressionEnabled ?? this.imageCompressionEnabled,
      imageCompressionLevel:
          imageCompressionLevel ?? this.imageCompressionLevel,
      smartRepliesUsePersona:
          smartRepliesUsePersona ?? this.smartRepliesUsePersona,
      keepPersonaOnNewChat: keepPersonaOnNewChat ?? this.keepPersonaOnNewChat,
      roleSwapButtonEnabled:
          roleSwapButtonEnabled ?? this.roleSwapButtonEnabled,
      showSystemMessagesInChat:
          showSystemMessagesInChat ?? this.showSystemMessagesInChat,
      calendarToolsEnabled: calendarToolsEnabled ?? this.calendarToolsEnabled,
      locationToolsEnabled: locationToolsEnabled ?? this.locationToolsEnabled,
      webToolsEnabled: webToolsEnabled ?? this.webToolsEnabled,
      webSearchProvider: webSearchProvider ?? this.webSearchProvider,
      webSearchApiKey: identical(webSearchApiKey, _unset)
          ? this.webSearchApiKey
          : webSearchApiKey as String?,
      webSearxUrl: identical(webSearxUrl, _unset)
          ? this.webSearxUrl
          : webSearxUrl as String?,
      terminalToolsEnabled: terminalToolsEnabled ?? this.terminalToolsEnabled,
      deviceToolsEnabled: deviceToolsEnabled ?? this.deviceToolsEnabled,
      shareTargetEnabled: shareTargetEnabled ?? this.shareTargetEnabled,
      toolWhitelist: toolWhitelist ?? this.toolWhitelist,
      autoApproveAllTools: autoApproveAllTools ?? this.autoApproveAllTools,
      skillsEnabled: skillsEnabled ?? this.skillsEnabled,
      memoriesEnabled: memoriesEnabled ?? this.memoriesEnabled,
      autoMemoryEnabled: autoMemoryEnabled ?? this.autoMemoryEnabled,
      screenMemoryEnabled: screenMemoryEnabled ?? this.screenMemoryEnabled,
      screenMemorySampleIntervalMs:
          screenMemorySampleIntervalMs ?? this.screenMemorySampleIntervalMs,
      screenMemorySamplingMode:
          screenMemorySamplingMode ?? this.screenMemorySamplingMode,
      screenMemoryBatchIntervalSeconds:
          screenMemoryBatchIntervalSeconds ??
          this.screenMemoryBatchIntervalSeconds,
      screenMemoryServerId: identical(screenMemoryServerId, _unset)
          ? this.screenMemoryServerId
          : screenMemoryServerId as String?,
      screenMemoryModelId: identical(screenMemoryModelId, _unset)
          ? this.screenMemoryModelId
          : screenMemoryModelId as String?,
      screenMemoryBlockedApps:
          screenMemoryBlockedApps ?? this.screenMemoryBlockedApps,
      backgroundTasksEnabled:
          backgroundTasksEnabled ?? this.backgroundTasksEnabled,
      notificationToolsEnabled:
          notificationToolsEnabled ?? this.notificationToolsEnabled,
      mailConnectorAccounts:
          mailConnectorAccounts ?? this.mailConnectorAccounts,
      autoCollapseThinking: autoCollapseThinking ?? this.autoCollapseThinking,
      sendTemperature: sendTemperature ?? this.sendTemperature,
      sendTopP: sendTopP ?? this.sendTopP,
      defaultSystemPrompt: defaultSystemPrompt ?? this.defaultSystemPrompt,
      savedMcpIntegrations: savedMcpIntegrations ?? this.savedMcpIntegrations,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'temperature': temperature,
      'topP': topP,
      'maxTokens': maxTokens,
      'contextLength': contextLength,
      'themeMode': themeMode.index,
      'fontSize': fontSize,
      'showSystemMessages': showSystemMessages,
      'hapticFeedbackEnabled': hapticFeedbackEnabled,
      'sendOnEnter': sendOnEnter,
      'defaultServerId': defaultServerId,
      'showDataIndicator': showDataIndicator,
      'autoGenerateTitle': autoGenerateTitle,
      'streamingEnabled': streamingEnabled,
      'defaultPersonaId': defaultPersonaId,
      'defaultModelId': defaultModelId,
      'defaultModelServerId': defaultModelServerId,
      'hasCompletedOnboarding': hasCompletedOnboarding,
      'hasAskedForNotifications': hasAskedForNotifications,
      'mcpEnabled': mcpEnabled,
      'newChatMcpEnabled': newChatMcpEnabled,
      'codeThemeDark': codeThemeDark.index,
      'codeThemeLight': codeThemeLight.index,
      'preferredBackend': preferredBackend.index,
      'ttsEngine': ttsEngine.name,
      'ttsVoiceId': ttsVoiceId,
      'ttsSpeed': ttsSpeed,
      'kittenTtsModelVariant': kittenTtsModelVariant.name,
      'autoSpeakEnabled': autoSpeakEnabled,
      'conciseVoiceResponsesEnabled': conciseVoiceResponsesEnabled,
      'ttsProcessMarkdown': ttsProcessMarkdown,
      'ttsSkipSeconds': ttsSkipSeconds,
      'smartReplyEnabled': smartReplyEnabled,
      'aiUserResponseEnabled': aiUserResponseEnabled,
      'localeCode': localeCode,
      'huggingFaceToken': huggingFaceToken,
      'unloadModelsBeforeLoad': unloadModelsBeforeLoad,
      'tempChatKeyboardIncognito': tempChatKeyboardIncognito,
      'resumeLastChat': resumeLastChat,
      'imageCompressionEnabled': imageCompressionEnabled,
      'imageCompressionLevel': imageCompressionLevel.name,
      'smartRepliesUsePersona': smartRepliesUsePersona,
      'keepPersonaOnNewChat': keepPersonaOnNewChat,
      'roleSwapButtonEnabled': roleSwapButtonEnabled,
      'showSystemMessagesInChat': showSystemMessagesInChat,
      'calendarToolsEnabled': calendarToolsEnabled,
      'locationToolsEnabled': locationToolsEnabled,
      'webToolsEnabled': webToolsEnabled,
      'webSearchProvider': webSearchProvider,
      'webSearchApiKey': webSearchApiKey,
      'webSearxUrl': webSearxUrl,
      'terminalToolsEnabled': terminalToolsEnabled,
      'deviceToolsEnabled': deviceToolsEnabled,
      'shareTargetEnabled': shareTargetEnabled,
      'toolWhitelist': toolWhitelist,
      'autoApproveAllTools': autoApproveAllTools,
      'skillsEnabled': skillsEnabled,
      'memoriesEnabled': memoriesEnabled,
      'autoMemoryEnabled': autoMemoryEnabled,
      'screenMemoryEnabled': screenMemoryEnabled,
      'screenMemorySampleIntervalMs': screenMemorySampleIntervalMs,
      'screenMemorySamplingMode': screenMemorySamplingMode,
      'screenMemoryBatchIntervalSeconds': screenMemoryBatchIntervalSeconds,
      'screenMemoryServerId': screenMemoryServerId,
      'screenMemoryModelId': screenMemoryModelId,
      'screenMemoryBlockedApps': screenMemoryBlockedApps,
      'backgroundTasksEnabled': backgroundTasksEnabled,
      'notificationToolsEnabled': notificationToolsEnabled,
      'mailConnectorAccounts': mailConnectorAccounts,
      'autoCollapseThinking': autoCollapseThinking,
      'sendTemperature': sendTemperature,
      'sendTopP': sendTopP,
      'defaultSystemPrompt': defaultSystemPrompt,
      'savedMcpIntegrations': savedMcpIntegrations
          .map((i) => i.toJson())
          .toList(),
    };
  }

  factory AppSettings.fromMap(Map<String, dynamic> map) {
    return AppSettings(
      temperature: map['temperature']?.toDouble() ?? 0.7,
      topP: map['topP']?.toDouble() ?? 0.9,
      maxTokens: map['maxTokens']?.toInt() ?? 2048,
      contextLength: map['contextLength']?.toInt() ?? 4096,
      themeMode: ThemeMode.values[map['themeMode'] ?? 2],
      fontSize: map['fontSize']?.toDouble() ?? 16.0,
      showSystemMessages: map['showSystemMessages'] ?? false,
      hapticFeedbackEnabled: map['hapticFeedbackEnabled'] ?? true,
      sendOnEnter: map['sendOnEnter'] ?? false,
      defaultServerId: map['defaultServerId'],
      showDataIndicator: map['showDataIndicator'] ?? true,
      autoGenerateTitle: map['autoGenerateTitle'] ?? true,
      streamingEnabled: map['streamingEnabled'] ?? true,
      defaultPersonaId: map['defaultPersonaId'],
      defaultModelId: map['defaultModelId'] as String?,
      defaultModelServerId: map['defaultModelServerId'] as String?,
      hasCompletedOnboarding: map['hasCompletedOnboarding'] ?? false,
      hasAskedForNotifications: map['hasAskedForNotifications'] ?? false,
      mcpEnabled: map['mcpEnabled'] ?? true,
      newChatMcpEnabled: map['newChatMcpEnabled'] ?? true,
      codeThemeDark: SyntaxThemeName.values[map['codeThemeDark'] ?? 0],
      codeThemeLight: SyntaxThemeName.values[map['codeThemeLight'] ?? 1],
      preferredBackend: _parsePreferredBackend(map['preferredBackend']),
      ttsEngine: _parseEngine(map['ttsEngine']),
      ttsVoiceId: map['ttsVoiceId'],
      ttsSpeed: map['ttsSpeed']?.toDouble() ?? 1.0,
      kittenTtsModelVariant: _parseKittenVariant(map['kittenTtsModelVariant']),
      autoSpeakEnabled: map['autoSpeakEnabled'] ?? false,
      conciseVoiceResponsesEnabled: map['conciseVoiceResponsesEnabled'] ?? true,
      ttsProcessMarkdown: map['ttsProcessMarkdown'] ?? true,
      ttsSkipSeconds: _parseTtsSkipSeconds(map['ttsSkipSeconds']),
      smartReplyEnabled: map['smartReplyEnabled'] ?? true,
      aiUserResponseEnabled: map['aiUserResponseEnabled'] ?? false,
      localeCode: map['localeCode'] as String?,
      huggingFaceToken: map['huggingFaceToken'] as String?,
      unloadModelsBeforeLoad: map['unloadModelsBeforeLoad'] ?? false,
      tempChatKeyboardIncognito: map['tempChatKeyboardIncognito'] ?? true,
      resumeLastChat: map['resumeLastChat'] ?? true,
      imageCompressionEnabled: map['imageCompressionEnabled'] ?? false,
      imageCompressionLevel: _parseImageCompressionLevel(
        map['imageCompressionLevel'],
      ),
      smartRepliesUsePersona: map['smartRepliesUsePersona'] ?? false,
      keepPersonaOnNewChat: map['keepPersonaOnNewChat'] ?? false,
      roleSwapButtonEnabled: map['roleSwapButtonEnabled'] ?? false,
      showSystemMessagesInChat: map['showSystemMessagesInChat'] ?? true,
      calendarToolsEnabled: map['calendarToolsEnabled'] ?? false,
      locationToolsEnabled: map['locationToolsEnabled'] ?? false,
      webToolsEnabled: map['webToolsEnabled'] ?? false,
      webSearchProvider: map['webSearchProvider'] as String? ?? 'auto',
      webSearchApiKey: map['webSearchApiKey'] as String?,
      webSearxUrl: map['webSearxUrl'] as String?,
      terminalToolsEnabled: map['terminalToolsEnabled'] ?? false,
      deviceToolsEnabled: map['deviceToolsEnabled'] ?? false,
      shareTargetEnabled: map['shareTargetEnabled'] ?? true,
      toolWhitelist:
          (map['toolWhitelist'] as List?)?.cast<String>() ?? const [],
      autoApproveAllTools: map['autoApproveAllTools'] ?? true,
      skillsEnabled: map['skillsEnabled'] ?? true,
      memoriesEnabled: map['memoriesEnabled'] ?? true,
      autoMemoryEnabled: map['autoMemoryEnabled'] ?? false,
      screenMemoryEnabled: map['screenMemoryEnabled'] ?? false,
      screenMemorySampleIntervalMs:
          map['screenMemorySampleIntervalMs']?.toInt() ?? 500,
      screenMemorySamplingMode:
          map['screenMemorySamplingMode'] as String? ?? 'event',
      screenMemoryBatchIntervalSeconds:
          map['screenMemoryBatchIntervalSeconds']?.toInt() ?? 60,
      screenMemoryServerId: map['screenMemoryServerId'] as String?,
      screenMemoryModelId: map['screenMemoryModelId'] as String?,
      screenMemoryBlockedApps:
          (map['screenMemoryBlockedApps'] as List?)?.cast<String>() ??
          defaultScreenMemoryBlockedApps,
      backgroundTasksEnabled: map['backgroundTasksEnabled'] ?? false,
      notificationToolsEnabled: map['notificationToolsEnabled'] ?? false,
      mailConnectorAccounts:
          (map['mailConnectorAccounts'] as List?)
              ?.whereType<Map>()
              .map((entry) => entry.cast<String, dynamic>())
              .toList() ??
          const [],
      autoCollapseThinking: map['autoCollapseThinking'] ?? false,
      sendTemperature: map['sendTemperature'] ?? true,
      sendTopP: map['sendTopP'] ?? true,
      defaultSystemPrompt: map['defaultSystemPrompt'] as String? ?? '',
      savedMcpIntegrations: _parseSavedMcpIntegrations(
        map['savedMcpIntegrations'],
      ),
    );
  }

  static List<McpIntegration> _parseSavedMcpIntegrations(dynamic value) {
    if (value is List) {
      return value
          .whereType<Map<String, dynamic>>()
          .map((m) => McpIntegration.fromJson(m))
          .toList();
    }
    return const [];
  }

  static ImageCompressionLevel _parseImageCompressionLevel(dynamic value) {
    if (value is String) {
      try {
        return ImageCompressionLevel.values.byName(value);
      } catch (_) {}
    }
    return ImageCompressionLevel.medium;
  }

  static PreferredBackend _parsePreferredBackend(dynamic value) {
    if (value is int && value < PreferredBackend.values.length) {
      return PreferredBackend.values[value];
    }
    // Handle migration from old LiteLmBackendType (had cpu=0, gpu=1, npu=2)
    // Map npu (2) to gpu since flutter_gemma only has cpu/gpu
    if (value is int && value == 2) return PreferredBackend.gpu;
    return PreferredBackend.cpu;
  }

  static EngineId _parseEngine(dynamic value) {
    if (value is String) {
      return engineIdFromString(value);
    }
    if (value is int && value >= 0 && value < EngineId.values.length) {
      return EngineId.values[value];
    }
    return EngineId.system;
  }

  static KittenTtsModelVariant _parseKittenVariant(dynamic value) {
    if (value is String) {
      try {
        return KittenTtsModelVariant.values.byName(value);
      } catch (_) {}
    }
    return KittenTtsModelVariant.nanoInt8;
  }

  static int _parseTtsSkipSeconds(dynamic value) {
    const allowed = {5, 10, 15, 30};
    if (value is int && allowed.contains(value)) return value;
    return 10;
  }

  String toJson() => json.encode(toMap());

  factory AppSettings.fromJson(String source) =>
      AppSettings.fromMap(json.decode(source));
}
