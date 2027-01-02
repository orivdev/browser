import Foundation
@testable import OrivVault
import Synchronization
import XCTest

/// Fails once after the given number of successful writes, then allows a retry.
private final class FullDuringImport: VaultStorage {
    private let storage = MemoryVaultStorage()
    private let remaining: Mutex<Int>

    init(after writes: Int) { remaining = Mutex(writes) }
    func loadAll() throws -> [SealedItem] { try storage.loadAll() }
    func remove(id: UUID) throws { try storage.remove(id: id) }
    func save(_ item: SealedItem) throws {
        let full = remaining.withLock { count in
            defer { count -= 1 }
            return count == 0
        }
        if full { throw CocoaError(.fileWriteOutOfSpace) }
        try storage.save(item)
    }
}

/// Holds the first write until the test lets it go on.
private final class HeldWrites: VaultStorage {
    private let items = MemoryVaultStorage()
    private let isFirst = Mutex(true)
    private let started = DispatchSemaphore(value: 0), goOn = DispatchSemaphore(value: 0)
    let wroteOnMain = Mutex<[Bool]>([])

    func loadAll() throws -> [SealedItem] { try items.loadAll() }
    func remove(id: UUID) throws { try items.remove(id: id) }
    func save(_ item: SealedItem) throws {
        wroteOnMain.withLock { $0.append(Thread.isMainThread) }
        let holds = isFirst.withLock { first in defer { first = false }; return first }
        if holds {
            started.signal()
            // On the main thread the test itself would stop.
            if !Thread.isMainThread { _ = goOn.wait(timeout: .now() + 10) }
        }
        try items.save(item)
    }
    func hasStarted() -> Bool { started.wait(timeout: .now()) == .success }
    func letGo() { goOn.signal() }
}

/// Every write takes a moment and says when it begins. The second one is under way until the test lets it go on,
/// so a busy machine can't be past it before the test looks.
private final class SlowWrites: VaultStorage {
    private let items = MemoryVaultStorage()
    private let goOn = DispatchSemaphore(value: 0)
    let started = Mutex(0)
    func loadAll() throws -> [SealedItem] { try items.loadAll() }
    func remove(id: UUID) throws { try items.remove(id: id) }
    func save(_ item: SealedItem) throws {
        let number = started.withLock { $0 += 1; return $0 }
        if number == 2 { _ = goOn.wait(timeout: .now() + 10) }
        Thread.sleep(forTimeInterval: 0.02)
        try items.save(item)
    }
    /// Stopping waits for the write under way and holds the main thread, so this comes from elsewhere.
    func letGoSoon() { DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { self.goOn.signal() } }
}

