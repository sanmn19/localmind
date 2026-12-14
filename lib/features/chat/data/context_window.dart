import 'dart:math' as math;

import 'package:localmind/core/models/enums.dart';
import 'package:localmind/core/utils/utf16_safe.dart';

import 'models/message.dart';

/// Characters-to-tokens ratio used for the pre-flight context estimate.
///
/// This is a deliberately cheap approximation (no tokenizer on the request
/// path); it only needs to be conservative enough to keep ordinary turns
/// inside the user's context budget.
const int contextCharsPerToken = 4;

const String _truncationMarker = '\n…[truncated to fit the context window]';

/// Conservative per-image prompt cost used by [estimateApiMessagesTokens].
/// Vision servers cap a single image around 1–1.1k tokens; counting the cap
/// keeps the output-limit clamp safe for image-heavy chats.
const int imageTokensPerImage = 1024;

/// Rough token count for a built API message list: text, image parts and
/// tool-call arguments — the three things a request actually spends tokens on.
int estimateApiMessagesTokens(
  List<Map<String, dynamic>> apiMessages, {
  int extraPromptTokens = 0,
}) {
  var tokens = extraPromptTokens;
  for (final message in apiMessages) {
    tokens += 4; // role / separators
    final content = message['content'];
    if (content is String) {
      tokens += (content.length / contextCharsPerToken).ceil();
    } else if (content is List) {
      for (final part in content) {
        if (part is! Map) continue;
        if (part['type'] == 'image_url') {
          tokens += imageTokensPerImage;
          continue;
        }
        final text = part['text'];
        if (text is String) {
          tokens += (text.length / contextCharsPerToken).ceil();
        }
      }
    }
    final calls = message['tool_calls'];
    if (calls is List) {
      for (final call in calls) {
        tokens += 16;
        final fn = call is Map ? call['function'] : null;
        final args = fn is Map ? fn['arguments'] : null;
        if (args is String) {
          tokens += (args.length / contextCharsPerToken).ceil();
        } else if (args is Map) {
          tokens += 16;
        }
      }
    }
  }
  return tokens;
}

/// Caps the requested output limit so `prompt + max_tokens` fits the context.
///
/// A chat with `Max tokens` set near the model's window (easy to type in the
/// settings field) makes the server reject EVERY request with
/// `context_length_exceeded` — even a one-line prompt — because the output
/// budget alone exceeds the window. Returns [requested] untouched when the
/// context length is unknown.
int clampMaxOutputTokens({
  required int requested,
  required int contextLength,
  required int promptTokens,
  int margin = 64,
}) {
  if (contextLength <= 0 || requested <= 0) return requested;
  final available = contextLength - promptTokens - margin;
  if (available <= 0) return requested < 256 ? requested : 256;
  return requested < available ? requested : available;
}

