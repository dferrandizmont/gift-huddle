import CryptoKit
import Foundation
import XCTest
@testable import Runner

class RunnerTests: XCTestCase {

  func testMatchesTheStoredPinVector() {
    let salt = Data([0xff, 0x00, 0x80, 0x01, 0x7f, 0x00, 0xff, 0xee])
    let expected = Data([
      0xfe, 0x0f, 0x38, 0x87, 0xa1, 0x97, 0xfb, 0x04,
      0x50, 0x99, 0x0c, 0xc6, 0xc1, 0x81, 0x8d, 0x1a,
      0x87, 0x58, 0xb5, 0xc8, 0xec, 0x4f, 0x84, 0xf5,
      0x19, 0xfc, 0xea, 0x03, 0x5b, 0x54, 0x1b, 0x28,
    ])
    XCTAssertEqual(AppDelegate.derivePin("000042", salt: salt, rounds: 200_000), expected)
  }

  func testEd25519RejectsInvalidPublicKey() throws {
    let key = Curve25519.Signing.PrivateKey()
    let message = Data([0x72])
    let signature = try key.signature(for: message)
    let publicKey = key.publicKey.rawRepresentation
    var results: [Bool?] = []
    for candidate in [publicKey, Data(publicKey.dropLast())] {
      AppDelegate.verifyEd25519(publicKey: candidate, signature: signature, message: message) {
        results.append($0 as? Bool)
      }
    }
    XCTAssertEqual(results, [true, false])
  }

  func testCopiesBeforeFlutterListensArriveOnceAndInOrder() {
    let queue = IncomingFiles()
    var received: [Data] = []
    var rejected: [Int] = []
    queue.offer(Data([1]))
    queue.offer(Data([2]))
    queue.connect(onFile: { received.append($0) }, onRejected: { rejected.append($0) })
    XCTAssertEqual(received, [Data([1]), Data([2])])
    queue.offer(Data([3]))
    queue.connect(onFile: { received.append($0) }, onRejected: { rejected.append($0) })
    XCTAssertEqual(received, [Data([1]), Data([2]), Data([3])])
    XCTAssertEqual(rejected, [])
  }

  func testFullQueueKeepsTheFirstCopiesAndCountsTheRest() {
    let queue = IncomingFiles()
    var received: [Data] = []
    var rejected: [Int] = []
    for value in 1...6 { queue.offer(Data([UInt8(value)])) }
    queue.offer(nil)
    queue.connect(onFile: { received.append($0) }, onRejected: { rejected.append($0) })
    XCTAssertEqual(received, (1...4).map { Data([UInt8($0)]) })
    XCTAssertEqual(rejected, [3])
    queue.offer(nil)
    XCTAssertEqual(rejected, [3, 1])
    queue.offer(Data([7]))
    XCTAssertEqual(received.last, Data([7]))
    XCTAssertEqual(rejected, [3, 1])
  }

  func testInboxCopiesAreRemovedEvenWhenRejected() throws {
    let files = FileManager.default
    let inbox = try XCTUnwrap(AppDelegate.inboxFolders().last)
    try files.createDirectory(at: inbox, withIntermediateDirectories: true)
    let app = AppDelegate()
    var copies: [URL] = []
    // Cuatro que caben, una de más y una demasiado grande.
    for index in 0..<6 {
      let copy = inbox.appendingPathComponent("\(UUID().uuidString).regalos")
      let size = index == 5 ? 2 * 1024 * 1024 + 1025 : 1
      try Data(repeating: UInt8(index), count: size).write(to: copy)
      copies.append(copy)
    }
    let outside = files.temporaryDirectory.appendingPathComponent(
      "\(UUID().uuidString).regalos")
    try Data([9]).write(to: outside)
    defer { try? files.removeItem(at: outside) }
    for url in copies + [outside] { app.deliverIncomingFile(url) }
    for copy in copies { XCTAssertFalse(files.fileExists(atPath: copy.path)) }
    XCTAssertTrue(files.fileExists(atPath: outside.path))

    var received: [Data] = []
    var rejected: [Int] = []
    app.incomingFiles.connect(
      onFile: { received.append($0) }, onRejected: { rejected.append($0) })
    XCTAssertEqual(received, (0..<4).map { Data([UInt8($0)]) })
    XCTAssertEqual(rejected, [3])
  }

}
