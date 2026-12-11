import CoreBluetooth
import UIKit

/// 车辆 BLE 探测页：扫描附近 BLE 设备、标出带 CFMOTO 服务（0xB354）的设备、
/// 连接后 dump 服务/特征并打印所有通知帧。结果同时写入 App 日志。
final class BleVehicleProbeViewController: UIViewController {
    /// CFMOTO / 极核车辆 BLE 的主服务（来自 open-cfmoto 逆向文档）。
    static let cfmotoService = CBUUID(string: "0000B354-D6D8-C7EC-BDF0-EAB1BFC6BCBC")
    static let cfmotoWrite = CBUUID(string: "0000B356-D6D8-C7EC-BDF0-EAB1BFC6BCBC")
    static let cfmotoNotify = CBUUID(string: "0000B357-D6D8-C7EC-BDF0-EAB1BFC6BCBC")

    private let logHandler: (String) -> Void
    private var central: CBCentralManager?
    private var scanning = false
    private var scanTimer: Timer?
    private var devices: [CBPeripheral] = []
    private var names: [UUID: String] = [:]
    private var rssis: [UUID: Int] = [:]
    private var cfFlags: Set<UUID> = []
    private var connected: CBPeripheral?
    private var pendingNotifyLog = 0

    private let statusLabel = UILabel()
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let hexField = UITextField()
    private let sendButton = UIButton(type: .system)
    private var writable: [CBCharacteristic] = []

    init(log: @escaping (String) -> Void) {
        self.logHandler = log
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = CWL("车辆 BLE 探测")
        view.backgroundColor = .systemGroupedBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: CWL("重扫"), style: .plain, target: self, action: #selector(rescan))

        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.text = CWL("准备中…")

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")

        hexField.placeholder = CWL("hex，如 ABCD5A0000F3CF")
        hexField.borderStyle = .roundedRect
        hexField.autocapitalizationType = .allCharacters
        hexField.autocorrectionType = .no
        hexField.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        hexField.delegate = self
        sendButton.setTitle(CWL("发送"), for: .normal)
        sendButton.addTarget(self, action: #selector(sendHex), for: .touchUpInside)
        let sendRow = UIStackView(arrangedSubviews: [hexField, sendButton])
        sendRow.axis = .horizontal
        sendRow.spacing = 8

        let stack = UIStackView(arrangedSubviews: [statusLabel, tableView, sendRow])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])
        central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    @objc private func rescan() {
        devices.removeAll(); names.removeAll(); rssis.removeAll(); cfFlags.removeAll()
        tableView.reloadData()
        if connected == nil { startScan() }
    }

    private func startScan() {
        guard let central, central.state == .poweredOn else {
            statusLabel.text = CWL("蓝牙未就绪，请稍候或检查系统蓝牙。")
            return
        }
        scanning = true
        names.removeAll(); rssis.removeAll(); devices.removeAll(); cfFlags.removeAll()
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        statusLabel.text = CWL("扫描中…（15 秒，点设备可连接）")
        logHandler("BLE 车辆探测：开始扫描 15 秒")
        scanTimer?.invalidate()
        scanTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
            self?.stopScan(reason: "完成")
        }
    }

    private func stopScan(reason: String) {
        guard scanning else { return }
        scanning = false
        scanTimer?.invalidate()
        central?.stopScan()
        statusLabel.text = CWL("扫描\(reason)：\(devices.count) 台，其中 \(cfFlags.count) 台带 CFMOTO 服务")
        logHandler("BLE 车辆探测：扫描\(reason)，共 \(devices.count) 台，带 CFMOTO 服务 \(cfFlags.count) 台")
        if connected == nil,
           let target = devices.first(where: { (names[$0.identifier] ?? "").uppercased().contains("ZEEHO") }) {
            logHandler("BLE 自动连接：\(names[target.identifier] ?? "")")
            central?.connect(target, options: nil)
        }
        for (i, p) in devices.enumerated() {
            let n = names[p.identifier] ?? "未知"
            let r = rssis[p.identifier] ?? 0
            let flag = cfFlags.contains(p.identifier) ? "★CF" : ""
            logHandler("BLE 设备[\(i)] \(n) \(p.identifier.uuidString) rssi=\(r) \(flag)")
        }
    }
}

