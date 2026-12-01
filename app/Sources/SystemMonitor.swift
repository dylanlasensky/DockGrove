import AppKit
import SwiftUI
import Darwin
import CoreAudio

struct SystemSample {
    var cpu: Double
    var memory: Double
    var received: UInt64
    var sent: UInt64
}
@MainActor final class SystemMonitor: ObservableObject {
    @Published var cpu = 0.0
    @Published var memory = 0.0
    @Published var download = 0.0
    @Published var upload = 0.0
    @Published var history: [Double] = []
    @Published var available = false
    private(set) var timer: Timer?
    private let readCPU: (mach_port_t) -> host_cpu_load_info?
    private var previousCPU: (UInt64, UInt64)?
    private var previousNetwork: (UInt64, UInt64, Date)?
    init(readCPU: @escaping (mach_port_t) -> host_cpu_load_info? = SystemMonitor.hostCPULoad) {
        self.readCPU = readCPU
    }

    private nonisolated static func hostCPULoad(_ host: mach_port_t) -> host_cpu_load_info? {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &load) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        return result == KERN_SUCCESS ? load : nil
    }

    func start() {
        guard timer == nil else { return }; sample()
        let timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer.tolerance = 0.2
        self.timer = timer
    }
    func stop() {
        guard timer != nil else { return }
        timer?.invalidate()
        timer = nil
        previousNetwork = nil
        previousCPU = nil
        available = false
        history.removeAll()
        download = 0
        upload = 0
    }
    deinit { timer?.invalidate() }
    static func rate(previous: UInt64, current: UInt64, elapsed: Double) -> Double {
        guard elapsed > 0, current >= previous else { return 0 }; return Double(current - previous) / elapsed
    }
    func sample() {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        if let ticks = readCPU(host)?.cpu_ticks {
            let idle = UInt64(ticks.2), total = UInt64(ticks.0) + UInt64(ticks.1) + idle + UInt64(ticks.3)
            if let old = previousCPU, total > old.0, idle >= old.1 {
                cpu = max(0, min(100, 100 * (1 - Double(idle - old.1) / Double(total - old.0))))
                history = Array(history.suffix(39)) + [cpu]; available = true
            }
            previousCPU = (total, idle)
        }
        var vm = vm_statistics64(), vmCount = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &vm) { ptr in ptr.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) { host_statistics64(host, HOST_VM_INFO64, $0, &vmCount) } }
        if status == KERN_SUCCESS {
            let used = UInt64(vm.active_count) + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)
            memory = min(100, Double(used) * Double(vm_kernel_page_size) / Double(ProcessInfo.processInfo.physicalMemory) * 100)
        }
        var address: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&address) == 0 {
            defer { freeifaddrs(address) }
            var current = address, received: UInt64 = 0, sent: UInt64 = 0
            while let item = current {
                defer { current = item.pointee.ifa_next }
                guard item.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), item.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                      let data = item.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) else { continue }
                received += UInt64(data.pointee.ifi_ibytes); sent += UInt64(data.pointee.ifi_obytes)
            }
            let now = Date()
            if let old = previousNetwork { download = Self.rate(previous: old.0, current: received, elapsed: now.timeIntervalSince(old.2)); upload = Self.rate(previous: old.1, current: sent, elapsed: now.timeIntervalSince(old.2)) }
            previousNetwork = (received, sent, now)
        }
    }
    static func speed(_ value: Double) -> String { ByteCountFormatter.string(fromByteCount: Int64(max(0, min(value, Double(Int64.max / 2)))), countStyle: .file) + "/s" }
}

