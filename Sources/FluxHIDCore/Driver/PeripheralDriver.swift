import Foundation

/// Extensible hardware driver contract allowing FluxHID to support additional peripheral brands cleanly.
public protocol PeripheralDriver: AnyObject, Sendable {
    var driverID: String { get }
    var displayName: String { get }
    var supportedVendorIDs: Set<UInt16> { get }
    var supportedUsagePages: Set<UInt32> { get }
    func matches(vendorID: UInt16, productID: UInt16) -> Bool
    func describeDevice(vendorID: UInt16, productID: UInt16, fallbackName: String?) -> KnownHIDDevice
}

/// Built-in Corsair Bragi (`0xFF42`), K65 PLUS (`0x6D60`), and Legacy NXP (`0xFFC2`/`0xFF00`) driver descriptor.
public final class CorsairBragiDriver: PeripheralDriver, @unchecked Sendable {
    public let driverID = "dev.fluxhid.driver.corsair-bragi"
    public let displayName = "Corsair Bragi / Legacy HID"
    public let supportedVendorIDs: Set<UInt16> = [corsairVendorID]
    public let supportedUsagePages: Set<UInt32> = [bragiUsagePage, 0xFFC2, 0xFF00]

    public init() {}

    public func matches(vendorID: UInt16, productID: UInt16) -> Bool {
        vendorID == corsairVendorID
    }

    public func describeDevice(vendorID: UInt16, productID: UInt16, fallbackName: String?) -> KnownHIDDevice {
        KnownHIDDevice.lookup(vid: vendorID, pid: productID, fallbackName: fallbackName)
    }
}

/// Thread-safe registry of active `PeripheralDriver` implementations.
public final class DriverRegistry: @unchecked Sendable {
    public static let shared = DriverRegistry()

    private let lock = NSLock()
    private var drivers: [PeripheralDriver]

    public init(drivers: [PeripheralDriver] = [CorsairBragiDriver()]) {
        self.drivers = drivers
    }

    public func register(_ driver: PeripheralDriver) {
        lock.lock()
        defer { lock.unlock() }
        if !drivers.contains(where: { $0.driverID == driver.driverID }) {
            drivers.append(driver)
        }
    }

    public func registeredDrivers() -> [PeripheralDriver] {
        lock.lock()
        defer { lock.unlock() }
        return drivers
    }

    public var allSupportedVendorIDs: [UInt16] {
        lock.lock()
        defer { lock.unlock() }
        var vids = Set<UInt16>()
        for driver in drivers {
            vids.formUnion(driver.supportedVendorIDs)
        }
        return vids.sorted()
    }

    public func driver(forVendorID vendorID: UInt16, productID: UInt16) -> PeripheralDriver? {
        lock.lock()
        defer { lock.unlock() }
        return drivers.first { $0.matches(vendorID: vendorID, productID: productID) }
    }

    public func describeDevice(vendorID: UInt16, productID: UInt16, fallbackName: String?) -> KnownHIDDevice {
        if let drv = driver(forVendorID: vendorID, productID: productID) {
            return drv.describeDevice(vendorID: vendorID, productID: productID, fallbackName: fallbackName)
        }
        return KnownHIDDevice.lookup(vid: vendorID, pid: productID, fallbackName: fallbackName)
    }
}