extension BleVehicleProbeViewController: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if !scanning { startScan() }
        case .unauthorized:
            statusLabel.text = CWL("蓝牙权限被拒绝，请在系统设置里允许。")
            logHandler("BLE 车辆探测：蓝牙权限被拒绝")
        case .poweredOff:
            statusLabel.text = CWL("蓝牙已关闭。")
        default:
            statusLabel.text = CWL("蓝牙状态：\(central.state.rawValue)")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        if !devices.contains(where: { $0.identifier == peripheral.identifier }) {
            devices.append(peripheral)
        }
        if !name.isEmpty { names[peripheral.identifier] = name }
        rssis[peripheral.identifier] = RSSI.intValue
        if let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID],
           services.contains(Self.cfmotoService) { cfFlags.insert(peripheral.identifier) }
        tableView.reloadData()
        statusLabel.text = CWL("扫描中… \(devices.count) 台 · 带 CFMOTO 服务 \(cfFlags.count) 台")
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connected = peripheral
        peripheral.delegate = self
        logHandler("BLE 已连接：\(names[peripheral.identifier] ?? "未知") \(peripheral.identifier.uuidString)")
        statusLabel.text = CWL("已连接 \(names[peripheral.identifier] ?? "未知")，正在发现服务…")
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        logHandler("BLE 连接失败：\(names[peripheral.identifier] ?? "未知") \(error.map { "\($0)" } ?? "无错误")")
        connected = nil
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        logHandler("BLE 断开：\(names[peripheral.identifier] ?? "未知") \(error.map { "\($0)" } ?? "")")
        connected = nil
        statusLabel.text = CWL("已断开，点「重扫」重新扫描。")
    }
}

extension BleVehicleProbeViewController: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error { logHandler("BLE 发现服务失败：\(error)"); return }
        let services = peripheral.services ?? []
        logHandler("BLE 服务数：\(services.count)")
        for service in services {
            let mark = service.uuid == Self.cfmotoService ? " ★CFMOTO" : ""
            logHandler("BLE 服务 \(service.uuid.uuidString)\(mark)")
            peripheral.discoverCharacteristics(nil, for: service)
        }
        statusLabel.text = CWL("服务 \(services.count) 个，正在发现特征…")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error { logHandler("BLE 发现特征失败：\(error)"); return }
        for ch in service.characteristics ?? [] {
            logHandler("BLE 特征 \(ch.uuid.uuidString) props=\(ch.properties.rawValue)")
            if ch.properties.contains(.write) || ch.properties.contains(.writeWithoutResponse) {
                writable.append(ch)
                logHandler("BLE 可写特征 \(ch.uuid.uuidString)")
            }
            if ch.properties.contains(.notify) || ch.properties.contains(.indicate) {
                peripheral.setNotifyValue(true, for: ch)
                logHandler("BLE 已订阅 \(ch.uuid.uuidString)")
            }
        }
        if peripheral.services?.allSatisfy({ ($0.characteristics?.isEmpty ?? true) }) == true {
            statusLabel.text = CWL("无特征可读（可能需要在车辆上操作解锁）。")
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value, !data.isEmpty else { return }
        if pendingNotifyLog < 40 {
            pendingNotifyLog += 1
            let hex = data.prefix(64).map { String(format: "%02x", $0) }.joined()
            logHandler("BLE 通知 \(characteristic.uuid.uuidString.prefix(4)) \(data.count)B \(hex)")
        } else if pendingNotifyLog == 40 {
            pendingNotifyLog += 1
            logHandler("BLE 通知：已达 40 条，后续不再逐条记录")
        }
    }
}

extension BleVehicleProbeViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { devices.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        let p = devices[indexPath.row]
        var config = cell.defaultContentConfiguration()
        let name = names[p.identifier] ?? "未知设备"
        let rssi = rssis[p.identifier] ?? 0
        let flag = cfFlags.contains(p.identifier) ? " ★CFMOTO" : ""
        config.text = name + flag
        config.secondaryText = "\(p.identifier.uuidString.prefix(8))… rssi \(rssi)"
        cell.contentConfiguration = config
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let p = devices[indexPath.row]
        central?.stopScan()
        scanning = false
        scanTimer?.invalidate()
        central?.connect(p, options: nil)
        statusLabel.text = CWL("正在连接 \(names[p.identifier] ?? "未知")…")
        logHandler("BLE 连接请求：\(names[p.identifier] ?? "未知") \(p.identifier.uuidString)")
    }
}


extension BleVehicleProbeViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        sendHex(); return true
    }
}

extension BleVehicleProbeViewController {
    @objc private func sendHex() {
        guard let peripheral = connected else {
            statusLabel.text = CWL("未连接，先点一个设备。"); return
        }
        guard let text = hexField.text?.replacingOccurrences(of: " ", with: ""),
              !text.isEmpty, text.count % 2 == 0,
              let data = Self.data(fromHex: text) else {
            statusLabel.text = CWL("十六进制格式不对。"); return
        }
        guard let target = writable.first(where: { $0.uuid == Self.cfmotoWrite }) ?? writable.first else {
            statusLabel.text = CWL("没有可写特征。"); return
        }
        let type: CBCharacteristicWriteType = target.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(data, for: target, type: type)
        let hex = data.map { String(format: "%02x", $0) }.joined()
        logHandler("BLE 发送 -> \(target.uuid.uuidString.prefix(4)) \(data.count)B \(hex)")
        statusLabel.text = CWL("已发送 \(data.count) 字节")
    }

    static func data(fromHex hex: String) -> Data? {
        var out = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        return out
    }
}
