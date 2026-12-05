//
//  UsageMonitorView.swift
//  boringNotch
//

import Darwin
import SwiftUI

private struct UsageSnapshot {
    let cpuUser: Double
    let cpuSystem: Double
    let cpuIdle: Double
    let memoryUsed: UInt64
    let memoryTotal: UInt64
    let swapUsed: UInt64
    let swapTotal: UInt64
}

@MainActor
private final class UsageMonitorModel: ObservableObject {
    @Published private(set) var snapshot: UsageSnapshot?

    private var timer: Timer?
    private var previousCPUTicks: (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)?

    func start() {
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        previousCPUTicks = nil
    }

    private func refresh() {
        guard let memory = readMemory(), let swap = readSwap(), let cpu = readCPU() else { return }
        snapshot = UsageSnapshot(
            cpuUser: cpu.user,
            cpuSystem: cpu.system,
            cpuIdle: cpu.idle,
            memoryUsed: memory.used,
            memoryTotal: memory.total,
            swapUsed: swap.used,
            swapTotal: swap.total
        )
    }

    private func readCPU() -> (user: Double, system: Double, idle: Double)? {
        var stats = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        let ticks = (
            user: stats.cpu_ticks.0,
            system: stats.cpu_ticks.1,
            idle: stats.cpu_ticks.2,
            nice: stats.cpu_ticks.3
        )
        defer { previousCPUTicks = ticks }
        guard let previousCPUTicks else { return nil }

        let user = Double(ticks.user &- previousCPUTicks.user) + Double(ticks.nice &- previousCPUTicks.nice)
        let system = Double(ticks.system &- previousCPUTicks.system)
        let idle = Double(ticks.idle &- previousCPUTicks.idle)
        let total = user + system + idle
        guard total > 0 else { return nil }
        return (user / total, system / total, idle / total)
    }

    private func readMemory() -> (used: UInt64, total: UInt64)? {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        var pageSize: vm_size_t = 0
        guard host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS else { return nil }
        let total = ProcessInfo.processInfo.physicalMemory
        let usedPages = UInt64(stats.active_count)
            + UInt64(stats.wire_count)
            + UInt64(stats.compressor_page_count)
        return (min(usedPages * UInt64(pageSize), total), total)
    }

    private func readSwap() -> (used: UInt64, total: UInt64)? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return (usage.xsu_used, usage.xsu_total)
    }
}

struct UsageMonitorView: View {
    @StateObject private var model = UsageMonitorModel()
    @State private var cpuExpanded = true
    @State private var memoryExpanded = true

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 10) {
                if let snapshot = model.snapshot {
                    metricSection(
                        title: "CPU",
                        icon: "cpu",
                        summary: "\(percentage(1 - snapshot.cpuIdle)) used",
                        isExpanded: $cpuExpanded
                    ) {
                        percentageRow("User", value: snapshot.cpuUser)
                        percentageRow("System", value: snapshot.cpuSystem)
                        percentageRow("Idle", value: snapshot.cpuIdle)
                    }

                    metricSection(
                        title: "Memory",
                        icon: "memorychip",
                        summary: "\(percentage(Double(snapshot.memoryUsed) / Double(snapshot.memoryTotal))) used",
                        isExpanded: $memoryExpanded
                    ) {
                        amountRow("RAM used", used: snapshot.memoryUsed, total: snapshot.memoryTotal)
                        amountRow("Swap used", used: snapshot.swapUsed, total: snapshot.swapTotal)
                    }
                } else {
                    ProgressView("Reading system usage…")
                        .tint(.white)
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(maxWidth: .infinity, minHeight: 120)
                }
            }
            .padding(14)
        }
        .frame(maxWidth: 600, maxHeight: 280)
        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 18))
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    private func metricSection<Content: View>(
        title: String,
        icon: String,
        summary: String,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        DisclosureGroup(isExpanded: isExpanded) {
            VStack(spacing: 9, content: content)
                .padding(.top, 10)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 22)
                Text(title).font(.headline)
                Spacer(minLength: 6)
                Text(summary)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .contentShape(Rectangle())
        }
        .tint(.white.opacity(0.7))
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .top)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    private func percentageRow(_ title: String, value: Double) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 54, alignment: .leading)
            ProgressView(value: value)
                .tint(title == "Idle" ? .gray : .cyan)
            Text(percentage(value))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 42, alignment: .trailing)
        }
    }

    private func amountRow(_ title: String, used: UInt64, total: UInt64) -> some View {
        HStack {
            Text(title).foregroundStyle(.white.opacity(0.75))
            Spacer()
            Text("\(byteCount(used)) / \(byteCount(total))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white)
        }
    }

    private func percentage(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    private func byteCount(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory)
    }
}
