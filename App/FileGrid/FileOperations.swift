import AppKit
import Foundation

enum FileTransferOperation: Equatable, Sendable {
    case copy
    case move

    static func defaultOperation(
        sourceVolumeURLs: [URL],
        destinationVolumeURL: URL
    ) -> FileTransferOperation {
        sourceVolumeURLs.allSatisfy {
            $0.standardizedFileURL == destinationVolumeURL.standardizedFileURL
        } ? .move : .copy
    }
}

enum FileOperationError: LocalizedError, Equatable, Sendable {
    case sourceAlreadyInDestination(URL)
    case destinationAlreadyExists(URL)
    case directoryIntoDescendant(URL)
    case invalidDestinationDirectory(URL)
    case volumeUnavailable(URL)
    case invalidName
    case compressionNoSources
    case compressionSourcesNotColocated
    case compressionFailed(Int32)
    case duplicateDestinationName(String)
    case operationFailed(completedCount: Int, totalCount: Int)

    var errorDescription: String? {
        switch self {
        case .sourceAlreadyInDestination:
            return NSLocalizedString(
                "portal.files.same_destination",
                comment: "File transfer source is already in the destination"
            )
        case .destinationAlreadyExists:
            return NSLocalizedString(
                "portal.files.name_conflict",
                comment: "File transfer destination name conflict"
            )
        case .directoryIntoDescendant:
            return NSLocalizedString(
                "portal.files.descendant_destination",
                comment: "A directory cannot be moved into its own descendant"
            )
        case .invalidDestinationDirectory:
            return NSLocalizedString(
                "portal.files.invalid_destination_directory",
                comment: "File transfer destination is no longer an ordinary directory"
            )
        case .volumeUnavailable:
            return NSLocalizedString(
                "portal.files.volume_unavailable",
                comment: "File transfer volume identity is unavailable"
            )
        case .invalidName:
            return NSLocalizedString(
                "portal.files.invalid_name",
                comment: "A file or folder name is invalid"
            )
        case .compressionNoSources:
            return NSLocalizedString(
                "portal.files.compression_no_sources",
                comment: "Compression requires at least one source"
            )
        case .compressionSourcesNotColocated:
            return NSLocalizedString(
                "portal.files.compression_sources_not_colocated",
                comment: "Compression sources must share a directory"
            )
        case .compressionFailed:
            return NSLocalizedString(
                "portal.files.compression_failed",
                comment: "The system compression process failed"
            )
        case .duplicateDestinationName:
            return NSLocalizedString(
                "portal.files.duplicate_names",
                comment: "Multiple transfer sources have the same name"
            )
        case .operationFailed(let completedCount, let totalCount):
            let format = NSLocalizedString(
                "portal.files.partial_failure",
                comment: "File transfer partial failure detail"
            )
            return String(format: format, completedCount, totalCount)
        }
    }
}

struct FileRenamePlan: Equatable, Sendable {
    let sourceURL: URL
    let destinationURL: URL

    static func make(
        sourceURL: URL,
        newName: String,
        fileManager: FileManager = .default
    ) throws -> FileRenamePlan {
        let source = sourceURL.standardizedFileURL
        guard !newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              newName != ".",
              newName != "..",
              !newName.contains("/"),
              !newName.contains("\0") else {
            throw FileOperationError.invalidName
        }

        let destination = source.deletingLastPathComponent()
            .appendingPathComponent(newName)
            .standardizedFileURL
        let sourceValues = try source.resourceValues(forKeys: [
            .fileResourceIdentifierKey,
            .volumeSupportsCaseSensitiveNamesKey,
        ])
        guard let sourceIdentifier = sourceValues.fileResourceIdentifier else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        if destination.path == source.path {
            return FileRenamePlan(sourceURL: source, destinationURL: destination)
        }

        if fileManager.entryExists(atPath: destination.path) {
            let destinationIdentifier = (try? destination.resourceValues(
                forKeys: [.fileResourceIdentifierKey]
            ))?.fileResourceIdentifier
            guard let supportsCaseSensitiveNames = sourceValues.volumeSupportsCaseSensitiveNames else {
                throw FileOperationError.volumeUnavailable(source)
            }
            let namesIdentifySameEntry = FileTransferPlan.destinationNameKey(
                source.lastPathComponent,
                caseSensitive: supportsCaseSensitiveNames
            ) == FileTransferPlan.destinationNameKey(
                newName,
                caseSensitive: supportsCaseSensitiveNames
            )
            guard let destinationIdentifier,
                  namesIdentifySameEntry,
                  sourceIdentifier.isEqual(destinationIdentifier) else {
                throw FileOperationError.destinationAlreadyExists(destination)
            }
        }
        return FileRenamePlan(sourceURL: source, destinationURL: destination)
    }
}

