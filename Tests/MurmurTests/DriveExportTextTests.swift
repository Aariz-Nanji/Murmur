import XCTest
@testable import MurmurKit

/// Spec test 34: every code has a sentence, and the counts and "Into" lines produce the
/// documented strings. The expected strings are copied from the spec's "Error taxonomy and copy"
/// and "Client UX" sections.
final class DriveExportTextTests: XCTestCase {

    private let counts = ExportRunSummary.Counts(
        total: 214, pending: 175, running: 2, done: 35, unchanged: 5, skipped: 2, failed: 0
    )

    // MARK: - Progress

    func testCountsLineMatchesTheSpecExample() {
        // "Done" excludes the unchanged ones, which the server counts inside `done`: the spec's
        // example reads 30 + 5 + 2 + 0 = 37 of 214.
        XCTAssertEqual(DriveExportText.countsLine(counts), "Done 30 · Unchanged 5 · Skipped 2 · Failed 0")
    }

    func testProgressTitleIsACountNeverAPercentage() {
        XCTAssertEqual(DriveExportText.progressTitle(done: 37, total: 214), "37 of 214")
        XCTAssertEqual(DriveExportText.progressTitle(for: counts), "37 of 214")
        XCTAssertFalse(DriveExportText.progressTitle(for: counts).contains("%"))
    }

    func testSidebarFooterOnTheMac() {
        XCTAssertEqual(DriveExportText.sidebarFooter(for: counts), "Exporting to Drive · 37 of 214")
    }

    func testRunStatusLabelsAreNamedStages() {
        let statuses: [ExportRunStatus] = [.pending, .preparing, .running, .finished,
                                           .pausedReconnect, .failed, .cancelled, .unknownValue]
        for status in statuses {
            let label = DriveExportText.statusLabel(for: status)
            XCTAssertFalse(label.isEmpty, "\(status)")
            XCTAssertFalse(label.contains("%"), "\(status)")
        }
        XCTAssertEqual(DriveExportText.statusLabel(for: .finished), "Finished")
    }

    func testFixedProgressCopy() {
        XCTAssertEqual(DriveExportText.progressHeading, "Exporting to Google Drive")
        XCTAssertEqual(
            DriveExportText.progressFootnote,
            "Exporting continues while Murmur is open. If you close it, it carries on from where it stopped next time you open Murmur."
        )
        XCTAssertEqual(DriveExportText.openInDrive, "Open in Drive")
        XCTAssertEqual(DriveExportText.couldntExportHeading, "Couldn't export")
        XCTAssertEqual(DriveExportText.tryTheseAgain, "Try these again")
        XCTAssertEqual(DriveExportText.skippedHeading(count: 2), "Skipped (2)")
    }

    // MARK: - The export sheet

    func testExportButtonPluralises() {
        XCTAssertEqual(DriveExportText.exportButton(count: 214), "Export 214 lectures")
        XCTAssertEqual(DriveExportText.exportButton(count: 1), "Export 1 lecture")
        XCTAssertEqual(DriveExportText.exportButton(count: 0), "Export 0 lectures")
    }

    func testIntoAndPairingLines() {
        XCTAssertEqual(DriveExportText.intoLine("Murmur Notes"), "Into: Murmur Notes")
        XCTAssertEqual(DriveExportText.pairedLine(driveFolderName: "Maths"), "→ Maths (Drive)")
        XCTAssertEqual(DriveExportText.unpairedLine(defaultFolderName: "Murmur Notes"), "→ Murmur Notes")
        XCTAssertEqual(DriveExportText.unfiledLine(defaultFolderName: "Murmur Notes"),
                       "Lectures with no folder → Murmur Notes")
        XCTAssertEqual(DriveExportText.createFolderChoice(folderName: "Math", in: "Murmur Notes"),
                       "Create “Math” in Murmur Notes")
        XCTAssertEqual(DriveExportText.putInChoice(defaultFolderName: "Murmur Notes"), "Put in Murmur Notes")
        XCTAssertEqual(DriveExportText.dontExportChoice, "Don't export")
        XCTAssertEqual(DriveExportText.chooseDriveFolder, "Choose a Drive folder…")
        XCTAssertEqual(DriveExportText.modeMirror, "Match my folders")
        XCTAssertEqual(DriveExportText.modeMap, "Choose a folder for each")
        XCTAssertEqual(DriveExportText.includeTranscripts, "Include transcripts")
    }

