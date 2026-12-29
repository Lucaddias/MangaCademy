import Compression
import Foundation

/// Gzip (RFC 1952) com o deflate do sistema. O leitor confere cabeçalho, tamanho e CRC e para
/// assim que a saída passa do limite.
enum Gzip {
    static func isGzip(_ data: Data) -> Bool {
        data.count > 18 && data[data.startIndex] == 0x1F && data[data.startIndex + 1] == 0x8B
    }

    static func compress(_ data: Data) throws -> Data {
        // `NSData.compressed(using: .zlib)` é deflate puro.
        let deflated = try (data as NSData).compressed(using: .zlib) as Data
        var out = Data([0x1F, 0x8B, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0xFF])
        out.append(deflated)
        var crc = CRC32.checksum(data).littleEndian
        var size = UInt32(truncatingIfNeeded: data.count).littleEndian
        withUnsafeBytes(of: &crc) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &size) { out.append(contentsOf: $0) }
        return out
    }

    /// Só aceita um membro: com outro em seguida, o CRC do fim do arquivo não confere.
    static func decompress(_ data: Data, limit: Int = BackupLimits.maxInflatedBytes) throws -> Data {
        guard isGzip(data) else { throw BackupError.corrupted }
        return try data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let start = try bodyOffset(bytes)
            let trailer = bytes.count - 8
            guard start < trailer else { throw BackupError.corrupted }
            let (output, crc) = try inflate(UnsafeBufferPointer(rebasing: bytes[start..<trailer]), limit: limit)
            guard crc == littleEndian32(bytes, trailer),
                  UInt32(truncatingIfNeeded: output.count) == littleEndian32(bytes, trailer + 4) else { throw BackupError.corrupted }
            return output
        }
    }

    private static func littleEndian32(_ bytes: UnsafeBufferPointer<UInt8>, _ index: Int) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(bytes[index + $1]) << (8 * UInt32($1)) }
    }

    /// Onde o deflate começa, pulando os campos opcionais do cabeçalho.
    private static func bodyOffset(_ bytes: UnsafeBufferPointer<UInt8>) throws -> Int {
        let flags = bytes[3]
        // Método 8 (deflate); os três bits altos são reservados.
        guard bytes[2] == 8, flags & 0xE0 == 0 else { throw BackupError.corrupted }
        var index = 10
        if flags & 0x04 != 0 { // FEXTRA: tamanho de 16 bits e os dados
            guard index + 2 <= bytes.count else { throw BackupError.corrupted }
            index += 2 + (Int(bytes[index]) | Int(bytes[index + 1]) << 8)
        }
        for flag: UInt8 in [0x08, 0x10] where flags & flag != 0 { // FNAME e FCOMMENT: texto até o zero
            while index < bytes.count, bytes[index] != 0 { index += 1 }
            index += 1
        }
        if flags & 0x02 != 0 { // FHCRC: 16 bits baixos do CRC do cabeçalho
            guard index + 2 <= bytes.count else { throw BackupError.corrupted }
            let expected = UInt32(bytes[index]) | UInt32(bytes[index + 1]) << 8
            guard CRC32.checksum(bytes[0..<index]) & 0xFFFF == expected else { throw BackupError.corrupted }
            index += 2
        }
        return index
    }

    private static func inflate(_ input: UnsafeBufferPointer<UInt8>, limit: Int) throws -> (Data, UInt32) {
        guard let source = input.baseAddress else { throw BackupError.corrupted }
        let capacity = 256 << 10
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { buffer.deallocate() }
        var stream = compression_stream(dst_ptr: buffer, dst_size: capacity, src_ptr: source, src_size: input.count, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw BackupError.corrupted
        }
        defer { compression_stream_destroy(&stream) }
        // O init zera os ponteiros.
        stream.src_ptr = source
        stream.src_size = input.count

        var output = Data()
        var crc = CRC32()
        while true {
            stream.dst_ptr = buffer
            stream.dst_size = capacity
            let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
            let produced = capacity - stream.dst_size
            guard produced <= limit - output.count else { throw BackupError.tooLarge }
            let chunk = UnsafeBufferPointer(start: buffer, count: produced)
            crc.update(chunk)
            output.append(chunk)
            switch status {
            case COMPRESSION_STATUS_END: return (output, crc.value)
            // Sem saída nova e sem fim: a entrada acabou no meio.
            case COMPRESSION_STATUS_OK where produced > 0: continue
            default: throw BackupError.corrupted
            }
        }
    }
}

struct CRC32 {
    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    private var state: UInt32 = 0xFFFFFFFF
    var value: UInt32 { state ^ 0xFFFFFFFF }

    mutating func update(_ bytes: some Sequence<UInt8>) {
        var crc = state
        Self.table.withUnsafeBufferPointer { table in
            for byte in bytes { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        }
        state = crc
    }

    static func checksum(_ bytes: some Sequence<UInt8>) -> UInt32 {
        var crc = CRC32()
        crc.update(bytes)
        return crc.value
    }
}