@MainActor final class VaultImportTests: XCTestCase {
    private static let fiveLogins = "url,username,password\n" + (1...5).map { "site\($0).example,user,pw\($0)" }.joined(separator: "\n")

    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<2_000 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
        throw XCTestError(.timeoutWhileWaiting, userInfo: [NSLocalizedDescriptionKey: what])
    }

    private func makeVault() throws -> Vault {
        let vault = Vault(storage: MemoryVaultStorage())
        try vault.unlock(with: .generate())
        return vault
    }

    private func read(_ text: String) throws -> VaultImportFile { try VaultImporter.read(Data(text.utf8)) }

    func testRetryAfterPartialImportKeepsEachLoginAndNoteOnce() async throws {
        let vault = Vault(storage: FullDuringImport(after: 2))
        let key = VaultKey.generate()
        try vault.unlock(with: key)
        let records = [
            VaultImportRecord(kind: .note, title: "Example", notes: "first"),
            VaultImportRecord(sites: ["example.test"], username: "user", password: "one"),
            VaultImportRecord(sites: ["example.test"], username: "user", password: "two"),
            VaultImportRecord(kind: .note, title: "Example", notes: "second")
        ]
        let file = VaultImportFile(format: .csv, records: records, withoutPassword: 0, verificationCodes: 0, unsupported: 0)
        let plan = try vault.importPlan(for: file)
        do {
            _ = try await vault.apply(plan, replacingConflicts: false)
            XCTFail("The storage was full")
        } catch let stopped as VaultImportStopped {
            XCTAssertEqual((stopped.reason as? CocoaError)?.code, .fileWriteOutOfSpace)
        }
        XCTAssertEqual(vault.entries.count, 2)
        vault.lock()
        try vault.unlock(with: key)
        let result1 = try await vault.apply(plan, replacingConflicts: false)
        XCTAssertEqual(result1, VaultImportResult(added: 2, updated: 0))
        XCTAssertEqual(vault.entries.count, 4)
        let result2 = try await vault.apply(plan, replacingConflicts: false)
        XCTAssertEqual(result2.added, 0)
        let deleted = try XCTUnwrap(vault.entries.first { $0.kind == .login })
        try vault.moveToRecentlyDeleted(deleted.id)
        let result3 = try await vault.apply(plan, replacingConflicts: false)
        XCTAssertEqual(result3.added, 1)
        XCTAssertEqual(vault.entries.count, 4)
    }

    /// New logins and notes first, then what joins saved ones. Wherever it stops, the rest is what is left.
    func testAnImportThatStopsSaysWhatIsSavedAndTheRestCompletesIt() async throws {
        for stop in 0..<7 {
            let storage = FullDuringImport(after: stop + 3), vault = Vault(storage: storage), key = VaultKey.generate()
            try vault.unlock(with: key)
            for name in ["ann", "bo", "cy"] { try vault.add(VaultEdit(sites: ["https://demo.example"], username: name, password: "old")) }
            let csv = """
            url,username,password,totp
            new.example,one,1,
            new.example,two,2,
            new.example,three,3,
            demo.example,ann,old,JBSWY3DPEHPK3PXP
            demo.example,bo,new,JBSWY3DPEHPK3PXP
            demo.example,cy,new,
            """
            let plan = try vault.importPlan(for: read(csv)), all = plan.changes(replacingConflicts: true)
            XCTAssertEqual(all.total, 7)
            var rest = plan
            do {
                _ = try await vault.apply(plan, replacingConflicts: true)
                XCTFail("The storage was full")
            } catch let stopped as VaultImportStopped { rest = stopped.rest }
            XCTAssertEqual(rest.savedEarlier.total, stop)
            XCTAssertEqual(rest.changes(replacingConflicts: true).total, 7 - stop)
            let person = VaultRequester.person(PresenceProof(verifiedAt: .now))
            func saved() throws -> [String] {
                try vault.entries.map { "\($0.username) \(try vault.reveal($0.id, for: person)) \($0.hasOneTimeCode)" }.sorted()
            }
            XCTAssertEqual(vault.entries.count, 3 + min(stop, 3), "What was saved shows at once")
            let atStop = try saved()
            vault.lock(); try vault.unlock(with: key)
            XCTAssertEqual(try saved(), atStop, "And it is what's in the storage")

            let result = try await vault.apply(rest, replacingConflicts: true)
            XCTAssertEqual(result, all, "Both attempts count together")
            XCTAssertEqual(try saved(), ["ann old true", "bo new true", "cy new false", "one 1 false", "three 3 false", "two 2 false"])
        }
    }

    func testNewItemsAreWrittenOffTheMainThreadAndShowTogether() async throws {
        let storage = HeldWrites(), vault = Vault(storage: storage)
        try vault.unlock(with: .generate())
        var changes = 0
        vault.onChange = { changes += 1 }
        let importing = Task { try await vault.apply(vault.importPlan(for: read(Self.fiveLogins)), replacingConflicts: false) }
        try await eventually("writing starts") { storage.hasStarted() }
        // The app goes on: something else can be saved meanwhile.
        try vault.add(VaultEdit(title: "Meanwhile"))
        XCTAssertEqual(vault.entries.map(\.title), ["Meanwhile"])
        storage.letGo()
        let result = try await importing.value
        XCTAssertEqual(result.added, 5)
        XCTAssertEqual(vault.entries.count, 6)
        XCTAssertEqual(changes, 2, "One change for all five")
        XCTAssertEqual(storage.wroteOnMain.withLock { $0 }, [false, true, false, false, false, false])
        XCTAssertTrue(vault.writings.isEmpty)
    }

    func testLockingStopsAnImportAndTheNextUnlockHasWhatWasWritten() async throws {
        let storage = HeldWrites(), vault = Vault(storage: storage), key = VaultKey.generate()
        try vault.unlock(with: key)
        let importing = Task { try await vault.apply(vault.importPlan(for: read(Self.fiveLogins)), replacingConflicts: false) }
        try await eventually("writing starts") { storage.hasStarted() }
        vault.lock()
        // Turned on again while the last write still hangs. It has to wait, or it would miss that one.
        let opening = Task { try await vault.unlockInBackground(with: key) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(vault.isLocked)
        storage.letGo()
        do {
            _ = try await importing.value
            XCTFail("It went on after locking")
        } catch let stopped as VaultImportStopped {
            XCTAssertEqual(stopped.reason as? VaultError, .locked)
            XCTAssertEqual(stopped.rest.savedEarlier.added, 1)
        }
        let opened = try await opening.value
        XCTAssertTrue(opened)
        XCTAssertEqual(vault.entries.count, 1)
        XCTAssertEqual(try storage.loadAll().count, 1)
        XCTAssertTrue(vault.writings.isEmpty)
    }

    func testNothingIsWrittenOnceAnImportIsStopped() async throws {
        for locks in [true, false] {
            let storage = SlowWrites(), vault = Vault(storage: storage)
            try vault.unlock(with: .generate())
            let importing = Task { try await vault.apply(vault.importPlan(for: read(Self.fiveLogins)), replacingConflicts: false) }
            try await eventually("the second write starts") { storage.started.withLock { $0 } == 2 }
            storage.letGoSoon()
            if locks { vault.lock() } else { vault.stopImports() }
            let written = try storage.loadAll().count
            XCTAssertEqual(written, 2, "The write under way is waited for")
            do { _ = try await importing.value; XCTFail("It went on") }
            catch let stopped as VaultImportStopped {
                XCTAssertEqual(stopped.reason as? VaultError, .locked)
                XCTAssertEqual([stopped.rest.savedEarlier.added, stopped.rest.new.count], [2, 3])
            }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(try storage.loadAll().count, written)
            XCTAssertEqual(vault.entries.count, locks ? 0 : 2)
            XCTAssertFalse(vault.isImporting)
        }
    }

    func testImportsRunOneAfterTheOtherAndAddNothingTwice() async throws {
        let storage = HeldWrites(), vault = Vault(storage: storage)
        try vault.unlock(with: .generate())
        let plan = try vault.importPlan(for: read(Self.fiveLogins))
        // Another file has one of the same logins, one with another password, one with a code, and one of its own.
        let other = try vault.importPlan(for: read("""
            url,username,password,totp
            site1.example,user,pw1,
            site2.example,user,other,
            site3.example,user,pw3,JBSWY3DPEHPK3PXP
            site6.example,user,pw6,
            """))
        XCTAssertEqual(other.new.count, 4)
        let first = Task { try await vault.apply(plan, replacingConflicts: true) }
        try await eventually("writing starts") { storage.hasStarted() }
        let second = Task { try await vault.apply(plan, replacingConflicts: true) }
        let third = Task { try await vault.apply(other, replacingConflicts: true) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(vault.isImporting)
        storage.letGo()
        let results = try await [first.value, second.value, third.value]
        XCTAssertEqual(results.map(\.added), [5, 0, 1])
        XCTAssertEqual(results.map(\.codes), [0, 0, 1])
        XCTAssertEqual(results.map(\.changedSince.count), [0, 0, 1], "Nobody chose between those two passwords")
        XCTAssertEqual(vault.allItems.map { "\($0.title) \($0.password)" }.sorted(), (1...6).map { "site\($0).example pw\($0)" })
        XCTAssertEqual(vault.entries.filter(\.hasOneTimeCode).map(\.title), ["site3.example"])
        XCTAssertFalse(vault.isImporting)
    }

    func testACodeOnOnlyOneOfTwoEqualRowsComesIn() async throws {
        let code = "JBSWY3DPEHPK3PXP", other = "KRSXG5CTMVRXEZLU"
        for (codes, left) in [(["", code], 0), ([code, ""], 0), (["", code, other], 1), (["", code, code], 0)] {
            let vault = try makeVault()
            let plan = try vault.importPlan(for: read("url,username,password,totp\n" + codes.map { "demo.example,sam,pw,\($0)" }.joined(separator: "\n")))
            XCTAssertEqual([plan.new.count, plan.differentCodes, plan.alreadySaved], [1, left, codes.count - 1 - left])
            let result = try await vault.apply(plan, replacingConflicts: false)
            XCTAssertEqual([result.added, result.differentCodes], [1, left])
            XCTAssertEqual(vault.allItems.map(\.oneTimeCode), [OneTimeCodeSetup(code)?.link], "\(codes)")
        }
    }

    func testACodeLeftOutAfterWaitingIsInTheResult() async throws {
        let vault = try makeVault()
        let first = try vault.importPlan(for: read("url,username,password,totp\ndemo.example,sam,pw,JBSWY3DPEHPK3PXP"))
        let second = try vault.importPlan(for: read("url,username,password,totp\ndemo.example,sam,pw,KRSXG5CTMVRXEZLU"))
        XCTAssertEqual(second.differentCodes, 0, "Nothing is saved yet at the review")
        try await vault.apply(first, replacingConflicts: false)
        let result = try await vault.apply(second, replacingConflicts: false)
        XCTAssertEqual([result.total, result.differentCodes], [0, 1])
        XCTAssertTrue(result.leavesOut)
        XCTAssertEqual(vault.allItems.map(\.oneTimeCode), [OneTimeCodeSetup("JBSWY3DPEHPK3PXP")?.link])
    }

    func testLoginsThatArriveWhileAnImportWritesArentAddedTwice() async throws {
        let storage = HeldWrites(), vault = Vault(storage: storage), phone = Vault(storage: MemoryVaultStorage()), key = VaultKey.generate()
        try vault.unlock(with: key); try phone.unlock(with: key)
        let importing = Task { try await vault.apply(vault.importPlan(for: read(Self.fiveLogins)), replacingConflicts: false) }
        try await eventually("writing starts") { storage.hasStarted() }
        // The first is being written right now. The others are still to come, one of them with another password.
        for (site, password) in [("site1", "pw1"), ("site2", "other"), ("site3", "pw3")] {
            let id = try phone.add(VaultEdit(sites: ["https://\(site).example"], username: "USER", password: password)).id
            try vault.receive(phone.sealed(id))
        }
        storage.letGo()
        let result = try await importing.value
        XCTAssertEqual([result.added, result.changedSince.count], [2, 1])
        XCTAssertEqual(vault.allItems.map { "\($0.title) \($0.password)" }.sorted(),
                       ["site1.example pw1", "site2.example other", "site3.example pw3", "site4.example pw4", "site5.example pw5"])
        XCTAssertEqual(Set(try storage.loadAll().map(\.id)), Set(vault.entries.map(\.id)), "Nothing extra is left on disk")
    }

    func testNotesThatOnlyTheFileHasAreNoticed() async throws {
        let storage = HeldWrites(), vault = Vault(storage: storage), phone = Vault(storage: MemoryVaultStorage()), key = VaultKey.generate()
        try vault.unlock(with: key); try phone.unlock(with: key)
        let file = try read("url,username,password,notes\nsite1.example,user,pw1,only in the file\nsite2.example,user,pw2,both")
        let importing = Task { try await vault.apply(vault.importPlan(for: file), replacingConflicts: false) }
        try await eventually("writing starts") { storage.hasStarted() }
        // The same logins come from another device, one of them without its note.
        for (site, password, notes) in [("site1", "pw1", ""), ("site2", "pw2", "both")] {
            let id = try phone.add(VaultEdit(sites: ["https://\(site).example"], username: "user", password: password, notes: notes)).id
            try vault.receive(phone.sealed(id))
        }
        storage.letGo()
        let result = try await importing.value
        XCTAssertEqual([result.added, vault.entries.count], [0, 2])
        XCTAssertTrue(result.fileHasMore)
        try vault.update(XCTUnwrap(vault.allItems.first { $0.password == "pw1" }).id, with: VaultEdit(notes: "only in the file"))
        let again = try await vault.apply(vault.importPlan(for: file), replacingConflicts: false)
        XCTAssertFalse(again.fileHasMore)
    }

    func testWhatWasSavedAtTheReviewIsCheckedAgainAtTheEnd() async throws {
        let first = "JBSWY3DPEHPK3PXP", second = "KRSXG5CTMVRXEZLU"
        let edits: [(String, (Vault, UUID) throws -> Void, Bool)] = [
            ("nothing", { _, _ in }, false),
            ("another code", { try $0.update($1, with: VaultEdit(oneTimeCode: second)) }, true),
            ("no code", { try $0.update($1, with: VaultEdit(oneTimeCode: "")) }, true),
            ("another password", { try $0.update($1, with: VaultEdit(password: "new")) }, false), // The old one is in its history.
            ("deleted", { try $0.moveToRecentlyDeleted($1) }, true)]
        for (name, edit, hasMore) in edits {
            let vault = try makeVault()
            let file = try read("url,username,password,totp\ndemo.example,sam,pw,\(first)")
            try await vault.apply(vault.importPlan(for: file), replacingConflicts: false)
            let plan = try vault.importPlan(for: file)
            XCTAssertEqual(plan.alreadySaved, 1)
            try edit(vault, XCTUnwrap(vault.entries.first).id)
            let result = try await vault.apply(plan, replacingConflicts: false)
            XCTAssertEqual(result.fileHasMore, hasMore, name)
            XCTAssertEqual(result.total, 0, name)
        }
    }

    func testNothingAboutArrivedItemsStaysAfterLockingOrImporting() async throws {
        for locks in [true, false] {
            let storage = HeldWrites(), vault = Vault(storage: storage)
            try vault.unlock(with: .generate())
            let importing = Task { try await vault.apply(vault.importPlan(for: read(Self.fiveLogins)), replacingConflicts: false) }
            try await eventually("writing starts") { storage.hasStarted() }
            try vault.add(VaultEdit(title: "Private", notes: "Text"), kind: .note)
            XCTAssertFalse(vault.arrivals.isEmpty)
            if locks {
                vault.lock()
                XCTAssertTrue(vault.arrivals.isEmpty, "Gone as soon as it's locked")
            }
            storage.letGo()
            _ = try? await importing.value
            XCTAssertTrue(vault.arrivals.isEmpty)
        }
    }

    func testLockingTwiceWaitsOnce() async throws {
        let storage = HeldWrites(), vault = Vault(storage: storage)
        try vault.unlock(with: .generate())
        let importing = Task { try await vault.apply(vault.importPlan(for: read(Self.fiveLogins)), replacingConflicts: false) }
        try await eventually("writing starts") { storage.hasStarted() }
        let clock = ContinuousClock()
        let first = clock.measure { vault.stopImports() }, again = clock.measure { vault.stopImports(); vault.lock() }
        storage.letGo()
        _ = try? await importing.value
        XCTAssertGreaterThan(first, .milliseconds(200))
        XCTAssertLessThan(again, .milliseconds(100))
    }

    func testStoppingAlsoStopsTheImportsThatWait() async throws {
        let storage = HeldWrites(), vault = Vault(storage: storage)
        try vault.unlock(with: .generate())
        let plan = try vault.importPlan(for: read(Self.fiveLogins)), other = try vault.importPlan(for: read("url,username,password\nother.example,me,pw"))
        let first = Task { try await vault.apply(plan, replacingConflicts: false) }
        try await eventually("writing starts") { storage.hasStarted() }
        let second = Task { try await vault.apply(other, replacingConflicts: false) }
        try await Task.sleep(for: .milliseconds(50))
        vault.stopImports()
        storage.letGo()
        for task in [first, second] { do { _ = try await task.value; XCTFail("It went on") } catch {} }
        XCTAssertEqual(try storage.loadAll().count, 1)
        // Asked for again, it goes ahead.
        let again = try await vault.apply(other, replacingConflicts: false)
        XCTAssertEqual(again.added, 1)
    }

    func testALoginThatChangedSinceTheReviewIsLeftAsItIs() async throws {
        let vault = try makeVault()
        var ids: [String: UUID] = [:]
        for name in ["ann", "bo", "cy", "di", "ed", "flo", "gil"] {
            ids[name] = try vault.add(VaultEdit(sites: ["https://demo.example"], username: name, password: "old")).id
        }
        let code = try XCTUnwrap(OneTimeCodeSetup("JBSWY3DPEHPK3PXP")?.link), mine = try XCTUnwrap(OneTimeCodeSetup("KRSXG5CTMVRXEZLU")?.link)
        let plan = try vault.importPlan(for: read("""
            url,username,password,totp
            demo.example,ann,new,
            demo.example,bo,new,
            demo.example,cy,new,
            demo.example,di,old,JBSWY3DPEHPK3PXP
            demo.example,ed,new,JBSWY3DPEHPK3PXP
            demo.example,flo,new,
            demo.example,gil,old,JBSWY3DPEHPK3PXP
            """))
        XCTAssertEqual([plan.conflicts.count, plan.newCodes.count], [5, 3])
        try vault.update(ids["ann"]!, with: VaultEdit(password: "newest"))
        try vault.moveToRecentlyDeleted(ids["bo"]!)
        try vault.update(ids["cy"]!, with: VaultEdit(username: "cyril"))
        try vault.update(ids["di"]!, with: VaultEdit(oneTimeCode: mine))
        try vault.update(ids["flo"]!, with: VaultEdit(password: "new"))
        try vault.moveToRecentlyDeleted(ids["gil"]!)
        let result = try await vault.apply(plan, replacingConflicts: true)
        XCTAssertEqual([result.updated, result.codes], [1, 1], "Only ed is still as it was")
        XCTAssertEqual(result.changedSince, Set(["ann", "bo", "cy", "di", "gil"].map { ids[$0]! }))
        func values(_ name: String) -> [String] { vault.item(ids[name]!).map { [$0.username, $0.password, $0.oneTimeCode] } ?? [] }
        XCTAssertEqual(values("ann"), ["ann", "newest", ""])
        XCTAssertEqual(values("bo"), ["bo", "old", ""])
        XCTAssertEqual(values("cy"), ["cyril", "old", ""])
        XCTAssertEqual(values("di"), ["di", "old", mine])
        XCTAssertEqual(values("ed"), ["ed", "new", code])
        XCTAssertEqual(values("flo"), ["flo", "new", ""])
        XCTAssertEqual(values("gil"), ["gil", "old", ""])
    }

    func testAPasskeyJoiningALoginDoesntHideAnotherChange() async throws {
        let person = VaultRequester.person(PresenceProof(verifiedAt: .now)), sender = try makeVault()
        _ = try sender.createPasskey(relyingParty: "demo.example", userName: "sam", userHandle: Data([1]), requester: person)
        for changes in [false, true] {
            let vault = try makeVault()
            let id = try vault.add(VaultEdit(sites: ["https://demo.example"], username: "sam", password: "old")).id
            var file = try read("url,username,password,totp\ndemo.example,sam,new,JBSWY3DPEHPK3PXP")
            file.passkeys = try VaultExchange.file(from: sender.exchangeExport(for: person)).passkeys
            let plan = try vault.importPlan(for: file)
            if changes { try vault.update(id, with: VaultEdit(password: "newest")) }
            let result = try await vault.apply(plan, replacingConflicts: true)
            XCTAssertEqual([result.passkeys, result.updated, result.codes, result.changedSince.count], changes ? [1, 0, 0, 1] : [1, 1, 1, 0])
            XCTAssertEqual(vault.item(id)?.password, changes ? "newest" : "new")
            XCTAssertNotNil(vault.item(id)?.passkey)
        }
    }

    func testAChangeWhileTheImportRunsIsKeptToo() async throws {
        let held = Vault(storage: MemoryVaultStorage()), other = Vault(storage: MemoryVaultStorage()), key = VaultKey.generate()
        try held.unlock(with: key); try other.unlock(with: key)
        let id = try other.add(VaultEdit(sites: ["https://demo.example"], username: "ann", password: "old")).id
        try held.receive(other.sealed(id))
        let plan = try held.importPlan(for: read("url,username,password\nnew.example,one,1\ndemo.example,ann,imported"))
        try other.update(id, with: VaultEdit(password: "from the phone"))
        let newer = try other.sealed(id)
        var received = false
        held.onChange = { if !received { received = true; try? held.receive(newer) } }
        let result = try await held.apply(plan, replacingConflicts: true)
        held.onChange = nil
        XCTAssertEqual([result.added, result.updated, result.changedSince.count], [1, 0, 1])
        XCTAssertEqual(held.item(id)?.password, "from the phone")
    }

    func testADifferentVerificationCodeIsReportedAsKeptOut() async throws {
        let vault = try makeVault()
        for name in ["ann", "bo", "cy"] {
            try vault.add(VaultEdit(sites: ["https://demo.example"], username: name, password: "pw", oneTimeCode: "otpauth://totp/Demo:\(name)?secret=KRSXG5CTMVRXEZLU&issuer=Demo"))
        }
        let plan = try vault.importPlan(for: read("""
            url,username,password,totp
            demo.example,ann,pw,JBSWY3DPEHPK3PXP
            demo.example,bo,pw,KRSXG5CTMVRXEZLU
            demo.example,cy,new,JBSWY3DPEHPK3PXP
            new.example,di,pw,JBSWY3DPEHPK3PXP
            new.example,di,pw,KRSXG5CTMVRXEZLU
            """))
        XCTAssertEqual(plan.alreadySaved, 1, "Only bo's code makes the same codes")
        XCTAssertEqual(plan.differentCodes, 3)
        XCTAssertEqual([plan.new.count, plan.conflicts.count, plan.newCodes.count], [1, 1, 0])
        try await vault.apply(plan, replacingConflicts: true)
        let saved = try XCTUnwrap(OneTimeCodeSetup("KRSXG5CTMVRXEZLU")), other = try XCTUnwrap(OneTimeCodeSetup("JBSWY3DPEHPK3PXP"))
        for item in vault.allItems {
            XCTAssertEqual(OneTimeCodeSetup(item.oneTimeCode)?.makesSameCodes(as: item.username == "di" ? other : saved), true, item.username)
        }
    }

    func testLockingWhileSavedLoginsChangeStopsThereToo() async throws {
        let vault = try makeVault()
        for index in 0..<60 { try vault.add(VaultEdit(sites: ["https://demo.example"], username: "user\(index)", password: "pw")) }
        let rows = (0..<60).map { "demo.example,user\($0),pw,JBSWY3DPEHPK3PXP" }.joined(separator: "\n")
        let plan = try vault.importPlan(for: read("url,username,password,totp\n" + rows))
        var isLocking = false
        vault.onChange = { if !isLocking { isLocking = true; Task { @MainActor in vault.lock() } } }
        do {
            _ = try await vault.apply(plan, replacingConflicts: false)
            XCTFail("It counted codes it could no longer save")
        } catch let stopped as VaultImportStopped {
            XCTAssertEqual(stopped.reason as? VaultError, .locked)
            XCTAssertLessThan(stopped.rest.savedEarlier.codes, 60)
            XCTAssertEqual(stopped.rest.savedEarlier.codes + stopped.rest.newCodes.count, 60)
        }
        vault.onChange = nil
    }

    func testApplyPreservesRepeatedRowsInTheReview() async throws {
        let vault = try makeVault()
        let record = VaultImportRecord(sites: ["example.test"], username: "user", password: "one")
        let file = VaultImportFile(format: .csv, records: [record, record], withoutPassword: 0, verificationCodes: 0, unsupported: 0)
        let plan = VaultImportPlan(file: file, new: file.records, alreadySaved: 0, conflicts: [], newCodes: [])
        let result4 = try await vault.apply(plan, replacingConflicts: false)
        XCTAssertEqual(result4, plan.changes(replacingConflicts: false))
        XCTAssertEqual(vault.entries.count, 2)
        let result5 = try await vault.apply(plan, replacingConflicts: false)
        XCTAssertEqual(result5.added, 0)
    }

    func testRetryAfterPartialCodeImportDoesNotDuplicateNewLogins() throws {
        let vault = Vault(storage: FullDuringImport(after: 1))
        try vault.unlock(with: .generate())
        let setups = try [UInt8(1), 2].map { byte in
            try XCTUnwrap(OneTimeCodeSetup(secret: Data(repeating: byte, count: 20), issuer: "Example", account: "user"))
        }
        let arrivals = try vault.codeArrivals(for: setups)
        XCTAssertThrowsError(try vault.save(arrivals)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteOutOfSpace)
        }
        let first = try XCTUnwrap(vault.entries.first)
        let result = try vault.save(arrivals)
        XCTAssertEqual(result.logins.first, first.id)
        XCTAssertEqual(result.logins.count, 2)
        XCTAssertEqual(vault.entries.count, 2)
        XCTAssertEqual(Set(vault.allItems.map(\.oneTimeCode)), Set(setups.map(\.link)))
        var copy = try vault.codeArrivals(for: [setups[0]])
        XCTAssertTrue(copy[0].isAlreadySaved)
        copy[0].destination = .newLogin
        try vault.save(copy)
        XCTAssertEqual(vault.entries.count, 3, "an explicitly requested copy still creates a login")
        try vault.save(copy)
        XCTAssertEqual(vault.entries.count, 3)
    }

    func testCSVPreservesLastPasswordAndRejectsTruncatedQuotes() throws {
        let csv = "username,password\nexample,  with spaces  "
        XCTAssertEqual(try read(csv).records.first?.password, "  with spaces  ")
        XCTAssertEqual(try VaultImporter.read(XCTUnwrap(csv.data(using: .utf16))).records.first?.password, "  with spaces  ")
        XCTAssertThrowsError(try read("username,password\nexample,\"unfinished\nother,second"))
    }

    func testFileReadStopsAtLimitAndRejectsExcessiveCSVStructure() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("username,password\nexample,first".utf8).write(to: url)
        XCTAssertEqual(try VaultImporter.read(from: url).records.first?.password, "first")
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(VaultImporter.maximumSize) + 1)
        try file.close()
        XCTAssertThrowsError(try VaultImporter.read(from: url)) {
            XCTAssertEqual($0 as? VaultImportError, .tooLarge)
        }
        let excessive = VaultImporter.maximumSize / MemoryLayout<String>.stride + 1
        XCTAssertThrowsError(try read("username,password\n" + String(repeating: ",", count: excessive))) {
            XCTAssertEqual($0 as? VaultImportError, .tooLarge)
        }
    }

    func testLargeReviewPreservesOverlapAndDistinctAccounts() async throws {
        let vault = try makeVault()
        let records = (0..<3000).map { VaultImportRecord(sites: ["site\($0).example.test"], username: "user", password: "same") }
        let duplicate = VaultImportRecord(sites: ["example.com", "site20.example.test"], username: "USER", password: "same")
        let file = VaultImportFile(format: .csv, records: records + [duplicate], withoutPassword: 0, verificationCodes: 0, unsupported: 0)
        let plan = try vault.importPlan(for: file)
        XCTAssertEqual(plan.new.count, records.count)
        XCTAssertEqual(plan.alreadySaved, 1)
        try await vault.apply(plan, replacingConflicts: false)
        let repeated = try vault.importPlan(for: file)
        XCTAssertTrue(repeated.new.isEmpty && repeated.conflicts.isEmpty)
        XCTAssertEqual(repeated.alreadySaved, records.count + 1)
    }

    func testManyLoginsForOneSiteOrNoneAreComparedQuickly() async throws {
        let vault = try makeVault()
        for site in ["", "https://one.example"] {
            let file = VaultImportFile(format: .csv, records: (0..<5_000).map {
                VaultImportRecord(sites: site.isEmpty ? [] : [site], username: "User\($0)", password: "pw\($0)")
            }, withoutPassword: 0, verificationCodes: 0, unsupported: 0)
            let result = try await vault.apply(vault.importPlan(for: file), replacingConflicts: false)
            XCTAssertEqual(result.added, 5_000)
            XCTAssertFalse(result.fileHasMore)
            let clock = ContinuousClock()
            let took = try clock.measure { XCTAssertEqual(try vault.importPlan(for: file).alreadySaved, 5_000) }
            XCTAssertLessThan(took, .seconds(2))
        }
    }

    func testASiteThatOnlyTheFileHasIsNoticed() async throws {
        let vault = try makeVault()
        try vault.add(VaultEdit(sites: ["https://one.example"], username: "sam", password: "pw"))
        let file = VaultImportFile(format: .csv, records: [VaultImportRecord(sites: ["one.example", "two.example"], username: "Sam", password: "pw")],
                                   withoutPassword: 0, verificationCodes: 0, unsupported: 0)
        let result = try await vault.apply(vault.importPlan(for: file), replacingConflicts: false)
        XCTAssertEqual(result.total, 0)
        XCTAssertTrue(result.fileHasMore)
    }

    func testCSVQuotingCommasAndLineBreaks() throws {
        let rows = try CSV.rows("a,\"b,c\",\"say \"\"hi\"\"\"\r\n\"multi\nline\",,x\n")
        XCTAssertEqual(rows, [["a", "b,c", "say \"hi\""], ["multi\nline", "", "x"]])
    }

    func testApplePasswordsExport() throws {
        let file = try read("""
        \u{FEFF}Title,URL,Username,Password,Notes,OTPAuth
        github.com (octo),https://github.com/login,octo,s3cret,"Recovery codes, in the safe",otpauth://totp/GitHub?secret=ABC
        Example,https://www.example.com/,ann,pass,,
        No password,https://nopass.example,ann,,,
        """)
        XCTAssertEqual(file.format, .applePasswords)
        XCTAssertEqual(file.records.count, 2)
        XCTAssertEqual(file.records[0].sites, ["https://github.com"])
        XCTAssertEqual(file.records[0].title, "github.com (octo)")
        XCTAssertEqual(file.records[0].notes, "Recovery codes, in the safe")
        XCTAssertEqual(file.records[1].sites, ["https://www.example.com"])
        XCTAssertEqual(file.withoutPassword, 1)
        XCTAssertEqual(file.verificationCodes, 1)
    }

    func testVerificationCodesComeInAndFillSavedLoginsThatLackOne() async throws {
        let vault = Vault(storage: MemoryVaultStorage())
        try vault.unlock(with: .generate())
        let saved = try vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "s3cret"))
        let file = try read("""
        Title,URL,Username,Password,Notes,OTPAuth
        GitHub,https://github.com,octo,s3cret,,otpauth://totp/GitHub:octo?secret=JBSWY3DPEHPK3PXP&issuer=GitHub
        Bank,https://bank.example,ann,pw,,otpauth://totp/Bank?secret=KRSXG5CTMVRXEZLUKN2XAZLSKNSWG4TFOQ
        Codes only,https://codes.example,me,,,JBSWY3DPEHPK3PXP
        Steam,https://store.steampowered.com,me,pw,,steam://ABCDEFGHIJKL
        """)
        XCTAssertEqual(file.records.count, 4)
        XCTAssertEqual(file.verificationCodes, 1, "the Steam code can't be read")
        XCTAssertTrue(file.records[2].password.isEmpty, "a login with only a code still comes in")
        let plan = try vault.importPlan(for: file)
        XCTAssertEqual(plan.newCodes.map(\.existing), [saved.id])
        XCTAssertEqual(plan.codesAdded, 3)
        try await vault.apply(plan, replacingConflicts: false)
        let me = VaultRequester.person(PresenceProof(verifiedAt: .now))
        XCTAssertTrue(vault.entry(saved.id)!.hasOneTimeCode)
        XCTAssertEqual(try vault.oneTimeCode(saved.id, for: me)?.code.count, 6)
        XCTAssertEqual(vault.entries.filter(\.hasOneTimeCode).count, 3)
        XCTAssertThrowsError(try vault.oneTimeCode(saved.id, for: .agent(id: "a"))) {
            XCTAssertEqual($0 as? VaultAccessError, .agentsCannotReadSecrets)
        }
        let page = URL(string: "https://github.com/sessions/two-factor")!
        XCTAssertEqual(vault.codeEntries(for: page).map(\.id), [saved.id])
        XCTAssertNoThrow(try vault.oneTimeCode(saved.id, for: page, requester: me))
        XCTAssertThrowsError(try vault.oneTimeCode(saved.id, for: URL(string: "https://evil.example")!, requester: me))
        XCTAssertThrowsError(try vault.oneTimeCode(saved.id, for: page, requester: .person(PresenceProof(verifiedAt: .distantPast))))
        XCTAssertThrowsError(try vault.update(saved.id, with: VaultEdit(oneTimeCode: "nope"))) {
            XCTAssertEqual($0 as? VaultError, .invalidCode)
        }
        try vault.update(saved.id, with: VaultEdit(oneTimeCode: ""))
        XCTAssertFalse(vault.entry(saved.id)!.hasOneTimeCode, "removing a code")
    }

    func testARowWithOnlyACodeNeverTakesASavedPasswordAway() async throws {
        let link = try XCTUnwrap(OneTimeCodeSetup("KRSXG5CTMVRXEZLU")?.link)
        for (savedCode, expected) in [("", OneTimeCodeSetup("JBSWY3DPEHPK3PXP")?.link), (link, link)] {
            let vault = try makeVault()
            let entry = try vault.add(VaultEdit(title: "Mine", sites: ["https://demo.example"], username: "sam", password: "saved", notes: "note", oneTimeCode: savedCode))
            // Every other field the row leaves empty stays as it is too.
            let plan = try vault.importPlan(for: read("title,url,username,password,notes,totp\n,demo.example,SAM,,,JBSWY3DPEHPK3PXP"))
            XCTAssertTrue(plan.conflicts.isEmpty && plan.new.isEmpty, "Nothing to choose between")
            XCTAssertEqual([plan.alreadySaved, plan.differentCodes], savedCode.isEmpty ? [1, 0] : [0, 1])
            XCTAssertEqual(plan.newCodes.count, savedCode.isEmpty ? 1 : 0)
            try await vault.apply(plan, replacingConflicts: true)
            let item = try XCTUnwrap(vault.item(entry.id))
            XCTAssertEqual([item.title, item.username, item.password, item.notes], ["Mine", "sam", "saved", "note"])
            XCTAssertEqual(item.sites, ["https://demo.example"])
            XCTAssertEqual(item.oneTimeCode, expected)
        }
        // The other way round, a login saved for its code gets the password.
        let vault = try makeVault()
        let entry = try vault.add(VaultEdit(sites: ["https://demo.example"], username: "sam", oneTimeCode: link))
        let plan = try vault.importPlan(for: read("url,username,password\ndemo.example,sam,new"))
        try await vault.apply(plan, replacingConflicts: true)
        XCTAssertEqual(vault.item(entry.id)?.password, "new")
        XCTAssertEqual(vault.item(entry.id)?.oneTimeCode, link)
    }

    func testChromeAndFirefoxExports() throws {
        let chrome = try read("name,url,username,password,note\naccounts.google.com,https://accounts.google.com/signin/v2,me@example.com,pw,\n")
        XCTAssertEqual(chrome.format, .chrome)
        XCTAssertEqual(chrome.records.first?.sites, ["https://accounts.google.com"])
        XCTAssertEqual(chrome.records.first?.username, "me@example.com")

        let firefox = try read("""
        "url","username","password","httpRealm","formActionOrigin","guid","timeCreated","timeLastUsed","timePasswordChanged"
        "https://www.mozilla.org","fox","pw1",,"https://www.mozilla.org","{1}","1","1","1"
        "chrome://FirefoxAccounts","fox","pw2",,,"{2}","1","1","1"
        """)
        XCTAssertEqual(firefox.format, .firefox)
        XCTAssertEqual(firefox.records.map(\.sites), [["https://www.mozilla.org"]])
        XCTAssertEqual(firefox.unsupported, 1, "a browser's own page isn't a website")
    }

    func testBitwardenCSV() throws {
        let file = try read("""
        folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp
        Work,1,login,GitHub,,,0,"https://github.com,androidapp://com.github.android",octo,pw,JBSWY3DP
        ,,note,Wi-Fi,"Router: hunter2",,0,,,,
        ,,login,App only,,,0,androidapp://com.example,me,pw,
        """)
        XCTAssertEqual(file.format, .bitwardenCSV)
        XCTAssertEqual(file.records.count, 2)
        XCTAssertEqual(file.records[0].sites, ["https://github.com"])
        XCTAssertEqual(file.records[1].kind, .note)
        XCTAssertEqual(file.records[1].notes, "Router: hunter2")
        XCTAssertEqual(file.verificationCodes, 1)
        XCTAssertEqual(file.unsupported, 1)
    }

    func testBitwardenJSON() throws {
        let file = try read("""
        {"encrypted": false, "items": [
          {"type": 1, "name": "GitHub", "notes": null, "login": {"username": "octo", "password": "pw", "totp": null,
            "uris": [{"uri": "https://github.com/session"}, {"uri": "https://gist.github.com"}]}},
          {"type": 2, "name": "Note", "notes": "text"},
          {"type": 3, "name": "Visa", "card": {}},
          {"type": 1, "name": "Passkey only", "login": {"username": "me", "password": null, "uris": []}}
        ]}
        """)
        XCTAssertEqual(file.format, .bitwardenJSON)
        XCTAssertEqual(file.records.map(\.kind), [.login, .note])
        XCTAssertEqual(file.records[0].sites, ["https://github.com", "https://gist.github.com"])
        XCTAssertEqual(file.unsupported, 1)
        XCTAssertEqual(file.withoutPassword, 1)
        XCTAssertThrowsError(try read(#"{"encrypted": true, "encKeyValidation_DO_NOT_EDIT": "x", "data": "y"}"#)) {
            XCTAssertEqual($0 as? VaultImportError, .encrypted)
        }
        XCTAssertThrowsError(try read(#"{"passwordProtected": true, "salt": "x"}"#)) {
            XCTAssertEqual($0 as? VaultImportError, .encrypted)
        }
    }

    func testUnrecognizedFiles() {
        for text in ["", "just some text", "a,b,c\n1,2,3", "{\"hello\": 1}", "Title,URL,Username,Password\n"] {
            XCTAssertThrowsError(try read(text), text)
        }
        XCTAssertThrowsError(try VaultImporter.read(Data(count: VaultImporter.maximumSize + 1))) {
            XCTAssertEqual($0 as? VaultImportError, .tooLarge)
        }
    }

    func testGenericCSVReviewAndKeepSavedDoNotReplaceThePassword() async throws {
        let vault = try makeVault()
        let entry = try vault.add(VaultEdit(sites: ["https://demo.example"], username: "sam", password: "saved"))
        let file = try read("Website,Email,Password,Comments\ndemo.example,sam,incoming,work")
        XCTAssertEqual(file.format, .csv)
        let plan = try vault.importPlan(for: file)
        XCTAssertEqual(plan.conflicts.map(\.existing), [entry.id])
        let person = VaultRequester.person(PresenceProof(verifiedAt: .now))
        XCTAssertEqual(try vault.reveal(entry.id, for: person), "saved")
        let result6 = try await vault.apply(plan, replacingConflicts: false)
        var expected = VaultImportResult(added: 0, updated: 0)
        expected.fileHasMore = true // The password that was kept out.
        XCTAssertEqual(result6, expected)
        XCTAssertEqual(try vault.reveal(entry.id, for: person), "saved")
        XCTAssertTrue(try vault.details(entry.id, for: person).passwordChanges.isEmpty)
    }

    func testBitwardenCodeCanBeTheOnlyAdditionToASavedLogin() async throws {
        let json = #"{ "items": [{"type":1,"login":{"username":"sam","password":"same","uris":[{"uri":"https://demo.example"}],"totp":"JBSWY3DPEHPK3PXP"}},{"type":4}] }"#
        let csv = "type,login_uri,login_username,login_password,login_totp\nlogin,https://demo.example,sam,same,JBSWY3DPEHPK3PXP\nidentity,,,,"
        for text in [csv, json] {
            let vault = try makeVault()
            let entry = try vault.add(VaultEdit(sites: ["https://demo.example"], username: "sam", password: "same"))
            let plan = try vault.importPlan(for: read(text))
            XCTAssertEqual(plan.file.unsupported, 1)
            XCTAssertTrue(plan.new.isEmpty && plan.conflicts.isEmpty)
            XCTAssertEqual(plan.newCodes.map(\.existing), [entry.id])
            XCTAssertFalse(try XCTUnwrap(vault.entry(entry.id)).hasOneTimeCode)
            try await vault.apply(plan, replacingConflicts: false)
            let person = VaultRequester.person(PresenceProof(verifiedAt: .now))
            XCTAssertEqual(try vault.oneTimeCodeLink(entry.id, for: person), OneTimeCodeSetup("JBSWY3DPEHPK3PXP")?.link)
            XCTAssertEqual(try vault.reveal(entry.id, for: person), "same")
        }
    }

    func testPlanSortsNewDuplicatesAndConflicts() async throws {
        let vault = try makeVault()
        let octo = try vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "old"))
        try vault.add(VaultEdit(sites: ["https://example.com"], username: "ann", password: "same"))
        let file = try read("""
        name,url,username,password
        GitHub,https://github.com,Octo,new
        Example,https://example.com,ann,same
        Example,https://example.com,ann,same
        Fresh,https://fresh.example,bo,one
        Fresh,https://fresh.example,bo,two
        """)
        let plan = try vault.importPlan(for: file)
        XCTAssertEqual(plan.new.map(\.password), ["one", "two"], "two passwords for one new account both come in")
        XCTAssertEqual(plan.alreadySaved, 2)
        XCTAssertEqual(plan.conflicts.map(\.existing), [octo.id])

        let kept = try await vault.apply(plan, replacingConflicts: false)
        var expected = VaultImportResult(added: 2, updated: 0)
        expected.fileHasMore = true // The password that was kept out.
        XCTAssertEqual(kept, expected)
        let proof = VaultRequester.person(PresenceProof(verifiedAt: .now))
        XCTAssertEqual(try vault.reveal(octo.id, for: proof), "old")
        XCTAssertEqual(try vault.importPlan(for: file).new.count, 0, "importing again adds nothing")
    }

    func testReplacingConflictsKeepsTheOldPasswordInHistory() async throws {
        let vault = try makeVault()
        let octo = try vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "old"))
        let plan = try vault.importPlan(for: read("name,url,username,password\nGitHub,https://github.com,octo,new\n"))
        let result7 = try await vault.apply(plan, replacingConflicts: true)
        XCTAssertEqual(result7, VaultImportResult(added: 0, updated: 1))
        let proof = VaultRequester.person(PresenceProof(verifiedAt: .now))
        XCTAssertEqual(try vault.reveal(octo.id, for: proof), "new")
        XCTAssertEqual(try vault.details(octo.id, for: proof).passwordChanges.count, 1)
        XCTAssertEqual(try vault.revealHistory(octo.id, at: 0, for: proof), "old")
    }

    func testDetailsAndHistoryRefuseAgentsAndStaleChecks() throws {
        let vault = try makeVault()
        let entry = try vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "a", notes: "n"))
        try vault.update(entry.id, with: VaultEdit(password: "b"))
        XCTAssertThrowsError(try vault.details(entry.id, for: .agent(id: "x")))
        XCTAssertThrowsError(try vault.revealHistory(entry.id, at: 0, for: .agent(id: "x")))
        let stale = VaultRequester.person(PresenceProof(verifiedAt: .now.addingTimeInterval(-120)))
        XCTAssertThrowsError(try vault.revealHistory(entry.id, at: 0, for: stale)) {
            XCTAssertEqual($0 as? VaultAccessError, .presenceRequired)
        }
        XCTAssertEqual(try vault.details(entry.id, for: stale).notes, "n")
    }

    func testRecordsNeverPrintSecrets() throws {
        let record = VaultImportRecord(sites: ["https://a.example"], username: "u", password: "topsecret", notes: "private")
        for text in [String(describing: record), String(reflecting: record), "\(record)"] {
            XCTAssertFalse(text.contains("topsecret"))
            XCTAssertFalse(text.contains("private"))
        }
        var dumped = ""
        dump(record, to: &dumped)
        XCTAssertFalse(dumped.contains("topsecret"))
    }
}