/// Drops the oldest rows of [messages] until the estimated prompt fits
/// [contextLength] tokens.
///
/// Returns [messages] unchanged when it already fits or when
/// [contextLength] is not a positive number.
///
/// The result is a well-formed request wire, not just a suffix:
/// - the leading system row(s) are always kept;
/// - the newest turn is always kept — a single oversized `terminal.run` dump
///   is clamped instead of evicting everything (an empty `messages` array made
///   OpenAI-compatible servers answer `400 cannot encode an empty
///   conversation`, which surfaced as the generic "server rejected the
///   request" bubble after a long tool-call chain);
/// - a kept `tool` row drags in the assistant row that carries its
///   `tool_calls[].id`, and a `tool` row whose owner was evicted is dropped,
///   so the tool-call pairing never breaks;
/// - trailing empty assistant rows (the live streaming placeholder) survive,
///   because continuation relies on them as prefill.
List<Message> truncateToContextWindow(
  List<Message> messages,
  int contextLength,
) {
  if (messages.isEmpty || contextLength <= 0) return messages;

  final tail = _streamingPlaceholders(messages);
  final contentEnd = messages.length - tail.length;

  final head = <Message>[];
  var start = 0;
  while (start < contentEnd && messages[start].role == MessageRole.system) {
    head.add(messages[start]);
    start++;
  }
  if (start >= contentEnd) return [...head, ...tail];

  final headTokens = head.fold<int>(0, (sum, m) => sum + _estimateTokens(m));

  // Walk the wire backwards, keeping the newest rows until the budget is
  // spent. The newest content row is always kept (oversize or not), and
  // zero-cost rows — assistant(tool_calls) rows carry an empty content — never
  // stop the walk because they add nothing to the prompt.
  var first = contentEnd;
  var used = headTokens;
  while (first > start) {
    final cost = _estimateTokens(messages[first - 1]);
    if (first < contentEnd && used + cost > contextLength && cost > 0) break;
    used += cost;
    first--;
  }

  // A kept tool row must travel with the assistant row that owns it; a tool
  // row whose owner is gone is dropped instead of opening the wire.
  while (first < contentEnd && messages[first].role == MessageRole.tool) {
    final ownerIndex = first - 1;
    final owner = ownerIndex >= start ? messages[ownerIndex] : null;
    if (owner != null &&
        owner.role == MessageRole.assistant &&
        (owner.toolCalls?.isNotEmpty ?? false)) {
      first = ownerIndex;
      break;
    }
    first++;
  }

  final body = _fitToBudget(
    messages.sublist(first, contentEnd),
    contextLength - headTokens,
  );
  return [...head, ...body, ...tail];
}

/// Trailing empty assistant rows produced by the live streaming turn. They
/// cost no prompt tokens and must survive truncation for continuation prefill.
List<Message> _streamingPlaceholders(List<Message> messages) {
  final tail = <Message>[];
  var end = messages.length;
  while (end > 0) {
    final last = messages[end - 1];
    final isPlaceholder =
        last.role == MessageRole.assistant &&
        last.content.isEmpty &&
        (last.toolCalls?.isEmpty ?? true);
    if (!isPlaceholder) break;
    tail.insert(0, last);
    end--;
  }
  return tail;
}

/// Shrinks the largest content row(s) until [rows] fits [budget] tokens.
///
/// Overage is taken from the biggest row first so small, high-value rows (a
/// search result, the user's question) survive a huge `terminal.run` dump.
List<Message> _fitToBudget(List<Message> rows, int budget) {
  final result = rows.toList();
  if (budget <= 0) return result; // Head already over budget: don't blank data.
  var total = result.fold<int>(0, (sum, m) => sum + _estimateTokens(m));
  var guard = 0;
  while (total > budget && guard <= result.length) {
    guard++;
    var largest = -1;
    var largestChars = 0;
    for (var i = 0; i < result.length; i++) {
      final chars = result[i].content.length;
      if (chars > largestChars) {
        largestChars = chars;
        largest = i;
      }
    }
    if (largest < 0) break;
    final overageChars = (total - budget) * contextCharsPerToken;
    final targetChars = math.max(largestChars - overageChars, 0);
    final clamped = _clampedContent(result[largest].content, targetChars);
    if (clamped == result[largest].content) break;
    result[largest] = result[largest].copyWith(content: clamped);
    total = result.fold<int>(0, (sum, m) => sum + _estimateTokens(m));
  }
  return result;
}

String _clampedContent(String content, int targetChars) {
  if (content.length <= targetChars) return content;
  if (targetChars <= _truncationMarker.length) {
    return _truncationMarker.trimLeft();
  }
  final end = targetChars - _truncationMarker.length;
  // Keep surrogate pairs whole: a lone half is not representable on a JSON
  // wire.
  final head = truncateUtf16(content, end);
  return '$head$_truncationMarker';
}

int _estimateTokens(Message message) =>
    (message.content.length / contextCharsPerToken).ceil();
