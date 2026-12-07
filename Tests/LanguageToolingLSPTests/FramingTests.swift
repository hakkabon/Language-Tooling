import Foundation
import Testing
@testable import LanguageToolingLSP

struct FramingTests {
    @Test func fragmentedUTF8AndCoalescedFrames() throws {
        let body = Data("{\"text\":\"😀\"}".utf8)
        let frame = LSPFrameDecoder.encode(body)
        var decoder = LSPFrameDecoder()
        for byte in frame.dropLast() { decoder.append(Data([byte])); #expect(try decoder.next() == nil) }
        decoder.append(Data([frame.last!]) + frame)
        #expect(try decoder.next() == body)
        #expect(try decoder.next() == body)
        try decoder.finish()
    }
    @Test func invalidLengthsAndTruncationFail() throws {
        for header in ["Content-Length: -1", "Content-Length: true", "Content-Length: 999999999", "Content-Length: 0\r\nContent-Length: 1"] {
            var decoder = LSPFrameDecoder(); decoder.append(Data((header + "\r\n\r\n").utf8))
            #expect(throws: (any Error).self) { try decoder.next() }
        }
        var decoder = LSPFrameDecoder(); decoder.append(Data("Content-Length: 3\r\n\r\nx".utf8))
        #expect(try decoder.next() == nil)
        #expect(throws: (any Error).self) { try decoder.finish() }
    }
}
