// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CryptoKit
import Darwin
import Foundation

/// Bounded, offset-addressed POSIX file-descriptor reader shared by macOS and iOS folder adapters.
///
/// Uses `pread` so concurrent or sequential header reads never disturb the descriptor's seek cursor,
/// retries `EINTR`, and guards `off_t` bounds against overflow.
public nonisolated struct FolderPhotoPOSIXSeekableReader: FolderPhotoSeekableReader, Sendable {
    public let fd: Int32
    public let fileLength: UInt64

    public init(fd: Int32, fileLength: UInt64) {
        self.fd = fd
        self.fileLength = fileLength
    }

    public func read(at offset: UInt64, length: Int) throws -> Data {
        guard length > 0, offset < self.fileLength, offset <= UInt64(Int64.max) else {
            return Data()
        }
        let toRead = Int(min(UInt64(length), self.fileLength - offset))
        guard UInt64(toRead) <= UInt64(Int64.max) - offset else {
            return Data()
        }
        var out = Data(count: toRead)
        var filled = 0
        while filled < toRead {
            let n = out.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return pread(
                    self.fd,
                    base.advanced(by: filled),
                    toRead - filled,
                    off_t(offset) + off_t(filled)
                )
            }
            if n > 0 {
                filled += n
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw CocoaError(.fileReadUnknown)
            }
        }
        if filled < out.count {
            out.removeSubrange(filled..<out.count)
        }
        return out
    }
}

