import NeoMacCore
import Testing

// SPEC.md WIN-4, FONT-6, PROC-4: when a window tells its server what size fits.

private typealias Size = GridSizeReporter.Size

private func size(_ columns: Int, _ rows: Int) -> Size { Size(columns: columns, rows: rows) }

@Test func beforeTheAttachIsSentAChangeOfSizeIsNeitherSentNorKept() {
  var reporter = GridSizeReporter()
  reporter.connected()
  // The window is resized twice while the calls before the attach are being made.
  #expect(reporter.fits(size(100, 30)) == nil)
  #expect(reporter.fits(size(90, 28)) == nil)
  // The attach carries what fits when it is sent, and nothing is owed for the two above.
  reporter.willAttach(with: size(90, 28))
  #expect(reporter.fits(size(90, 28)) == nil)
  #expect(reporter.didAttach(fitting: size(90, 28)) == nil)
}

@Test func onceTheAttachIsSentEachChangeIsSentOnce() {
  var reporter = GridSizeReporter()
  reporter.connected()
  reporter.willAttach(with: size(80, 24))
  // While nvim_ui_attach has not returned, as while a configuration is asking something.
  #expect(reporter.fits(size(80, 24)) == nil)
  #expect(reporter.fits(size(100, 30)) == size(100, 30))
  #expect(reporter.fits(size(100, 30)) == nil)
  #expect(reporter.fits(size(80, 24)) == size(80, 24))
}

@Test func whatFitsWhenTheAttachReturnsIsSentIfTheServerWasNotToldIt() {
  var reporter = GridSizeReporter()
  reporter.connected()
  reporter.willAttach(with: size(80, 24))
  #expect(reporter.didAttach(fitting: size(81, 24)) == size(81, 24))
  #expect(reporter.fits(size(81, 24)) == nil)
  #expect(reporter.fits(size(82, 24)) == size(82, 24))
}

@Test func aRequestMadeWhileTheAttachWasOnItsWayIsRepeatedWhenTheAttachReturns() {
  // It may have reached the server before the attach and been refused.
  var reporter = GridSizeReporter()
  reporter.connected()
  reporter.willAttach(with: size(80, 24))
  #expect(reporter.fits(size(100, 30)) == size(100, 30))
  #expect(reporter.didAttach(fitting: size(100, 30)) == size(100, 30))
  #expect(reporter.fits(size(100, 30)) == nil)

  // Even when what fits is back to what the attach asked for: the request in between may
  // have been carried out, and then the server has the other size.
  var back = GridSizeReporter()
  back.connected()
  back.willAttach(with: size(80, 24))
  #expect(back.fits(size(100, 30)) == size(100, 30))
  #expect(back.fits(size(80, 24)) == size(80, 24))
  #expect(back.didAttach(fitting: size(80, 24)) == nil)
  var away = GridSizeReporter()
  away.connected()
  away.willAttach(with: size(80, 24))
  #expect(away.fits(size(100, 30)) == size(100, 30))
  #expect(away.didAttach(fitting: size(80, 24)) == size(80, 24))
}

@Test func aNewConnectionStartsWithNothingSentAndNothingOwed() {
  var reporter = GridSizeReporter()
  reporter.connected()
  reporter.willAttach(with: size(80, 24))
  #expect(reporter.didAttach(fitting: size(80, 24)) == nil)
  #expect(reporter.fits(size(100, 30)) == size(100, 30))
  // The server is replaced (PROC-6, PROC-7). What the old one was told says nothing
  // about the new one, and a change before the new attach is again not sent.
  reporter.connected()
  #expect(reporter == GridSizeReporter())
  #expect(reporter.fits(size(120, 40)) == nil)
  reporter.willAttach(with: size(120, 40))
  #expect(reporter.didAttach(fitting: size(120, 40)) == nil)
  // The size the old server was told last is sent to the new one when it is what fits.
  #expect(reporter.fits(size(100, 30)) == size(100, 30))
}
