import AppKit
import CoreGraphics
import Foundation
import HostKit
import MacSystem

/// Creates a `CGVirtualDisplay` through the Objective-C runtime (CoreGraphics declares it in no public header).
/// The display lives as long as the returned object: releasing it removes the display.
enum VirtualDisplayFactory {
    static let classNames = ["CGVirtualDisplayDescriptor", "CGVirtualDisplay", "CGVirtualDisplaySettings", "CGVirtualDisplayMode"]

    private typealias Alloc = @convention(c) (AnyClass, Selector) -> UnsafeMutableRawPointer?
    // init consumes alloc's reference and returns a retained one, so alloc's result goes in as a raw pointer
    // and init's comes back as Unmanaged to take.
    private typealias InitWithObject = @convention(c) (UnsafeMutableRawPointer, Selector, AnyObject) -> Unmanaged<AnyObject>?
    private typealias InitMode = @convention(c) (UnsafeMutableRawPointer, Selector, UInt32, UInt32, Double) -> Unmanaged<AnyObject>?
    private typealias ApplySettings = @convention(c) (AnyObject, Selector, AnyObject) -> Bool

    static var missingClasses: [String] { classNames.filter { NSClassFromString($0) == nil } }

    /// A display of `width`×`height` pixels at one pixel per point, 60 Hz, as arc-cua makes it; nil when the
    /// window server refuses (a display with this serial still exists, waiting to be removed).
    static func make(name: String, serial: UInt32, width: UInt32, height: UInt32, queue: DispatchQueue) throws -> (object: AnyObject, id: CGDirectDisplayID)? {
        guard let msgSend = objcMsgSend,
              let descriptorClass = NSClassFromString("CGVirtualDisplayDescriptor") as? NSObject.Type,
              let displayClass = NSClassFromString("CGVirtualDisplay"),
              let settingsClass = NSClassFromString("CGVirtualDisplaySettings") as? NSObject.Type,
              let modeClass = NSClassFromString("CGVirtualDisplayMode") else {
            throw VirtualDisplay.unavailableError()
        }
        let alloc = unsafeBitCast(msgSend, to: Alloc.self)
        return try autoreleasepool {
            let descriptor = descriptorClass.init()
            descriptor.setValue(name, forKey: "name")
            descriptor.setValue(width, forKey: "maxPixelsWide")
            descriptor.setValue(height, forKey: "maxPixelsHigh")
            descriptor.setValue(NSValue(size: NSSize(width: Double(width) * 0.26, height: Double(height) * 0.26)), forKey: "sizeInMillimeters")
            descriptor.setValue(VirtualDisplay.vendorID, forKey: "productID")
            descriptor.setValue(VirtualDisplay.vendorID, forKey: "vendorID")
            descriptor.setValue(serial, forKey: "serialNum")
            descriptor.setValue(queue, forKey: "queue")

            guard let displayMemory = alloc(displayClass, NSSelectorFromString("alloc")),
                  let display = unsafeBitCast(msgSend, to: InitWithObject.self)(displayMemory, NSSelectorFromString("initWithDescriptor:"), descriptor)?
                    .takeRetainedValue() else { return nil }
            guard let modeMemory = alloc(modeClass, NSSelectorFromString("alloc")),
                  let mode = unsafeBitCast(msgSend, to: InitMode.self)(modeMemory, NSSelectorFromString("initWithWidth:height:refreshRate:"), width, height, 60)?
                    .takeRetainedValue() else {
                throw HostError(.internalError, "Could not describe a mode for the virtual display")
            }
            let settings = settingsClass.init()
            settings.setValue(0, forKey: "hiDPI")
            settings.setValue([mode], forKey: "modes")
            guard unsafeBitCast(msgSend, to: ApplySettings.self)(display, NSSelectorFromString("applySettings:"), settings),
                  let id = (display as? NSObject)?.value(forKey: "displayID") as? NSNumber, id.uint32Value != 0 else {
                throw HostError(.internalError, "The window server refused the virtual display's settings")
            }
            return (display, id.uint32Value)
        }
    }

    /// `objc_msgSend`, which Swift does not expose; called with the exact signature of each method.
    private static var objcMsgSend: UnsafeMutableRawPointer? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_msgSend")
    }
}
