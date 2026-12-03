import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:antigravity_mobile/data/api/dtos/embedding.dart';
import 'package:antigravity_mobile/data/api/dtos/grouping.dart';
import 'package:antigravity_mobile/data/api/dtos/system.dart';
import 'package:antigravity_mobile/data/api/mobile_api.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/files/file_store.dart';
import 'package:antigravity_mobile/data/repositories/people_repository.dart';
import 'package:antigravity_mobile/data/repositories/review_repository.dart';
import 'package:antigravity_mobile/domain/grouping/grouping_config.dart';
import 'package:antigravity_mobile/domain/grouping/grouping_runner.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/fixtures.dart';
import '../support/seed.dart';

class _RecordingAdapter implements HttpClientAdapter {
  RequestOptions? lastOptions;
  Uint8List? lastBody;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    lastOptions = options;
    final builder = BytesBuilder();
    if (requestStream != null) {
      await for (final chunk in requestStream) {
        builder.add(chunk);
      }
    }
    lastBody = builder.takeBytes();
    final jsonBody = utf8.encode(
      jsonEncode(
        const GroupingPlanResponse(mode: 'apply').toJson(),
      ),
    );
    return ResponseBody.fromBytes(
      jsonBody,
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('IEEE-754 float16 conversion', () {
    test('round-trips normals, subnormals, signed zero, infinities, and NaN', () {
      final input = Float32List.fromList([
        0.0,
        -0.0,
        1.0,
        -1.0,
        0.5,
        -0.125,
        65504.0, // max normal float16
        6.103515625e-5, // smallest normal float16 (2^-14)
        5.960464477539063e-8, // smallest subnormal float16 (2^-24)
        double.infinity,
        double.negativeInfinity,
        double.nan,
      ]);
      final encoded = float32ToFloat16Bytes(input);
      expect(encoded.length, input.length * 2);
      final decoded = float16BytesToFloat32(encoded);
      expect(decoded.length, input.length);

      expect(decoded[0], 0.0);
      expect(decoded[1].isNegative, isTrue);
      expect(decoded[2], 1.0);
      expect(decoded[3], -1.0);
      expect(decoded[4], 0.5);
      expect(decoded[5], -0.125);
      expect(decoded[6], 65504.0);
      expect(decoded[7], closeTo(6.103515625e-5, 1e-9));
      expect(decoded[8], closeTo(5.960464477539063e-8, 1e-11));
      expect(decoded[9], double.infinity);
      expect(decoded[10], double.negativeInfinity);
      expect(decoded[11].isNaN, isTrue);

      // Overflow clamps to infinity
      final overflow = float16BytesToFloat32(
        float32ToFloat16Bytes(Float32List.fromList([100000.0, -100000.0])),
      );
      expect(overflow[0], double.infinity);
      expect(overflow[1], double.negativeInfinity);
    });

    test('preserves unit-vector cosine precision within float16 tolerance', () {
      final a = unitVec(11);
      final b = unitVec(22);
      final aDec = float16BytesToFloat32(float32ToFloat16Bytes(a));
      final bDec = float16BytesToFloat32(float32ToFloat16Bytes(b));
      expect(dot(a, aDec), greaterThan(0.9999));
      expect(dot(aDec, bDec), closeTo(dot(a, b), 2e-3));
      expect(
        () => float16BytesToFloat32(Uint8List(3)),
        throwsFormatException,
      );
    });
  });

  group('AGGP v1 binary envelope and DTOs', () {
    test('encodeBinaryGzip writes valid AGGP header, metadata, and v1/v2 float16 payload', () {
      final v1a = unitVec(1);
      final v1b = unitVec(2);
      final v1Pending = unitVec(3);
      final v1Weak = unitVec(4);
      final v2Proto = unitVec(5);
      final v2Pending = unitVec(6);

      final req = GroupingPlanRequest(
        mode: 'apply',
        stages: const ['match', 'cluster'],
        strictness: 'auto',
        algorithm: 'graph_v2',
        models: [
          GroupingModel(
            pid: 7,
            proto: v1a,
            members: [v1a, v1b],
            count: 2,
            protoV2: v2Proto,
            membersV2: [v2Proto],
          ),
        ],
        pending: [
          GroupingFace(
            id: 42,
            embedding: v1Pending,
            embeddingV2: v2Pending,
            quality: 0.9,
            frameKey: '10:0',
          ),
        ],
        bodies: [
          GroupingBody(id: 99, weakFaceEmbedding: v1Weak),
        ],
      );

      final raw = Uint8List.fromList(gzip.decode(req.encodeBinaryGzip()));
      expect(utf8.decode(raw.sublist(0, 4)), 'AGGP');
      final view = ByteData.sublistView(raw);
      expect(view.getUint16(4, Endian.little), 1);
      final metaLen = view.getUint32(6, Endian.little);
      final meta = jsonDecode(
        utf8.decode(raw.sublist(10, 10 + metaLen)),
      ) as Map<String, dynamic>;

      expect(meta['algorithm'], 'graph_v2');
      expect(meta['vec_dim'], embeddingDim);
      expect(meta['vec_count'], 5); // proto + 2 members + 1 pending + 1 weak
      expect(meta['vec_v2_dim'], embeddingDim);
      expect(meta['vec_v2_count'], 3); // protoV2 + 1 memberV2 + 1 pendingV2

      final payload = raw.sublist(10 + metaLen);
      expect(payload.length, (5 + 3) * embeddingDim * 2);

      // Decode first v1 vector (proto) and first v2 vector (protoV2)
      final decodedProto = float16BytesToFloat32(
        payload.sublist(0, embeddingDim * 2),
      );
      final decodedProtoV2 = float16BytesToFloat32(
        payload.sublist(5 * embeddingDim * 2, 6 * embeddingDim * 2),
      );
      expect(dot(decodedProto, v1a), greaterThan(0.9999));
      expect(dot(decodedProtoV2, v2Proto), greaterThan(0.9999));
    });

    test('Engines parses grouping_graph_v2 and grouping_binary_f16 with false defaults', () {
      final legacy = Engines.fromJson(
        fixture('Capabilities.idle')['engines'] as Map<String, dynamic>,
      );
      expect(legacy.groupingGraphV2, isFalse);
      expect(legacy.groupingBinaryF16, isFalse);

      final json = Map<String, dynamic>.from(
        fixture('Capabilities.idle')['engines'] as Map<String, dynamic>,
      )
        ..['grouping_graph_v2'] = true
        ..['grouping_binary_f16'] = true;
      final modern = Engines.fromJson(json);
      expect(modern.groupingGraphV2, isTrue);
      expect(modern.groupingBinaryF16, isTrue);
    });

    test('effectiveMemberCap expands budget for binary float16', () {
      expect(groupingMemberBudgetBinary, 150000);
      expect(groupingMinMemberCapBinary, 12);
      expect(effectiveMemberCap(500, binaryF16: true), 100);
      expect(effectiveMemberCap(1500, binaryF16: true), 100);
      expect(effectiveMemberCap(3000, binaryF16: true), 50);
      expect(effectiveMemberCap(20000, binaryF16: true), 12);
      expect(effectiveMemberCap(500), 72);
    });

    test('HttpMobileApi sends binary content-type and gzip when useBinaryF16 is true', () async {
      final adapter = _RecordingAdapter();
      final dio = Dio(BaseOptions(baseUrl: 'https://localhost:8443'))
        ..httpClientAdapter = adapter;
      final api = HttpMobileApi(
        const ServerSession(
          serverId: 'srv',
          name: 'PC',
          host: 'localhost',
          port: 8443,
          fingerprint: 'aa',
          token: 'tok',
        ),
        dio: dio,
      );
      addTearDown(api.close);

      final req = GroupingPlanRequest(
        mode: 'apply',
        stages: const ['match'],
        strictness: 'auto',
        algorithm: 'graph_v2',
        models: [
          GroupingModel(pid: 1, proto: unitVec(1), members: [unitVec(1)], count: 1),
        ],
        pending: [
          GroupingFace(id: 1, embedding: unitVec(2), quality: 0.9),
        ],
      );
      await api.groupingPlan(req, useBinaryF16: true);
      expect(
        adapter.lastOptions?.contentType,
        'application/vnd.antigravity.grouping+bin',
      );
      expect(adapter.lastOptions?.headers['Content-Encoding'], 'gzip');
      final decoded = Uint8List.fromList(gzip.decode(adapter.lastBody!));
      expect(utf8.decode(decoded.sublist(0, 4)), 'AGGP');
    });
  });

  group('GroupingRunner capability negotiation', () {
    late AppDatabase db;
    late Directory tmp;
    late FakeMobileApi api;
    late GroupingRunner runner;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      tmp = Directory.systemTemp.createTempSync('ag_bin_runner_');
      api = FakeMobileApi();
      final people = PeopleRepository(
        db,
        FileStore(Directory('${tmp.path}/crops')),
      );
      runner = GroupingRunner(
        db: db,
        api: () => api,
        review: ReviewRepository(db, people),
        people: people,
      );
    });
    tearDown(() async {
      await db.close();
      tmp.deleteSync(recursive: true);
    });

    test('negotiates graph_v2 and binary float16 only when server advertises them', () async {
      final sara = await seedPerson(db, name: 'Sara');
      await seedFace(db, personId: sara, seed: 1);
      await seedFace(db, seed: 2);

      // Default legacy server (flags omitted)
      await runner.run();
      expect(api.groupingCalls, isNotEmpty);
      expect(api.groupingCalls.every((c) => c.algorithm == null), isTrue);
      expect(api.groupingBinaryFlags.every((b) => !b), isTrue);

      api.groupingCalls.clear();
      api.groupingBinaryFlags.clear();

      // Modern server advertising both flags
      final caps = copyOf(fixture('Capabilities.idle'));
      (caps['engines'] as Map)['grouping_graph_v2'] = true;
      (caps['engines'] as Map)['grouping_binary_f16'] = true;
      api.capabilities_ = Capabilities.fromJson(caps);

      await runner.run();
      expect(api.groupingCalls, isNotEmpty);
      expect(api.groupingCalls.every((c) => c.algorithm == 'graph_v2'), isTrue);
      expect(api.groupingBinaryFlags.every((b) => b), isTrue);
    });
  });
}
