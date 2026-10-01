import Foundation

protocol ApplicationClock {
    var now: Date { get }
}

struct SystemApplicationClock: ApplicationClock {
    var now: Date { Date() }
}
