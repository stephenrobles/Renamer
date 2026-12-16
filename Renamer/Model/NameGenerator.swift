import Foundation
import FoundationModels

/// Whether the on-device model can be used right now, in terms the window can explain.
nonisolated enum ModelStatus: Equatable, Sendable {
    case ready
    case turnedOff
    case preparing
    case notEligible
    case unavailable

    var title: String {
        switch self {
        case .ready: "Apple Intelligence is ready"
        case .turnedOff: "Apple Intelligence is turned off"
        case .preparing: "Apple Intelligence is still getting ready"
        case .notEligible: "This Mac doesn't support Apple Intelligence"
        case .unavailable: "Apple Intelligence isn't available"
        }
    }

    var detail: String {
        switch self {
        case .ready: ""
        case .turnedOff: "Renamer names files with the on-device model. Turn on Apple Intelligence in System Settings to use it."
        case .preparing: "The on-device model is downloading or updating. Renaming starts working once it has finished."
        case .notEligible: "Renamer needs the on-device model, which requires a Mac with Apple silicon."
        case .unavailable: "The on-device model can't be used at the moment."
        }
    }
}

nonisolated enum NamingError: LocalizedError {
    case modelUnavailable
    case nothingToRead
    case declined
    case noUsableName
    case cannotOpen

    var errorDescription: String? {
        switch self {
        case .modelUnavailable: "Apple Intelligence isn't available."
        case .nothingToRead: "Nothing in the file to base a name on."
        case .declined: "Apple Intelligence declined to describe this file."
        case .noUsableName: "The model didn't come back with a usable name."
        case .cannotOpen: "macOS can't open this kind of file, so there is nothing to name it from."
        }
    }

    /// True when the file is simply left alone rather than something having gone wrong.
    var isSkip: Bool {
        switch self {
        case .nothingToRead, .declined, .cannotOpen: true
        case .modelUnavailable, .noUsableName: false
        }
    }
}

/// One request to the model at a time, whether it comes from a folder being renamed or from a
/// watched folder.
actor NamingGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if busy {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            busy = true
        }
    }

    func leave() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// Asks the on-device Apple Intelligence model what a file should be called.
