// Untyped JSON as JSONSerialization gives it, read the way the original reads JavaScript objects: a number is a finite
// double (never a boolean), a missing key and a null are both "not set".
import Foundation

public typealias JObj = [String: Any]

@inline(__always) func isNull(_ v: Any?) -> Bool { v == nil || v is NSNull }

func jbool(_ v: Any?) -> Bool? {
    guard let v, !(v is NSNull) else { return nil }
    #if canImport(Darwin)
    if let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue }
    return nil
    #else
    if let n = v as? NSNumber, String(cString: n.objCType) == "c" { return n.boolValue }
    return v as? Bool == true && !(v is NSNumber) ? true : nil
    #endif
}

func jnum(_ v: Any?) -> Double? {
    guard let v, !(v is NSNull) else { return nil }
    #if canImport(Darwin)
    if let n = v as? NSNumber {
        if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }
    return nil
    #else
    if let n = v as? NSNumber {
        if String(cString: n.objCType) == "c" { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }
    if v is Bool { return nil }
    if let d = v as? Double { return d.isFinite ? d : nil }
    if let i = v as? Int { return Double(i) }
    return nil
    #endif
}

@inline(__always) func jstr(_ v: Any?) -> String? { v as? String }
@inline(__always) func jobj(_ v: Any?) -> JObj? { v as? JObj }
@inline(__always) func jarr(_ v: Any?) -> [Any]? { v as? [Any] }

func jnums(_ v: Any?) -> [Double]? {
    guard let a = jarr(v) else { return nil }
    var out: [Double] = []
    out.reserveCapacity(a.count)
    for x in a { guard let d = jnum(x) else { return nil }; out.append(d) }
    return out
}

func jweights(_ v: Any?) -> [String: Double]? {
    guard let o = jobj(v) else { return nil }
    var out: [String: Double] = [:]
    for (k, x) in o { if let d = jnum(x) { out[k] = d } }
    return out
}

func jlabels(_ v: Any?) -> [String: String]? {
    guard let o = jobj(v) else { return nil }
    var out: [String: String] = [:]
    for (k, x) in o { if let s = x as? String { out[k] = s } }
    return out
}

public func parseJSON(_ data: Data) throws -> Any {
    do { return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) } catch {
        throw LivLivError(.notAModel, "LivLiv: this is not JSON (\(error.localizedDescription))")
    }
}

/// JSON kept as it is for a reader further on (rig.parts): Sendable, read the same way as above
public indirect enum JSONValue: Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    public init(_ v: Any?) {
        guard let v, !(v is NSNull) else { self = .null; return }
        if let b = jbool(v) { self = .bool(b); return }
        if let d = jnum(v) { self = .number(d); return }
        if let s = v as? String { self = .string(s); return }
        if let a = v as? [Any] { self = .array(a.map { JSONValue($0) }); return }
        if let o = v as? JObj { self = .object(o.mapValues { JSONValue($0) }); return }
        self = .null
    }
    public var number: Double? { if case let .number(d) = self { return d }; return nil }
    public var string: String? { if case let .string(s) = self { return s }; return nil }
    public var bool: Bool? { if case let .bool(b) = self { return b }; return nil }
    public var array: [JSONValue]? { if case let .array(a) = self { return a }; return nil }
    public var object: [String: JSONValue]? { if case let .object(o) = self { return o }; return nil }
    public var isNull: Bool { if case .null = self { return true }; return false }
    public subscript(_ k: String) -> JSONValue { object?[k] ?? .null }
    public subscript(_ i: Int) -> JSONValue { guard let a = array, i >= 0, i < a.count else { return .null }; return a[i] }
    /// a list of numbers, nil if it is not one
    public var numbers: [Double]? {
        guard let a = array else { return nil }
        var out: [Double] = []
        for x in a { guard let d = x.number else { return nil }; out.append(d) }
        return out
    }
}
