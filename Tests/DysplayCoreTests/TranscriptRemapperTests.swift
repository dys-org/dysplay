import DysplayCore
import Testing

@Suite struct TranscriptRemapperTests {
    @Test func uneditedDocumentPassesThrough() {
        let original = TranscriptDocument(
            schemaVersion: 7, localeIdentifier: "en-GB", originalDurationMs: 2_000,
            words: [word("Hello", 100, 300), word("world!", 310, 500)],
            segments: [TranscriptSegment(text: "Hello world!", startMs: 100, endMs: 510)]
        )
        let result = TranscriptRemapper.remap(original, through: EditState(originalDurationMs: 2_000))
        #expect(result.document == original)
        #expect(result.cutBoundariesMs.isEmpty)
        #expect(result.plainText == "Hello world!")
        #expect(result.srt == SubtitleWriter.formatSRT(original))
    }

    @Test func startAndEndTrim() {
        let original = TranscriptDocument(
            schemaVersion: 7, localeIdentifier: "en-GB", originalDurationMs: 3_000,
            words: [word("before", 50, 300), word("keep", 600, 900), word("after", 2_500, 2_800)]
        )
        var edit = EditState(originalDurationMs: 3_000)
        edit.trim(startMs: 600, endMs: 2_000)
        let result = TranscriptRemapper.remap(original, through: edit)
        #expect(result.document.words == [word("keep", 0, 300)])
        #expect(result.document.originalDurationMs == 1_400)
        #expect(result.document.schemaVersion == 7)
        #expect(result.document.localeIdentifier == "en-GB")
        #expect(result.cutBoundariesMs.isEmpty)
        #expect(result.cues == [SubtitleCue(index: 1, startMs: 0, endMs: 800, text: "keep")])
    }

