import AppKit
import Testing
@testable import Arnuo

/// Fitting the saved window frame to the screen
@Suite("Window frame")
struct WindowFrameTests {
    let minSize = NSSize(width: 960, height: 668)
    let screen = NSRect(x: 0, y: 0, width: 1440, height: 875)

    @Test("A frame that fits is restored as it was")
    func fittingFrameIsKept() {
        let saved = NSRect(x: 100, y: 50, width: 1100, height: 788)
        #expect(WindowConfigurator.fittedFrame(saved, minSize: minSize, in: screen) == saved)
    }

    @Test("A frame smaller than the minimum is enlarged, keeping the top edge")
    func smallFrameIsEnlarged() {
        let saved = NSRect(x: 100, y: 100, width: 800, height: 600)
        let fitted = WindowConfigurator.fittedFrame(saved, minSize: minSize, in: screen)
        #expect(fitted.size == minSize)
        #expect(fitted.maxY == saved.maxY)
        #expect(fitted.minX == 100)
    }

    @Test("A frame larger than the screen is shrunk to the screen")
    func largeFrameIsShrunk() {
        let saved = NSRect(x: 200, y: -100, width: 1800, height: 1100)
        let fitted = WindowConfigurator.fittedFrame(saved, minSize: minSize, in: screen)
        #expect(fitted == screen)
    }

    @Test("A frame partly off the screen is moved onto it")
    func offScreenFrameIsMoved() {
        let saved = NSRect(x: 900, y: 400, width: 1100, height: 788)
        let fitted = WindowConfigurator.fittedFrame(saved, minSize: minSize, in: screen)
        #expect(fitted.size == saved.size)
        #expect(screen.contains(fitted))
    }

    @Test("On a screen smaller than the minimum, the minimum size is kept at the top left of the screen")
    func screenSmallerThanMinimum() {
        let small = NSRect(x: 0, y: 0, width: 900, height: 600)
        let fitted = WindowConfigurator.fittedFrame(NSRect(x: 50, y: 50, width: 1000, height: 700),
                                                    minSize: minSize, in: small)
        #expect(fitted.size == minSize)
        #expect(fitted.minX == small.minX)
        #expect(fitted.maxY == small.maxY)
    }
}
