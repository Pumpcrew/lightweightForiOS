// Parts a model switches on and off (runtime/toggles.ts, format 4.3), apart from its expressions: the slots it declares
// in `toggles[]`, each layer of one naming it in `layer.toggle`. A slot fades over toggleFade; one switched on in a
// group switches the others of the group off.
import Foundation

public let toggleFade = 0.18
/// what a toggle layer's `show` carries so an older player keeps it hidden; this one leaves it out
public let toggleSentinel = "x_toggle"

/// a slot as the model declares it
public struct ToggleDef: Sendable {
    public var id: String
    public var group: String?
    public var defaultOn: Bool?
    public var label: [String: String]?
    public var hotkey: String?
}

/// a slot of the loaded model: on at load, its names by language and the one in the player's, its key 1-9
public struct ToggleInfo: Sendable, Identifiable, Equatable {
    public var id: String
    public var group: String?
    public var defaultOn: Bool
    public var label: String?
    public var labels: [String: String]?
    public var hotkey: String?
}

/// one model's slots: each one's state and fade. A slot the model does not declare is off
public final class ToggleStore {
    private var slots: [ToggleInfo] = []
    private var byId: [String: Int] = [:]
    private var target: [String: Double] = [:]
    private var shown: [String: Double] = [:]

    public init(_ decls: [ToggleDef] = []) {
        var groupOn = Set<String>()
        for d in decls where !d.id.isEmpty && byId[d.id] == nil {
            let group = (d.group?.isEmpty ?? true) ? nil : d.group
            var on = d.defaultOn != false
            if on, let g = group { if groupOn.contains(g) { on = false } else { groupOn.insert(g) } }
            let hk = d.hotkey.flatMap { $0.count == 1 && "123456789".contains($0) ? $0 : nil }
            byId[d.id] = slots.count
            slots.append(ToggleInfo(id: d.id, group: group, defaultOn: on, label: nil, labels: d.label, hotkey: hk))
            target[d.id] = on ? 1 : 0; shown[d.id] = on ? 1 : 0
        }
    }

    public var count: Int { slots.count }
    public func list() -> [ToggleInfo] { slots }
    /// which slots are on (where they are going)
    public func state() -> [String: Bool] {
        var out: [String: Bool] = [:]
        for s in slots { out[s.id] = (target[s.id] ?? 0) > 0.5 }
        return out
    }
    /// a slot's opacity now (0..1)
    public func alpha(_ id: String) -> Double { shown[id] ?? 0 }

    @discardableResult
    public func set(_ id: String, _ on: Bool, immediate: Bool = false) -> Bool {
        guard let i = byId[id] else { return false }
        let want: Double = on ? 1 : 0
        target[id] = want
        if immediate { shown[id] = want }
        if want > 0, let g = slots[i].group {
            for o in slots where o.id != id && o.group == g {
                target[o.id] = 0
                if immediate { shown[o.id] = 0 }
            }
        }
        return true
    }
    /// several at once: those going off first, then those going on (a group's last one on wins)
    public func setMany(_ patch: [(String, Bool)], immediate: Bool = false) {
        for (id, on) in patch where !on { set(id, false, immediate: immediate) }
        for (id, on) in patch where on { set(id, true, immediate: immediate) }
    }
    /// the slots of the model loaded before, where this one has them too
    public func carry(_ prev: ToggleStore) {
        if slots.isEmpty || prev.slots.isEmpty { return }
        let ps = prev.state()
        var onIds: [String] = []
        for s in slots {
            guard let was = ps[s.id] else { continue }
            if was { onIds.append(s.id) } else { target[s.id] = 0; shown[s.id] = prev.alpha(s.id) }
        }
        for id in onIds { set(id, true); shown[id] = prev.alpha(id) }
    }
    public func step(_ dt: Double) {
        if !(dt > 0) || slots.isEmpty { return }
        let d = dt / toggleFade
        for s in slots {
            let want = target[s.id] ?? 0, cur = shown[s.id] ?? 0
            if cur == want { continue }
            shown[s.id] = abs(want - cur) <= d ? want : cur + (want > cur ? d : -d)
        }
    }
    /// a layer's opacity: its slot's times its expressions' (`show`, `toggle_show`, each a weighted sum up to 1) times 1
    /// less `hide`'s. A toggle layer's `show` leaves out the sentinel, and shows whatever its expressions if that is all
    public func layerAlpha(_ L: LayerDef, _ exprOf: (String) -> Double) -> Double {
        func sum(_ m: [String: Double], _ skip: String?) -> Double {
            var a = 0.0, n = 0
            for (k, v) in m where k != skip { n += 1; a += v * exprOf(k) }
            return n > 0 || skip == nil ? min(1, max(0, a)) : 1
        }
        var slot = 1.0, isToggle = false
        if let t = L.toggle {
            isToggle = true
            slot = t.hasPrefix("!") ? 1 - alpha(String(t.dropFirst())) : alpha(t)
        }
        return slot * (L.show.map { sum($0, isToggle ? toggleSentinel : nil) } ?? 1) * (L.toggleShow.map { sum($0, nil) } ?? 1)
            * (L.hide.map { 1 - sum($0, nil) } ?? 1)
    }
}
