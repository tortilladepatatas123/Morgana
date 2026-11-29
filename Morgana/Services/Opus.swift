import Foundation

/// Lee los paquetes del primer flujo de un archivo Ogg.
private struct OggReader {
    private let handle: FileHandle
    private(set) var serial: UInt32?
    /// Posición (granule) de la última página leída que la traía.
    private(set) var granule: Int64 = 0
    private var ready: [Data] = []
    private var partial = Data()
    private let maxPacket = 24 * 1024 * 1024

    init(handle: FileHandle) {
        self.handle = handle
    }

    private mutating func read(_ count: Int) -> Data? {
        guard count > 0 else { return Data() }
        guard let data = try? handle.read(upToCount: count), data.count == count else { return nil }
        return data
    }

    mutating func nextPacket() -> Data? {
        while ready.isEmpty {
            guard readPage() else { return nil }
        }
        return ready.removeFirst()
    }

    private mutating func readPage() -> Bool {
        guard let header = read(27) else { return false }
        let h = [UInt8](header)
        guard h[0] == 0x4F, h[1] == 0x67, h[2] == 0x67, h[3] == 0x53,  // "OggS"
              let table = read(Int(h[26])) else { return false }
        let lacing = [UInt8](table)
        guard let body = read(lacing.reduce(0) { $0 + Int($1) }) else { return false }

        let pageSerial = (0..<4).reduce(UInt32(0)) { $0 | UInt32(h[14 + $1]) << (8 * $1) }
        if serial == nil { serial = pageSerial }
        guard pageSerial == serial else { return true }

        let position = (0..<8).reduce(UInt64(0)) { $0 | UInt64(h[6 + $1]) << (8 * $1) }
        if position != UInt64.max { granule = Int64(bitPattern: position) }

        // Un paquete termina en el primer segmento de menos de 255 bytes.
        var offset = body.startIndex
        for length in lacing {
            let next = offset + Int(length)
            partial.append(body[offset..<next])
            offset = next
            if partial.count > maxPacket { return false }
            if length < 255 {
                ready.append(partial)
                partial = Data()
            }
        }
        return true
    }
}

private struct OpusHead {
    let channels: Int
    let preSkip: Int
    let inputSampleRate: Int
    let mappingFamily: Int

    init?(_ packet: Data) {
        let b = [UInt8](packet)
        guard b.count >= 19, String(decoding: b[0..<8], as: UTF8.self) == "OpusHead" else { return nil }
        channels = Int(b[9])
        preSkip = Int(b[10]) | Int(b[11]) << 8
        inputSampleRate = Int(b[12]) | Int(b[13]) << 8 | Int(b[14]) << 16 | Int(b[15]) << 24
        mappingFamily = Int(b[18])
    }
}

/// Metadatos de un archivo .opus: cabecera, comentarios (como los de FLAC) y duración.
enum OpusParser {
    static func parse(url: URL, collectLyrics: Bool = false) -> FLACMetadata? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        var reader = OggReader(handle: handle)
        guard let first = reader.nextPacket(), let head = OpusHead(first) else { return nil }

        var meta = FLACMetadata()
        // Opus siempre decodifica a 48 kHz.
        meta.sampleRate = 48_000
        if let tags = reader.nextPacket(), tags.count > 8, tags.starts(with: Data("OpusTags".utf8)) {
            FLACParser.parseVorbisComment([UInt8](tags.dropFirst(8)), collectLyrics: collectLyrics, into: &meta)
        }
        if let serial = reader.serial, let last = lastGranule(handle: handle, serial: serial) {
            meta.duration = Double(max(last - Int64(head.preSkip), 0)) / 48_000
        }
        return meta
    }

    static func lyrics(url: URL) -> String? {
        guard let text = parse(url: url, collectLyrics: true)?.lyrics,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    /// Busca la última página del flujo al final del archivo.
    private static func lastGranule(handle: FileHandle, serial: UInt32) -> Int64? {
        guard let size = try? handle.seekToEnd() else { return nil }
        let window = min(size, 128 * 1024)
        guard (try? handle.seek(toOffset: size - window)) != nil,
              let data = try? handle.readToEnd() else { return nil }
        let b = [UInt8](data)
        guard b.count >= 27 else { return nil }

        for i in stride(from: b.count - 27, through: 0, by: -1)
        where b[i] == 0x4F && b[i + 1] == 0x67 && b[i + 2] == 0x67 && b[i + 3] == 0x53 {
            let pageSerial = (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[i + 14 + $1]) << (8 * $1) }
            let position = (0..<8).reduce(UInt64(0)) { $0 | UInt64(b[i + 6 + $1]) << (8 * $1) }
            if pageSerial == serial, position != UInt64.max { return Int64(bitPattern: position) }
        }
        return nil
    }
}

enum OpusRemuxError: Error {
    case invalidFile
    /// Solo mono y estéreo.
    case unsupportedLayout
}

