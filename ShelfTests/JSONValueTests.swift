import Foundation
import Testing
@testable import Shelf

@Suite("JSONValue")
struct JSONValueTests {
    @Test func parsesEveryKind() throws {
        let value = try JSONValue(parsing: #"{"a": 1, "b": [true, null, "x"], "c": 1.5, "d": {"e": false}}"#)
        #expect(value["a"] == .number(1))
        #expect(value["b"] == [true, nil, "x"])
        #expect(value["c"] == .number(1.5))
        #expect(value["d"]?["e"] == false)
        #expect(value["missing"] == nil)
    }

    @Test func booleansStayBooleans() throws {
        #expect(try JSONValue(parsing: "true") == .bool(true))
        #expect(try JSONValue(parsing: "1") == .number(1))
    }

    @Test func invalidJSONThrows() {
        #expect(throws: (any Error).self) { try JSONValue(parsing: "{nope") }
    }

    @Test func wholeNumbersEncodeAsIntegers() {
        #expect(JSONValue.number(5).text == "5")
        #expect(JSONValue.number(-3).text == "-3")
        #expect(JSONValue.number(1.5).text == "1.5")
        #expect(JSONValue.number(1e20).text.contains("e") || JSONValue.number(1e20).text.contains("00000"))
    }

    @Test func textHasSortedKeysAndUnescapedSlashes() {
        let value: JSONValue = ["b": 1, "a": "x/y", "c": nil]
        #expect(value.text == #"{"a":"x/y","b":1,"c":null}"#)
    }

    @Test func roundTripsThroughText() throws {
        let value: JSONValue = ["list": [1, "two", false, nil, ["nested": .number(2.25)]], "name": "Shelf"]
        #expect(try JSONValue(parsing: value.text) == value)
    }

    @Test func accessorsOnlyMatchTheirKind() {
        let string: JSONValue = "hi"
        #expect(string.string == "hi")
        #expect(string.int == nil)
        #expect(string.bool == nil)
        #expect(string.array == nil)
        #expect(string["key"] == nil)
        #expect(JSONValue.number(7.9).int == 7)
        #expect(JSONValue.bool(true).bool == true)
        #expect(JSONValue.array([1]).array == [1])
    }

    @Test func optionalStringInit() {
        #expect(JSONValue("x") == .string("x"))
        #expect(JSONValue(nil as String?) == .null)
    }

    @Test func duplicateDictionaryLiteralKeysKeepTheLast() {
        let value: JSONValue = ["a": 1, "a": 2]
        #expect(value["a"] == 2)
    }
}