    @Test func middleCutsSplitSegmentsAndCues() throws {
        let original = TranscriptDocument(
            originalDurationMs: 3_000,
            words: [word("one", 450, 500), word("removed", 600, 700), word("two", 1_000, 1_450),
                    word("discard", 1_700, 1_900), word("three", 2_000, 2_100)],
            segments: [TranscriptSegment(text: "Stale text must not leak through", startMs: 450, endMs: 2_100)]
        )
        let result = remap(original, keeping: [range(0, 500), range(1_000, 1_500), range(2_000, 3_000)])
        #expect(result.document.originalDurationMs == 2_000)
        #expect(result.cutBoundariesMs == [500, 1_000])
        #expect(result.document.words == [word("one", 450, 500), word("two", 500, 950), word("three", 1_000, 1_100)])
        let segments = result.document.segments
        try #require(segments.count == 3)
        #expect(segments.map(\.text) == ["one", "two", "three"])
        #expect(segments.map(\.startMs) == [450, 500, 1_000])
        #expect(segments.map(\.endMs) == [500, 950, 1_100])
        #expect(Set(segments.map(\.id)).count == 3)
        #expect(result.plainText == "one\ntwo\nthree")
        #expect(result.cues == [
            SubtitleCue(index: 1, startMs: 450, endMs: 500, text: "one"),
            SubtitleCue(index: 2, startMs: 500, endMs: 1_000, text: "two"),
            SubtitleCue(index: 3, startMs: 1_000, endMs: 1_800, text: "three"),
        ])
        #expect(result.srt == """
            1
            00:00:00,450 --> 00:00:00,500
            one

            2
            00:00:00,500 --> 00:00:01,000
            two

            3
            00:00:01,000 --> 00:00:01,800
            three
            """)
    }

    @Test func cutInsideWordUsesTotalKeptAndLargestSingleOverlap() {
        let original = TranscriptDocument(
            originalDurationMs: 1_000,
            words: [word("clamp", 100, 500), word("drop", 350, 520), word("span", 300, 760)]
        )
        let result = remap(original, keeping: [range(0, 400), range(600, 1_000)])
        #expect(result.document.words == [word("clamp", 100, 400), word("span", 400, 560)])
        #expect(result.plainText == "clamp\nspan")
        #expect(result.cues.map(\.text) == ["clamp", "span"])
    }

    @Test func exactHalfKeptTieChoosesEarliestRangeDeterministically() {
        let original = TranscriptDocument(originalDurationMs: 1_000, words: [word("tie", 300, 700)])
        let ranges = [range(600, 1_000), range(0, 400)]
        let result = remap(original, keeping: ranges)
        #expect(result.document.words == [word("tie", 300, 400)])
        #expect(result.plainText == "tie")
        #expect(result.cues.map(\.text) == ["tie"])
        #expect(result == remap(original, keeping: ranges.reversed()))
    }

    @Test func cueDurationFitsBeforeNextCueCutAndVideoEnd() {
        let document = TranscriptDocument(
            originalDurationMs: 2_600,
            words: [word("Short.", 0, 90), word("Overlap!", 300, 790), word("Precut.", 600, 650),
                    word("Room.", 1_000, 1_010), word("End.", 2_300, 2_310)]
        )
        let cues = SubtitleWriter.buildCues(from: document, cutBoundariesMs: [0, 800, 2_600, 800])
        #expect(cues.map(\.startMs) == [0, 300, 600, 1_000, 2_300])
        #expect(cues.map(\.endMs) == [300, 600, 800, 1_800, 2_600])
        #expect(cues.map(\.index) == [1, 2, 3, 4, 5])
        #expect(SubtitleWriter.formatSRTTimestamp(3_723_004) == "01:02:03,004")
    }

    @Test func segmentOnlyUsesLargestOverlapWithoutRepeatingText() {
        let original = TranscriptDocument(
            originalDurationMs: 2_000,
            segments: [
                TranscriptSegment(text: "  The\n whole\tphrase ", startMs: 300, endMs: 1_600),
                TranscriptSegment(text: "too little", startMs: 450, endMs: 1_100),
                TranscriptSegment(text: "no overlap", startMs: 600, endMs: 800),
                TranscriptSegment(text: "zero", startMs: 200, endMs: 200),
                TranscriptSegment(text: " last ", startMs: 1_900, endMs: 2_000),
            ]
        )
        let result = remap(original, keeping: [range(0, 500), range(1_000, 2_000)])
        #expect(result.document.words.isEmpty)
        #expect(result.document.segments.map(\.id) == [original.segments[0].id, original.segments[4].id])
        #expect(result.document.segments.map(\.startMs) == [500, 1_400])
        #expect(result.document.segments.map(\.endMs) == [1_100, 1_500])
        #expect(result.plainText == "The whole phrase\nlast")
        #expect(result.cues == [
            SubtitleCue(index: 1, startMs: 500, endMs: 1_300, text: "The whole phrase"),
            SubtitleCue(index: 2, startMs: 1_400, endMs: 1_500, text: "last"),
        ])
    }

    @Test func emptyAndAllRemovedEditsProduceNoArtifacts() {
        let empty = TranscriptDocument(originalDurationMs: 1_000)
        let original = TranscriptDocument(originalDurationMs: 1_000, words: [word("removed", 0, 1_000)])
        let emptyResult = remap(empty, keeping: [range(100, 800)])
        let removed = remap(original, keeping: [])
        #expect(emptyResult.document.originalDurationMs == 700)
        #expect(removed.document.originalDurationMs == 0)
        for result in [emptyResult, removed] {
            #expect(result.document.words.isEmpty)
            #expect(result.document.segments.isEmpty)
            #expect(result.cutBoundariesMs.isEmpty)
            #expect(result.cues.isEmpty)
            #expect(result.plainText.isEmpty)
            #expect(result.srt.isEmpty)
        }
    }

    @Test func zeroLengthWordsUseEditStateEndpointConvention() {
        let original = TranscriptDocument(
            originalDurationMs: 1_000,
            words: [word("zero", 0, 0), word("cut starts", 300, 300), word("removed", 450, 450),
                    word("cut ends", 600, 600), word("clipped", 900, 1_100), word("end", 1_000, 1_000)]
        )
        let result = remap(original, keeping: [range(0, 300), range(600, 1_000)])
        #expect(result.document.words == [
            word("zero", 0, 0), word("cut ends", 300, 300), word("clipped", 600, 700), word("end", 700, 700),
        ])
        #expect(result.cues.map(\.endMs) == [300, 700])
        #expect(result.cues.map(\.text) == ["zero", "cut ends clipped end"])
        #expect(result.plainText == "zero\ncut ends clipped end")
    }

    @Test func aStandaloneWordAtVideoEndGetsAValidCue() {
        let document = TranscriptDocument(originalDurationMs: 1_000, words: [word("end", 1_000, 1_000)])
        #expect(SubtitleWriter.buildCues(from: document) == [
            SubtitleCue(index: 1, startMs: 999, endMs: 1_000, text: "end"),
        ])
    }

    @Test func whitespaceIsCleanWithoutRemovingDeliberatelyRepeatedWords() {
        let original = TranscriptDocument(
            originalDurationMs: 1_000,
            words: [word(" \tgo\r\n ", 100, 160), word("\t", 170, 180), word("go ", 190, 210)]
        )
        let result = remap(original, keeping: [range(50, 1_000)])
        #expect(result.plainText == "go go")
        #expect(result.cues.map(\.text) == ["go go"])
        #expect(SubtitleWriter.formatPlainText(original) == "go go")
    }

    private func remap(_ document: TranscriptDocument, keeping ranges: [KeptRange]) -> RemappedTranscript {
        TranscriptRemapper.remap(document, through: EditState(originalDurationMs: document.originalDurationMs, keptRanges: ranges))
    }

    private func word(_ text: String, _ startMs: Int64, _ endMs: Int64) -> TimedWord {
        TimedWord(text: text, startMs: startMs, endMs: endMs, confidence: 0.75)
    }

    private func range(_ startMs: Int64, _ endMs: Int64) -> KeptRange {
        KeptRange(startMs: startMs, endMs: endMs)
    }
}
