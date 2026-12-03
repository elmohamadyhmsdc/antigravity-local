import 'dart:convert';
import 'dart:typed_data';

/// Face identity vectors are 512 x float32 (InsightFace buffalo_l), unit length.
const embeddingDim = 512;
const embeddingBytes = embeddingDim * 4;

/// Versioned whole-person descriptors are 512 signed bytes, opaque on the phone.
Uint8List? decodeOsnetV1(Object? value) {
  if (value is! String || value.length != 684) return null;
  try {
    final bytes = base64Decode(value);
    return bytes.length == 512 ? bytes : null;
  } on FormatException {
    return null;
  }
}

/// openapi.yaml `Embedding`: 512 x float32 little-endian, base64 (always 2732 chars).
Float32List decodeEmbedding(String base64Text) {
  final bytes = base64Decode(base64Text);
  if (bytes.length != embeddingBytes) {
    throw FormatException(
      'An embedding must be $embeddingBytes bytes, got ${bytes.length}',
    );
  }
  final view = ByteData.sublistView(bytes);
  final out = Float32List(embeddingDim);
  for (var i = 0; i < embeddingDim; i++) {
    out[i] = view.getFloat32(i * 4, Endian.little);
  }
  return out;
}

/// Drawn (anime/cartoon) faces are identified by CCIP: 768 x float32, unit length.
const characterEmbeddingModelId = 'ccip-caformer24@1';
const characterEmbeddingDim = 768;

/// Any identity vector of a known length, base64 little-endian float32.
Float32List decodeVector(String base64Text, int dim) {
  final bytes = base64Decode(base64Text);
  if (bytes.length != dim * 4) {
    throw FormatException(
      'A vector must be ${dim * 4} bytes, got ${bytes.length}',
    );
  }
  return vectorFromBlob(Uint8List.fromList(bytes));
}

/// A stored identity vector of any length (people: 512, characters: 768).
Float32List vectorFromBlob(Uint8List blob) {
  if (blob.isEmpty || blob.length % 4 != 0) {
    throw FormatException('Stored vector has ${blob.length} bytes');
  }
  final view = ByteData.sublistView(blob);
  final out = Float32List(blob.length ~/ 4);
  for (var i = 0; i < out.length; i++) {
    out[i] = view.getFloat32(i * 4, Endian.little);
  }
  return out;
}

/// Base64 little-endian float32 of a vector of any length (people: 512, characters: 768).
String encodeVector(Float32List vector) {
  final out = ByteData(vector.length * 4);
  for (var i = 0; i < vector.length; i++) {
    out.setFloat32(i * 4, vector[i], Endian.little);
  }
  return base64Encode(out.buffer.asUint8List());
}

/// The reverse of [encodeVector]; the length is whatever the sender used.
Float32List decodeVectorAuto(String base64Text) {
  final bytes = base64Decode(base64Text);
  return vectorFromBlob(Uint8List.fromList(bytes));
}

String encodeEmbedding(Float32List vector) {
  if (vector.length != embeddingDim) {
    throw ArgumentError(
      'An embedding has $embeddingDim values, got ${vector.length}',
    );
  }
  final out = ByteData(embeddingBytes);
  for (var i = 0; i < embeddingDim; i++) {
    out.setFloat32(i * 4, vector[i], Endian.little);
  }
  return base64Encode(out.buffer.asUint8List());
}

/// 80-float outfit descriptor (torso + legs histograms) as stored in `bodies.appearance`.
Uint8List packFloat32(List<double> values) {
  final out = ByteData(values.length * 4);
  for (var i = 0; i < values.length; i++) {
    out.setFloat32(i * 4, values[i], Endian.little);
  }
  return out.buffer.asUint8List();
}

/// Embedding vector as the BLOB stored in the local database.
Uint8List embeddingToBlob(Float32List v) => packFloat32(v);

Float32List embeddingFromBlob(Uint8List blob) {
  if (blob.length != embeddingBytes) {
    throw FormatException(
      'Stored embedding must be $embeddingBytes bytes, got ${blob.length}',
    );
  }
  final view = ByteData.sublistView(blob);
  final out = Float32List(embeddingDim);
  for (var i = 0; i < embeddingDim; i++) {
    out[i] = view.getFloat32(i * 4, Endian.little);
  }
  return out;
}

/// Converts [values] into contiguous IEEE-754 half-precision (little-endian float16) bytes.
Uint8List float32ToFloat16Bytes(Float32List values) {
  final out = Uint8List(values.length * 2);
  final outView = ByteData.sublistView(out);
  final scratch = ByteData(4);
  for (var i = 0; i < values.length; i++) {
    scratch.setFloat32(0, values[i], Endian.little);
    final bits = scratch.getUint32(0, Endian.little);
    final sign = (bits >> 16) & 0x8000;
    final exp = (bits >> 23) & 0xff;
    final mant = bits & 0x7fffff;
    int half;
    if (exp == 0xff) {
      if (mant == 0) {
        half = sign | 0x7c00;
      } else {
        half = sign | 0x7e00 | (mant >> 13);
      }
    } else if (exp > 142) {
      half = sign | 0x7c00;
    } else if (exp < 102) {
      half = sign;
    } else if (exp < 113) {
      final m = mant | 0x800000;
      final shift = 126 - exp;
      var halfMant = m >> shift;
      final rem = m & ((1 << shift) - 1);
      final halfway = 1 << (shift - 1);
      if (rem > halfway || (rem == halfway && (halfMant & 1) != 0)) {
        halfMant++;
      }
      half = sign | halfMant;
    } else {
      var newExp = exp - 112;
      var halfMant = mant >> 13;
      final rem = mant & 0x1fff;
      if (rem > 0x1000 || (rem == 0x1000 && (halfMant & 1) != 0)) {
        halfMant++;
        if (halfMant == 0x400) {
          halfMant = 0;
          newExp++;
        }
        if (newExp >= 31) {
          half = sign | 0x7c00;
        } else {
          half = sign | (newExp << 10) | halfMant;
        }
      } else {
        half = sign | (newExp << 10) | halfMant;
      }
    }
    outView.setUint16(i * 2, half, Endian.little);
  }
  return out;
}

/// Decodes contiguous IEEE-754 half-precision (little-endian float16) [bytes] into [Float32List].
Float32List float16BytesToFloat32(Uint8List bytes) {
  if (bytes.length % 2 != 0) {
    throw FormatException(
      'Float16 byte buffer must have even length, got ${bytes.length}',
    );
  }
  final view = ByteData.sublistView(bytes);
  final out = Float32List(bytes.length ~/ 2);
  final scratch = ByteData(4);
  for (var i = 0; i < out.length; i++) {
    final h = view.getUint16(i * 2, Endian.little);
    final sign = (h & 0x8000) << 16;
    final exp = (h >> 10) & 0x1f;
    var mant = h & 0x3ff;
    int bits;
    if (exp == 0) {
      if (mant == 0) {
        bits = sign;
      } else {
        var e = 113;
        while ((mant & 0x400) == 0) {
          mant <<= 1;
          e--;
        }
        mant &= 0x3ff;
        bits = sign | (e << 23) | (mant << 13);
      }
    } else if (exp == 0x1f) {
      bits = sign | 0x7f800000 | (mant << 13);
    } else {
      bits = sign | ((exp + 112) << 23) | (mant << 13);
    }
    scratch.setUint32(0, bits, Endian.little);
    out[i] = scratch.getFloat32(0, Endian.little);
  }
  return out;
}
