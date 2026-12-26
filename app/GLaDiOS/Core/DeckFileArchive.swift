// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin
import DeckCompression

extension DeckFileBatch {
    /// Use a seekable ZIP reader so central-directory attributes are known
    /// before accepting an entry. Never restore permissions, links or devices.
    func extract(_ item: DeckFileItem, to folder: DeckFilePath) throws {
        guard item.archive, item.stamp.size > 0 else { throw DeckFileError.archive }
        let input = try root.read(item)
        defer { try? input.close() }
        guard let archive = archive_read_new() else { throw DeckFileError.archive }
        defer { archive_read_free(archive) }
        let format = item.ext == "7z" ? archive_read_support_format_7zip(archive)
                                      : archive_read_support_format_zip_seekable(archive)
        guard format == 0, archive_read_support_filter_none(archive) == 0,
              archive_read_open_fd(archive, input.fileDescriptor, 128 << 10) == 0 else { throw DeckFileError.archive }

        var seen = Set<String>()
        var total: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: 256 << 10)
        while true {
            try Task.checkCancellation()
            var record: OpaquePointer?
            let status = archive_read_next_header(archive, &record)
            if status == 1 { break } // ARCHIVE_EOF
            guard status == 0, let record, archive_entry_is_encrypted(record) == 0,
                  archive_entry_hardlink(record) == nil, archive_entry_symlink(record) == nil,
                  let bytes = archive_entry_pathname_utf8(record) ?? archive_entry_pathname(record),
                  var raw = String(validatingCString: bytes) else { throw DeckFileError.archive }
            let mode = archive_entry_filetype(record)
            guard mode == S_IFDIR || mode == S_IFREG else { throw DeckFileError.unsupported }
            if mode == S_IFDIR && (raw.hasSuffix("/") || raw.hasSuffix("\\")) { raw.removeLast() }
            let relative = try DeckFilePath(raw)
            let target = try folder.appending(relative)
            guard target.key != item.path.key, seen.insert(relative.key).inserted else { throw DeckFileError.duplicate }
            guard seen.count <= Self.maxCount else { throw DeckFileError.limit }
            if mode == S_IFDIR { try directory(target); continue }

            let length = archive_entry_size(record)
            guard archive_entry_size_is_set(record) != 0, length >= 0,
                  length <= Self.maxArchiveBytes - total else { throw DeckFileError.limit }
            total += length
            guard total < 512 << 20 || total / 512 <= item.stamp.size else { throw DeckFileError.limit }
            try file(target, size: length) { output in
                var remaining = length
                while true {
                    try Task.checkCancellation()
                    let amount = buffer.withUnsafeMutableBytes { archive_read_data(archive, $0.baseAddress, $0.count) }
                    if amount == 0 { break }
                    guard amount > 0, amount <= remaining else { throw DeckFileError.archive }
                    try output.write(contentsOf: Data(buffer.prefix(amount)))
                    remaining -= Int64(amount)
                    progress(length - remaining)
                }
                guard remaining == 0 else { throw DeckFileError.archive }
            }
        }
        guard !seen.isEmpty, archive_read_close(archive) == 0 else { throw DeckFileError.archive }
        guard try DeckFileStamp.read(input.fileDescriptor) == item.stamp else { throw DeckFileError.changed }
    }
}
