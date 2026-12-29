#if os(macOS) || os(Linux)
import Foundation

// Messages sent while a reply runs. A server of contract revision 4 or newer keeps them and sends
// them itself; here they are stored there, listed, taken back, and never lost on the way. An older
// server is sent nothing while a reply runs, as before.

/// Why a message is taken back: into the box to change it, to drop it, or because Stop was pressed.
enum TakeBack: Equatable { case edit, cancel, stop }

/// The wait before something is asked of the server again.
struct Pause {
    var failures = 0
    /// `uptime` before which it is not asked by itself.
    var until: TimeInterval?
    /// The server named the wait: nothing cuts it short but the user.
    var named = false
    /// A refusal of it was said.
    var told = false
}

/// A message on its way into the server's queue.
struct AddingMessage {
    enum State: Equatable {
        /// Never asked of the server, which cannot have it.
        case new
        /// A request is under way. `again`: an earlier one got no answer.
        case posting(again: Bool)
        /// The server may have it.
        case unconfirmed
        /// Stop took it back and that was refused: it stays until the user says what to do.
        case held
    }

    let id: String
    let waitsFor: String
    let text: String
    let files: [PendingFile]
    let dictated: Bool
    var state = State.new
    var takeBack: TakeBack?
    /// How a take-back that was refused had been asked for.
    var refused: TakeBack?
    var pause = Pause()
    /// Names one withdrawal to the server, the same for every repeat of it.
    var take: String?

    var tried: Bool { state != .new }
    var posting: Bool { if case .posting = state { true } else { false } }
    var unconfirmed: Bool { state == .unconfirmed || state == .held || state == .posting(again: true) }
}

/// One the server has, being taken back.
struct Withdrawal {
    var row: WaitingMessage
    var back: TakeBack
    let take: String
    /// A request is under way, or about to be.
    var asking = true
    /// An answer never came: the server may have taken it back then.
    var lost = false
    var pause = Pause()
}

/// What became of taking one back.
enum Taken { case here, elsewhere, not }

extension Account {
    /// The revision of the contract that brought the server's queue (0.99.0 has 3).
    static let waitingRevision = 4
    /// The revision that answers a repeated withdrawal with the same content.
    static let takeRevision = 5
    /// How long a chat on screen leaves held messages to the device that pressed Stop.
    static let waitingHold: TimeInterval = 2

    var queuesOnServer: Bool { pages.revision >= Self.waitingRevision }

    private func named(_ take: String) -> String? { pages.revision >= Self.takeRevision ? take : nil }

    private var zone: String { TimeZone.current.identifier }

    private func place() async -> DeviceLocation? {
        guard sendsDeviceLocation, let locate = engine.env.deviceLocation else { return nil }
        let place = await locate()
        // Turned off while it was being read.
        return sendsDeviceLocation ? place : nil
    }

    /// The rows that are not yet in the thread. Held ones are not listed: they come back to the box.
    private func unsent(_ chat: Chat, held: Bool = false) -> [WaitingMessage] {
        var rows = chat.waiting.filter { held || $0.state?.known != .held }
        guard !rows.isEmpty else { return [] }
        for message in chat.path {
            guard !rows.isEmpty else { break }
            let byID = rows.filter { $0.sentMessageId != message.id }
            if byID.count < rows.count { rows = byID; continue }
            guard message.role.known == .user, message.parentId == rows[0].waitsFor else { continue }
            // The oldest ones go as one message, their texts joined: only the whole of it hides them.
            let content = message.parts.filter { $0.type.known == .text }.compactMap(\.text).joined()
            var texts: [String] = []
            let end = rows.firstIndex { row in
                guard let text = row.text, !text.isEmpty else { return false }
                texts.append(text)
                return texts.joined(separator: "\n\n") == content
            }
            if let end { rows.removeFirst(end + 1) }
        }
        return rows
    }

    func waitingLines(_ chat: Chat) -> [LiveWaiting] {
        // The reply asks for an approval or an answer: nothing is read before that.
        let paused = approvals.contains { $0.conversationId == chat.id }
        // One whose taking back was cut off is no longer listed by the server, but its words are not
        // back either: it stays on screen until they are, unless the thread has them.
        let there = Set(chat.waiting.map(\.id))
        let lost = chat.withdrawing.values.filter { $0.lost && !there.contains($0.row.id) }.map(\.row).filter { row in
            !chat.path.contains { message in
                guard message.role.known == .user, message.parentId == row.waitsFor else { return false }
                let content = message.parts.filter { $0.type.known == .text }.compactMap(\.text).joined()
                return ("\n\n" + content + "\n\n").contains("\n\n" + (row.text ?? "") + "\n\n")
            }
        }
        var rows = unsent(chat) + lost
        if !lost.isEmpty { rows.sort { chat.place($0.id) < chat.place($1.id) } }
        var lines = rows.map { row in
            LiveWaiting(id: row.id, text: row.text ?? "", files: row.uploads.count + row.files.count,
                        busy: row.state?.known == .sending || chat.withdrawing[row.id]?.asking == true || isLeft(row.id))
        }
        let listed = Set(lines.map(\.id))
        // On their way: they can be taken back only while the server does not answer.
        let stuck = chat.adding.first { $0.state != .held }?.unconfirmed == true
        lines += chat.adding.filter { !listed.contains($0.id) }.map {
            let free = $0.state == .held || $0.takeBack == nil && stuck
            return LiveWaiting(id: $0.id, text: $0.text, files: $0.files.count,
                               busy: $0.posting || !free, unconfirmed: $0.unconfirmed)
        }
        if let item = chat.stopSending {
            lines.append(LiveWaiting(id: item.id, text: item.text, files: item.files.count, busy: true))
        }
        if paused { for i in lines.indices { lines[i].paused = true } }
        return lines
    }