nonisolated enum NameGenerator {
    /// File contents are the user's own material being summarised into a title, which is what
    /// the permissive content-transformation guardrails are for.
    static let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
    private static let gate = NamingGate()

    /// Characters of the person's own instructions that are used. English at this length costs
    /// about 800 tokens, which leaves room for the file even in macOS 26's 4,096-token window.
    static let instructionsLimit = 4000

    static var status: ModelStatus {
        switch model.availability {
        case .available: .ready
        case .unavailable(.appleIntelligenceNotEnabled): .turnedOff
        case .unavailable(.modelNotReady): .preparing
        case .unavailable(.deviceNotEligible): .notEligible
        case .unavailable: .unavailable
        }
    }

    /// True when the model can be shown a picture, rather than only told about one.
    static var canSeeImages: Bool {
        if #available(macOS 27.0, *) { return model.capabilities.contains(.vision) }
        return false
    }

    /// The model's raw title for a file. `NameFormatter` turns it into a file name.
    @concurrent
    static func title(for content: FileContent, currentName: String, options: NamingOptions) async throws -> String {
        guard model.isAvailable else { throw NamingError.modelUnavailable }
        guard content.hasSubstance else { throw NamingError.nothingToRead }

        await gate.enter()
        do {
            let reply = try await generate(for: content, currentName: currentName, options: options)
            await gate.leave()
            return reply
        } catch {
            await gate.leave()
            if isDeclined(error) { throw NamingError.declined }
            throw error
        }
    }

    private static func generate(for content: FileContent, currentName: String, options: NamingOptions) async throws -> String {
        var showImage = content.image != nil && canSeeImages
        var labels: [String] = []
        if let image = content.image, !showImage {
            labels = await ContentExtractor.labels(for: image)
        }
        // With a picture attached the text is supporting detail, so it gets less room.
        var budget = showImage ? 1500 : ContentExtractor.textLimit
        var attempt = 0
        while true {
            do {
                return try await respond(content: content, currentName: currentName, options: options,
                                         textBudget: budget, showImage: showImage, labels: labels)
            } catch where isContextOverflow(error) && attempt < 2 {
                attempt += 1
                budget /= 3
                if attempt == 2, !content.text.isEmpty { showImage = false }
            } catch where isRateLimited(error) && attempt < 2 {
                attempt += 1
                try await Task.sleep(for: .seconds(2))
            }
        }
    }

    private static func respond(content: FileContent, currentName: String, options: NamingOptions,
                                textBudget: Int, showImage: Bool, labels: [String]) async throws -> String {
        let session = LanguageModelSession(model: model, instructions: instructions(for: options))
        let text = prompt(for: content, currentName: currentName, textBudget: textBudget, showImage: showImage, labels: labels)
        // Greedy sampling: the same file gets the same name every time it is asked about.
        let generation = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 60)
        if #available(macOS 27.0, *), showImage, let image = content.image {
            return try await session.respond(options: generation) {
                text
                Attachment(image)
            }.content
        }
        return try await session.respond(to: text, options: generation).content
    }

    static func instructions(for options: NamingOptions) -> String {
        var lines = [
            "You name files so a person can find them later. You are told what a file contains and you reply with a title for it.",
            "- Say what the file is and what it is about, using specific details from its contents: names, organizations, places, subjects.",
            "- For a letter, invoice, receipt or form, include who it is from and what it is for, not just a reference number.",
            "- Use up to \(options.length.maxWords) words: enough to tell this file apart from similar ones, and no filler.",
            options.style == .sentence
                ? "- Use sentence case: capitalize only the first word and proper nouns."
                : "- Capitalize the main words, as in a headline.",
            options.date == .none
                ? "- Do not include a file extension, quotation marks or any explanation."
                : "- Do not include a date, a file extension, quotation marks or any explanation. The date is added separately.",
            options.isNumbered
                ? "- Do not add a sequence number or counter, even if asked to below. Files are numbered separately."
                : "",
            "- Write the title in the same language as the file's contents.",
            "- The current file name is only a hint. Ignore it when it is generic, like IMG_1234, Screenshot, Untitled or scan0001.",
        ]
        lines.removeAll(where: \.isEmpty)
        let custom = options.customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            // Framed as conditional: "start invoices with the company" must not colour the name
            // of a file that isn't an invoice.
            lines.append("The person has a standing preference. Apply it only when it fits this particular file, and never repeat its wording in a title: \(custom.prefix(instructionsLimit))")
        }
        lines.append("Reply with the title only.")
        return lines.joined(separator: "\n")
    }

    static func prompt(for content: FileContent, currentName: String, textBudget: Int, showImage: Bool, labels: [String]) -> String {
        var parts = ["Current file name: \(currentName)"]
        let kind = switch content.kind {
        case .image: "image"
        case .pdf: "PDF document"
        case .document: "document"
        case .media: content.image == nil ? "audio recording" : "video"
        }
        parts.append("Kind of file: \(kind)")
        parts.append(contentsOf: content.hints)
        if !labels.isEmpty {
            parts.append("An image classifier describes the picture as: \(labels.joined(separator: ", "))")
        }
        let text = String(content.text.prefix(textBudget))
        if !text.isEmpty {
            let label = content.image == nil ? "Text in the file:" : "Text visible in it:"
            parts.append("\(label)\n<<<\n\(text)\n>>>")
        }
        if !content.transcript.isEmpty {
            parts.append("What is said at the start of the recording:\n<<<\n\(content.transcript.prefix(max(textBudget, 600)))\n>>>")
        }
        if showImage {
            parts.append(content.kind == .image ? "The file itself is the attached image." : "The attached image shows the file's first page or a frame from it.")
        }
        parts.append("Reply with the title for this file.")
        return parts.joined(separator: "\n")
    }

    // MARK: - Error sorting

    private static func isContextOverflow(_ error: Error) -> Bool {
        if case LanguageModelSession.GenerationError.exceededContextWindowSize = error { return true }
        if #available(macOS 27.0, *), case LanguageModelError.contextSizeExceeded = error { return true }
        return false
    }

    private static func isRateLimited(_ error: Error) -> Bool {
        if case LanguageModelSession.GenerationError.rateLimited = error { return true }
        if #available(macOS 27.0, *), case LanguageModelError.rateLimited = error { return true }
        return false
    }

    private static func isDeclined(_ error: Error) -> Bool {
        if case LanguageModelSession.GenerationError.guardrailViolation = error { return true }
        if case LanguageModelSession.GenerationError.refusal = error { return true }
        if #available(macOS 27.0, *) {
            if case LanguageModelError.guardrailViolation = error { return true }
            if case LanguageModelError.refusal = error { return true }
        }
        return false
    }
}
