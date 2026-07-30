import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/relay/relay.dart';
import '../../shared/theme/theme_provider.dart';

@immutable
class MessageReceiptSummary {
  final int count;
  final int? total;
  final List<String> participantPubkeys;

  const MessageReceiptSummary({
    required this.count,
    required this.total,
    required this.participantPubkeys,
  });
}

@immutable
class MessageReceiptFold {
  final Map<String, MessageReceiptSummary> processed;
  final Map<String, MessageReceiptSummary> rendered;

  const MessageReceiptFold({required this.processed, required this.rendered});
}

String? _singleExactTag(NostrEvent event, String name) {
  String? value;
  for (final tag in event.tags) {
    if (tag.isEmpty || tag.first != name) continue;
    if (tag.length != 2 || value != null) return null;
    value = tag[1];
  }
  return value;
}

bool _isLowerHex64(String value) => RegExp(r'^[0-9a-f]{64}$').hasMatch(value);

@visibleForTesting
bool shouldEmitRenderedReceipt({
  required bool enabled,
  required String channelId,
  required String currentPubkey,
  required NostrEvent message,
}) =>
    enabled &&
    currentPubkey.toLowerCase() != message.pubkey.toLowerCase() &&
    message.channelId == channelId &&
    EventKind.channelMessageEventKinds.contains(message.kind) &&
    _isLowerHex64(message.id);

MessageReceiptFold foldMessageReceipts(
  List<NostrEvent> events, {
  required String channelId,
  required String currentPubkey,
  required Set<String> activeMemberPubkeys,
}) {
  final normalizedCurrent = currentPubkey.toLowerCase();
  final members = activeMemberPubkeys
      .map((value) => value.toLowerCase())
      .toSet();
  final messageIds = {
    for (final event in events)
      if (EventKind.channelMessageEventKinds.contains(event.kind) &&
          event.channelId == channelId)
        event.id,
  };
  final latest = <String, NostrEvent>{};

  for (final event in events) {
    if (event.kind != EventKind.messageReceiptProcessed &&
        event.kind != EventKind.messageReceiptRendered) {
      continue;
    }
    final target = _singleExactTag(event, 'e');
    final participant = _singleExactTag(event, 'p')?.toLowerCase();
    final receiptChannel = _singleExactTag(event, 'h');
    if (target == null ||
        participant == null ||
        receiptChannel != channelId ||
        !_isLowerHex64(target) ||
        !_isLowerHex64(participant) ||
        event.pubkey.toLowerCase() != participant ||
        !members.contains(participant) ||
        !messageIds.contains(target)) {
      continue;
    }
    final key = '${event.kind}:$target:$participant';
    final previous = latest[key];
    if (previous == null ||
        event.createdAt > previous.createdAt ||
        (event.createdAt == previous.createdAt &&
            event.id.compareTo(previous.id) > 0)) {
      latest[key] = event;
    }
  }

  Map<String, MessageReceiptSummary> summariesFor(int kind) {
    final byTarget = <String, Set<String>>{};
    for (final event in latest.values.where((event) => event.kind == kind)) {
      final target = _singleExactTag(event, 'e')!;
      final participant = _singleExactTag(event, 'p')!.toLowerCase();
      byTarget.putIfAbsent(target, () => <String>{}).add(participant);
    }
    return {
      for (final entry in byTarget.entries)
        entry.key: MessageReceiptSummary(
          count: entry.value.length,
          total: members.contains(normalizedCurrent)
              ? members.where((member) => member != normalizedCurrent).length
              : null,
          participantPubkeys: entry.value.toList()..sort(),
        ),
    };
  }

  return MessageReceiptFold(
    processed: summariesFor(EventKind.messageReceiptProcessed),
    rendered: summariesFor(EventKind.messageReceiptRendered),
  );
}

String _preferenceKey(RelayConfig config, String? pubkey) =>
    'message_receipts.rendered.enabled.v1:${config.baseUrl}:${pubkey ?? "unknown"}';

class RenderedReceiptPreferenceNotifier extends Notifier<bool> {
  late String _key;

  @override
  bool build() {
    final config = ref.watch(relayConfigProvider);
    final pubkey = ref.watch(myPubkeyProvider)?.toLowerCase();
    _key = _preferenceKey(config, pubkey);
    return ref.read(savedPrefsProvider).getBool(_key) ?? true;
  }

  Future<void> setEnabled(bool enabled) async {
    if (await ref.read(savedPrefsProvider).setBool(_key, enabled)) {
      state = enabled;
    }
  }
}

final renderedReceiptPreferenceProvider =
    NotifierProvider<RenderedReceiptPreferenceNotifier, bool>(
      RenderedReceiptPreferenceNotifier.new,
    );

class RenderedReceiptEmitter extends Notifier<Set<String>> {
  @override
  Set<String> build() {
    ref.watch(relayConfigProvider);
    return <String>{};
  }

  Future<void> messageDisplayed({
    required String channelId,
    required NostrEvent message,
  }) async {
    if (!ref.read(renderedReceiptPreferenceProvider)) return;
    final config = ref.read(relayConfigProvider);
    final current = ref.read(myPubkeyProvider)?.toLowerCase();
    if (current == null ||
        !shouldEmitRenderedReceipt(
          enabled: true,
          channelId: channelId,
          currentPubkey: current,
          message: message,
        )) {
      return;
    }
    final key = '$channelId:${message.id}';
    if (state.contains(key)) return;
    state = {...state, key};
    try {
      await SignedEventRelay(
        session: ref.read(relaySessionProvider.notifier),
        nsec: config.nsec,
      ).submit(
        kind: EventKind.messageReceiptRendered,
        content: '',
        tags: [
          ['e', message.id],
          ['p', current],
          ['h', channelId],
        ],
      );
    } catch (error) {
      state = {...state}..remove(key);
      debugPrint('rendered receipt emission failed: $error');
    }
  }
}

final renderedReceiptEmitterProvider =
    NotifierProvider<RenderedReceiptEmitter, Set<String>>(
      RenderedReceiptEmitter.new,
    );
