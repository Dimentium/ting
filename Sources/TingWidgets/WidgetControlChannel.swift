import AppKit
import Darwin
import TingWidga

/// Only the owning Ting process supplies control messages.
@MainActor final class WidgetControlChannel {
    struct Decoder {
        private var buffer = Data()
        private var skipping = false

        mutating func append(_ data: Data) -> [WidgetCommand] {
            var commands = [WidgetCommand]()
            for byte in data {
                if byte == 10 {
                    if !skipping, let command = decode() { commands.append(command) }
                    buffer.removeAll(keepingCapacity: true)
                    skipping = false
                } else if !skipping && buffer.count == WidgetCommand.byteLimit {
                    NSLog("Widga discarded a control message larger than 64 KiB")
                    skipping = true
                } else if !skipping {
                    buffer.append(byte)
                }
            }
            return commands
        }

        private func decode() -> WidgetCommand? {
            guard let command = try? JSONDecoder().decode(WidgetCommand.self, from: buffer) else { return nil }
            switch command {
            case .reload(let limit, _) where !(1...86400).contains(limit): return nil
            case .retry(let id) where id.isEmpty: return nil
            default: return command
            }
        }
    }

    private let source: DispatchSourceRead
    private var decoder = Decoder()

    init(receive: @escaping (WidgetCommand) -> Void) {
        let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .global(qos: .utility))
        source = input
        input.setEventHandler { [weak self, weak input] in
            var bytes = [UInt8](repeating: 0, count: 4096)
            let count = read(STDIN_FILENO, &bytes, bytes.count)
            if count < 0 && (errno == EINTR || errno == EAGAIN) { return }
            guard count > 0 else {
                input?.cancel()
                DispatchQueue.main.async { NSApp.terminate(nil) }
                return
            }
            let data = Data(bytes.prefix(count))
            // Drain one chunk at a time so a busy UI applies backpressure to Ting.
            DispatchQueue.main.sync { [weak self] in
                guard let self else { return }
                for command in self.decoder.append(data) { receive(command) }
            }
        }
        input.resume()
    }

    func stop() { source.cancel() }
}