    func testInDriveLine() {
        XCTAssertEqual(DriveExportText.inDriveLine(folderNames: ["Maths"]), "In Drive: Maths")
        XCTAssertEqual(DriveExportText.inDriveLine(folderNames: ["Maths", "Revision"]), "In Drive: Maths, Revision")
        // A destination Murmur no longer knows the name of still gets a line.
        XCTAssertEqual(DriveExportText.inDriveLine(folderNames: [nil]), "In Drive: a Drive folder")
        XCTAssertNil(DriveExportText.inDriveLine(folderNames: []))
    }

    // MARK: - Settings

    func testSettingsCopy() {
        XCTAssertEqual(DriveExportText.connectButton, "Connect Google Drive")
        XCTAssertEqual(DriveExportText.accountRow(email: "name@gmail.com"), "Account: name@gmail.com")
        XCTAssertEqual(DriveExportText.defaultFolderRow(name: "Murmur Notes"), "Default folder: Murmur Notes")
        XCTAssertEqual(DriveExportText.needsReconnectChip, "Can't reach Drive")
        XCTAssertEqual(DriveExportText.connectAgain, "Connect again")
        XCTAssertEqual(DriveExportText.disconnectConfirmationTitle, "Disconnect Google Drive?")
        XCTAssertEqual(DriveExportText.disconnectConfirmation,
                       "Docs already in your Drive stay there. Murmur stops adding to them.")
        XCTAssertEqual(DriveExportText.makeMurmurFolder, "Make a “Murmur” folder in My Drive")
    }

    func testPrivacyFootnoteIsTheSpecsSentence() {
        XCTAssertEqual(DriveExportText.privacyFootnote, """
            To export, Murmur's server keeps a key from Google that lets it add files to your Drive. \
            It can see only the folders you pick and the files it creates. When you export, the server \
            reads your notes and writes them to Drive as Google Docs. Disconnect at any time here; \
            Murmur then asks Google to cancel the key. You can also remove Murmur from your Google \
            account's settings.
            """)
    }

    // MARK: - A Mac that is not connected

    func testTheSettingsSentenceNamesTheTabAndDoesNotSendYouToSettings() {
        XCTAssertEqual(
            DriveExportText.macNotConnectedInSettings,
            "This Mac is not connected to Murmur. Connect it in the Sync & Drive tab."
        )
        XCTAssertFalse(DriveExportText.macNotConnectedInSettings.contains("in Settings"))
    }

    // MARK: - Errors

    func testEveryCodeHasASentenceAndAShortLabel() {
        for code in ExportErrorCode.allCases {
            XCTAssertFalse(DriveExportText.message(for: code).isEmpty, "\(code)")
            XCTAssertFalse(DriveExportText.shortLabel(for: code).isEmpty, "\(code)")
        }
    }