    /// Words of a chat that would be gone with the app: what the server may not have. Saved as they
    /// become so, since the app may not quit cleanly. One the server may hold is saved with its id.
    func waitingTexts(_ chat: Chat) -> [UnsentText] {
        let id = chat.isNew ? nil : chat.id
        var texts = chat.adding.filter { $0.takeBack != .cancel }.map {
            UnsentText(chatID: id, text: $0.text, messageID: $0.tried ? $0.id : nil, take: $0.take)
        }
        texts += chat.withdrawing.values.sorted { chat.place($0.row.id) < chat.place($1.row.id) }
            .filter { $0.back != .cancel }.map {
                UnsentText(chatID: id, text: $0.row.text ?? "", messageID: $0.row.id, take: $0.take)
            }
        if let item = chat.stopSending { texts.append(UnsentText(chatID: id, text: item.text)) }
        return texts.filter { !$0.text.isEmpty || $0.messageID != nil }
    }

    /// Whether a message sent now waits: a reply runs, or what waited has not gone yet.
    func queuesBehind(_ chat: Chat, bare: Bool) -> Bool {
        guard queuesOnServer, chat.loaded else { return false }
        // Words the app wrote are not sent while a reply runs.
        if streaming { return !bare }
        guard !chat.stoppedHere, !unsent(chat).isEmpty || !chat.adding.isEmpty else { return false }
        // Over, stopped or failed: nothing would end it, so this goes as ever.
        let last = chat.path.last { $0.role.known == .assistant }
        return last.map { $0.status?.known != .stopped && $0.status?.known != .failed } ?? false
    }

    /// Takes a message into the queue of the open chat; the words are out of the box.
    func queue(_ text: String, _ held: [PendingFile], bare: Bool, in chat: Chat) -> Bool {
        let sending = chat.pending.values.filter { $0.problem == nil }.max { $0.order < $1.order }
        guard let waitsFor = sending?.message.replyID ?? chat.unfinished?.id
                ?? chat.path.last(where: { $0.role.known == .assistant })?.id else { return false }
        if !bare { chat.attachments = [] }
        chat.stoppedHere = false
        if !bare { chat.returned = [] }
        let dictated = !bare && dictatedIn == chat.id
        if dictated { dictatedIn = nil }
        let id = Self.newID()
        chat.written.append(id)
        chat.adding.append(AddingMessage(id: id, waitsFor: waitsFor, text: text, files: held, dictated: dictated))
        pumpWaiting(chat)
        changed()
        return true
    }

    // MARK: Adding

    /// Sends the queued messages of a chat to the server, one after another, in the order written.
    func pumpWaiting(_ chat: Chat) {
        guard !closed, chat.addingTask == nil, !chat.adding.isEmpty else { return }
        chat.addingRun += 1
        let run = chat.addingRun
        chat.addingTask = Task { [weak self] in
            await self?.addWaiting(chat)
            if chat.addingRun == run { chat.addingTask = nil }
        }
    }

    /// Does not wait out a pause between tries. A request under way is left to finish.
    private func repump(_ chat: Chat) {
        if !chat.adding.contains(where: \.posting) {
            chat.addingTask?.cancel()
            chat.addingTask = nil
        }
        pumpWaiting(chat)
    }

    /// The server answers. A pause between tries stays as it is, or an answer to one request would
    /// set off the next one at once.
    func retryWaiting() {
        for chat in chats.values {
            pumpWaiting(chat)
            repeatWithdrawals(chat)
        }
        // Files put back into a box while the server could not be reached.
        for chat in chats.values { for file in chat.attachments where file.failed != nil && file.replaces != nil { bringBack(file) } }
        for file in draftAttachments where file.failed != nil && file.replaces != nil { bringBack(file) }
        settle()
    }

    /// The network or the user is back: what waits out a pause of the app's own is tried now.
    func nudgeWaiting() {
        for chat in chats.values {
            var cut = false
            for i in chat.adding.indices where chat.adding[i].pause.until != nil && !chat.adding[i].pause.named {
                chat.adding[i].pause.until = nil
                cut = true
            }
            if cut { repump(chat) }
            for (id, taking) in chat.withdrawing where !taking.pause.named { chat.withdrawing[id]?.pause.until = nil }
            repeatWithdrawals(chat)
        }
        if !settlePause.named { settlePause.until = nil }
        settle()
    }

    /// Those not settled are asked for again until the server says what became of them, one at a
    /// time and in the order written.
    private func repeatWithdrawals(_ chat: Chat) {
        let now = pacing.uptime()
        let due = chat.withdrawing.filter { !$0.value.asking && ($0.value.pause.until ?? now) <= now }
        for (id, taking) in due.sorted(by: { chat.place($0.key) < chat.place($1.key) }) {
            _ = request(id, taking.back, in: chat, byUser: false)
        }
    }