struct AudioOutput: Identifiable, Hashable { let id: AudioDeviceID; let name: String }
/// Core Audio output-device properties. Tests use a fake so the real output never changes.
protocol AudioHardware {
    func devices() -> [AudioDeviceID]?
    func hasOutput(_ device: AudioDeviceID) -> Bool
    func name(_ device: AudioDeviceID) -> String?
    func defaultOutput() -> AudioDeviceID?
    func observeOutputChanges(_ changed: @escaping @MainActor () -> Void) -> () -> Void
    func volume(_ device: AudioDeviceID) -> (value: Float, settable: Bool)
    func setVolume(_ value: Float, device: AudioDeviceID) -> Bool
    func setDefaultOutput(_ device: AudioDeviceID) -> Bool
}
struct CoreAudioHardware: AudioHardware {
    var system = AudioObjectID(kAudioObjectSystemObject)
    func devices() -> [AudioDeviceID]? {
        var key = AudioControl.address(kAudioHardwarePropertyDevices), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &key, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &key, 0, nil, &size, &ids) == noErr else { return nil }
        return ids
    }
    func hasOutput(_ device: AudioDeviceID) -> Bool {
        var streams = AudioControl.address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput), bytes: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &bytes) == noErr && bytes > 0
    }
    func name(_ device: AudioDeviceID) -> String? {
        var name: Unmanaged<CFString>?, nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size), nameKey = AudioControl.address(kAudioObjectPropertyName)
        guard AudioObjectGetPropertyData(device, &nameKey, 0, nil, &nameSize, &name) == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }
    func defaultOutput() -> AudioDeviceID? {
        var deviceKey = AudioControl.address(kAudioHardwarePropertyDefaultOutputDevice), deviceSize = UInt32(MemoryLayout<AudioDeviceID>.size), device: AudioDeviceID = 0
        guard AudioObjectGetPropertyData(system, &deviceKey, 0, nil, &deviceSize, &device) == noErr else { return nil }
        return device
    }
    func observeOutputChanges(_ changed: @escaping @MainActor () -> Void) -> () -> Void {
        let listener = Self.routeListener(changed)
        let selectors = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice]
        let registered = selectors.filter { selector in
            var address = AudioControl.address(selector)
            return AudioObjectAddPropertyListenerBlock(system, &address, .main, listener) == noErr
        }
        return {
            for selector in registered {
                var address = AudioControl.address(selector)
                AudioObjectRemovePropertyListenerBlock(system, &address, .main, listener)
            }
        }
    }
    static func routeListener(_ changed: @escaping @MainActor () -> Void) -> AudioObjectPropertyListenerBlock {
        { _, _ in Task { @MainActor in changed() } }
    }
    func volume(_ device: AudioDeviceID) -> (value: Float, settable: Bool) {
        var volumeKey = AudioControl.address(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeOutput), volumeSize = UInt32(MemoryLayout<Float>.size), value: Float = 0, writable: DarwinBoolean = false
        let settable = AudioObjectGetPropertyData(device, &volumeKey, 0, nil, &volumeSize, &value) == noErr && AudioObjectIsPropertySettable(device, &volumeKey, &writable) == noErr && writable.boolValue
        return (value, settable)
    }
    func setVolume(_ value: Float, device: AudioDeviceID) -> Bool {
        var key = AudioControl.address(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeOutput), v = value
        return AudioObjectSetPropertyData(device, &key, 0, nil, UInt32(MemoryLayout<Float>.size), &v) == noErr
    }
    func setDefaultOutput(_ device: AudioDeviceID) -> Bool {
        var key = AudioControl.address(kAudioHardwarePropertyDefaultOutputDevice), value = device
        return AudioObjectSetPropertyData(system, &key, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &value) == noErr
    }
}
@MainActor final class AudioControl: ObservableObject {
    @Published var outputs: [AudioOutput] = []
    @Published var selected: AudioDeviceID = 0
    @Published var volume: Float = 0
    @Published var adjustable = false
    @Published var status = ""
    let hardware: AudioHardware
    init(hardware: AudioHardware = CoreAudioHardware()) { self.hardware = hardware }
    private var readers = Set<UUID>()
    private var stopObserving: (() -> Void)?

    func beginReading(_ id: UUID) {
        readers.insert(id)
        if stopObserving == nil {
            stopObserving = hardware.observeOutputChanges { [weak self] in
                guard let self, !readers.isEmpty else { return }
                refresh()
            }
        }
        refresh()
    }
    func endReading(_ id: UUID) {
        readers.remove(id)
        if readers.isEmpty {
            stopObserving?()
            stopObserving = nil
        }
    }
    deinit { stopObserving?() }

