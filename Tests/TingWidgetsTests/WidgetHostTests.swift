import Foundation
import Testing
import TingWidga
@testable import ting_widgets

@Suite struct WidgetHostTests {
    @Test func controlFramesAreBoundedAndOrdered() throws {
        var decoder = WidgetControlChannel.Decoder()
        var response = WidgetBadgeResponse(badgeRequest: UUID())
        response.values = ["com.apple.mail": Data("{}".utf8)]
        func frame(_ command: WidgetCommand) throws -> Data {
            try JSONEncoder().encode(command) + Data([10])
        }
        let commands: [WidgetCommand] = [
            .badges(response), .retry(id: "weather"), .hidden(ids: ["copy", "widga"]),
            .reload(maxTimeout: 300, retryBuilds: true), .refreshApprovals,
            .disabled(ids: ["a"], suppressedFailures: ["b"])
        ]
        for command in commands {
            let data = try frame(command)
            #expect(decoder.append(data) == [command])
        }
        for invalid in [Data("{\"retry\":{}}\n".utf8), try frame(.retry(id: "")), try frame(.reload(maxTimeout: 0))] {
            #expect(decoder.append(invalid).isEmpty)
        }
        let edit = try frame(.editing(enabled: true))
        let reload = try frame(.reload(maxTimeout: 300))
        #expect(decoder.append(edit.prefix(8)).isEmpty)
        #expect(decoder.append(edit.dropFirst(8) + reload) == [.editing(enabled: true), .reload(maxTimeout: 300)])
        #expect(decoder.append(Data(repeating: 32, count: 65537)).isEmpty)
        #expect(decoder.append(edit + reload) == [.reload(maxTimeout: 300)])
    }

    @Test func widthIgnoresTwoPhysicalPixelsOfShrinkJitter() {
        #expect(WidgetSizing.stableWidth(proposed: 99, current: 100, scale: 2) == 100)
        #expect(WidgetSizing.stableWidth(proposed: 98.9, current: 100, scale: 2) == 98.9)
        #expect(WidgetSizing.stableWidth(proposed: 100.5, current: 100, scale: 2) == 100.5)
        #expect(WidgetSizing.stableWidth(proposed: 98, current: 100, scale: 1) == 100)
    }
}