    private static func retryAfter(_ error: any Error) -> TimeInterval? {
        if let error = error as? SignInError, case .unavailable(let wait) = error { return wait }
        return (error as? APIError)?.retryAfter
    }

    /// Notes the wait before the next try, and gives it.
    @discardableResult
    private func wait(_ pause: inout Pause, after error: (any Error)?) -> TimeInterval {
        let asked = error.flatMap(Self.retryAfter)
        let delay = pacing.delay(asked: asked, attempt: min(pause.failures, 6))
        pause.failures += 1
        pause.until = pacing.uptime() + delay
        pause.named = asked != nil
        return delay
    }

    private func addWaiting(_ chat: Chat) async {
        while !closed, !Task.isCancelled, let item = chat.adding.first(where: { $0.state != .held }) {
            if let until = item.pause.until {
                let left = until - pacing.uptime()
                if left > 0 {
                    do { try await pacing.sleep(left) } catch { return }
                    if closed || Task.isCancelled { return }
                }
                update(item.id, in: chat) { $0.pause.until = nil }
                continue
            }
            if let back = item.takeBack {
                if !(await takeBackAdding(item, back, in: chat)) { return }
                continue
            }
            if let send = chat.pending[item.waitsFor] {
                // Waits for that send to be taken: it starts this again.
                if send.problem == nil { return }
                drop(item.id, from: chat)
                giveBack(item, to: chat)
                continue
            }
            // A chat that was never made.
            if chat.isNew { drop(item.id, from: chat); giveBack(item, to: chat); continue }
            update(item.id, in: chat) { $0.state = .posting(again: $0.unconfirmed) }
            changed()
            let message = NewWaitingMessage(id: item.id, waitsFor: item.waitsFor, text: item.text,
                                            uploadIDs: item.files.compactMap(\.uploadID), dictated: item.dictated)
            let location = await place()
            let zone = zone
            let result = await attempt {
                try await self.client.addWaitingMessage(message, conversation: chat.id, timeZone: zone, location: location)
            }
            // The chat went away meanwhile, and the words with it to the new chat's box.
            guard current(item.id, in: chat) != nil else { return }
            switch result {
            case .success(let row):
                // Stop was pressed while this was on its way.
                let back = current(item.id, in: chat)?.takeBack
                drop(item.id, from: chat)
                chat.waitingFiles[item.id] = item.files
                if row.state?.known != .sent {
                    chat.waiting.removeAll { $0.id == row.id }
                    chat.waiting.append(row)
                }
                chat.epoch += 1
                changed()
                if let back, row.state?.known != .sent {
                    _ = request(row.id, back, in: chat, byUser: true)
                } else if openID == chat.id { refresh(chat) }
            case .failure(let error):
                update(item.id, in: chat) { $0.state = .unconfirmed }
                if Self.unanswered(error) {
                    _ = engine.problem(error)
                    if closed { return }
                    // Stop was pressed meanwhile: taking it back is asked for at once.
                    if current(item.id, in: chat)?.takeBack == nil {
                        update(item.id, in: chat) { self.wait(&$0.pause, after: error) }
                    }
                    changed()
                    continue
                }
                let problem = engine.problem(error)
                if closed { return }
                // The chat may have been deleted elsewhere: the read finds out, and then everything of
                // it goes to the new chat's box.
                if (error as? APIError)?.code.known == .not_found, !deletingHere.contains(chat.id) {
                    if await read(chat) == .gone { return }
                }
                guard let now = current(item.id, in: chat) else { return }
                drop(item.id, from: chat)
                if (error as? APIError)?.code.known == .gone {
                    // Another device took it back and has the words, unless this one asked for it and
                    // did not hear.
                    if let back = now.refused { finish(now, back, in: chat) }
                } else if now.takeBack == .cancel {
                    forget(now.files)
                } else {
                    giveBack(now, to: chat)
                    tell(chat, problem)
                }
                if (error as? APIError)?.code.known == .message_not_found { refresh(chat) }
                changed()
            case nil: return
            }
        }
    }

    /// The server did not say whether it took the request, or says to come back.
    static func unanswered(_ error: any Error) -> Bool {
        if let error = error as? SignInError, case .unavailable = error { return true }
        // A 404 that is not Cerea's word is a proxy's, while the server starts.
        if let error = error as? APIError {
            return error.status >= 500 || error.status == 429 || error.code == .bad_response
                || error.status == 404 && !error.named
        }
        return false
    }

    private func current(_ id: String, in chat: Chat) -> AddingMessage? { chat.adding.first { $0.id == id } }

    private func drop(_ id: String, from chat: Chat) { chat.adding.removeAll { $0.id == id } }

    private func update(_ id: String, in chat: Chat, _ change: (inout AddingMessage) -> Void) {
        guard let i = chat.adding.firstIndex(where: { $0.id == id }) else { return }
        change(&chat.adding[i])
    }