/// Shared POSIX file-descriptor byte-processing helpers for watched-folder photo adapters.
///
/// Native platform adapters retain security-scoped bookmark resolution, non-materializing file
/// opens, cloud download initiation, and post-upload eviction. This processor owns the shared
/// bounded header/XMP read, streamed SHA-256 hashing, preview encoding, original byte reads,
/// and `fstat`/`lstat` unchanged-file verification.
public nonisolated enum FolderPhotoPOSIXFileProcessor {
    public static let defaultStreamChunkSize = 65_536

    /// Inspects a still image's header bytes (`<= 256 KiB`) on an already-open local file descriptor
    /// and optionally merges a unique XMP sidecar provided by the native adapter.
    public static func inspectStillHeader(
        fd: Int32,
        fileLength: UInt64,
        sidecarState: PhotoSidecarPairingState = .none,
        readSidecar: (() -> Data?)? = nil
    ) -> (outcome: FolderPhotoEdgeMetadataResult, bytesRead: UInt64) {
        guard fileLength > 0 else {
            return (.notSupportedStill, 0)
        }
        let reader = FolderPhotoPOSIXSeekableReader(fd: fd, fileLength: fileLength)
        guard var extracted = try? FolderPhotoMetadataExtractor.inspectStillHeader(reader: reader) else {
            return (.notSupportedStill, min(fileLength, FolderPhotoMetadataConstants.maxHeaderReadBytes))
        }
        var totalRead = extracted.headerBytesRead
        if sidecarState == .unique, let xmp = readSidecar?() {
            totalRead += UInt64(xmp.count)
            FolderPhotoMetadataExtractor.mergeSidecarXMP(
                into: &extracted,
                sidecarState: .unique,
                sidecarData: xmp
            )
        }
        return (.extracted(extracted), totalRead)
    }

    /// Streams an open file descriptor from byte offset 0 through SHA-256 using `pread` without
    /// buffering the whole file in memory.
    public static func sha256HexStreamed(
        fd: Int32,
        chunkSize: Int = defaultStreamChunkSize
    ) -> String? {
        let effectiveChunk = max(4_096, chunkSize)
        var hasher = SHA256()
        var buf = [UInt8](repeating: 0, count: effectiveChunk)
        var offset: UInt64 = 0
        while true {
            guard offset <= UInt64(Int64.max) else { return nil }
            let n = pread(fd, &buf, buf.count, off_t(offset))
            if n > 0 {
                hasher.update(data: buf[0..<n])
                offset &+= UInt64(n)
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Verifies that `fd` and `resolvedPath` still refer to the exact unmodified, linked regular file
    /// captured in `before` (same device, inode, size, nanosecond mtime, and positive link count).
    public static func verifyUnchanged(
        fd: Int32,
        resolvedPath: String,
        before: stat
    ) -> Bool {
        var afterSt = stat()
        var pathSt = stat()
        guard fstat(fd, &afterSt) == 0,
              lstat(resolvedPath, &pathSt) == 0,
              pathSt.st_dev == before.st_dev,
              pathSt.st_ino == before.st_ino,
              afterSt.st_size == before.st_size,
              afterSt.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              afterSt.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              afterSt.st_nlink > 0
        else {
            return false
        }
        return true
    }

    /// Streams SHA-256 of the open local file, encodes a `preview_512` JPEG from `resolvedPath`,
    /// and verifies the underlying file did not change or get replaced during preparation.
    public static func preparePreview512(
        fd: Int32,
        resolvedPath: String,
        beforeStat: stat,
        maxEdge: Int,
        maxBytes: UInt64,
        downloadedFromCloud: Bool
    ) -> Result<FolderPhotoPreparedPayload, FolderPhotoPrepareFailure> {
        guard let origSHA = Self.sha256HexStreamed(fd: fd) else {
            return .failure(.unavailable)
        }
        let encoded = FolderPhotoPreviewEncoder.encodePreview512(
            fileURL: URL(fileURLWithPath: resolvedPath),
            maxEdge: maxEdge,
            maxBytes: maxBytes
        )
        guard Self.verifyUnchanged(fd: fd, resolvedPath: resolvedPath, before: beforeStat) else {
            return .failure(.unavailable)
        }
        switch encoded {
        case .success(let jpeg):
            return .success(FolderPhotoPreparedPayload(
                bytes: jpeg,
                originalSHA256: origSHA,
                downloadedFromCloud: downloadedFromCloud
            ))
        case .failure(.exceedsMaxBytes):
            return .failure(.exceedsMaxBytes)
        case .failure(.unsupportedOrInvalidImage):
            return .failure(.decodeFailed)
        }
    }

    /// Reads bounded original bytes from an open local file descriptor while computing SHA-256
    /// in one pass and verifying the file remained unchanged at `resolvedPath`.
    public static func readOriginal(
        fd: Int32,
        resolvedPath: String,
        beforeStat: stat,
        maxBytes: UInt64,
        downloadedFromCloud: Bool,
        chunkSize: Int = defaultStreamChunkSize
    ) -> Result<FolderPhotoPreparedPayload, FolderPhotoPrepareFailure> {
        guard beforeStat.st_size >= 0 else { return .failure(.unavailable) }
        let declaredSize = UInt64(beforeStat.st_size)
        guard declaredSize <= maxBytes else { return .failure(.exceedsMaxBytes) }

        let effectiveChunk = max(4_096, chunkSize)
        var data = Data()
        if declaredSize <= UInt64(Int.max) {
            data.reserveCapacity(Int(declaredSize))
        }
        var hasher = SHA256()
        var buf = [UInt8](repeating: 0, count: effectiveChunk)
        var offset: UInt64 = 0
        while true {
            guard offset <= UInt64(Int64.max) else { return .failure(.unavailable) }
            let n = pread(fd, &buf, buf.count, off_t(offset))
            if n > 0 {
                let nextOffset = offset &+ UInt64(n)
                if nextOffset > maxBytes {
                    return .failure(.exceedsMaxBytes)
                }
                let slice = buf[0..<n]
                hasher.update(data: slice)
                data.append(contentsOf: slice)
                offset = nextOffset
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return .failure(.unavailable)
            }
        }
        guard Self.verifyUnchanged(fd: fd, resolvedPath: resolvedPath, before: beforeStat) else {
            return .failure(.unavailable)
        }
        let origSHA = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return .success(FolderPhotoPreparedPayload(
            bytes: data,
            originalSHA256: origSHA,
            downloadedFromCloud: downloadedFromCloud
        ))
    }
}
