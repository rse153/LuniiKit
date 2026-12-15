import XCTest
@testable import LuniiKit

final class CryptoTests: XCTestCase {
    struct Vectors: Decodable {
        struct V: Decodable { var plain: String; var cipher: String; var rounds: Int? }
        var key: String; var iv: String; var xxtea: [V]; var aes: [V]
    }

    func testAgainstReferenceLibraries() throws {
        let v = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: Fixtures.url("crypto_vectors.json")))
        let key = Data(hexString: v.key), iv = Data(hexString: v.iv)
        for t in v.xxtea {
            let p = Data(hexString: t.plain), c = Data(hexString: t.cipher)
            XCTAssertEqual(XXTEA.luniiRounds(byteCount: p.count), t.rounds)
            XCTAssertEqual(XXTEA.encrypt(p, key: key), c, "xxtea \(p.count)")
            XCTAssertEqual(XXTEA.decrypt(c, key: key), p)
        }
        for t in v.aes {
            let p = Data(hexString: t.plain), c = Data(hexString: t.cipher)
            XCTAssertEqual(try AESCBC.encrypt(p, key: key, iv: iv), c)
            XCTAssertEqual(try AESCBC.decrypt(c, key: key, iv: iv), p)
        }
    }

    func testHeaderCipherOnlyTouchesFirst512Bytes() {
        let data = Data((0..<2000).map { UInt8($0 % 251) })
        for c in [LuniiCipher.generic, .aes(key: Data(count: 16), iv: Data(count: 16))] {
            let enc = c.encryptHeader(data)
            XCTAssertEqual(enc.count, data.count)
            XCTAssertNotEqual(enc.prefix(512), data.prefix(512))
            XCTAssertEqual(enc.dropFirst(512), data.dropFirst(512))
            XCTAssertEqual(c.decryptHeader(enc), data)
        }
    }

    func testAESPadsShortFilesLikeReference() {
        let c = LuniiCipher.aes(key: Data(count: 16), iv: Data(count: 16))
        let enc = c.encryptHeader(Data("000\\00000000".utf8))
        XCTAssertEqual(enc.count, 16)
        XCTAssertEqual(c.decryptHeader(enc).prefix(12), Data("000\\00000000".utf8))
    }

    func testWordReversal() {
        XCTAssertEqual(Data([1, 2, 3, 4, 5, 6, 7, 8]).reversingWords(), Data([4, 3, 2, 1, 8, 7, 6, 5]))
    }
}