    /// Takes back one the server may or may not have. False: stop here.
    private func takeBackAdding(_ item: AddingMessage, _ back: TakeBack, in chat: Chat) async -> Bool {
        if !item.tried {
            drop(item.id, from: chat)
            finish(item, back, in: chat)
            return true
        }
        let take = item.take ?? Self.newID()
        update(item.id, in: chat) { $0.take = take; $0.state = .posting(again: $0.unconfirmed) }
        changed()
        let result = await attempt {
            try await self.client.withdrawWaitingMessage(item.id, conversation: chat.id, take: self.named(take))
        }
        guard current(item.id, in: chat) != nil else { return false }
        update(item.id, in: chat) { $0.state = .unconfirmed }
        switch result {
        case .success:
            drop(item.id, from: chat)
            finish(item, back, in: chat)
        case .failure(let error):
            let code = (error as? APIError)?.code.known
            if code == .not_found, !Self.unanswered(error) {
                // It never arrived.
                drop(item.id, from: chat)
                finish(item, back, in: chat)
            } else if code == .conflict {
                // It is being sent, or was: the server has the words.
                drop(item.id, from: chat)
                chat.waitingFiles[item.id] = item.files
                if back != .stop { tell(chat, engine.problem(error)) }
                refresh(chat)
            } else if Self.unanswered(error) {
                _ = engine.problem(error)
                if closed { return false }
                update(item.id, in: chat) { self.wait(&$0.pause, after: error) }
            } else {
                // Refused. The row is the user's again, and the queue goes on: after Stop without
                // sending this one, else by sending it under the same id.
                let problem = engine.problem(error)
                if closed { return false }
                if !item.pause.told { tell(chat, problem) }
                update(item.id, in: chat) {
                    $0.pause.told = true
                    $0.refused = back
                    if back == .stop { $0.state = .held }
                    else { $0.takeBack = nil; self.wait(&$0.pause, after: error) }
                }
            }
        case nil: return false
        }
        changed()
        return true
    }

    private func finish(_ item: AddingMessage, _ back: TakeBack, in chat: Chat) {
        if back == .cancel { forget(item.files) } else { giveBack(item, to: chat) }
        changed()
    }

    /// A message the server does not have, back into the box as it was.
    private func giveBack(_ item: AddingMessage, to chat: Chat) {
        give(item.text, item.id, to: chat, dictated: item.dictated)
        putBack(item.files, into: chat)
        changed()
    }

    /// The user deleted the chat: what would go back into its box goes with it.
    private func alive(_ chat: Chat) -> Bool { !deletingHere.contains(chat.id) && chats[chat.id] === chat }

    private func tell(_ chat: Chat, _ problem: LiveProblem) {
        if alive(chat) { engine.show(.waiting, problem) }
    }

    /// Into the chat's box, before what is typed there, in the order written whatever order the
    /// server answers in. A chat still being made has a box of its own, which moves with it.
    private func give(_ text: String, _ id: String, to chat: Chat, dictated: Bool) {
        guard !text.isEmpty, alive(chat) else { return }
        if dictated { dictatedIn = chat.id }
        let place = chat.place(id)
        let earlier = chat.returned.filter { chat.place($0.id) < place }.map(\.text)
        hand(UnsentText(chatID: chat.id, text: text, after: earlier.isEmpty ? nil : earlier.joined(separator: "\n\n")))
        chat.returned.insert((id, text), at: earlier.count)
    }

    private func hand(_ unsent: UnsentText) {
        if let takenBack = engine.env.takenBack { takenBack(unsent) } else { engine.env.returnUnsent([unsent]) }
    }

    /// Files into a box again, before those added there. Nil: the new chat's box.
    private func putBack(_ files: [PendingFile], into chat: Chat?) {
        if let chat, !alive(chat) { return forget(files) }
        for file in files {
            seat(file, in: chat)
            bringBack(file)
        }
    }

    /// The server keeps an upload for an hour: while it is ready there it is used again, and only
    /// else is the file uploaded anew. The old one is let go once the new one is ready.
    private func bringBack(_ file: PendingFile) {
        file.task?.cancel()
        file.failed = nil
        guard let old = file.replaces ?? file.uploadID else { return upload(file) }
        file.replaces = old
        file.uploadID = nil
        file.ready = false
        file.sent = 0
        file.task = Task { [weak self] in
            guard let self else { return }
            let result = await attempt { try await self.client.upload(old) }
            guard !Task.isCancelled, !file.cancelled else { return }
            switch result {
            case .success(let held) where held.state.known == .ready:
                file.uploadID = old
                file.replaces = nil
                file.ready = true
            case .failure(let error)
                where Self.unanswered(error) || ![.not_found, .gone].contains((error as? APIError)?.code.known):
                file.failed = engine.problem(error)
            case .success, .failure:
                if FileManager.default.isReadableFile(atPath: file.file.path) { upload(file) }
                else {
                    file.replaces = nil
                    file.failed = .gone
                    engine.show(.waiting, .filesNotKept)
                }
            case nil: return
            }
            changed()
        }
    }

    private func seat(_ file: PendingFile, in chat: Chat?) {
        file.returned = true
        var box = chat?.attachments ?? draftAttachments
        box.removeAll { $0 === file }
        box.insert(file, at: box.lastIndex { $0.returned }.map { $0 + 1 } ?? 0)
        if let chat { chat.attachments = box } else { draftAttachments = box }
    }

