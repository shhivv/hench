import ApplicationServices
import Foundation
import HostKit
import MacSystem

/// The private `AXUIElementCopyHierarchy` (HIServices), which XCTest uses to snapshot a window: one message
/// returns the attributes of a whole subtree.
///
/// Worked out on macOS 27.2 from the disassembly of HIServices and of XCTAutomationSupport, which calls it:
///
///     AXError AXUIElementCopyHierarchy(AXUIElementRef root, CFArrayRef attributes,
///                                      CFDictionaryRef _Nullable options, CFTypeRef *result);
///
/// `attributes` must be a non-empty array. The result is a dictionary from each element of the subtree to
/// `{attribute: {"value": v, "count": n}}` ("count" only for arrays); a missing attribute is left out. The
/// server follows every element-valued attribute requested plus the `ArrayAttributes` (XCTest: AXChildren),
/// except those listed in `SkipInspectionForAttributes` (XCTest: AXParent). `MaxArrayCount` (XCTest: 1000)
/// shortens the arrays returned but not the walk, and the server never reads `MaxDepth` (AXCHMD), so a call
/// always reads the whole subtree: through a 2,000-row list it reads every row. `TruncateStrings` (XCTest: true)
/// shortens long values, so it is off here. A timeout returns kAXErrorCannotComplete, as for other messages.
struct HierarchyAPI {
    typealias Function = @convention(c) (AXUIElement, CFArray, CFDictionary?, UnsafeMutablePointer<CFTypeRef?>) -> AXError

    static let feature = "Whole-subtree accessibility reads"

    let copyHierarchy: Function
    let options: CFDictionary

    /// The function and its option keys, or `private_api_unavailable`.
    static func load() throws -> HierarchyAPI {
        let function = try PrivateAPI.require("AXUIElementCopyHierarchy", as: Function.self, for: feature)
        func key(_ name: String) throws -> CFString {
            guard PrivateAPI.enabled, let address = PrivateAPI.address(name) else {
                throw HostError(.privateAPIUnavailable, "\(feature) need \(name), which this macOS (\(MacOS.versionString)) does not export",
                                details: ["symbol": .string(name)])
            }
            return address.assumingMemoryBound(to: CFString.self).pointee
        }
        let options: [CFString: Any] = [
            try key("kAXUIElementCopyHierarchyArrayAttributesKey"): ["AXChildren"],
            try key("kAXUIElementCopyHierarchySkipInspectionForAttributesKey"): ["AXParent"],
            try key("kAXUIElementCopyHierarchyMaxArrayCountKey"): 5000,
            try key("kAXUIElementCopyHierarchyReturnAttributeErrorsKey"): false,
            try key("kAXUIElementCopyHierarchyTruncateStringsKey"): false,
        ]
        return HierarchyAPI(copyHierarchy: function, options: options as CFDictionary)
    }

    /// Whether this Mac exports it (and private APIs are allowed), without throwing.
    static var isAvailable: Bool { (try? load()) != nil }

    /// Read `attributes` for every element under `root`.
    func read(_ root: AXElement, attributes: [String]) -> Result<HierarchyResult, AXFailure> {
        var out: CFTypeRef?
        let error = copyHierarchy(root.raw, attributes as CFArray, options, &out)
        // -25238 is not a public AXError; the client still decodes a result for it (an incomplete one).
        guard error == .success || error.rawValue == -25238 else { return .failure(AXFailure(error, "read hierarchy")) }
        guard let dictionary = out as? NSDictionary else { return .failure(AXFailure(.failure, "read hierarchy")) }
        return .success(HierarchyResult(dictionary, incomplete: error != .success))
    }
}

/// What one `AXUIElementCopyHierarchy` call returned.
struct HierarchyResult {
    var nodes: [AXElement: [String: CFTypeRef]] = [:]
    /// Elements whose AXChildren came back shortened: read those children directly.
    var truncated: Set<AXElement> = []
    var incomplete = false

    init(_ dictionary: NSDictionary, incomplete: Bool) {
        let elementType = AXUIElementGetTypeID()
        var nodes: [AXElement: [String: CFTypeRef]] = [:]
        var truncated: Set<AXElement> = []
        var incomplete = incomplete
        nodes.reserveCapacity(dictionary.count)
        for (key, entry) in dictionary {
            guard CFGetTypeID(key as CFTypeRef) == elementType, let entry = entry as? NSDictionary else {
                if (key as? String) == "incmplt" { incomplete = true }
                continue
            }
            let element = AXElement(key as! AXUIElement)
            var attributes: [String: CFTypeRef] = [:]
            for (name, wrapped) in entry {
                guard let name = name as? String, let wrapped = wrapped as? NSDictionary, let value = wrapped["value"] else { continue }
                let raw = value as CFTypeRef
                if CFGetTypeID(raw) == CFNullGetTypeID() { continue }
                if CFGetTypeID(raw) == AXValueGetTypeID(), AXValueGetType(raw as! AXValue) == .axError { continue }
                attributes[name] = raw
                if name == "AXChildren", let count = (wrapped["count"] as? NSNumber)?.intValue, let array = value as? NSArray, array.count < count {
                    truncated.insert(element)
                }
            }
            nodes[element] = attributes
        }
        self.nodes = nodes
        self.truncated = truncated
        self.incomplete = incomplete
    }

    init() {}
}
