import Foundation
import NvimTestSupport
import NvimUI
import Testing

private func bellEvents(_ range: Range<Int>) -> [QueuedUIEvent] {
  range.map { QueuedUIEvent(generation: $0, event: .bell) }
}

@Test func eventsAreDrainedInTheOrderTheyWereAppended() {
  let queue = UIEventQueue()
  queue.append(QueuedUIEvent(generation: 1, event: .titleChanged("a")))
  queue.append(QueuedUIEvent(generation: 1, event: .bell))
  queue.append(QueuedUIEvent(generation: 2, event: .restart(address: "x")))
  #expect(queue.count == 3)
  #expect(
    queue.drain() == [
      QueuedUIEvent(generation: 1, event: .titleChanged("a")),
      QueuedUIEvent(generation: 1, event: .bell),
      QueuedUIEvent(generation: 2, event: .restart(address: "x")),
    ])
  #expect(queue.drain().isEmpty)
}

@Test func aFullQueueBlocksTheAppenderAndLosesNothing() async {
  // The consumer is stalled while 10,000 events arrive.
  let queue = UIEventQueue(capacity: 4096)
  let finished = Locked(false)
  let waits = Locked(0)
  let producer = Thread {
    for event in bellEvents(0..<10_000) {
      queue.append(event, aboutToWait: { waits.update { $0 += 1 } })
    }
    finished.update { $0 = true }
  }
  producer.start()

  #expect(await eventually { queue.count == 4096 && waits.value > 0 })
  try? await Task.sleep(for: .milliseconds(50))
  #expect(queue.count == 4096)
  #expect(!finished.value)

  // Draining resumes: every event comes out, once, in order.
  var drained: [QueuedUIEvent] = []
  let deadline = ContinuousClock.now + .seconds(10)
  while drained.count < 10_000 && ContinuousClock.now < deadline {
    let batch = queue.drain()
    #expect(batch.count <= 4096)
    drained.append(contentsOf: batch)
    if batch.isEmpty { try? await Task.sleep(for: .milliseconds(1)) }
  }
  #expect(drained == bellEvents(0..<10_000))
  #expect(await eventually { finished.value })
}

@Test func shuttingDownReleasesABlockedAppenderAndDropsLaterEvents() async {
  let queue = UIEventQueue(capacity: 2)
  let results = Locked<[Bool]>([])
  let producer = Thread {
    for event in bellEvents(0..<3) {
      let accepted = queue.append(event)
      results.update { $0.append(accepted) }
    }
  }
  producer.start()
  #expect(await eventually { results.value.count == 2 })
  queue.shutDown()
  #expect(await eventually { results.value.count == 3 })
  #expect(results.value == [true, true, false])
  #expect(queue.append(QueuedUIEvent(generation: 9, event: .bell)) == false)
}