    /// The files of a message added elsewhere, read from the server.
    private func fetch(_ uploads: [WaitingUpload], into chat: Chat) {
        let folder = engine.env.pasted ?? engine.env.downloads
        chat.fetching += 1
        Task { [weak self] in
            defer { chat.fetching -= 1 }
            guard let self else { return }
            var failed = false
            for upload in uploads {
                switch await attempt({ try await self.client.uploadContent(upload.id) }) {
                case .success(let data):
                    guard alive(chat) else { return cancel(uploads: uploads.map(\.id)) }
                    let directory = URL(fileURLWithPath: folder).appendingPathComponent(UUID().uuidString)
                    let file = directory.appendingPathComponent(ChatEngine.fileName(upload.name))
                    do {
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try data.write(to: file)
                        let added = attachment(file, upload.type ?? "application/octet-stream", temporary: true)
                        added.replaces = upload.id
                        seat(added, in: chat)
                        if added.failed == nil { bringBack(added) }
                        changed()
                    } catch { failed = true }
                case .failure: failed = true
                case nil: return
                }
            }
            if failed { tell(chat, .filesNotKept) }
        }
    }

    private func forget(_ files: [PendingFile]) {
        for file in files {
            file.cancelled = true
            file.task?.cancel()
            discard(file)
            cancel(uploads: [file.uploadID, file.replaces].compactMap { $0 })
        }
    }

    // MARK: Taking back

    /// Edit or Cancel on a waiting message.
    func takeBack(_ id: String, _ back: TakeBack) {
        guard let chat = openChat, !isLeft(id) else { return }
        if let item = current(id, in: chat) {
            if item.posting { return }
            // Never asked of the server: nothing to take back there.
            if !item.tried {
                drop(id, from: chat)
                return finish(item, back, in: chat)
            }
            update(id, in: chat) { $0.takeBack = back; $0.state = .unconfirmed; $0.pause = Pause() }
            changed()
            return repump(chat)
        }
        _ = request(id, back, in: chat, byUser: true)
    }

    /// Queues the taking back of one the server has: one is asked for at a time. Nil when it is
    /// under way already, or there is none.
    private func request(_ id: String, _ back: TakeBack, in chat: Chat, byUser: Bool) -> Task<Taken, Never>? {
        if var taking = chat.withdrawing[id] {
            guard !taking.asking else { return nil }
            taking.back = back
            taking.asking = true
            taking.pause.until = nil
            if byUser { taking.pause = Pause() }
            chat.withdrawing[id] = taking
        } else {
            guard let row = chat.waiting.first(where: { $0.id == id }) else { return nil }
            chat.withdrawing[id] = Withdrawal(row: row, back: back, take: Self.newID())
        }
        chat.epoch += 1
        changed()
        let before = chat.takingChain
        let task = Task { [weak self] () -> Taken in
            await before?.value
            return await self?.withdraw(id, in: chat) ?? .not
        }
        chat.takingChain = Task { _ = await task.value }
        return task
    }

    /// The server gives what it held to one withdrawal. One that names itself is answered the same
    /// again; else, asked again after a lost answer, the server says that the message is being sent,
    /// or that it is no longer waiting, and then this device had it: the words are in what was listed.
    private func withdraw(_ id: String, in chat: Chat) async -> Taken {
        for _ in 0..<4 {
            guard !closed, let taking = chat.withdrawing[id] else { return .not }
            let result = await attempt {
                try await self.client.withdrawWaitingMessage(id, conversation: chat.id, take: self.named(taking.take))
            }
            // The chat went away meanwhile, and the words with it to the new chat's box.
            guard let now = chat.withdrawing[id] else { return .not }
            switch result {
            case .success(let content):
                chat.withdrawing[id] = nil
                chat.waiting.removeAll { $0.id == id }
                chat.epoch += 1
                finish(content, now.back, in: chat)
                if openID == chat.id { refresh(chat) }
                return .here
            case .failure(let error):
                if Self.unanswered(error) {
                    chat.withdrawing[id]?.lost = true
                    _ = engine.problem(error)
                    if closed { return .not }
                    var pause = now.pause
                    let delay = wait(&pause, after: error)
                    chat.withdrawing[id]?.pause = pause
                    // A long wait is not held in line: those asked after it would wait it out too.
                    if delay > 30 {
                        chat.withdrawing[id]?.asking = false
                        later(chat, delay)
                        changed()
                        return .not
                    }
                    changed()
                    do { try await pacing.sleep(delay) } catch { return .not }
                    continue
                }
                let code = (error as? APIError)?.code.known
                if code == .not_found {
                    chat.withdrawing[id] = nil
                    chat.waiting.removeAll { $0.id == id }
                    chat.epoch += 1
                    if now.lost { finish(now.row, now.back, in: chat) }
                    refresh(chat)
                    changed()
                    return now.lost ? .here : .elsewhere
                }
                if code == .conflict {
                    chat.withdrawing[id] = nil
                    if now.back != .stop { tell(chat, engine.problem(error)) }
                    refresh(chat)
                } else {
                    // Refused: kept, and asked again later or when the user asks.
                    if !now.pause.told { tell(chat, engine.problem(error)) }
                    var pause = now.pause
                    pause.told = true
                    let delay = wait(&pause, after: error)
                    chat.withdrawing[id]?.pause = pause
                    chat.withdrawing[id]?.asking = false
                    later(chat, delay)
                }
                changed()
                return .not
            case nil: return .not
            }
        }
        guard var pause = chat.withdrawing[id]?.pause else { return .not }
        let delay = wait(&pause, after: nil)
        chat.withdrawing[id]?.pause = pause
        chat.withdrawing[id]?.asking = false
        tell(chat, .offline)
        later(chat, delay)
        changed()
        return .not
    }

