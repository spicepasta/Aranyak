//
//  VectorMath.swift
//  Aranyak
//
//  Small Accelerate-backed helpers for embedding vectors. Vectors are stored
//  L2-normalized, so cosine similarity reduces to a dot product.
//

import Accelerate

enum VectorMath {
    /// L2-normalizes a vector. Returns the input unchanged if its norm is zero.
    static func normalized(_ v: [Float]) -> [Float] {
        guard !v.isEmpty else { return v }
        var sumOfSquares: Float = 0
        vDSP_svesq(v, 1, &sumOfSquares, vDSP_Length(v.count))
        let norm = sqrt(sumOfSquares)
        guard norm > 0 else { return v }

        var divisor = norm
        var out = [Float](repeating: 0, count: v.count)
        vDSP_vsdiv(v, 1, &divisor, &out, 1, vDSP_Length(v.count))
        return out
    }

    /// Dot product. For normalized inputs this is the cosine similarity.
    static func dot(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var result: Float = 0
        vDSP_dotpr(a, 1, b, 1, &result, vDSP_Length(a.count))
        return result
    }
}
