import CoreGraphics
import Testing
@testable import DSHRemote

@Suite("Column fit") struct ColumnFitTests {
    private let upright = CGSize(width: 635, height: 867)
    private let sideways = CGSize(width: 867, height: 635)
    private let closed = CGSize(width: 382, height: 644)

    /// iOS lays an app out in other sizes for the app switcher while nobody sees it.
    @Test func picturesForTheAppSwitcherChangeNothing() {
        for (own, others) in [(upright, [sideways, upright]), (sideways, [closed, sideways]), (closed, [sideways, closed])] {
            var fit = ColumnFit()
            fit.measure(own, isInBackground: false)
            let before = fit
            for size in others {
                fit.measure(size, isInBackground: true)
                #expect(fit == before)
            }
        }
    }

    @Test func aRealTurnChangesTheFit() {
        var fit = ColumnFit()
        fit.measure(upright, isInBackground: false)
        #expect(fit.coversPage)
        fit.measure(sideways, isInBackground: false)
        #expect(!fit.coversPage)
    }

    /// Opened or turned while away: the size from the background counts once the app is back.
    @Test func aTurnWhileAwayCountsOnReturn() {
        var fit = ColumnFit()
        fit.measure(upright, isInBackground: false)
        fit.measure(sideways, isInBackground: true)
        #expect(fit.coversPage)
        fit.measure(sideways, isInBackground: false)
        #expect(!fit.coversPage)
    }
}