protocol FileRenaming: Sendable {
    func rename(_ sourceURL: URL, to newName: String) async throws -> URL
}

actor CoordinatedFileRenamingService: FileRenaming {
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    func rename(_ sourceURL: URL, to newName: String) throws -> URL {
        let plan = try FileRenamePlan.make(
            sourceURL: sourceURL,
            newName: newName,
            fileManager: fileManager
        )
        guard plan.sourceURL != plan.destinationURL else { return plan.destinationURL }
        return try CoordinatedFileRenamer.rename(plan, using: fileManager)
    }
}

private enum CoordinatedFileRenamer {
    static func rename(_ plan: FileRenamePlan, using fileManager: FileManager) throws -> URL {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var operationError: Error?
        coordinator.coordinate(
            writingItemAt: plan.sourceURL,
            options: .forMoving,
            error: &coordinationError
        ) { coordinatedSource in
            do {
                coordinator.item(
                    at: coordinatedSource,
                    willMoveTo: plan.destinationURL
                )
                try fileManager.moveItem(at: coordinatedSource, to: plan.destinationURL)
                coordinator.item(at: coordinatedSource, didMoveTo: plan.destinationURL)
            } catch {
                operationError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let operationError { throw operationError }
        return plan.destinationURL
    }
}

struct FileTransferPlan: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let sourceURL: URL
        let destinationURL: URL
    }

    let destinationDirectoryURL: URL
    let entries: [Entry]

    static func make(
        sourceURLs: [URL],
        destinationDirectoryURL: URL,
        fileManager: FileManager = .default
    ) throws -> FileTransferPlan {
        let destination = destinationDirectoryURL.standardizedFileURL
        let destinationValues = try destination.resourceValues(forKeys: [
            .isDirectoryKey,
            .isPackageKey,
            .isSymbolicLinkKey,
            .volumeSupportsCaseSensitiveNamesKey,
        ])
        guard destinationValues.isDirectory == true,
              destinationValues.isPackage != true,
              destinationValues.isSymbolicLink != true else {
            throw FileOperationError.invalidDestinationDirectory(destination)
        }
        let supportsCaseSensitiveNames = destinationValues.volumeSupportsCaseSensitiveNames
            ?? false
        var names = Set<String>()
        var entries: [Entry] = []

        for rawSource in sourceURLs {
            let source = rawSource.standardizedFileURL
            guard fileManager.entryExists(atPath: source.path) else {
                throw CocoaError(
                    .fileReadNoSuchFile,
                    userInfo: [NSFilePathErrorKey: source.path]
                )
            }
            guard source.deletingLastPathComponent() != destination else {
                throw FileOperationError.sourceAlreadyInDestination(source)
            }
            let destinationNameKey = destinationNameKey(
                source.lastPathComponent,
                caseSensitive: supportsCaseSensitiveNames
            )
            guard names.insert(destinationNameKey).inserted else {
                throw FileOperationError.duplicateDestinationName(source.lastPathComponent)
            }

            let target = destination.appendingPathComponent(source.lastPathComponent)
            guard !fileManager.entryExists(atPath: target.path) else {
                throw FileOperationError.destinationAlreadyExists(target)
            }

            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory),
               isDirectory.boolValue,
               destination.resolvingSymlinksInPath().isSameAsOrDescendant(
                    of: source.resolvingSymlinksInPath()
               ) {
                throw FileOperationError.directoryIntoDescendant(source)
            }

            entries.append(Entry(sourceURL: source, destinationURL: target))
        }

        return FileTransferPlan(
            destinationDirectoryURL: destination,
            entries: entries
        )
    }

    static func destinationNameKey(_ name: String, caseSensitive: Bool) -> String {
        let normalizedName = name.precomposedStringWithCanonicalMapping
        return caseSensitive
            ? normalizedName
            : normalizedName.folding(options: [.caseInsensitive], locale: nil)
    }
}

extension FileManager {
    /// Returns true if any directory entry exists at `path`, including broken symlinks.
    func entryExists(atPath path: String) -> Bool {
        fileExists(atPath: path) || (try? attributesOfItem(atPath: path)) != nil
    }
}

private extension URL {
    func isSameAsOrDescendant(of ancestor: URL) -> Bool {
        let ancestorComponents = ancestor.standardizedFileURL.pathComponents
        let candidateComponents = standardizedFileURL.pathComponents
        return candidateComponents.starts(with: ancestorComponents)
    }
}

protocol FileTransferPerforming: Sendable {
    func defaultOperation(sourceURLs: [URL], to destinationDirectoryURL: URL) async throws -> FileTransferOperation

