import MoonreadAI
import MoonreadCoreBindings
import MoonreadData
import MoonreadDataTypes

extension AppDataService {
    nonisolated var aiProposalHost: AIProposalHost {
        AIProposalHost(
            reading: aiReadingAccess,
            fileSnapshot: { try await self.shelf.aiFileSnapshot($0) },
            directoryState: { location in
                let state = try await self.shelf.aiDirectoryState(location)
                return (snapshot: state.snapshot, names: state.names)
            },
            createFolder: { try await self.shelf.aiCreateLibraryFolder(at: $0, name: $1, id: $2) },
            moveItem: { await self.shelf.aiMoveLibraryItem($0, to: $1, name: $2, check: $3) },
            renameFile: { try await self.shelf.renameLibraryItem($0, name: $1, replace: false, expected: $2) },
            saveMetadata: { try await self.metadata.saveMetadata(base: $0, edited: $1) },
            coverBytes: { try await self.metadata.coverBytes($0) },
            makeCover: { try await self.metadata.makeCover($0) },
            discardCoverDraft: { await self.metadata.discardCoverDraft($0) },
            chapterTitle: { try await self.reader.chapter(bookID: $0, offset: $1)?.title },
            annotationAdmission: { try await self.reader.annotationActionAdmission() },
            ensureBookmark: { try await self.reader.ensureBookmark($0, at: $1, admission: $2) },
            prepareUserAnnotation: { try await self.reader.prepareUserAnnotation($0, start: $1, end: $2, admission: $3) },
            saveUserNote: { try await self.reader.saveUserNote($0, text: $1) },
            parseCoverPage: AICoverPageParser.extract
        )
    }
}

@MainActor
extension AIProposalRegistry {
    convenience init(reader: AppDataService = .shared) {
        self.init(host: reader.aiProposalHost)
    }
}