    private func later(_ chat: Chat, _ delay: TimeInterval) {
        Task { [weak self] in
            guard let self else { return }
            do { try await pacing.sleep(delay) } catch { return }
            if !closed { repeatWithdrawals(chat) }
        }
    }

    /// What was taken back: dropped, or put into the box.
    private func finish(_ content: WaitingMessage, _ back: TakeBack, in chat: Chat) {
        let uploads = content.uploads.map(\.id)
        if back == .cancel {
            let own = chat.waitingFiles.removeValue(forKey: content.id) ?? []
            forget(own)
            cancel(uploads: uploads.filter { id in !own.contains { $0.uploadID == id } })
            return changed()
        }
        // The text at once, before anything else can fail.
        give(content.text ?? "", content.id, to: chat, dictated: content.dictated == true)
        returnFiles(content, to: chat)
        changed()
    }

    private func cancel(uploads: [String]) {
        for id in uploads { Task { [client] in try? await client.cancelUpload(id) } }
    }

    private func returnFiles(_ content: WaitingMessage, to chat: Chat) {
        // Files the chat had already, which the box cannot hold.
        if !content.files.isEmpty { tell(chat, .filesNotKept) }
        if let own = chat.waitingFiles.removeValue(forKey: content.id) {
            putBack(own, into: chat)
        } else if !content.uploads.isEmpty {
            if alive(chat) { fetch(content.uploads, into: chat) } else { cancel(uploads: content.uploads.map(\.id)) }
        }
    }

    // MARK: What an earlier run left

    /// Words saved with the id of a message the server may hold: they are here until it says.
    func leftover() -> [UnsentText] {
        if left == nil, !key.isEmpty { left = engine.env.savedUnsent(key).filter { $0.messageID != nil } }
        return left ?? []
    }

    private func isLeft(_ message: String) -> Bool { leftover().contains { $0.messageID == message } }

    /// Takes back what an earlier run could not tell of: taken back or never arrived, the words go
    /// into the box; being sent, the server has them.
    func settle() {
        guard !closed, settling == nil, !leftover().isEmpty,
              settlePause.until.map({ $0 <= pacing.uptime() }) ?? true else { return }
        settling = Task { [weak self] in
            guard let self else { return }
            var failure: (any Error)?
            for item in leftover() {
                guard !closed, let message = item.messageID else { break }
                if let error = await settle(item, message) { failure = error }
            }
            settling = nil
            guard !closed, let failure else { return settlePause = Pause() }
            let delay = wait(&settlePause, after: failure)
            do { try await pacing.sleep(delay) } catch { return }
            settle()
        }
    }

    /// Nil when it is settled; else why not.
    private func settle(_ item: UnsentText, _ message: String) async -> (any Error)? {
        guard let id = item.chatID, queuesOnServer else {
            settled(item, in: item.chatID)
            return nil
        }
        var item = item
        if item.take == nil, let i = left?.firstIndex(of: item) {
            item.take = Self.newID()
            left?[i] = item
            changed()
        }
        let take = item.take ?? Self.newID()
        let result = await attempt { try await self.client.withdrawWaitingMessage(message, conversation: id, take: self.named(take)) }
        guard left?.contains(item) == true else { return nil }
        switch result {
        case .success(let content):
            settled(item, in: id, content: content)
        case .failure(let error):
            let code = (error as? APIError)?.code.known
            if Self.unanswered(error) || code != .not_found && code != .conflict {
                _ = engine.problem(error)
                return error
            }
            if code == .conflict {
                left?.removeAll { $0 == item }
                changed()
            } else {
                // Not waiting: never arrived, or taken back. Or the chat itself is gone.
                switch await attempt({ try await self.client.conversation(id) }) {
                case .success: settled(item, in: id)
                case .failure(let error):
                    if Self.unanswered(error) || (error as? APIError)?.code.known != .not_found { return error }
                    settled(item, in: nil)
                case nil: return nil
                }
            }
        case nil: return nil
        }
        return nil
    }

    private func settled(_ item: UnsentText, in id: String?, content: WaitingMessage? = nil) {
        guard left?.contains(item) == true else { return }
        left?.removeAll { $0 == item }
        if let id {
            let chat = chats[id] ?? Chat(id: id)
            chats[id] = chat
            give(content?.text ?? item.text, item.messageID ?? "", to: chat, dictated: content?.dictated == true)
            if let content { returnFiles(content, to: chat) }
        } else if !item.text.isEmpty {
            hand(UnsentText(chatID: nil, text: item.text))
        }
        changed()
    }

    // MARK: Reading

