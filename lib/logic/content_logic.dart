import 'package:nerdster/utils/most_strings.dart';
import 'package:nerdster/models/content_statement.dart';
import 'package:nerdster/models/dismiss_statement.dart';
import 'package:nerdster/models/equivalence_statement.dart';
import 'package:nerdster/utils/tag.dart';
import 'package:oneofus_common/jsonish.dart';
import 'package:oneofus_common/statement.dart';
import 'package:oneofus_common/merger.dart';
import 'package:oneofus_common/distincter.dart';
import 'package:nerdster/models/model.dart';
import 'package:nerdster/logic/delegates.dart';
import 'package:nerdster/logic/labeler.dart';
import 'package:oneofus_common/keys.dart';
import 'package:nerdster/equivalence/equivalence.dart';

List<Iterable<ContentStatement>> _collectSources(
    IdentityKey identity, DelegateResolver delegateResolver, ContentResult contentResult) {
  final List<Iterable<ContentStatement>> sources = [];
  for (final DelegateKey key in delegateResolver.getDelegatesForIdentity(identity)) {
    final content = contentResult.delegateContent[key];
    if (content != null) sources.add(content);
  }
  return sources;
}

/// The Pure Function Core of the Content Aggregation Algorithm.
/// - no awaits, all the content is already fetched and passed in.
ContentAggregation reduceContentAggregation(
  FollowNetwork followNetwork,
  TrustGraph trustGraph,
  DelegateResolver delegateResolver,
  ContentResult contentResult, {
  EquivalenceResult? equivalenceResult,
  bool enableCensorship = true,
  List<DelegateKey>? meDelegateKeys,
  Map<DelegateKey, List<DismissStatement>> myDisContent = const {},
  required Labeler labeler,
}) {
  final Set<String> censored = {};

  // 1. Decentralized Censorship (Proximity Wins)
  // Computed even when censorship is disabled so the UI can mark would-be-censored content.
  // Process identities in trust order (discovery order in FollowNetwork)
  for (final IdentityKey identity in followNetwork.identities) {
    final List<Iterable<ContentStatement>> sources = _collectSources(
      identity,
      delegateResolver,
      contentResult,
    );

    final Iterable<ContentStatement> statements = Merger.merge(sources);

    for (final ContentStatement s
        in statements.where((s) => s.verb == ContentVerb.rate && s.censor == true)) {
      // If the censor statement itself is already censored (by someone more trusted obviously because
      // this already happened; we're working from most to least trusted), then it is censored,
      // and we ignore the censorship its trying to apply.
      if (censored.contains(s.token)) continue;

      censored.add(s.subjectToken);
    }
  }

  // 2. Collect and Filter Statements (Merge All Sources)
  final List<Iterable<ContentStatement>> identityStreams = [];
  for (final IdentityKey identity in followNetwork.identities) {
    final List<Iterable<ContentStatement>> sources = _collectSources(
      identity,
      delegateResolver,
      contentResult,
    );

    identityStreams.add(distinct(
      Merger.merge(sources),
      iTransformer: (_) => identity.value,
    ).cast<ContentStatement>());
  }

  final List<ContentStatement> filteredStatements = distinct(
    Merger.merge(identityStreams),
  ).where((s) {
    // Filter out follow statements (they are for network building)
    if (s.verb == ContentVerb.follow) return false;
    if (s.verb == ContentVerb.clear) return false;

    // Filter censored
    if (enableCensorship) {
      if (censored.contains(s.token)) return false;
      if (censored.contains(s.subjectToken)) return false;
      if (s.other != null && censored.contains(getToken(s.other))) return false;
    }
    return true;
  }).toList();

  // 3. Equivalence Grouping (network-order priority: POV identity wins for conflicting pairs)
  final Map<ContentKey, ContentKey> subjectEquivalence = {};
  final Equivalence eqLogic = Equivalence();
  final Set<String> subjectEquateClaimed = {};
  for (final IdentityKey identity in followNetwork.identities) {
    final List<Iterable<ContentStatement>> sources =
        _collectSources(identity, delegateResolver, contentResult);
    for (final ContentStatement s in distinct(
      Merger.merge(sources),
      iTransformer: (_) => identity.value,
    ).cast<ContentStatement>()) {
      if (s.verb != ContentVerb.equate && s.verb != ContentVerb.dontEquate) continue;
      if (enableCensorship) {
        if (censored.contains(s.token)) continue;
        if (censored.contains(s.subjectToken)) continue;
        if (s.other != null && censored.contains(getToken(s.other))) continue;
      }
      final String s1 = s.subjectToken;
      final String s2 = getToken(s.other);
      assert(s1 != s2);
      final String pairKey = ([s1, s2]..sort()).join(':');
      if (!subjectEquateClaimed.add(pairKey)) continue;
      eqLogic.equate(s2, s1, not: s.verb == ContentVerb.dontEquate);
    }
  }
  for (final EquivalenceGroup group in eqLogic.groups) {
    final ContentKey canonical = ContentKey(group.canonical);
    for (final String token in group.all) {
      subjectEquivalence[ContentKey(token)] = canonical;
    }
  }

  final Map<ContentKey, Json> subjectDefinitions = {};
  for (final statement in filteredStatements) {
    // Every statement is its own definition (if someone replies to it)
    subjectDefinitions[ContentKey(statement.token)] = statement.json;

    if (statement.subject is Map) {
      subjectDefinitions[ContentKey(statement.subjectToken)] = statement.subject as Json;
    }
    if (statement.other != null && statement.other is Map) {
      subjectDefinitions[ContentKey(getToken(statement.other))] = statement.other as Json;
    }
  }

  // 4. Relational Discovery (Related) — network-order priority
  final Map<ContentKey, Set<ContentKey>> related = {};
  final Set<String> subjectRelateClaimed = {};
  for (final IdentityKey identity in followNetwork.identities) {
    final List<Iterable<ContentStatement>> sources =
        _collectSources(identity, delegateResolver, contentResult);
    for (final ContentStatement s in distinct(
      Merger.merge(sources),
      iTransformer: (_) => identity.value,
    ).cast<ContentStatement>()) {
      if (s.verb != ContentVerb.relate && s.verb != ContentVerb.dontRelate) continue;
      if (enableCensorship) {
        if (censored.contains(s.token)) continue;
        if (censored.contains(s.subjectToken)) continue;
        if (s.other != null && censored.contains(getToken(s.other))) continue;
      }
      final ContentKey s1 =
          subjectEquivalence[ContentKey(s.subjectToken)] ?? ContentKey(s.subjectToken);
      final ContentKey s2 =
          subjectEquivalence[ContentKey(getToken(s.other))] ?? ContentKey(getToken(s.other));
      if (s1 == s2) continue;
      final String pairKey = ([s1.value, s2.value]..sort()).join(':');
      if (!subjectRelateClaimed.add(pairKey)) continue;
      if (s.verb == ContentVerb.relate) {
        related.putIfAbsent(s1, () => {}).add(s2);
        related.putIfAbsent(s2, () => {}).add(s1);
      }
      // dontRelate: pair is claimed but not added — relation is blocked for less-trusted identities
    }
  }

  // 5. Aggregation
  // Calculate transitive involvement for nested ratings
  final Map<String, Set<String>> transitiveInvolvement = {};

  // Parents MUST be processed before children for transitive closure to work in one pass.
  // In Nerdster, a child statement (reply) always has a later timestamp than its parent.
  // Server returns descending; reversed gives ascending (oldest first = parents first).
  Statement.validateOrderTypes(filteredStatements);
  for (final s in filteredStatements.reversed) {
    final Set<String> inv = {};
    for (final t in s.involvedTokens) {
      inv.add(t);
      if (transitiveInvolvement.containsKey(t)) {
        inv.addAll(transitiveInvolvement[t]!);
      }
    }
    transitiveInvolvement[s.token] = inv;
  }

  final Map<ContentKey, SubjectGroup> canonicalSubject2group = {};
  final Map<ContentKey, SubjectGroup> literalSubject2group = {};
  final Map<ContentKey, List<ContentStatement>> canonicalSubject2statements = {};
  final Map<ContentKey, List<ContentStatement>> literalSubject2statements = {};

  for (final ContentStatement s in filteredStatements) {
    final Set<String> allInvolved = transitiveInvolvement[s.token] ?? s.involvedTokens.toSet();

    final Set<ContentKey> canonicals = {};
    for (final String t in allInvolved) {
      final ContentKey literal = ContentKey(t);
      final ContentKey canonical = subjectEquivalence[literal] ?? literal;
      canonicals.add(canonical);

      literalSubject2statements.putIfAbsent(literal, () => []).add(s);
    }

    for (final canonical in canonicals) {
      canonicalSubject2statements.putIfAbsent(canonical, () => []).add(s);
    }
  }

  // Pass 1: Identify all tokens that should be top-level subjects or recognized variants.
  final Set<ContentKey> topLevelSubjects = {};
  final Set<ContentKey> recognizedLiteralSubjects = {};

  for (final ContentStatement s in filteredStatements) {
    recognizedLiteralSubjects.add(ContentKey(s.token));
    for (final String token in s.involvedTokens) {
      recognizedLiteralSubjects.add(ContentKey(token));
    }

    if ((s.verb == ContentVerb.clear && s.subject is Map) ||
        s.verb == ContentVerb.relate ||
        s.verb == ContentVerb.dontRelate ||
        s.verb == ContentVerb.equate) {
      for (final token in s.involvedTokens) {
        topLevelSubjects.add(subjectEquivalence[ContentKey(token)] ?? ContentKey(token));
      }
    } else if (s.verb == ContentVerb.rate) {
      // Only make it a top-level subject if we have a definition for it,
      // AND that definition is not itself a statement (rating-of-a-rating).
      final subjectKey = ContentKey(s.subjectToken);
      final subjectDef = subjectDefinitions[subjectKey];
      if (s.subject is Map || subjectDef != null) {
        final isStatement = (s.subject is Map && (s.subject as Map).containsKey('statement')) ||
            (subjectDef != null && subjectDef.containsKey('statement'));

        if (!isStatement) {
          topLevelSubjects.add(subjectEquivalence[subjectKey] ?? subjectKey);
        }
      }
    }
  }

  // Pass 2: Aggregate all statements into those subjects.
  for (final ContentStatement s in filteredStatements) {
    final ContentKey literalSubject = ContentKey(s.subjectToken);
    final ContentKey canonicalSubject = subjectEquivalence[literalSubject] ?? literalSubject;

    final List<ContentKey> primaryLiteralTokens =
        s.involvedTokens.map((t) => ContentKey(t)).toList();
    final ContentKey l1 = primaryLiteralTokens[0];
    final ContentKey? l2 = primaryLiteralTokens.length > 1 ? primaryLiteralTokens[1] : null;

    final List<ContentKey> primaryCanonicalTokens =
        primaryLiteralTokens.map((t) => subjectEquivalence[t] ?? t).toList();
    final ContentKey c1 = primaryCanonicalTokens[0];
    final ContentKey? c2 = primaryCanonicalTokens.length > 1 ? primaryCanonicalTokens[1] : null;

    final Set<String> allInvolved = transitiveInvolvement[s.token] ?? s.involvedTokens.toSet();

    final IdentityKey signerIdentity =
        delegateResolver.getIdentityForDelegate(DelegateKey(s.iToken))!;

    void update(Map<ContentKey, SubjectGroup> map, ContentKey key, bool isCanonical) {
      if (isCanonical && !topLevelSubjects.contains(key)) return;
      if (!isCanonical && !recognizedLiteralSubjects.contains(key)) return;

      bool isQualifiedActivity = false;
      if (s.verb == ContentVerb.relate || s.verb == ContentVerb.equate) {
        isQualifiedActivity = true;
      } else if (s.verb == ContentVerb.rate) {
        if (s.censor == true) {
          isQualifiedActivity = false;
        } else if (s.like != null || (s.comment != null && s.comment!.isNotEmpty)) {
          isQualifiedActivity = true;
        }
      }

      final DateTime epoch = DateTime.fromMillisecondsSinceEpoch(0);
      final SubjectGroup group = map[key] ??
          SubjectGroup(
            canonical: isCanonical ? key : canonicalSubject,
            lastActivity: isQualifiedActivity ? s.time : epoch,
          );

      // Update stats: ONLY if this subject is a primary target of the rating
      int likes = group.likes;
      int dislikes = group.dislikes;
      final bool isPrimary = isCanonical ? (key == c1 || key == c2) : (key == l1 || key == l2);

      if (isPrimary && s.verb == ContentVerb.rate) {
        if (s.like == true) likes++;
        if (s.like == false) dislikes++;
      }

      // Update related: ONLY if this is a primary target
      final Set<ContentKey> relatedSet = Set.from(group.related);
      if (isPrimary && s.verb == ContentVerb.relate) {
        if (isCanonical) {
          if (key == c1 && c2 != null) {
            relatedSet.add(c2);
          } else if (key == c2) {
            relatedSet.add(c1);
          }
        } else {
          // For literal, we still add the CANONICAL related token
          if (key == literalSubject && s.other != null) {
            relatedSet.add(
                subjectEquivalence[ContentKey(getToken(s.other))] ?? ContentKey(getToken(s.other)));
          } else if (s.other != null && key == ContentKey(getToken(s.other))) {
            relatedSet.add(canonicalSubject);
          }
        }
      }

      List<ContentStatement> newPovStatements = group.povStatements;
      if (signerIdentity == followNetwork.povIdentity) {
        newPovStatements = [...newPovStatements, s];
      }

      final DateTime lastActivity =
          (isQualifiedActivity && s.time.isAfter(group.lastActivity)) ? s.time : group.lastActivity;

      map[key] = SubjectGroup(
        canonical: isCanonical ? key : canonicalSubject,
        statements: [...group.statements, s],
        tags: group.tags, // Will be updated in Pass 3
        likes: likes,
        dislikes: dislikes,
        lastActivity: lastActivity,
        related: relatedSet,
        povStatements: newPovStatements,
        isCensored: group.isCensored ||
            censored.contains(key.value) ||
            (isPrimary && censored.contains(s.subjectToken)),
      );
    }

    // Update Canonical map
    final Set<ContentKey> canonicalTargets =
        allInvolved.map((t) => subjectEquivalence[ContentKey(t)] ?? ContentKey(t)).toSet();
    canonicalTargets.add(subjectEquivalence[ContentKey(s.token)] ?? ContentKey(s.token));

    for (final canonical in canonicalTargets) {
      update(canonicalSubject2group, canonical, true);
    }

    // Update Literal map
    final Set<String> allLiteralTargets = Set.from(allInvolved)..add(s.token);
    for (final String t in allLiteralTargets) {
      update(literalSubject2group, ContentKey(t), false);
    }
  }

  // Pass 2b: Aggregate My Statements (For [RateDialog, RelateDialog, NodeDetails] and "My Disses")
  final List<Iterable<ContentStatement>> mySources = meDelegateKeys
          ?.map((k) => contentResult.delegateContent[k])
          .whereType<Iterable<ContentStatement>>()
          .toList() ??
      [];

  final List<ContentStatement> mergedMyStatements = distinct(
    Merger.merge(mySources),
    iTransformer: (_) => 'me',
  ).cast<ContentStatement>().toList();

  final Map<ContentKey, List<ContentStatement>> myLiteralStatements = {};

  // Track which statement tokens have been added to each key's list so we
  // can skip duplicates. An equate(X, Y) statement would otherwise appear in
  // myLiteralStatements[X] twice: once for its literal involvedToken X and
  // again when Y's canonical resolves to X.
  // mergedMyStatements is already in descending time order (from Merger.merge),
  // so appending in iteration order preserves that order — no sort needed.
  final Map<ContentKey, Set<String>> seenTokens = {};

  for (final ContentStatement s in mergedMyStatements) {
    for (final String token in s.involvedTokens) {
      final ContentKey literalKey = ContentKey(token);
      if (seenTokens.putIfAbsent(literalKey, () => {}).add(s.token)) {
        myLiteralStatements.putIfAbsent(literalKey, () => []).add(s);
      }

      // Also index under the canonical key so that a canonical feed card
      // can still find statements originally filed under any equivalent literal.
      final ContentKey canonicalKey = subjectEquivalence[literalKey] ?? literalKey;
      if (canonicalKey != literalKey) {
        if (seenTokens.putIfAbsent(canonicalKey, () => {}).add(s.token)) {
          myLiteralStatements.putIfAbsent(canonicalKey, () => []).add(s);
        }
      }
    }
  }

  // Build myDismissStatements: merge DismissStatements from all my delegate keys,
  // deduplicate (one per delegate per subject), then index by canonical subject key.
  final Map<ContentKey, List<DismissStatement>> myDismissStatements = {};
  if (myDisContent.isNotEmpty) {
    final List<Iterable<DismissStatement>> disSources = myDisContent.values.toList();
    final List<DismissStatement> mergedDis = distinct(
      Merger.merge(disSources),
      iTransformer: (_) => 'me',
    ).cast<DismissStatement>().toList();

    for (final DismissStatement d in mergedDis) {
      final ContentKey literalKey = ContentKey(d.subjectToken);
      final ContentKey canonicalKey = subjectEquivalence[literalKey] ?? literalKey;
      myDismissStatements.putIfAbsent(canonicalKey, () => []).add(d);
    }
  }

  // Tag Equivalence/Relate: two levels of deduplication.
  // Level 1 (per identity): distinct() with identity-scoped signature — newest statement per
  //   (identity, sorted pair) wins, handling multi-delegate and statement superseding.
  // Level 2 (cross-identity, network order): iterate identities POV-first; the first identity
  //   to claim a sorted pair wins. A relate from POV beats an equate from anyone further out.
  final Equivalence tagEquate = Equivalence();
  final Equivalence tagRelate = Equivalence();
  final Map<String, List<EquivalenceStatement>> tagEquivalenceStatements = {};
  final Set<String> claimedPairs = {};

  if (equivalenceResult != null) {
    for (final IdentityKey identity in followNetwork.identities) {
      final List<List<EquivalenceStatement>> sources = [];
      for (final DelegateKey key in delegateResolver.getDelegatesForIdentity(identity)) {
        final content = equivalenceResult.delegateContent[key];
        if (content != null) sources.add(content);
      }
      for (final EquivalenceStatement s in distinct(
        Merger.merge(sources),
        iTransformer: (_) => identity.value,
      )) {
        if (s.isClear) continue;
        // Always collect for provenance display, regardless of priority.
        tagEquivalenceStatements.putIfAbsent(s.equivalent, () => []).add(s);
        tagEquivalenceStatements.putIfAbsent(s.canonical, () => []).add(s);
        // Network-order priority: first identity (closest to POV) to claim a pair wins.
        final String pairKey = ([s.equivalent, s.canonical]..sort()).join(':');
        if (!claimedPairs.add(pairKey)) continue;
        if (s.isRelate) {
          tagRelate.equate(s.equivalent, s.canonical, not: s.isNotRelate);
        } else {
          tagEquate.equate(s.equivalent, s.canonical, not: s.not);
        }
      }
    }
  }
  final Map<String, String> tagEquivalence = {};
  for (final EquivalenceGroup group in tagEquate.groups) {
    for (final String tag in group.all) {
      tagEquivalence[tag] = group.canonical;
    }
  }

  // Pass 3: Recursive Tag Collection and Most Frequent Tags
  final MostStrings mostStrings = MostStrings({});

  Set<String> collectTagsRecursive(ContentKey token, Set<ContentKey> visited,
      Map<ContentKey, List<ContentStatement>> statementsMap) {
    if (visited.contains(token)) return {};
    visited.add(token);

    final Set<String> tags = {};

    final subject = subjectDefinitions[token];
    if (subject != null && subject['comment'] != null) {
      tags.addAll(extractTags(subject['comment']));
    }

    // Tags from statements about this token
    final List<ContentStatement> stmts = statementsMap[token] ?? [];
    for (final s in stmts) {
      if (s.comment != null) {
        tags.addAll(extractTags(s.comment!));
      }
      tags.addAll(collectTagsRecursive(ContentKey(s.token), visited, statementsMap));
    }
    return tags;
  }

  void updateTags(Map<ContentKey, SubjectGroup> targetMap,
      Map<ContentKey, List<ContentStatement>> statementsMap,
      {bool updateMostStrings = false}) {
    for (final ContentKey key in targetMap.keys.toList()) {
      final SubjectGroup group = targetMap[key]!;
      final Set<String> recursiveTags = collectTagsRecursive(key, {}, statementsMap);
      targetMap[key] = group.copyWith(tags: recursiveTags);
      if (updateMostStrings) {
        // Count by canonical tag so equivalent tags are grouped together.
        final Set<String> normalized = recursiveTags.map((t) => tagEquivalence[t] ?? t).toSet();
        mostStrings.process(normalized);
      }
    }
  }

  updateTags(canonicalSubject2group, canonicalSubject2statements, updateMostStrings: true);

  // Pass 4: Final flavored aggregation Map.
  final Map<ContentKey, SubjectAggregation> subjects = {};

  void createAggregation(ContentKey token, Json subjectJson) {
    final ContentKey canonical = subjectEquivalence[token] ?? token;

    SubjectGroup? group = canonicalSubject2group[canonical];
    SubjectGroup? narrowGroup = literalSubject2group[token];

    if (group != null) {
      narrowGroup ??= SubjectGroup(
        canonical: canonical,
        lastActivity: group.lastActivity,
      );

      subjects[token] = SubjectAggregation(
        subject: subjectJson,
        group: group,
        narrowGroup: narrowGroup,
      );
    }
  }

  for (final MapEntry<ContentKey, Json> entry in subjectDefinitions.entries) {
    createAggregation(entry.key, entry.value);
  }

  final List<String> mostTags = mostStrings.most().toList();

  return ContentAggregation(
    statements: filteredStatements,
    censored: censored,
    equivalence: subjectEquivalence,
    related: related,
    mostTags: mostTags,
    tagEquivalence: tagEquivalence,
    tagRelate: tagRelate,
    tagEquivalenceStatements: tagEquivalenceStatements,
    subjects: subjects,
    myDismissStatements: myDismissStatements,
    myLiteralStatements: myLiteralStatements,
  );
}