    func testMessagesMatchTheSpecTable() {
        XCTAssertEqual(DriveExportText.message(for: .notConfigured), "Google Drive export isn't set up on this server yet.")
        XCTAssertEqual(DriveExportText.message(for: .notConnected), "Connect a Google account to export to Drive.")
        XCTAssertEqual(DriveExportText.message(for: .noDefaultFolder), "Choose a default Drive folder first.")
        XCTAssertEqual(DriveExportText.message(for: .needsReconnect),
                       "Murmur can't reach your Google Drive any more. Connect again to carry on. Docs already exported are still in your Drive.")
        XCTAssertEqual(DriveExportText.message(for: .accountMismatch, email: "name@gmail.com"),
                       "That's a different Google account. Pick a folder from name@gmail.com, or disconnect and connect the other account.")
        XCTAssertEqual(DriveExportText.message(for: .sessionExpired), "That took too long. Try again.")
        XCTAssertEqual(DriveExportText.message(for: .exportInProgress), "An export is already running.")
        XCTAssertEqual(DriveExportText.message(for: .destinationMissing, name: "Maths"),
                       "The Drive folder “Maths” can't be found. It may have been deleted or moved to the bin. Choose another folder.")
        XCTAssertEqual(DriveExportText.message(for: .destinationNoAccess, name: "Maths"),
                       "Murmur doesn't have permission to add files to “Maths”. Pick the folder again to give access.")
        XCTAssertEqual(DriveExportText.message(for: .storageFull), "Your Google Drive is full, so this lecture couldn't be added.")
        XCTAssertEqual(DriveExportText.message(for: .rateLimited), "Google Drive asked Murmur to slow down. Try again in a few minutes.")
        XCTAssertEqual(DriveExportText.message(for: .driveUnavailable), "Google Drive didn't respond. Try again.")
        XCTAssertEqual(DriveExportText.message(for: .notesNotReady), "Notes for this lecture aren't ready yet.")
        XCTAssertEqual(DriveExportText.message(for: .noNotes), "This lecture has no notes to export.")
        XCTAssertEqual(DriveExportText.message(for: .captureDeleted), "This lecture was deleted.")
        XCTAssertEqual(DriveExportText.message(for: .folderNotExported), "Its folder wasn't included in this export.")
        XCTAssertEqual(DriveExportText.message(for: .cancelled), "Export was cancelled.")
        XCTAssertEqual(DriveExportText.message(for: .unknown), "This lecture couldn't be exported. Try again.")
    }

    func testPlaceholdersWithoutAValueStillReadAsASentence() {
        let missing = DriveExportText.message(for: .destinationMissing)
        XCTAssertFalse(missing.contains("{name}"))
        XCTAssertFalse(missing.contains("“”"))
        XCTAssertFalse(DriveExportText.message(for: .destinationNoAccess).contains("{name}"))
        XCTAssertFalse(DriveExportText.message(for: .accountMismatch).contains("{email}"))
    }

    func testFallbackMessageCoversAnUnknownCode() {
        XCTAssertEqual(DriveExportText.fallbackMessage(for: .unknownValue),
                       "This lecture couldn't be exported. Try again.")
        XCTAssertEqual(DriveExportText.fallbackMessage(for: .storageFull),
                       DriveExportText.message(for: .storageFull))
    }

    func testServerMessagesAreDisplayedAsSent() {
        let error = ExportError(code: .destinationMissing, message: "The Drive folder “Physics” can't be found.")
        XCTAssertEqual(DriveExportText.display(error), "The Drive folder “Physics” can't be found.")
        // An empty message from a misbehaving server falls back to our own sentence.
        XCTAssertEqual(DriveExportText.display(ExportError(code: .noNotes, message: "  ")),
                       "This lecture has no notes to export.")
    }

    func testShortLabelsForTheChips() {
        XCTAssertEqual(DriveExportText.shortLabel(for: .needsReconnect), "Can't reach Drive")
        XCTAssertEqual(DriveExportText.shortLabel(for: .driveUnavailable), "No response")
        XCTAssertEqual(DriveExportText.shortLabel(for: .unknownValue), DriveExportText.shortLabel(for: .unknown))
    }

    // MARK: - Screen furniture (moved from the apps' DriveCopy and MacDriveText)

