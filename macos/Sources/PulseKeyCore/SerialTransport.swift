import Darwin
import Foundation
import IOKit
import IOKit.serial

public struct SerialPortDescriptor: Identifiable, Hashable, Sendable {
    public let path: String
    public let displayName: String

    public var id: String { path }

    public init(path: String) {
        self.path = path
        self.displayName = URL(fileURLWithPath: path).lastPathComponent
    }
}

public enum SerialTransportError: Error, Sendable, Equatable {
    case openFailed(path: String, errnoCode: Int32)
    case configureFailed(errnoCode: Int32)
    case writeFailed(errnoCode: Int32)
    case disconnected
}

public protocol SerialPortDiscovery: Sendable {
    func availableUSBModemPorts() -> [SerialPortDescriptor]
}

public struct IOKitSerialPortDiscovery: SerialPortDiscovery {
    public init() {}

    public func availableUSBModemPorts() -> [SerialPortDescriptor] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOSerialBSDServiceValue),
                                           &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var ports: [SerialPortDescriptor] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let path = IORegistryEntryCreateCFProperty(service, kIOCalloutDeviceKey as CFString,
                                                            kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
                  path.hasPrefix("/dev/cu.usbmodem") else { continue }

            // The serial service sits below the USB device in the IOService plane.
            let parents = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
            let vendor = IORegistryEntrySearchCFProperty(service, kIOServicePlane, "idVendor" as CFString,
                                                         kCFAllocatorDefault, parents) as? NSNumber
            let product = IORegistryEntrySearchCFProperty(service, kIOServicePlane, "idProduct" as CFString,
                                                          kCFAllocatorDefault, parents) as? NSNumber
            guard vendor?.intValue == 0x303A, product?.intValue == 0x1001 else { continue }
            ports.append(SerialPortDescriptor(path: path))
        }
        return ports.sorted { $0.path < $1.path }
    }
}

public struct FileSystemSerialPortDiscovery: SerialPortDiscovery {
    private let devDirectory: String

    public init(devDirectory: String = "/dev") {
        self.devDirectory = devDirectory
    }

    public func availableUSBModemPorts() -> [SerialPortDescriptor] {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: devDirectory) else {
            return []
        }
        return entries
            .filter { $0.hasPrefix("cu.usbmodem") }
            .sorted()
            .map { SerialPortDescriptor(path: (devDirectory as NSString).appendingPathComponent($0)) }
    }
}

/// Abstract serial connection used by `SerialHardwareController` so unit tests can drive fake boards.
public protocol SerialConnection: AnyObject, Sendable {
    var portPath: String { get }
    var isOpen: Bool { get }
    var onLineReceived: (@Sendable (String) -> Void)? { get set }
    var onDisconnected: (@Sendable (Error?) -> Void)? { get set }

    func open() throws
    func send(_ data: Data) throws
    func close()
}

/// POSIX USB-CDC serial port reader/writer for `/dev/cu.usbmodem*`.
public final class POSIXSerialConnection: SerialConnection, @unchecked Sendable {
    public let portPath: String
    public var onLineReceived: (@Sendable (String) -> Void)?
    public var onDisconnected: (@Sendable (Error?) -> Void)?

    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.pulsekey.serial.io", qos: .userInitiated)
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var lineBuffer = Data()
    private var _isOpen = false

