import Foundation
import Testing
@testable import WisprLocalCore

@Suite struct RealDictationShapeTests {
    @Test func asrPunctuationIsAbsorbedLocally() {
        for raw in ["I bought some apples, comma pears, comma, milk period.",
                    "I bought some apples comma, pears, comma milk period."] {
            #expect(RuleCleaner().cleanSync(raw, level: .light) == "I bought some apples, pears, milk.")
        }
        #expect(SpokenPunctuation.apply("Hello comma comma world") == "Hello, world")
        #expect(SpokenPunctuation.apply("Hello comma,, comma world") == "Hello, world")
        #expect(SpokenPunctuation.apply("Keep,, old comma next") == "Keep,, old, next")
        #expect(SpokenPunctuation.apply("Use a comma, please.") == "Use a comma, please.")
    }

    @Test func previousSentenceOnlyWithProtectedRestatement() {
        for cue in ["No wait,", "Actually,", "Sorry,", "I mean,"] {
            let raw = "Keep the receipt. Send it to Alex. \(cue) send it to Sam."
            #expect(Backtrack.apply(raw).text == "Keep the receipt. Send it to Sam.")
            let projected = AlignmentProjection.apply(input: raw, output: "Keep the receipt. Send it to Sam.", level: .light)
            #expect(projected.text == "Keep the receipt. Send it to Sam.")
        }
        #expect(RuleCleaner().cleanSync("Send it to Alex. No wait, uh send it to Sam.", level: .light) == "Send it to Sam.")
        #expect(Backtrack.apply("Ship it Friday. Actually, ship it Monday.").text == "Ship it Monday.")
        for raw in ["Don't send it to Alex. Actually, send it to Sam.",
                    "Send 5 copies to Alex. Sorry, send copies to Sam.",
                    "Pay Bob 500 dollars on Friday. Email the team, actually email the board.",
                    "Send it to Alex. Actually, email it to Sam."] {
            #expect(Backtrack.apply(raw).text == raw)
        }
        let raw = "Keep this. Send it to Alex. Scratch that. Send it to Sam."
        #expect(RuleCleaner().cleanSync(raw, level: .light) == "Keep this. Send it to Sam.")
        #expect(AlignmentProjection.apply(input: raw, output: "Keep this. Send it to Sam.", level: .light).text == "Keep this. Send it to Sam.")
    }

    @Test func promptEchoFallsBackWithMeasuredLatency() async {
        let context = CleanupContext(preceding: "Prior release notes discuss testing and deployment after lunch.", spellings: ["SwiftUI"])
        for candidate in ["```json\n{}\n```", "{dictation: text}", "Spellings to keep: SwiftUI", "Prior release notes discuss testing and deployment after lunch."] {
            let result = await FoundationModelsCleaner(gate: .alwaysCall, model: FakeCleanupModel(.reply(candidate)))
                .cleanDetailed("I I need the report today.", level: .light, context: context)
            #expect(result.verdict == "llm-echo" && result.text == "I need the report today.")
            #expect(result.modelMs != nil && result.candidate == candidate)
            #expect(result.llmChangedWords == nil)
        }
        #expect(!FoundationModelsCleaner.isEcho("I need the report today.", context: context))
        #expect(FoundationModelsCleaner.isEcho("release notes discuss testing and deployment", context: context))
    }

    @Test func variantsCoverEveryOriginal() throws {
        let cases = try SmartCleanupCase.load()
        #expect(cases.count == 94)
        #expect(cases.allSatisfy { !$0.parakeet.isEmpty && $0.parakeetModel.count == 2 })
    }
}