    nonisolated static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }
    func refresh() {
        guard let ids = hardware.devices() else {
            outputs = []
            clearSelection("Audio outputs unavailable.")
            return
        }
        outputs = ids.compactMap { id in
            guard hardware.hasOutput(id), let name = hardware.name(id) else { return nil }
            return AudioOutput(id: id, name: name)
        }
        guard let device = hardware.defaultOutput(), outputs.contains(where: { $0.id == device }) else {
            clearSelection(outputs.isEmpty ? "No audio outputs available." : "Choose an audio output.")
            return
        }
        selected = device
        let reading = hardware.volume(device)
        adjustable = reading.settable
        volume = reading.value
        status = adjustable ? "System output volume" : "This output uses its own volume controls."
    }
    private func clearSelection(_ message: String) {
        selected = kAudioObjectUnknown
        adjustable = false
        volume = 0
        status = message
    }
    func setVolume(_ value: Float) {
        guard adjustable else { return }
        // A route can change between the pointer event and Core Audio’s notification.
        guard hardware.defaultOutput() == selected else { refresh(); return }
        let v = min(1, max(0, value))
        if hardware.setVolume(v, device: selected) { volume = v } else { status = "The output refused the volume change." }
    }
    func select(_ id: AudioDeviceID) {
        guard outputs.contains(where: { $0.id == id }) else { return }
        if hardware.setDefaultOutput(id) { refresh() } else { status = "Could not change the audio output." }
    }
}
/// AppKit keeps a closed popover host. Unmount its live readings until the next opening.
struct PresentedWidgetDetails<Content: View>: View {
    @ObservedObject var interaction: TileInteraction
    @ViewBuilder var content: () -> Content

    var body: some View {
        if interaction.expanded { content() }
    }
}

struct SystemDetailView: View {
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var kit: Toolkit
    @State private var readerID = UUID()

    init(kit: Toolkit) {
        self.kit = kit
        self.monitor = kit.monitor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { Label("CPU", systemImage: "cpu"); Spacer(); Text(monitor.available ? "\(Int(monitor.cpu))%" : "Sampling…").monospacedDigit() }
            Sparkline(values: monitor.history, color: .cyan).frame(height: 70)
            HStack { Text("Memory in use"); Spacer(); Text("\(Int(monitor.memory))%") }
            ProgressView(value: monitor.memory, total: 100)
            HStack { Label(SystemMonitor.speed(monitor.download), systemImage: "arrow.down"); Spacer(); Label(SystemMonitor.speed(monitor.upload), systemImage: "arrow.up") }.font(.caption).monospacedDigit()
            Divider(); Text(kit.battery); Text(kit.memory); Text(kit.storage)
            Text("CPU sampled every 2 seconds. Memory includes active, wired and compressed pages. Network totals include active interfaces; VPN traffic may be counted twice.").font(.caption).foregroundStyle(.secondary)
        }.onAppear {
            kit.beginSystemReading(readerID, showing: .details)
        }.onDisappear {
            kit.endSystemReading(readerID)
        }
    }
}
struct AudioControlView: View {
    @ObservedObject var audio: AudioControl
    @State private var readerID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Output", selection: Binding(get: { audio.selected }, set: { audio.select($0) })) {
                if audio.selected == kAudioObjectUnknown { Text("Select an output").tag(AudioDeviceID(kAudioObjectUnknown)) }
                ForEach(audio.outputs) { Text($0.name).tag($0.id) }
            }.disabled(audio.outputs.isEmpty)
            HStack { Image(systemName: "speaker.fill"); Slider(value: Binding(get: { audio.volume }, set: { audio.setVolume($0) }), in: 0...1).disabled(!audio.adjustable); Image(systemName: "speaker.wave.3.fill") }
            Text(audio.status).font(.caption).foregroundStyle(.secondary)
            Button("Refresh outputs", action: audio.refresh)
        }.onAppear { audio.beginReading(readerID) }
        .onDisappear { audio.endReading(readerID) }
    }
}
