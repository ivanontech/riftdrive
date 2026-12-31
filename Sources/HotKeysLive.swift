import Cocoa
import Carbon.HIToolbox

// The real calls. RegisterEventHotKey reports only the registered combination, so
// riftdrive never sees other typing. It needs no Accessibility or Input Monitoring call.
@MainActor private enum HotKeyLive {
    static let signature: OSType = 0x4F444956 // "ODIV"
    static let store = "OpenDive.shortcuts.v1"
    static var refs: [UInt32: EventHotKeyRef] = [:]
    static var handler: EventHandlerRef?
    static var receive: (@MainActor (UInt32) -> Void)?
}

extension HotKeySystem {
    @MainActor static let live = HotKeySystem(
        listen: { receive in
            MainActor.assumeIsolated {
                guard HotKeyLive.handler == nil else { return false }
                HotKeyLive.receive = receive
                var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
                return InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                    var id = EventHotKeyID()
                    guard Thread.isMainThread, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                            MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr else { return OSStatus(eventNotHandledErr) }
                    let (signature, number) = (id.signature, id.id)
                    return MainActor.assumeIsolated {
                        guard signature == HotKeyLive.signature, let receive = HotKeyLive.receive else { return OSStatus(eventNotHandledErr) }
                        receive(number); return noErr
                    }
                }, 1, &spec, nil, &HotKeyLive.handler) == noErr
            }
        },
        register: { id, c in
            MainActor.assumeIsolated {
                var ref: EventHotKeyRef?
                // Exclusive, so a clash with another app is reported instead of both firing.
                guard RegisterEventHotKey(c.code, c.mods, EventHotKeyID(signature: HotKeyLive.signature, id: id), GetApplicationEventTarget(),
                        OptionBits(kEventHotKeyExclusive), &ref) == noErr, let ref else { return false }
                HotKeyLive.refs[id] = ref; return true
            }
        },
        unregister: { id in
            MainActor.assumeIsolated { if let ref = HotKeyLive.refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) } }
        },
        taken: {
            var out: Unmanaged<CFArray>?
            guard CopySymbolicHotKeys(&out) == noErr, let list = out?.takeRetainedValue() as? [[String: Any]] else { return nil }
            return list.compactMap { d in
                guard (d[kHISymbolicHotKeyEnabled] as? Bool) == true, let code = d[kHISymbolicHotKeyCode] as? Int, let mods = d[kHISymbolicHotKeyModifiers] as? Int,
                      (0...127).contains(code) else { return nil }
                return Chord(code: UInt32(code), mods: UInt32(truncatingIfNeeded: mods) & Chord.known, label: "system")
            }
        },
        load: { UserDefaults.standard.data(forKey: "OpenDive.shortcuts.v1") },
        save: { UserDefaults.standard.set($0, forKey: "OpenDive.shortcuts.v1") })
}
