import Dispatch
import Foundation

struct FolderVolumeMetadata: Equatable, Sendable {
    let isLocal: Bool?
    let isInternal: Bool?
    let isRemovable: Bool?
    let isEjectable: Bool?
}

enum FolderLocationRejection: Equatable, Sendable {
    case metadataUnavailable
    case notLocal
    case notInternal
    case removable
    case ejectable
}

enum FolderLocationPolicy {
    static func rejection(for metadata: FolderVolumeMetadata) -> FolderLocationRejection? {
        guard let isLocal = metadata.isLocal,
              let isInternal = metadata.isInternal,
              let isRemovable = metadata.isRemovable,
              let isEjectable = metadata.isEjectable else {
            return .metadataUnavailable
        }
        guard isLocal else { return .notLocal }
        guard isInternal else { return .notInternal }
        guard !isRemovable else { return .removable }
        guard !isEjectable else { return .ejectable }
        return nil
    }
}

struct FolderLocationValidator {
    private static let queue = DispatchQueue(
        label: "com.dylanwang.alcove.folder-location",
        qos: .userInitiated
    )
    private static let resourceKeys: Set<URLResourceKey> = [
        .isDirectoryKey,
        .volumeIsLocalKey,
        .volumeIsInternalKey,
        .volumeIsRemovableKey,
        .volumeIsEjectableKey,
    ]

    func validate(_ url: URL, within mappedRoot: URL? = nil) async throws -> URL {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<URL, Error>) in
            Self.queue.async {
                do {
                    continuation.resume(
                        returning: try Self.validateSynchronously(url, within: mappedRoot)
                    )
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    static func isContained(_ candidateURL: URL, within rootURL: URL) -> Bool {
        let candidateComponents = candidateURL.standardizedFileURL.pathComponents
        let rootComponents = rootURL.standardizedFileURL.pathComponents
        guard candidateComponents.count >= rootComponents.count else {
            return false
        }
        return Array(candidateComponents.prefix(rootComponents.count)) == rootComponents
    }

    func validateForRestoration(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<URL, Error>) in
            Self.queue.async {
                do {
                    continuation.resume(
                        returning: try Self.validateForRestorationSynchronously(url)
                    )
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func validateForRestorationSynchronously(_ url: URL) throws -> URL {
        do {
            return try validateSynchronously(url, within: nil)
        } catch let error as FolderAccessError {
            guard case .folderNotFound = error else { throw error }
            let standardized = url.standardizedFileURL
            let components = standardized.pathComponents
            if components.count >= 2, components[0] == "/", components[1] == "Network" {
                throw FolderAccessError.unsupportedLocation(
                    url: standardized,
                    reason: .notInternal
                )
            }
            if components.count >= 3, components[0] == "/", components[1] == "Volumes" {
                let mountPoint = "/Volumes/\(components[2])"
                guard FileManager.default.fileExists(atPath: mountPoint) else {
                    throw FolderAccessError.unsupportedLocation(
                        url: standardized,
                        reason: .notInternal
                    )
                }
            }
            var ancestor = standardized.deletingLastPathComponent()
            while ancestor.path != "/", !FileManager.default.fileExists(atPath: ancestor.path) {
                let parent = ancestor.deletingLastPathComponent()
                if parent.path == ancestor.path { break }
                ancestor = parent
            }
            guard ancestor.path != "/Volumes",
                  ancestor.path != "/Network" else {
                throw FolderAccessError.unsupportedLocation(
                    url: standardized,
                    reason: .notInternal
                )
            }
            _ = try validateSynchronously(ancestor, within: nil)
            return standardized
        }
    }

    private static func validateSynchronously(
        _ url: URL,
        within mappedRoot: URL?
    ) throws -> URL {
        let resolvedURL = url.resolvingSymlinksInPath().standardizedFileURL
        if let mappedRoot {
            let mappedRootAttributes = try? FileManager.default.attributesOfItem(
                atPath: mappedRoot.standardizedFileURL.path
            )
            if mappedRootAttributes?[.type] as? FileAttributeType == .typeSymbolicLink {
                throw FolderAccessError.folderReplaced(url: url.standardizedFileURL)
            }
            let resolvedMappedRoot = mappedRoot.resolvingSymlinksInPath().standardizedFileURL
            guard Self.isContained(resolvedURL, within: resolvedMappedRoot) else {
                throw FolderAccessError.folderReplaced(url: url.standardizedFileURL)
            }
        }
        let values: URLResourceValues
        do {
            values = try resolvedURL.resourceValues(forKeys: Self.resourceKeys)
        } catch let error as NSError {
            throw FolderAccessError.classifyRootError(url: resolvedURL, error: error)
        }

        guard values.isDirectory == true else {
            let error = NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(ENOTDIR),
                userInfo: [NSFilePathErrorKey: resolvedURL.path]
            )
            throw FolderAccessError.classifyRootError(url: resolvedURL, error: error)
        }

        let metadata = FolderVolumeMetadata(
            isLocal: values.volumeIsLocal,
            isInternal: values.volumeIsInternal,
            isRemovable: values.volumeIsRemovable,
            isEjectable: values.volumeIsEjectable
        )
        if let rejection = FolderLocationPolicy.rejection(for: metadata) {
            throw FolderAccessError.unsupportedLocation(url: resolvedURL, reason: rejection)
        }
        return resolvedURL
    }
}
