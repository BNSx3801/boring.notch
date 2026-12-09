//
//  ChipTemperatureReader.swift
//  boringNotch
//
//  Reads the Apple Silicon die temperature from inside the app sandbox,
//  using the private IOHIDEventSystemClient API (resolved at runtime with
//  dlsym, so a missing symbol degrades to "no reading" instead of a crash).
//
//  Only the PMU die sensors are used. On an M2 a load test showed they all
//  respond to both CPU and GPU load, so they are reported together as one
//  chip temperature; a CPU/GPU split would need the SMC, which the sandbox
//  does not allow.
//

import Foundation

struct ChipTemperature: Equatable {
    /// Average of the die sensors, in °C.
    let average: Double
    /// Hottest die sensor, in °C.
    let hottest: Double
}

enum ChipTemperatureAggregation {
    /// Readings outside this range (in °C) are treated as sensor noise.
    static let plausibleRange: ClosedRange<Double> = 1...150

    /// The PMU die sensors (`PMU tdie3`, `PMU2 tdie1`, …) measure the SoC die.
    static func isDieSensor(_ name: String) -> Bool {
        name.hasPrefix("PMU") && name.contains("tdie")
    }

    /// Average and maximum of the plausible values, or nil when none remain.
    static func summarize(_ values: [Double]) -> ChipTemperature? {
        let valid = values.filter { $0.isFinite && plausibleRange.contains($0) }
        guard let hottest = valid.max() else { return nil }
        return ChipTemperature(average: valid.reduce(0, +) / Double(valid.count), hottest: hottest)
    }
}

/// `@unchecked Sendable`: the HID client is only used inside `queue.sync`.
final class ChipTemperatureReader: @unchecked Sendable {
    private typealias ClientCreate = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatching = @convention(c) (AnyObject, CFDictionary) -> Int32
    private typealias CopyServices = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias CopyProperty = @convention(c) (AnyObject, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEvent = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias GetFloatValue = @convention(c) (AnyObject, Int32) -> Double

    private static let temperatureEventType: Int64 = 15
    private static let temperatureField = Int32(15 << 16)

    private let queue = DispatchQueue(label: "boringNotch.chipTemperature")
    private var client: AnyObject?
    private var dieSensors: [AnyObject] = []
    private var copyEvent: CopyEvent?
    private var getFloatValue: GetFloatValue?
    private var didSetUp = false

    /// Blocking; call off the main thread.
    func read() -> ChipTemperature? {
        queue.sync {
            setUpIfNeeded()
            guard let copyEvent, let getFloatValue else { return nil }
            let values = dieSensors.compactMap { sensor -> Double? in
                guard let event = copyEvent(sensor, Self.temperatureEventType, 0, 0)?.takeRetainedValue() else {
                    return nil
                }
                return getFloatValue(event, Self.temperatureField)
            }
            return ChipTemperatureAggregation.summarize(values)
        }
    }

    /// Creates the HID client and finds the die sensors once, so each read
    /// only copies one event per sensor.
    private func setUpIfNeeded() {
        guard !didSetUp else { return }
        didSetUp = true

        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
              let createSym = dlsym(handle, "IOHIDEventSystemClientCreate"),
              let matchingSym = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
              let servicesSym = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
              let propertySym = dlsym(handle, "IOHIDServiceClientCopyProperty"),
              let eventSym = dlsym(handle, "IOHIDServiceClientCopyEvent"),
              let floatSym = dlsym(handle, "IOHIDEventGetFloatValue")
        else { return }

        let create = unsafeBitCast(createSym, to: ClientCreate.self)
        let setMatching = unsafeBitCast(matchingSym, to: SetMatching.self)
        let copyServices = unsafeBitCast(servicesSym, to: CopyServices.self)
        let copyProperty = unsafeBitCast(propertySym, to: CopyProperty.self)

        guard let client = create(kCFAllocatorDefault)?.takeRetainedValue() else { return }
        // Apple vendor usage page, temperature sensor usage.
        _ = setMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        let services = (copyServices(client)?.takeRetainedValue() as? [AnyObject]) ?? []

        self.client = client
        dieSensors = services.filter { service in
            let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String
            return name.map(ChipTemperatureAggregation.isDieSensor) ?? false
        }
        copyEvent = unsafeBitCast(eventSym, to: CopyEvent.self)
        getFloatValue = unsafeBitCast(floatSym, to: GetFloatValue.self)
    }
}
