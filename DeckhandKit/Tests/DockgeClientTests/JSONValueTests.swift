import Foundation
import Testing
@testable import DockgeClient

@Suite struct JSONValueTests {
    @Test func parsesEveryKind() throws {
        let value = try JSONValue.parse(#"{"a":null,"b":true,"c":1.5,"d":"x","e":[1,2],"f":{"g":3}}"#)
        #expect(value["a"] == .null)
        #expect(value["b"]?.boolValue == true)
        #expect(value["c"]?.doubleValue == 1.5)
        #expect(value["d"]?.stringValue == "x")
        #expect(value["e"]?[1]?.intValue == 2)
        #expect(value["f"]?["g"]?.intValue == 3)
    }

    @Test func serializesCompactlyWithIntegersAndSortedKeys() {
        let value: JSONValue = ["b": 1, "a": [true, nil, "s/t"], "c": 2.5]
        #expect(value.serialized() == #"{"a":[true,null,"s/t"],"b":1,"c":2.5}"#)
    }

    @Test func boolIsNotNumber() throws {
        #expect(try JSONValue.parse("true") == .bool(true))
        #expect(try JSONValue.parse("1") == .number(1))
    }

    @Test func decodesIntoModels() throws {
        struct Model: Decodable, Equatable { let name: String; let count: Int }
        let value: JSONValue = ["name": "web", "count": 3]
        #expect(try value.decode(Model.self) == Model(name: "web", count: 3))
    }

    @Test func roundTripsUnicode() throws {
        let value: JSONValue = ["msg": "✅ done — 漢字"]
        #expect(try JSONValue.parse(value.serialized()) == value)
    }
}
