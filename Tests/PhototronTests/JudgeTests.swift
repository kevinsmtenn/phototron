import Testing
@testable import Phototron

@Suite("Judge scoring")
struct JudgeTests {
    let w = Judge.defaultWeights

    @Test func perfectPhotoScores100() {
        #expect(Judge.score([1, 1, 1, 1, 0, 0], weights: w) == 100)
    }

    @Test func emptyVectorScoresZero() {
        #expect(Judge.score([0, 0, 0, 0, 0, 0], weights: w) == 0)
    }

    @Test func bystandersLowerTheScore() {
        let clean = Judge.score([0.8, 0.8, 0.8, 0.8, 0, 0], weights: w)
        let crowded = Judge.score([0.8, 0.8, 0.8, 0.8, 0, 1], weights: w)
        #expect(crowded < clean)
    }

    @Test func familiarFacesRaiseTheScore() {
        let strangers = Judge.score([0.6, 0.6, 0.6, 0.6, 0, 0], weights: w)
        let friends = Judge.score([0.6, 0.6, 0.6, 0.6, 1, 0], weights: w)
        #expect(friends > strangers)
    }

    @Test func scoreIsClamped() {
        #expect(Judge.score([1, 1, 1, 1, 1, 0], weights: w) == 100)
        #expect(Judge.score([0, 0, 0, 0, 0, 1], weights: w) == 0)
    }

    @Test func badWeightsFallBackToDefaults() {
        let v: [Double] = [0.5, 0.7, 0.3, 0.9, 0, 0]
        #expect(Judge.score(v, weights: [1, 2]) == Judge.score(v, weights: w))
    }

    @Test func malformedVectorScoresZero() {
        #expect(Judge.score([1, 1], weights: w) == 0)
    }

    @Test func highestScoreIsPicked() {
        #expect(Judge.pick(scores: [40, 90, 70], favorites: [false, false, false]) == 1)
    }

    @Test func favoriteBeatsHigherScore() {
        #expect(Judge.pick(scores: [40, 90, 70], favorites: [true, false, false]) == 0)
    }

    @Test func bestFavoriteWinsAmongFavorites() {
        #expect(Judge.pick(scores: [40, 90, 70], favorites: [true, false, true]) == 2)
    }

    @Test func tieKeepsTheEarliest() {
        #expect(Judge.pick(scores: [80, 80], favorites: [false, false]) == 0)
    }

    @Test func pickOnEmptyIsZero() {
        #expect(Judge.pick(scores: [], favorites: []) == 0)
    }

    @Test(arguments: [(0.0, 55), (-10.0, 50), (5.0, 70), (100.0, 97)])
    func confidenceFromGap(gap: Double, expected: Int) {
        #expect(Judge.confidence(gap: gap) == expected)
    }
}