    public var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isOpen
    }

    public init(portPath: String) {
        self.portPath = portPath
    }

    deinit {
        close()
    }

    public func open() throws {
        lock.lock()
        defer { lock.unlock() }
        if _isOpen { return }

        let openedFD = Darwin.open(portPath, O_RDWR | O_NOCTTY | O_NONBLOCK)
        if openedFD < 0 {
            throw SerialTransportError.openFailed(path: portPath, errnoCode: errno)
        }

        // Prevent concurrent processes from opening the same CDC tty exclusively.
        _ = ioctl(openedFD, TIOCEXCL)

        var options = termios()
        if tcgetattr(openedFD, &options) != 0 {
            let err = errno
            Darwin.close(openedFD)
            throw SerialTransportError.configureFailed(errnoCode: err)
        }

        cfmakeraw(&options)
        cfsetspeed(&options, speed_t(B115200))
        options.c_cflag |= tcflag_t(CLOCAL | CREAD)
        options.c_cflag &= ~tcflag_t(CRTSCTS)
        // A drained nonblocking TTY must report EAGAIN so a zero read can mean EOF.
        options.c_cc.16 = 1 // VMIN
        options.c_cc.17 = 0 // VTIME

        if tcsetattr(openedFD, TCSANOW, &options) != 0 {
            let err = errno
            Darwin.close(openedFD)
            throw SerialTransportError.configureFailed(errnoCode: err)
        }

        // Assert DTR/RTS so ESP32-S3 USB-Serial/JTAG CDC streams reliably.
        var modemBits: Int32 = TIOCM_DTR | TIOCM_RTS
        _ = ioctl(openedFD, TIOCMBIS, &modemBits)

        self.fd = openedFD
        self._isOpen = true
        self.lineBuffer.removeAll(keepingCapacity: true)

        let source = DispatchSource.makeReadSource(fileDescriptor: openedFD, queue: ioQueue)
        source.setEventHandler { [weak self] in
            self?.handleReadable()
        }
        source.setCancelHandler {
            Darwin.close(openedFD)
        }
        self.readSource = source
        source.resume()
    }

    public func send(_ data: Data) throws {
        lock.lock()
        let currentFD = fd
        let openState = _isOpen
        lock.unlock()

        guard openState, currentFD >= 0 else {
            throw SerialTransportError.disconnected
        }

        var writtenTotal = 0
        let count = data.count
        var disconnectError: SerialTransportError?

        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            while writtenTotal < count {
                let remaining = count - writtenTotal
                let res = Darwin.write(currentFD, base.advanced(by: writtenTotal), remaining)
                if res > 0 {
                    writtenTotal += res
                } else if res < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) {
                    usleep(1000)
                } else {
                    disconnectError = .writeFailed(errnoCode: errno)
                    break
                }
            }
        }

        if let disconnectError {
            handleDisconnect(disconnectError)
            throw disconnectError
        }
    }

    public func close() {
        lock.lock()
        let source = readSource
        let currentFD = fd
        fd = -1
        _isOpen = false
        readSource = nil
        lineBuffer.removeAll(keepingCapacity: false)
        lock.unlock()

        if let source {
            source.cancel()
        } else if currentFD >= 0 {
            Darwin.close(currentFD)
        }
    }

    private func handleReadable() {
        lock.lock()
        let currentFD = fd
        let openState = _isOpen
        lock.unlock()

        guard openState, currentFD >= 0 else { return }

        var chunk = [UInt8](repeating: 0, count: 1024)
        while true {
            let n = Darwin.read(currentFD, &chunk, chunk.count)
            if n > 0 {
                appendAndDispatchLines(Data(chunk[0..<n]))
            } else if n == 0 {
                // EOF on USB-CDC means cable unplugged or device reset.
                handleDisconnect(SerialTransportError.disconnected)
                return
            } else {
                let err = errno
                if err == EAGAIN || err == EWOULDBLOCK {
                    return
                }
                if err == EINTR {
                    continue
                }
                handleDisconnect(SerialTransportError.disconnected)
                return
            }
        }
    }

    private func appendAndDispatchLines(_ chunk: Data) {
        var completedLines: [String] = []
        let lineHandler: (@Sendable (String) -> Void)?

        lock.lock()
        lineBuffer.append(chunk)
        while let newlineIndex = lineBuffer.firstIndex(of: 0x0A) {
            let slice = lineBuffer.subdata(in: lineBuffer.startIndex..<newlineIndex)
            lineBuffer.removeSubrange(lineBuffer.startIndex...newlineIndex)
            if let line = String(data: slice, encoding: .utf8)?
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines),
               !line.isEmpty {
                completedLines.append(line)
            }
        }
        if lineBuffer.count > PulseKeyProtocol.maxLineBytes * 4 {
            lineBuffer.removeAll(keepingCapacity: false)
        }
        lineHandler = onLineReceived
        lock.unlock()

        for line in completedLines {
            lineHandler?(line)
        }
    }

    private func handleDisconnect(_ error: Error?) {
        lock.lock()
        let wasOpen = _isOpen
        let handler = onDisconnected
        lock.unlock()

        guard wasOpen else { return }
        close()
        handler?(error)
    }
}

public protocol SerialConnectionFactory: Sendable {
    func makeConnection(portPath: String) -> SerialConnection
}

public struct POSIXSerialConnectionFactory: SerialConnectionFactory {
    public init() {}

    public func makeConnection(portPath: String) -> SerialConnection {
        POSIXSerialConnection(portPath: portPath)
    }
}
