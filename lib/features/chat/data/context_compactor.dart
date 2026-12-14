import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/models/enums.dart';
import 'context_window.dart';
import 'models/message.dart';

/// A compacted slice of a chat: the summary that replaced the older turns and
/// the id of the last message it covers.
///
/// Stored per conversation, so later sends reuse the summary instead of
/// re-summarizing the same history; when the chat outgrows the window again,
/// the compactor folds the new head into the existing summary.
class ChatCompaction {
  const ChatCompaction({
    required this.summary,
    required this.throughMessageId,
    required this.updatedAt,
  });

  final String summary;
  final String? throughMessageId;
  final DateTime updatedAt;

  Map<String, dynamic> toMap() => {
    'summary': summary,
    'throughMessageId': throughMessageId,
    'updatedAt': updatedAt.toIso8601String(),
  };

  static ChatCompaction? fromMap(Map<String, dynamic>? map) {
    if (map == null) return null;
    final summary = map['summary'];
    if (summary is! String || summary.trim().isEmpty) return null;
    return ChatCompaction(
      summary: summary.trim(),
      throughMessageId: map['throughMessageId'] as String?,
      updatedAt:
          DateTime.tryParse(map['updatedAt']?.toString() ?? '') ??
          DateTime.now(),
    );
  }

  static ChatCompaction? fromJson(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return fromMap(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return null;
    }
  }
}

/// Per-conversation compaction records, kept in SharedPreferences (same
/// storage the per-chat approval policies use). A compaction is disposable
/// metadata: losing it only costs one extra summarization call.
class ChatCompactionStore {
  ChatCompactionStore(this._prefs);

  final SharedPreferences _prefs;
  static String _key(String conversationId) => 'chatCompaction.$conversationId';

  ChatCompaction? read(String conversationId) =>
      ChatCompaction.fromJson(_prefs.getString(_key(conversationId)));

  Future<void> write(String conversationId, ChatCompaction compaction) =>
      _prefs.setString(_key(conversationId), jsonEncode(compaction.toMap()));

  Future<void> clear(String conversationId) =>
      _prefs.remove(_key(conversationId));
}

/// Injected summarizer: receives a plain-text transcript (existing summary +
/// the rows being dropped) and returns its replacement, or null on failure.
typedef TranscriptSummarizer = Future<String?> Function(String transcript);

class ContextCompactionResult {
  const ContextCompactionResult({
    required this.messages,
    required this.compaction,
    required this.compacted,
  });

  /// The wire to send: system rows, the summary row (when one exists), then
  /// the retained tail.
  final List<Message> messages;

  /// The record to persist after a successful compaction, or the record that
  /// was applied when [compacted] is false.
  final ChatCompaction? compaction;

  /// True when [summarize] ran and produced a new summary this call.
  final bool compacted;
}

/// Claude/opencode-style context compaction: when the wire approaches the
/// model's window, summarize the older turns once and continue from
/// system + summary + the most recent turns.
///
/// - Triggers at [triggerRatio] of the context budget, so there is always room
///   for the reply (the old behaviour silently dropped rows only when the
///   server had already refused the request).
/// - Keeps roughly [keepRatio] of the budget verbatim, cut on a user turn so a
///   tool-call chain is never split.
/// - Reuses the stored summary; only the newly dropped rows are folded in.
class ContextCompactor {
  const ContextCompactor();

  static const double triggerRatio = 0.8;
  static const double keepRatio = 0.3;
  static const int maxTranscriptRowChars = 4000;

  /// True when [timeline] (with [existing] applied) is close enough to
  /// [contextLength] that a summary should run. Lets the notifier show the
  /// "compacting" state before paying for a summarization call.
  static bool shouldCompact({
    required List<Message> timeline,
    required ChatCompaction? existing,
    required int contextLength,
  }) {
    if (contextLength <= 0) return false;
    final system = <Message>[];
    final body = <Message>[];
    for (final message in timeline) {
      (message.role == MessageRole.system ? system : body).add(message);
    }
    var start = 0;
    if (existing?.throughMessageId != null) {
      final index = body.indexWhere(
        (message) => message.id == existing!.throughMessageId,
      );
      if (index >= 0) start = index + 1;
    }
    final rows = body.sublist(start);
    final used =
        _staticTokensOf(system) +
        (existing == null ? 0 : _staticTokensOfText(existing.summary)) +
        _staticTokensOf(rows);
    return used > contextLength * triggerRatio;
  }

  static int _staticTokensOf(Iterable<Message> messages) => messages.fold(
    0,
    (sum, message) => sum + _staticTokensOfText(message.content) + 4,
  );

  static int _staticTokensOfText(String text) =>
      (text.length / contextCharsPerToken).ceil();

