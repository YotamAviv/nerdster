import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oneofus_common/channel_factory.dart';
import 'package:oneofus_common/crypto/crypto25519.dart';
import 'package:oneofus_common/direct_firestore_writer.dart';
import 'package:oneofus_common/home_statement.dart';
import 'package:oneofus_common/jsonish.dart';
import 'package:oneofus_common/oou_signer.dart';
import 'package:oneofus_common/statement.dart';
import 'package:oneofus_common/statement_source.dart';
import 'package:oneofus_common/trust_statement.dart';

const String _kUrl = 'https://export.example.com';

/// Fails from write number [failFrom] (1 is the first).
class _FailingWriter implements StatementWriter<Statement> {
  final StatementWriter<Statement> _real;
  final int failFrom;
  int writes = 0;
  _FailingWriter(this._real, this.failFrom);

  @override
  Future<Statement> push(Json json, StatementSigner signer,
      {ExpectedPrevious? previous, VoidCallback? optimisticConcurrencyFailed}) {
    if (++writes >= failFrom) throw StateError('no connection');
    return _real.push(json, signer, previous: previous);
  }
}

void main() {
  late FakeFirebaseFirestore firestore;
  late OouSigner signer;
  late Json me, bob, carl;
  late String token;
  int minute = 0;

  setUp(() async {
    TrustStatement.init();
    firestore = FakeFirebaseFirestore();
    final pair = await crypto.createKeyPair();
    signer = await OouSigner.make(pair);
    me = await (await pair.publicKey).json;
    token = getToken(me);
    bob = await (await (await crypto.createKeyPair()).publicKey).json;
    carl = await (await (await crypto.createKeyPair()).publicKey).json;
  });

  void start({bool writesHome = true, bool optimisticWrites = false, int? failFrom}) {
    channelFactory = ChannelFactory(FireChoice.fake,
        optimisticWrites: optimisticWrites, writesHome: writesHome, onWriteError: (_, __) async {});
    channelFactory.register('example.com', firestore: firestore);
    if (failFrom != null) {
      channelFactory.testWriterOverride = _FailingWriter(DirectFirestoreWriter(firestore), failFrom);
    }
  }

  Future<TrustStatement> vouch(Json subject) async {
    final channel = channelFactory.getChannel<TrustStatement>(_kUrl, 'statements');
    await channel.fetch({token: null});
    final json = TrustStatement.make(me, subject, TrustVerb.trust);
    json['time'] = DateTime.utc(2026, 1, 1, 0, minute++).toIso8601String();
    return channel.push(json, signer);
  }

  /// What's stored, oldest first.
  Future<List<Json>> stored() async => [
        for (final d in (await firestore
                .collection(token)
                .doc('statements')
                .collection('statements')
                .orderBy('time')
                .get())
            .docs)
          d.data()
      ];

  for (final optimistic in [false, true]) {
    test('The first statement is preceded by the home statement (optimistic: $optimistic)', () async {
      start(optimisticWrites: optimistic);
      final s = await vouch(bob);
      await channelFactory.clearAllChannelData(); // waits for writes
      final [home, trust] = await stored();
      expect(home['statement'], HomeStatement.kType);
      expect(home['home'], {'url': _kUrl});
      expect(home.containsKey('previous'), isFalse);
      expect(trust['previous'], getToken(home));
      expect(getToken(trust), s.token);
    });
  }

  test('It is written once', () async {
    start();
    await vouch(bob);
    await vouch(carl);
    await vouch(bob); // replaces the first vouch in the distinct view
    start(); // a new run
    await vouch(carl);
    final types = (await stored()).map((s) => s['statement']);
    expect(types.where((t) => t == HomeStatement.kType).length, 1);
    expect(types.first, HomeStatement.kType);
    expect(types.length, 5);
  });

  test('Cut off between the two: the next write carries on from the home statement', () async {
    start(failFrom: 2);
    await expectLater(vouch(bob), throwsStateError);
    expect((await stored()).length, 1);
    start();
    await vouch(bob);
    final [home, trust] = await stored();
    expect(trust['previous'], getToken(home));
  });

  test('If the home statement fails, nothing is written and the caller is told', () async {
    for (final optimistic in [false, true]) {
      start(failFrom: 1, optimisticWrites: optimistic);
      await expectLater(vouch(bob), throwsStateError);
      expect(await stored(), isEmpty);
    }
  });

  test('A stream from before home statements does not get one', () async {
    start(writesHome: false);
    await vouch(bob);
    start();
    await vouch(carl);
    expect((await stored()).map((s) => s['statement']), ['net.one-of-us', 'net.one-of-us']);
  });

  test("An app's typed channel doesn't show it", () async {
    start();
    await vouch(bob);
    final channel = channelFactory.getChannel<TrustStatement>(_kUrl, 'statements');
    expect((await channel.fetch({token: null}))[token]!.length, 1);
  });

  test('Emulator mode refuses to write to a server with no redirect', () async {
    channelFactory = ChannelFactory(FireChoice.emulator, optimisticWrites: false, onWriteError: (_, __) async {});
    final channel = channelFactory.getChannel<TrustStatement>(_kUrl, 'statements');
    channel.seed(token, []);
    final json = TrustStatement.make(me, bob, TrustVerb.trust);
    await expectLater(channel.push(json, signer),
        throwsA(isA<StateError>().having((e) => e.message, 'message', contains('registerRedirect'))));
  });
}