    /// The server's list of a chat, read just before its messages.
    func takeWaiting(_ rows: [WaitingMessage], in chat: Chat) {
        let listed = Set(rows.map(\.id))
        chat.note(rows.map(\.id))
        // One whose answer was lost arrived after all.
        let arrived = chat.adding.filter { listed.contains($0.id) && !$0.posting && ($0.takeBack == nil || $0.state == .held) }
        for item in arrived {
            drop(item.id, from: chat)
            chat.waitingFiles[item.id] = item.files
        }
        // Without the pause before the one that arrived is tried again.
        if !arrived.isEmpty { repump(chat) }
        chat.waiting = rows
        // What was sent needs its files no longer.
        let open = listed.union(chat.adding.map(\.id)).union(chat.withdrawing.keys)
        for (id, files) in chat.waitingFiles where !open.contains(id) {
            chat.waitingFiles[id] = nil
            files.forEach(discard)
        }
        if rows.isEmpty, chat.adding.isEmpty { chat.stoppedHere = false }
        repeatWithdrawals(chat)
        takeHeld(chat)
        pollWaiting(chat)
    }

    /// Without the feed, the list is read again while something waits, and the chat when it changed.
    /// A read that fails is made again, later each time.
    func pollWaiting(_ chat: Chat) {
        guard !feed.connected, !chat.waiting.isEmpty, openID == chat.id, chat.waitingPoll == nil else { return }
        chat.waitingPoll = Task { [weak self] in
            defer { chat.waitingPoll = nil }
            var failures = 0
            var asked: TimeInterval?
            while let self, !closed, !Task.isCancelled {
                let delay = failures == 0 ? 1.5 : max(1.5, pacing.delay(asked: asked, attempt: min(failures + 1, 6)))
                try? await pacing.sleep(delay)
                guard !Task.isCancelled, !closed, !feed.connected, openID == chat.id, chats[chat.id] === chat,
                      engine.appActive, !engine.suspended, !chat.waiting.isEmpty else { return }
                let epoch = chat.epoch
                switch await attempt({ try await self.client.waitingMessages(conversation: chat.id) }) {
                case .success(let rows):
                    asked = nil
                    if rows == chat.waiting, epoch == chat.epoch { failures = 0; takeWaiting(rows, in: chat); changed() }
                    else { failures = await read(chat) == .failed ? failures + 1 : 0 }
                case .failure(let error):
                    asked = Self.retryAfter(error)
                    failures += 1
                case nil: return
                }
            }
        }
    }

    /// Held messages are not sent by themselves: they go back into the box, of the device that
    /// pressed Stop at once, else of one that has the chat on screen.
    private func takeHeld(_ chat: Chat) {
        let held = chat.waiting.filter { $0.state?.known == .held && !isLeft($0.id) }
        guard let first = held.first else { chat.heldSince = nil; return }
        // One that is being taken back, or was refused, is seen to before those after it.
        guard chat.withdrawing[first.id] == nil, openID == chat.id, engine.appActive, !chat.takingHeld else { return }
        if !chat.stoppedHere {
            let now = pacing.uptime()
            guard let seen = chat.heldSince, seen.id == first.id, now - seen.at >= Self.waitingHold else {
                if chat.heldSince?.id == first.id { return }
                chat.heldSince = (first.id, now)
                Task { [weak self] in
                    guard let self else { return }
                    try? await pacing.sleep(Self.waitingHold)
                    if openID == chat.id { refresh(chat) }
                }
                return
            }
        }
        chat.takingHeld = true
        Task { [weak self] in
            guard let self else { return }
            var taken = false
            for row in held {
                guard let task = request(row.id, .stop, in: chat, byUser: false) else { break }
                let outcome = await task.value
                // Another device has the oldest: it takes the others too.
                if outcome != .here, !taken { break }
                taken = true
            }
            chat.takingHeld = false
            chat.heldSince = nil
            if taken {
                chat.stoppedHere = false
                if let refusal = held.compactMap(\.refusal).first { tell(chat, Self.problem(of: refusal)) }
            }
            changed()
        }
    }

    private static func problem(of refusal: WaitingMessage.Refusal) -> LiveProblem {
        switch refusal.code {
        case "model_gone": .modelGone
        case "rate_limited": .rateLimited
        case "unauthenticated": .signedOut
        default: refusal.detail.map { .server($0) } ?? .other
        }
    }

    // MARK: Stopping

    /// Stop: the server holds what it has; what it may not have is taken back.
    func stoppingWaiting(_ chat: Chat) {
        guard !chat.adding.isEmpty || !chat.waiting.isEmpty else { return }
        chat.stoppedHere = true
        for item in chat.adding where item.takeBack == nil {
            update(item.id, in: chat) { $0.takeBack = .stop; $0.pause.until = nil }
        }
        repump(chat)
    }