    func testSharedScreenCopy() {
        XCTAssertEqual(DriveExportText.checkingDrive, "Checking Google Drive")
        XCTAssertEqual(DriveExportText.checkingDriveVisible, "Checking Google Drive…")
        XCTAssertEqual(DriveExportText.exportInProgressRow, "Exporting to Drive")
        XCTAssertEqual(DriveExportText.unpairedFoldersHeading, "Folders with no Drive folder")
        XCTAssertEqual(DriveExportText.createFolderForEach, "Make a Drive folder for each")
        XCTAssertEqual(DriveExportText.knownFoldersHeading, "Folders Murmur can add to")
        XCTAssertEqual(DriveExportText.myDrive, "My Drive")
        XCTAssertEqual(DriveExportText.cancel, "Cancel")
        XCTAssertEqual(DriveExportText.close, "Close")
        XCTAssertEqual(DriveExportText.stayConnected, "Stay connected")
        XCTAssertEqual(DriveExportText.unpairedNoDefault, "Not paired.")
        XCTAssertEqual(DriveExportText.unpairedExplanation(defaultFolderName: "Murmur Notes"),
                       "Not paired. Its lectures go to Murmur Notes unless you choose otherwise when exporting.")
    }

    func testReExportSentencesSayTheDocIsUpdatedNotCopied() {
        XCTAssertEqual(DriveExportText.bulkUpdatesInPlace,
                       "Lectures already in Drive are updated in their existing Docs, so exporting again does not make copies.")
        XCTAssertEqual(DriveExportText.singleUpdatesInPlace,
                       "Already exported here. Exporting again updates the same Doc.")
        XCTAssertEqual(DriveExportText.reExportReplacesEdits,
                       "Exporting a lecture again updates the same Doc in place, so changes made to that Doc in Drive are replaced.")
    }

    func testMacOnlyCopy() {
        XCTAssertEqual(DriveExportText.exportFolderMenuItem, "Export Folder to Google Drive…")
        XCTAssertEqual(DriveExportText.connectedStatus, "Connected")
        XCTAssertEqual(DriveExportText.statusRowLabel, "Status")
        XCTAssertEqual(DriveExportText.stopExport, "Stop export")
        XCTAssertEqual(DriveExportText.noMurmurFolders, "No Murmur folders yet.")
        XCTAssertEqual(DriveExportText.destinationLabel, "Destination")
        XCTAssertEqual(DriveExportText.modeLabel, "Folders")
        XCTAssertEqual(DriveExportText.folderProgressHeading("Math"), "Exporting “Math” to Google Drive")
    }

    func testAccessibilityCopy() {
        XCTAssertEqual(DriveExportText.expanded, "Expanded")
        XCTAssertEqual(DriveExportText.collapsed, "Collapsed")
        XCTAssertEqual(DriveExportText.opensGoogleHint, "Opens Google in a secure browser sheet")
        XCTAssertEqual(DriveExportText.opensPickerHint, "Opens Google's folder picker")
    }

    // MARK: - The copy rules

    func testNoStringMakesAPromiseTheAppCannotKeep() {
        var all: [String] = [
            DriveExportText.privacyFootnote, DriveExportText.progressFootnote,
            DriveExportText.disconnectConfirmation, DriveExportText.disconnectConfirmationTitle,
            DriveExportText.countsLine(counts), DriveExportText.progressTitle(for: counts),
            DriveExportText.bulkUpdatesInPlace, DriveExportText.singleUpdatesInPlace,
            DriveExportText.reExportReplacesEdits, DriveExportText.unpairedNoDefault,
            DriveExportText.unpairedExplanation(defaultFolderName: "Murmur Notes"),
            DriveExportText.folderProgressHeading("Math"), DriveExportText.exportInProgressRow,
            DriveExportText.checkingDrive, DriveExportText.checkingDriveVisible,
        ]
        all += ExportErrorCode.allCases.map { DriveExportText.message(for: $0) }
        all += ExportErrorCode.allCases.map { DriveExportText.shortLabel(for: $0) }
        let banned = ["never leaves", "never uploaded", "nothing leaves", "never sent", "always stays"]
        for text in all {
            for phrase in banned {
                XCTAssertFalse(text.lowercased().contains(phrase), "“\(text)” contains “\(phrase)”")
            }
            XCTAssertFalse(text.contains("%"), "“\(text)” shows a percentage")
        }
    }
}