  Future<ContextCompactionResult> compact({
    required List<Message> timeline,
    required ChatCompaction? existing,
    required int contextLength,
    required TranscriptSummarizer summarize,
  }) async {
    final system = <Message>[];
    final body = <Message>[];
    for (final message in timeline) {
      (message.role == MessageRole.system ? system : body).add(message);
    }

    var start = 0;
    if (existing?.throughMessageId != null) {
      final index = body.indexWhere(
        (message) => message.id == existing!.throughMessageId,
      );
      if (index >= 0) start = index + 1;
    }
    var summary = existing?.summary;
    final rows = body.sublist(start);

    List<Message> wire() => [
      ...system,
      if (summary != null) _summaryMessage(summary, rows),
      ...rows,
    ];

    if (contextLength <= 0) {
      return ContextCompactionResult(
        messages: wire(),
        compaction: existing,
        compacted: false,
      );
    }

    final budget = contextLength;
    final used =
        _tokensOf(system) +
        (summary == null ? 0 : _estimateText(summary)) +
        _tokensOf(rows);
    if (used <= budget * triggerRatio) {
      return ContextCompactionResult(
        messages: wire(),
        compaction: existing,
        compacted: false,
      );
    }

    // Keep the newest ~30% of the budget, starting on a user turn.
    final keepBudget = (budget * keepRatio).round();
    var cut = rows.length;
    var tailTokens = 0;
    while (cut > 0) {
      final cost = _tokensOf([rows[cut - 1]]);
      if (tailTokens + cost > keepBudget) break;
      tailTokens += cost;
      cut--;
    }
    while (cut < rows.length && rows[cut].role != MessageRole.user) {
      cut++;
    }
    if (cut >= rows.length) {
      // No user turn to start the tail on (a long tool chain, say): keep the
      // last two rows as-is rather than summarizing away the live turn.
      cut = rows.length > 2 ? rows.length - 2 : 0;
    }
    if (cut <= 0) {
      return ContextCompactionResult(
        messages: wire(),
        compaction: existing,
        compacted: false,
      );
    }

    final head = rows.sublist(0, cut);
    final tail = rows.sublist(cut);
    final transcript = _transcript(summary, head);
    String? nextSummary;
    try {
      nextSummary = await summarize(transcript);
    } catch (_) {
      nextSummary = null;
    }
    if (nextSummary == null || nextSummary.trim().isEmpty) {
      return ContextCompactionResult(
        messages: wire(),
        compaction: existing,
        compacted: false,
      );
    }

    final compaction = ChatCompaction(
      summary: nextSummary.trim(),
      throughMessageId: head.last.id,
      updatedAt: DateTime.now(),
    );
    summary = compaction.summary;
    return ContextCompactionResult(
      messages: [...system, _summaryMessage(summary, tail), ...tail],
      compaction: compaction,
      compacted: true,
    );
  }

  /// The synthetic context row. A user turn (not an assistant one) keeps the
  /// tool-call pairing of the retained tail untouched.
  Message _summaryMessage(String summary, List<Message> tail) => Message(
    id: 'compaction-summary',
    conversationId: tail.isNotEmpty ? tail.first.conversationId : 'compaction',
    role: MessageRole.user,
    content:
        'Summary of the earlier conversation, compacted to fit the model\'s '
        'context window. Continue from here.\n\n$summary',
    createdAt: tail.isNotEmpty ? tail.first.createdAt : DateTime.now(),
  );

  String _transcript(String? previousSummary, List<Message> head) {
    final buffer = StringBuffer();
    if (previousSummary != null && previousSummary.trim().isNotEmpty) {
      buffer
        ..writeln('Summary of even earlier messages:')
        ..writeln(previousSummary.trim())
        ..writeln();
    }
    for (final message in head) {
      final role = switch (message.role) {
        MessageRole.user => 'User',
        MessageRole.assistant => 'Assistant',
        MessageRole.tool => 'Tool result',
        MessageRole.system => 'System',
      };
      final calls = message.toolCalls;
      if ((message.content.trim().isEmpty) &&
          calls != null &&
          calls.isNotEmpty) {
        final names = calls.map((call) => call.toolName).join(', ');
        buffer.writeln('$role: called $names');
        continue;
      }
      if (message.content.trim().isEmpty) continue;
      final text = message.content.length > maxTranscriptRowChars
          ? '${message.content.substring(0, maxTranscriptRowChars)}…'
          : message.content;
      buffer
        ..writeln('$role: $text')
        ..writeln();
    }
    return buffer.toString().trim();
  }

  int _tokensOf(Iterable<Message> messages) => messages.fold(
    0,
    (sum, message) => sum + _estimateText(message.content) + 4,
  );

  int _estimateText(String text) => (text.length / contextCharsPerToken).ceil();
}