    func transfer(
        sourceURLs: [URL],
        to destinationDirectoryURL: URL,
        operation: FileTransferOperation
    ) async throws
}

actor CoordinatedFileTransferService: FileTransferPerforming {
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    func defaultOperation(sourceURLs: [URL], to destinationDirectoryURL: URL) throws -> FileTransferOperation {
        let destinationVolume = try volumeURL(for: destinationDirectoryURL)
        let sourceVolumes = try sourceURLs.map { try volumeURL(for: $0) }
        return .defaultOperation(sourceVolumeURLs: sourceVolumes, destinationVolumeURL: destinationVolume)
    }

    func transfer(
        sourceURLs: [URL],
        to destinationDirectoryURL: URL,
        operation: FileTransferOperation
    ) async throws {
        let plan = try FileTransferPlan.make(
            sourceURLs: sourceURLs,
            destinationDirectoryURL: destinationDirectoryURL,
            fileManager: fileManager
        )
        var completedCount = 0
        do {
            for entry in plan.entries {
                try coordinate(
                    entry: entry,
                    destinationDirectoryURL: plan.destinationDirectoryURL,
                    operation: operation
                )
                completedCount += 1
            }
        } catch {
            throw FileOperationError.operationFailed(
                completedCount: completedCount,
                totalCount: plan.entries.count
            )
        }
    }

    private func volumeURL(for url: URL) throws -> URL {
        guard let volume = try url.resourceValues(forKeys: [.volumeURLKey]).volume else {
            throw FileOperationError.volumeUnavailable(url)
        }
        return volume
    }

    private func coordinate(
        entry: FileTransferPlan.Entry,
        destinationDirectoryURL: URL,
        operation: FileTransferOperation
    ) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var operationError: Error?

        switch operation {
        case .copy:
            coordinator.coordinate(
                readingItemAt: entry.sourceURL,
                options: .withoutChanges,
                writingItemAt: destinationDirectoryURL,
                options: .forMerging,
                error: &coordinationError
            ) { coordinatedSource, coordinatedDestination in
                do {
                    try fileManager.copyItem(
                        at: coordinatedSource,
                        to: coordinatedDestination.appendingPathComponent(entry.destinationURL.lastPathComponent)
                    )
                } catch {
                    operationError = error
                }
            }
        case .move:
            coordinator.coordinate(
                writingItemAt: entry.sourceURL,
                options: .forMoving,
                writingItemAt: destinationDirectoryURL,
                options: .forMerging,
                error: &coordinationError
            ) { coordinatedSource, coordinatedDestination in
                do {
                    try fileManager.moveItem(
                        at: coordinatedSource,
                        to: coordinatedDestination.appendingPathComponent(entry.destinationURL.lastPathComponent)
                    )
                } catch {
                    operationError = error
                }
            }
        }

        if let coordinationError { throw coordinationError }
        if let operationError { throw operationError }
    }
}

@MainActor
protocol FileRecycling: AnyObject {
    func recycle(
        _ urls: [URL],
        completion: @escaping @MainActor @Sendable (Error?) -> Void
    )
}

@MainActor
final class SystemFileRecycler: FileRecycling {
    func recycle(
        _ urls: [URL],
        completion: @escaping @MainActor @Sendable (Error?) -> Void
    ) {
        NSWorkspace.shared.recycle(urls) { _, error in
            Task { @MainActor in completion(error) }
        }
    }
}

@MainActor
protocol FileDuplicating: AnyObject {
    func duplicate(
        _ urls: [URL],
        completion: @escaping @MainActor @Sendable ([URL], Error?) -> Void
    )
}

@MainActor
final class SystemFileDuplicator: FileDuplicating {
    func duplicate(
        _ urls: [URL],
        completion: @escaping @MainActor @Sendable ([URL], Error?) -> Void
    ) {
        NSWorkspace.shared.duplicate(urls) { mappings, error in
            let duplicatedURLs = urls.compactMap { mappings[$0] }
            let resultError = error ?? (duplicatedURLs.count == urls.count
                ? nil
                : FileOperationError.operationFailed(
                    completedCount: duplicatedURLs.count,
                    totalCount: urls.count
                ))
            Task { @MainActor in
                completion(duplicatedURLs, resultError)
            }
        }
    }
}

@MainActor
protocol FileOperationFailurePresenting: AnyObject {
    func present(_ error: Error)
}

@MainActor
final class FileOperationFailurePresenter: FileOperationFailurePresenting {
    func present(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString(
            "portal.files.operation_failed",
            comment: "File operation failure title"
        )
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: NSLocalizedString("OK", comment: "Confirmation button"))
        alert.runModal()
    }
}