/// Pasa Opus de un contenedor Ogg a CAF sin recodificar: el audio es idéntico, bit a bit.
enum OpusRemuxer {
    static func remux(from source: URL, to destination: URL) throws {
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }

        var reader = OggReader(handle: handle)
        guard let first = reader.nextPacket(), let head = OpusHead(first),
              reader.nextPacket() != nil else { throw OpusRemuxError.invalidFile }
        guard head.mappingFamily == 0, head.channels == 1 || head.channels == 2 else {
            throw OpusRemuxError.unsupportedLayout
        }

        var audio = Data()
        var sizes: [Int] = []
        var frames: [Int] = []
        while let packet = reader.nextPacket() {
            guard !packet.isEmpty else { continue }
            audio.append(packet)
            sizes.append(packet.count)
            frames.append(frameCount(packet))
        }
        guard !sizes.isEmpty else { throw OpusRemuxError.invalidFile }

        let total = Int64(frames.reduce(0, +))
        let priming = Int64(head.preSkip)
        // La posición final indica cuántas muestras sobran del último paquete.
        let end = reader.granule > priming ? min(reader.granule, total) : total
        let valid = max(end - priming, 0)
        let remainder = max(total - priming - valid, 0)
        // Duración común a todos los paquetes (el último puede ser distinto) o 0 si varía.
        let constant = Set(frames).count == 1

        var out = Data("caff".utf8)
        out.appendBE(UInt16(1))
        out.appendBE(UInt16(0))

        out.chunk("desc") { d in
            d.appendBE(Double(48_000).bitPattern)
            d.append(Data("opus".utf8))
            d.appendBE(UInt32(0))                              // flags
            d.appendBE(UInt32(0))                              // bytes por paquete: variable
            d.appendBE(UInt32(constant ? frames[0] : 0))
            d.appendBE(UInt32(head.channels))
            d.appendBE(UInt32(0))                              // bits por canal
        }
        out.chunk("chan") { d in
            d.appendBE(UInt32(head.channels == 1 ? 0x0064_0001 : 0x0065_0002))  // mono o estéreo
            d.appendBE(UInt32(0))
            d.appendBE(UInt32(0))
        }
        out.chunk("data") { d in
            d.appendBE(UInt32(0))                              // número de ediciones
            d.append(audio)
        }
        out.chunk("pakt") { d in
            d.appendBE(UInt64(sizes.count))
            d.appendBE(UInt64(valid))
            d.appendBE(UInt32(truncatingIfNeeded: priming))
            d.appendBE(UInt32(truncatingIfNeeded: remainder))
            for (size, count) in zip(sizes, frames) {
                d.appendVariable(size)
                if !constant { d.appendVariable(count) }
            }
        }
        try out.write(to: destination, options: .atomic)
    }

    /// Muestras (a 48 kHz) de un paquete, según su byte TOC (RFC 6716, §3.1).
    private static func frameCount(_ packet: Data) -> Int {
        let toc = Int(packet[packet.startIndex])
        let config = toc >> 3
        let size: Int
        if config < 12 {
            size = [480, 960, 1920, 2880][config % 4]
        } else if config < 16 {
            size = [480, 960][config % 2]
        } else {
            size = [120, 240, 480, 960][config % 4]
        }
        switch toc & 3 {
        case 0: return size
        case 1, 2: return size * 2
        default:
            guard packet.count > 1 else { return size }
            return size * Int(packet[packet.startIndex + 1] & 0x3F)
        }
    }
}

private extension Data {
    mutating func appendBE<T: FixedWidthInteger>(_ value: T) {
        var big = value.bigEndian
        Swift.withUnsafeBytes(of: &big) { append(contentsOf: $0) }
    }

    /// Entero de longitud variable de CAF: 7 bits por byte, el más significativo primero.
    mutating func appendVariable(_ value: Int) {
        var bytes = [UInt8(value & 0x7F)]
        var rest = value >> 7
        while rest > 0 {
            bytes.append(UInt8(rest & 0x7F) | 0x80)
            rest >>= 7
        }
        append(contentsOf: bytes.reversed())
    }

    mutating func chunk(_ type: String, _ build: (inout Data) -> Void) {
        var body = Data()
        build(&body)
        append(Data(type.utf8))
        appendBE(UInt64(body.count))
        append(body)
    }
}

/// Caché de los .opus ya reempaquetados, listos para `AVPlayer`.
actor OpusRemuxCache {
    static let shared = OpusRemuxCache()

    private let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("opus", isDirectory: true)
    private let limit = 10

    func caf(trackID: UUID, source: URL) throws -> URL {
        // El tamaño en el nombre invalida la copia si el archivo cambia.
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let destination = directory.appendingPathComponent("\(trackID.uuidString)-\(size).caf")
        if FileManager.default.fileExists(atPath: destination.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
            return destination
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try OpusRemuxer.remux(from: source, to: destination)
        trim()
        return destination
    }

    private func trim() {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys),
              files.count > limit else { return }
        func date(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast
        }
        for url in files.sorted(by: { date($0) > date($1) }).dropFirst(limit) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
