import Foundation

/// No control authority here. Correlate one VAD item to one complete reply.
/// A new utterance, link reset or timeout invalidates the prior offer.
@MainActor final class OmniChannel {
    static let shared = OmniChannel()
    struct Candidate: Sendable {
        let proposal: OmniProposal
        let image: Data
        let item: String
    }

    private(set) var item: String?
    private var frame: Data?
    private var committed = false
    private var responseID: String?
    private var stream: AsyncStream<Candidate>?
    private var signal: AsyncStream<Candidate>.Continuation?
    private var expiry: Task<Void, Never>?

    func reset() {
        expiry?.cancel()
        expiry = nil
        signal?.finish()
        signal = nil
        stream = nil
        item = nil
        frame = nil
        committed = false
        responseID = nil
    }

    func begin(_ id: String) {
        reset()
        item = id
        let pair = AsyncStream<Candidate>.makeStream(bufferingPolicy: .bufferingNewest(1))
        stream = pair.stream
        signal = pair.continuation
        expire(in: 25)
    }

    private func expire(in seconds: Int) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.reset() }
        }
    }

    func sent(_ raw: Data, for id: String) {
        if item == id && !committed { frame = raw }
    }

    func offer(for id: String) -> AsyncStream<Candidate>? {
        guard id == item, frame != nil else { return nil }
        defer { stream = nil }
        return stream
    }

    func observe(_ json: [String: Any]) {
        guard let item, let type = json["type"] as? String else { return }
        let response = json["response"] as? [String: Any]
        switch type {
        case "input_audio_buffer.committed":
            guard !committed, json["item_id"] as? String == item else { reset(); return }
            committed = true
            expire(in: 5)
        case "response.created":
            guard committed, responseID == nil, let id = response?["id"] as? String, !id.isEmpty else {
                reset()
                return
            }
            responseID = id
        case "response.done":
            guard let responseID, let response, response["id"] as? String == responseID else { return }
            if let frame, let proposal = OmniProposal.parse(response) {
                signal?.yield(Candidate(proposal: proposal, image: frame, item: item))
            }
            signal?.finish()
            signal = nil
        default: break
        }
    }
}
