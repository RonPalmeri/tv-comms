import 'package:buzz/features/channels/message_receipts.dart';
import 'package:buzz/features/channels/timeline_message.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter_test/flutter_test.dart';

const sender =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const member =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const outsider =
    'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc';
const target =
    'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd';
const receipt1 =
    '1111111111111111111111111111111111111111111111111111111111111111';
const receipt2 =
    '2222222222222222222222222222222222222222222222222222222222222222';
const receipt3 =
    '3333333333333333333333333333333333333333333333333333333333333333';
const receipt4 =
    '4444444444444444444444444444444444444444444444444444444444444444';
const receipt5 =
    '5555555555555555555555555555555555555555555555555555555555555555';
const wrongTarget =
    'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';
const channel = '00000000-0000-0000-0000-000000000001';

NostrEvent event({
  required String id,
  required String pubkey,
  required int kind,
  required int createdAt,
  List<List<String>> tags = const [],
}) => NostrEvent(
  id: id,
  pubkey: pubkey,
  createdAt: createdAt,
  kind: kind,
  tags: tags,
  content: '',
  sig: 'sig',
);

void main() {
  test('receipt kind registry values stay exact and subscribed', () {
    expect(EventKind.messageReceiptProcessed, 9045);
    expect(EventKind.messageReceiptRendered, 9046);
    expect(EventKind.channelEventKinds, containsAll([9045, 9046]));
    expect(EventKind.channelAuxEventKinds, containsAll([9045, 9046]));
  });

  test(
    'folds latest unique participant and rejects outsiders and wrong target',
    () {
      final message = event(
        id: target,
        pubkey: sender,
        kind: EventKind.streamMessageV2,
        createdAt: 1,
        tags: const [
          ['h', channel],
        ],
      );
      NostrEvent receipt(
        String id,
        String pubkey,
        int createdAt,
        String targetId,
      ) => event(
        id: id,
        pubkey: pubkey,
        kind: EventKind.messageReceiptRendered,
        createdAt: createdAt,
        tags: [
          ['e', targetId],
          ['p', pubkey],
          ['h', channel],
        ],
      );
      final fold = foldMessageReceipts(
        [
          message,
          receipt(receipt1, member, 2, target),
          receipt(receipt2, member, 3, target),
          receipt(receipt3, outsider, 4, target),
          receipt(receipt4, member, 5, wrongTarget),
        ],
        channelId: channel,
        currentPubkey: sender,
        activeMemberPubkeys: {sender, member},
      );
      expect(fold.rendered[target]?.count, 1);
      expect(fold.rendered[target]?.total, 1);
      expect(fold.rendered[target]?.participantPubkeys, [member]);
    },
  );

  test('rejects signer mismatch duplicate tags and cross-channel receipt', () {
    final message = event(
      id: target,
      pubkey: sender,
      kind: EventKind.streamMessageV2,
      createdAt: 1,
      tags: const [
        ['h', channel],
      ],
    );
    final malformed = event(
      id: receipt5,
      pubkey: member,
      kind: EventKind.messageReceiptProcessed,
      createdAt: 2,
      tags: [
        ['e', target],
        ['e', target],
        ['p', sender],
        ['h', '00000000-0000-0000-0000-000000000002'],
      ],
    );
    final fold = foldMessageReceipts(
      [message, malformed],
      channelId: channel,
      currentPubkey: sender,
      activeMemberPubkeys: {sender, member},
    );
    expect(fold.processed, isEmpty);
  });

  test('rendered emission requires displayed non-self message and opt-in', () {
    final message = event(
      id: target,
      pubkey: sender,
      kind: EventKind.streamMessageV2,
      createdAt: 1,
      tags: const [
        ['h', channel],
      ],
    );
    expect(
      shouldEmitRenderedReceipt(
        enabled: true,
        channelId: channel,
        currentPubkey: member,
        message: message,
      ),
      isTrue,
    );
    expect(
      shouldEmitRenderedReceipt(
        enabled: false,
        channelId: channel,
        currentPubkey: member,
        message: message,
      ),
      isFalse,
    );
    expect(
      shouldEmitRenderedReceipt(
        enabled: true,
        channelId: channel,
        currentPubkey: sender,
        message: message,
      ),
      isFalse,
    );
  });

  test('receipt status is attached only for the original sender', () {
    final message = event(
      id: target,
      pubkey: sender,
      kind: EventKind.streamMessageV2,
      createdAt: 1,
      tags: const [
        ['h', channel],
      ],
    );
    final rendered = event(
      id: receipt1,
      pubkey: member,
      kind: EventKind.messageReceiptRendered,
      createdAt: 2,
      tags: const [
        ['e', target],
        ['p', member],
        ['h', channel],
      ],
    );

    final senderTimeline = formatTimeline(
      [message, rendered],
      currentPubkey: sender,
      channelId: channel,
      activeMemberPubkeys: {sender, member},
    );
    final memberTimeline = formatTimeline(
      [message, rendered],
      currentPubkey: member,
      channelId: channel,
      activeMemberPubkeys: {sender, member},
    );

    expect(senderTimeline.single.renderedReceipts?.count, 1);
    expect(memberTimeline.single.renderedReceipts, isNull);
  });
}
