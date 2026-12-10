import Foundation

/// Systematic Cauchy RS, polynomial 0x11D, generator 2. No platform or codec dependencies.
public enum QUICReedSolomon {
    private static let tables: (exp: [UInt8], log: [Int]) = {
        var exp = [UInt8](repeating: 0, count: 510)
        var log = [Int](repeating: 0, count: 256)
        var x = 1
        for i in 0..<255 {
            exp[i] = UInt8(x); log[x] = i
            x <<= 1
            if x & 256 != 0 { x ^= 0x11D }
        }
        for i in 255..<510 { exp[i] = exp[i - 255] }
        return (exp, log)
    }()
    public static func multiply(_ a: UInt8, _ b: UInt8) -> UInt8 {
        a == 0 || b == 0 ? 0 : tables.exp[tables.log[Int(a)] + tables.log[Int(b)]]
    }
    public static func inverse(_ a: UInt8) -> UInt8 {
        precondition(a != 0)
        return tables.exp[255 - tables.log[Int(a)]]
    }
    public static func coefficient(k: Int, parity: Int, data: Int) -> UInt8 {
        inverse(UInt8(data ^ (k + parity)))
    }
    // A multiplication row removes logarithm lookups from the byte loop (large keyframes).
    private static let products: [[UInt8]] = (0..<256).map { a in
        (0..<256).map { multiply(UInt8(a), UInt8($0)) }
    }
    private static func add(_ source: [UInt8], times c: UInt8, to target: inout [UInt8]) {
        guard c != 0 else { return }
        let row = products[Int(c)]
        for i in source.indices { target[i] ^= row[Int(source[i])] }
    }
    public static func encode(_ data: [Data], parity r: Int) -> [Data]? {
        let k = data.count
        guard k > 0, k <= 255, r >= 0, r <= 255 - k, let length = data.map(\.count).max(), length > 0 else { return nil }
        let bytes = data.map { [UInt8]($0) }
        return (0..<r).map { j in
            var p = [UInt8](repeating: 0, count: length)
            for i in 0..<k { add(bytes[i], times: coefficient(k: k, parity: j, data: i), to: &p) }
            return Data(p)
        }
    }
    /// Packet keys 0..<K are systematic data; K+j is parity j. Returns padded data.
    /// Solve only the missing columns, at most R, rather than a K by K matrix per block.
    public static func decode(k: Int, parity r: Int, packets: [Int: Data], length: Int) -> [Data]? {
        guard k > 0, k <= 255, r >= 0, r <= 255 - k, length > 0,
              packets.count >= k, packets.allSatisfy({ $0.key >= 0 && $0.key < k + r && !$0.value.isEmpty && $0.value.count <= length }),
              packets.filter({ $0.key >= k }).allSatisfy({ $0.value.count == length }) else { return nil }
        var result = (0..<k).map { i -> [UInt8] in
            let bytes = packets[i].map { [UInt8]($0) } ?? []
            return bytes + [UInt8](repeating: 0, count: length - bytes.count)
        }
        let missing = (0..<k).filter { packets[$0] == nil }
        let rows = packets.keys.filter { $0 >= k }.sorted().prefix(missing.count)
        guard rows.count == missing.count else { return nil }
        var matrix: [[UInt8]] = [], rhs: [[UInt8]] = []
        for row in rows {
            let j = row - k
            matrix.append(missing.map { coefficient(k: k, parity: j, data: $0) })
            var value = [UInt8](packets[row]!)
            for i in 0..<k where packets[i] != nil {
                add(result[i], times: coefficient(k: k, parity: j, data: i), to: &value)
            }
            rhs.append(value)
        }
        for col in missing.indices {
            guard let pivot = (col..<missing.count).first(where: { matrix[$0][col] != 0 }) else { return nil }
            matrix.swapAt(col, pivot); rhs.swapAt(col, pivot)
            let scale = inverse(matrix[col][col])
            matrix[col] = matrix[col].map { multiply($0, scale) }
            rhs[col] = rhs[col].map { multiply($0, scale) }
            for row in missing.indices where row != col {
                let c = matrix[row][col]
                add(matrix[col], times: c, to: &matrix[row])
                add(rhs[col], times: c, to: &rhs[row])
            }
        }
        for (row, i) in missing.enumerated() { result[i] = rhs[row] }
        return result.map { Data($0) }
    }
}