    /// "Stop and send": ends the reply, then sends this as an ordinary message.
    func stopAndSend(_ text: String) -> Bool {
        let held = attachments
        guard queuesOnServer, streaming, let chat = openChat, chat.loaded, chat.stopSending == nil,
              held.allSatisfy(\.ready), !text.isEmpty || !held.isEmpty else { return false }
        chat.attachments = []
        chat.returned = []
        let dictated = dictatedIn == chat.id
        let id = Self.newID()
        chat.written.append(id)
        chat.stopSending = AddingMessage(id: id, waitsFor: "", text: text, files: held, dictated: dictated)
        changed()
        Task { [weak self] in
            guard let self else { return }
            let stopped = await stopAll(chat)
            guard let item = chat.stopSending, !closed else { return }
            chat.stopSending = nil
            // Elsewhere by now, or still replying: back into the box.
            guard stopped, openID == chat.id, !streaming else {
                // One that could not be stopped has said so.
                if stopped { engine.show(.waiting, .keptInBox) }
                return giveBack(item, to: chat)
            }
            if item.dictated { dictatedIn = chat.id }
            post(item.text, item.files, to: chat)
            changed()
        }
        return true
    }

    /// Stops every reply of the chat and waits for it. False when one could not be stopped.
    private func stopAll(_ chat: Chat) async -> Bool {
        let sends = chat.pending.values.filter { $0.problem == nil }.compactMap(\.task)
        // A send on its way is named and stopped as Stop does it.
        if sends.isEmpty { stoppingWaiting(chat) } else { stopReply() }
        for send in sends { await send.value }
        let unfinished = chat.tree.all.filter { $0.role.known == .assistant && $0.isUnfinished }
        for reply in unfinished {
            guard chat.pending[reply.id] == nil else { return false }
            switch await attempt({ try await self.client.stopReply(conversation: chat.id, message: reply.id,
                                                                   lastEvent: reply.eventNumber) }) {
            case .success: break
            case .failure(let error):
                // A reply that is gone has nothing left to stop.
                if (error as? APIError)?.code.known == .not_found, !Self.unanswered(error) { break }
                engine.show(.stop, engine.problem(error))
                return false
            case nil: return false
            }
        }
        guard await ended(Set(unfinished.map(\.id)), in: chat) else { return false }
        for reply in unfinished {
            chat.followers.removeValue(forKey: reply.id)?.cancel()
            chat.drafts[reply.id] = nil
            if var held = chat.tree[reply.id] {
                held.status = Open(.stopped)
                chat.tree.insert([held])
            }
        }
        chat.epoch += 1
        refresh(chat)
        return true
    }

    /// The server takes a stop before the reply has ended, and refuses a send under it until it has.
    private func ended(_ replies: Set<String>, in chat: Chat) async -> Bool {
        guard !replies.isEmpty else { return true }
        var problem = LiveProblem.replyRunning
        // Some ten seconds.
        for _ in 0..<40 {
            switch await attempt({ try await self.client.messages(conversation: chat.id) }) {
            case .success(let page):
                if !page.items.contains(where: { replies.contains($0.id) && $0.isUnfinished }) { return true }
            case .failure(let error): problem = engine.problem(error)
            case nil: return false
            }
            do { try await pacing.sleep(0.25) } catch { return false }
            if closed { return false }
        }
        engine.show(.stop, problem)
        return false
    }

    // MARK: A chat that is gone

    /// Deleted elsewhere: the server drops what waited. Words and files go to the new chat's box,
    /// and what was typed there.
    func abandonWaiting(_ chat: Chat) {
        guard !deletingHere.contains(chat.id) else { return }
        let rows = unsent(chat, held: true).filter { chat.withdrawing[$0.id]?.back != .cancel }
        let listed = Set(chat.waiting.map(\.id))
        let taking = chat.withdrawing.values.filter { !listed.contains($0.row.id) && $0.back != .cancel }.map(\.row)
        let adding = (chat.adding.filter { !listed.contains($0.id) && $0.takeBack != .cancel })
            + [chat.stopSending].compactMap { $0 }
        // Sends that did not get through were only shown in the chat.
        let sends = chat.pending.values.filter { $0.message.mode != .retry }.sorted { $0.order < $1.order }
        let had = Set(rows.map(\.id) + taking.map(\.id) + adding.map(\.id))
        let earlier = leftover().filter { $0.chatID == chat.id }
        left?.removeAll { $0.chatID == chat.id }
        var texts = sends.map(\.message.text)
        texts += earlier.filter { !had.contains($0.messageID ?? "") }.map(\.text)
        texts += (rows + taking).compactMap(\.text)
        texts += adding.map(\.text)
        texts = texts.filter { !$0.isEmpty }

        var files: [PendingFile] = []
        var lost = sends.contains { !$0.files.isEmpty }
        for row in rows + taking {
            if let own = chat.waitingFiles[row.id] { files += own }
            else if !row.uploads.isEmpty { lost = true }
            if !row.files.isEmpty { lost = true }
        }
        files += adding.flatMap(\.files)
        let box = chat.attachments
        for send in chat.pending.values { send.task?.cancel() }
        chat.pending = [:]
        chat.attachments = []
        chat.waiting = []
        chat.adding = []
        chat.withdrawing = [:]
        chat.waitingFiles = [:]
        chat.stopSending = nil

        if !texts.isEmpty { hand(UnsentText(chatID: nil, text: texts.joined(separator: "\n\n"))) }
        engine.env.chatLost(chat.id)
        putBack(files, into: nil)
        // Not sent yet: their uploads are as they were.
        draftAttachments += box
        if lost { engine.show(.waiting, .filesNotKept) }
    }
}
#endif
