import 'package:oneofus_common/jsonish.dart';
import 'package:oneofus_common/statement.dart';

/// An identity key's own word on which server has its statements: always the first statement in its
/// stream, and permanent. [ChannelFactory.writesHome] writes it.
class HomeStatement extends Statement {
  static const String kType = 'net.one-of-us.home';

  static void init() => Statement.registerFactory(kType, _factory, HomeStatement);

  String get url => jsonish['home']['url'] as String;

  HomeStatement._(Jsonish jsonish) : super(jsonish, jsonish['home']);

  static Json make(Json iJson, String url, {required String time}) => {
        'statement': kType,
        'time': time,
        'I': iJson,
        'home': {'url': url},
      };

  @override
  bool get isClear => false;

  @override
  String getDistinctSignature({Transformer? iTransformer, Transformer? sTransformer}) =>
      '$iToken:home';
}

final StatementFactory _factory = _HomeStatementFactory();

class _HomeStatementFactory implements StatementFactory {
  @override
  Statement make(Jsonish j) => HomeStatement._(j);
}
