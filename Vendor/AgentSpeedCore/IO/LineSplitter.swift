import Darwin

/// Splits a byte stream into newline-terminated lines (METRICS 5): an incomplete trailing line is buffered until its
/// newline arrives, and lines longer than `maxLineBytes` are dropped.
struct LineSplitter: Sendable {
    let maxLineBytes: Int
    private(set) var oversizedLines = 0
    private var partial: [UInt8] = []
    // On the usage path the memory limit bounds retained bytes. A very long
    // string may be compacted without losing the fields that follow it.
    var compactCodexStrings = false
    private var quoted = false
    private var escaped = false
    private(set) var originalLength = 0
    /// Stream offset of the first byte of `partial`.
    private var partialStart: Int64 = 0
    /// Skipping bytes until the next newline (oversized or unaligned line).
    private var discarding = false

    init(maxLineBytes: Int) {
        self.maxLineBytes = max(1, maxLineBytes)
    }

    /// Drops everything up to and including the next newline.
    mutating func skipToNextNewline() {
        discarding = true
    }

    /// Forgets the buffered fragment.
    mutating func reset() {
        releasePartial()
        discarding = false
    }

    mutating func consume(_ chunk: UnsafeRawBufferPointer, onLine: (UnsafeRawBufferPointer) -> Void) {
        consume(chunk, at: 0) { line, _ in onLine(line) }
    }

    /// Like `consume(_:onLine:)`, with each line's byte offset in the stream; `chunkOffset` is the chunk's own.
    mutating func consume(_ chunk: UnsafeRawBufferPointer, at chunkOffset: Int64, onLine: (UnsafeRawBufferPointer, Int64) -> Void) {
        guard let base = chunk.baseAddress else { return }
        var lineStart = 0
        while lineStart < chunk.count {
            let remaining = chunk.count - lineStart
            if let newline = memchr(base + lineStart, 0x0A, remaining) {
                let lineEnd = base.distance(to: UnsafeRawPointer(newline))
                let fragment = UnsafeRawBufferPointer(rebasing: chunk[lineStart..<lineEnd])
                if discarding {
                    discarding = false
                } else if partial.isEmpty {
                    if fragment.count > maxLineBytes {
                        oversizedLines += 1
                    } else {
                        onLine(fragment, chunkOffset + Int64(lineStart))
                    }
                } else {
                    if appendIfFits(fragment) {
                        let start = partialStart
                        partial.withUnsafeBytes { onLine($0, start) }
                    } else {
                        oversizedLines += 1
                    }
                    releasePartial()
                }
                lineStart = lineEnd + 1
            } else {
                let fragment = UnsafeRawBufferPointer(rebasing: chunk[lineStart..<chunk.count])
                if !discarding {
                    if partial.isEmpty { partialStart = chunkOffset + Int64(lineStart) }
                    if !appendIfFits(fragment) {
                        oversizedLines += 1
                        releasePartial()
                        discarding = true
                    }
                }
                lineStart = chunk.count
            }
        }
    }

    private mutating func appendIfFits(_ fragment: UnsafeRawBufferPointer) -> Bool {
        if !compactCodexStrings && fragment.count > maxLineBytes - partial.count { return false }
        append(fragment)
        return partial.count <= maxLineBytes
    }

    private mutating func append(_ fragment: UnsafeRawBufferPointer) {
        originalLength += fragment.count
        guard compactCodexStrings else { appendBytes(fragment); return }

        // JSONScanner never captures a Codex string over 4096 bytes. For a
        // split line, shorten only runs of plain ASCII *inside* such a string,
        // retaining more than its capture limit. Preserve delimiters, escapes,
        // control bytes and UTF-8 so the normal scanner still validates them.
        // A whole line already inside the read buffer takes the zero-copy path.
        let keep = JSONScanner.maxCapturedStringBytes + 8
        var from = 0
        var i = 0
        while i < fragment.count {
            if quoted && !escaped {
                let start = i
                while i + 8 <= fragment.count,
                      !JSONScanner.hasSpecialByte(fragment.loadUnaligned(fromByteOffset: i, as: UInt64.self)) {
                    i += 8
                }
                if i - start > keep {
                    appendBytes(UnsafeRawBufferPointer(rebasing: fragment[from..<(start + keep)]))
                    from = i
                }
                if i == fragment.count { break }
            }
            let c = fragment[i]
            if escaped { escaped = false }
            else if c == UInt8(ascii: "\"") { quoted.toggle() }
            else if quoted && c == UInt8(ascii: "\\") { escaped = true }
            i += 1
        }
        appendBytes(UnsafeRawBufferPointer(rebasing: fragment[from...]))
    }

    private mutating func appendBytes(_ fragment: UnsafeRawBufferPointer) {
        let needed = partial.count + fragment.count
        // Long records can straddle several reads. Avoid geometric reallocations
        // that momentarily keep two large copies. Unused capacity is not initialized.
        if needed > (4 << 20) && needed > partial.capacity {
            partial.reserveCapacity(min(maxLineBytes, 32 << 20))
        }
        partial.append(contentsOf: fragment)
    }

    private mutating func releasePartial() {
        originalLength = 0
        quoted = false
        escaped = false
        if partial.capacity > 1 << 20 {
            partial = []
        } else {
            partial.removeAll(keepingCapacity: true)
        }
    }
}
