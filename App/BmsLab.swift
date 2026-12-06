import UIKit
import CoreBluetooth

/// Battery research lab: connect a Xiaoha battery, send candidate command frames and
/// capture every notification. Commands come from a remote plan file so the build does
/// not have to change between test rounds.
final class BmsLabViewController: UIViewController, CBCentralManagerDelegate,
        CBPeripheralDelegate, UITableViewDataSource, UITableViewDelegate {
    private let onLog: (String) -> Void
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var altWriteChar: CBCharacteristic?
    private var candidates: [(CBPeripheral, String, Int)] = []
    private var seen = Set<UUID>()
    private var plans: [(name: String, hex: String)] = []
    private let table = UITableView()
    private let logView = UITextView()
    private let hexField = UITextField()
    private var scanTimer: Timer?

    init(onLog: @escaping (String) -> Void) {
        self.onLog = onLog
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) unsupported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "电池实验室"
        view.backgroundColor = .systemBackground
        buildUI()
        central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        loadPlan()
    }
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        scanTimer?.invalidate()
        central?.stopScan()
    }

    // MARK: UI
    private func buildUI() {
        let nav = UINavigationBar(frame: .zero)
        nav.translatesAutoresizingMaskIntoConstraints = false
        let item = UINavigationItem(title: "电池实验室")
        item.rightBarButtonItem = UIBarButtonItem(title: "关闭", style: .done, target: self, action: #selector(close))
        nav.pushItem(item, animated: false)
        view.addSubview(nav)

        let scan = UIButton(type: .system); scan.setTitle("扫描 30 秒", for: .normal)
        scan.addTarget(self, action: #selector(startScan), for: .touchUpInside)
        let reload = UIButton(type: .system); reload.setTitle("重新拉取指令", for: .normal)
        reload.addTarget(self, action: #selector(loadPlan), for: .touchUpInside)
        let stop = UIButton(type: .system); stop.setTitle("断开", for: .normal)
        stop.addTarget(self, action: #selector(disconnectAll), for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [scan, reload, stop])
        row.distribution = .fillEqually; row.translatesAutoresizingMaskIntoConstraints = false

        table.dataSource = self; table.delegate = self
        table.register(UITableViewCell.self, forCellReuseIdentifier: "c")
        table.translatesAutoresizingMaskIntoConstraints = false

        hexField.placeholder = "自定义 HEX（空格可选）"
        hexField.borderStyle = .roundedRect
        hexField.autocapitalizationType = .allCharacters
        hexField.autocorrectionType = .no
        hexField.translatesAutoresizingMaskIntoConstraints = false
        let send = UIButton(type: .system); send.setTitle("发送", for: .normal)
        send.addTarget(self, action: #selector(sendTyped), for: .touchUpInside)
        let sendRow = UIStackView(arrangedSubviews: [hexField, send])
        sendRow.translatesAutoresizingMaskIntoConstraints = false

        logView.isEditable = false
        logView.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        logView.translatesAutoresizingMaskIntoConstraints = false

        [nav, row, table, sendRow, logView].forEach { view.addSubview($0) }
        NSLayoutConstraint.activate([
            nav.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            nav.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            nav.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            nav.heightAnchor.constraint(equalToConstant: 44),
            row.topAnchor.constraint(equalTo: nav.bottomAnchor, constant: 4),
            row.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            table.topAnchor.constraint(equalTo: row.bottomAnchor, constant: 4),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.28),
            sendRow.topAnchor.constraint(equalTo: table.bottomAnchor, constant: 4),
            sendRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            sendRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            logView.topAnchor.constraint(equalTo: sendRow.bottomAnchor, constant: 4),
            logView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            logView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            logView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])
    }
    @objc private func close() { dismiss(animated: true) }

    // MARK: plan
    @objc private func loadPlan() {
        let url = URL(string: "https://doc.hhyy.de5.net/cwlog/plan.txt")!
        var req = URLRequest(url: url); req.timeoutInterval = 8
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { [weak self] data, _, err in
            guard let self else { return }
            var parsed: [(String, String)] = []
            if let data, let text = String(data: data, encoding: .utf8) {
                for line in text.split(separator: "\n") {
                    let t = line.trimmingCharacters(in: .whitespaces)
                    if t.isEmpty || t.hasPrefix("#") { continue }
                    let parts = t.split(separator: "|", maxSplits: 1).map(String.init)
                    if parts.count == 2, !parts[1].isEmpty { parsed.append((parts[0], parts[1])) }
                }
            }
            let msg = parsed.isEmpty
                ? "指令计划拉取失败（\(err?.localizedDescription ?? "empty")），使用内置候选"
                : "指令计划已加载：\(parsed.count) 条"
            DispatchQueue.main.async {
                self.plans = parsed.isEmpty ? Self.builtinPlans : parsed
                self.table.reloadData()
                self.note(msg)
            }
        }.resume()
    }
    private static let builtinPlans: [(String, String)] = [
        ("读保持寄存器(03)", "0300000010"),
        ("读输入寄存器(04)", "0400000010"),
        ("读状态(01)", "0100000010"),
        ("唤醒(5A)", "5A"),
        ("握手(AA55)", "AA55")
    ]

    // MARK: scan
    @objc private func startScan() {
        guard let central, central.state == .poweredOn else { return note("蓝牙未就绪"); }
        candidates.removeAll(); seen.removeAll(); table.reloadData()
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        note("开始扫描 30 秒")
        scanTimer?.invalidate()
        scanTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
            self?.central?.stopScan(); self?.note("扫描结束，共 \(self?.candidates.count ?? 0) 台")
        }
    }
    @objc private func disconnectAll() {
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        peripheral = nil; writeChar = nil; altWriteChar = nil
        central?.stopScan(); note("已断开")
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        note("central \(c.state == .poweredOn ? "poweredOn" : "state=\(c.state.rawValue)")")
    }
    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard !seen.contains(p.identifier) else { return }
        seen.insert(p.identifier)
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
        candidates.append((p, name, RSSI.intValue))
        table.reloadData()
        note("发现 \(name.isEmpty ? "(无名)" : name) rssi=\(RSSI.intValue)")
    }
    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        peripheral = p; p.delegate = self
        note("已连接 \(p.name ?? "")")
        p.discoverServices(nil)
    }
    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        note("连接失败 \(p.name ?? "") \(error?.localizedDescription ?? "")")
    }
    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        note("已断开 \(p.name ?? "") \(error?.localizedDescription ?? "")")
        writeChar = nil; altWriteChar = nil
    }
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        for s in p.services ?? [] {
            note("服务 \(s.uuid.uuidString)")
            p.discoverCharacteristics(nil, for: s)
        }
    }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for ch in s.characteristics ?? [] {
            var props: [String] = []
            if ch.properties.contains(.write) { props.append("write") }
            if ch.properties.contains(.writeWithoutResponse) { props.append("writeNR") }
            if ch.properties.contains(.notify) || ch.properties.contains(.indicate) {
                props.append("notify"); p.setNotifyValue(true, for: ch)
            }
            if ch.properties.contains(.read) { props.append("read"); p.readValue(for: ch) }
            note("  特征 \(ch.uuid.uuidString) [\(props.joined(separator: ","))]")
            let u = ch.uuid.uuidString.uppercased()
            if u.contains("8901") { writeChar = ch }
            else if u.contains("6901") { altWriteChar = ch }
        }
    }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard let d = ch.value else { return }
        note("RX \(ch.uuid.uuidString) \(d.count)B \(hex(d)) \(ascii(d))")
    }
    func peripheral(_ p: CBPeripheral, didWriteValueFor ch: CBCharacteristic, error: Error?) {
        if let e = error { note("写失败 \(ch.uuid.uuidString) \(e.localizedDescription)") }
        else { note("写成功 \(ch.uuid.uuidString)") }
    }

    // MARK: send
    private func send(hexString: String, label: String) {
        guard let p = peripheral, let ch = writeChar ?? altWriteChar else { return note("先连接电池") }
        guard let data = Data(hex: hexString) else { return note("HEX 无效：\(hexString)") }
        note("TX[\(label)] \(ch.uuid.uuidString) \(data.count)B \(hexString.uppercased())")
        p.writeValue(data, for: ch, type: .withResponse)
    }
    @objc private func sendTyped() {
        let t = (hexField.text ?? "").replacingOccurrences(of: " ", with: "")
        guard !t.isEmpty else { return }
        send(hexString: t, label: "自定义")
    }

    // MARK: table
    func tableView(_ t: UITableView, numberOfRowsInSection s: Int) -> Int { candidates.count + plans.count + 1 }
    func tableView(_ t: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = t.dequeueReusableCell(withIdentifier: "c", for: indexPath)
        var cfg = cell.defaultContentConfiguration()
        if indexPath.row == 0 {
            cfg.text = "— 传感器/电池 —"; cfg.secondaryText = "点设备连接"
        } else if indexPath.row <= candidates.count {
            let (p, name, rssi) = candidates[indexPath.row - 1]
            cfg.text = name.isEmpty ? p.identifier.uuidString.prefix(8).description : name
            cfg.secondaryText = "RSSI \(rssi) 点按连接"
        } else {
            let plan = plans[indexPath.row - candidates.count - 1]
            cfg.text = "TX \(plan.name)"
            cfg.secondaryText = plan.hex
        }
        cell.contentConfiguration = cfg
        return cell
    }
    func tableView(_ t: UITableView, didSelectRowAt indexPath: IndexPath) {
        t.deselectRow(at: indexPath, animated: true)
        if indexPath.row == 0 { return }
        if indexPath.row <= candidates.count {
            let (p, _, _) = candidates[indexPath.row - 1]
            central?.stopScan(); scanTimer?.invalidate()
            if let old = peripheral, old.identifier != p.identifier { central?.cancelPeripheralConnection(old) }
            peripheral = p; p.delegate = self
            note("手动连接 \(p.name ?? String(p.identifier.uuidString.prefix(8)))")
            central?.connect(p, options: nil)
        } else {
            let plan = plans[indexPath.row - candidates.count - 1]
            send(hexString: plan.hex, label: plan.name)
        }
    }

    // MARK: helpers
    private func note(_ s: String) {
        onLog("[电池实验室] \(s)")
        let stamp = DateFormatter(); stamp.dateFormat = "HH:mm:ss.SSS"
        logView.text = (logView.text ?? "") + stamp.string(from: Date()) + "  " + s + "\n"
    }
    private func hex(_ d: Data) -> String { d.map { String(format: "%02X", $0) }.joined() }
    private func ascii(_ d: Data) -> String {
        let s = String(data: d, encoding: .utf8) ?? ""
        return s.isEmpty ? "" : "| " + s.replacingOccurrences(of: "\n", with: " ")
    }
}

enum BmsLabPresenter {
    private static var presented = false
    static func presentIfNeeded(from vc: UIViewController, onLog: @escaping (String) -> Void) {
        guard !presented, (Bundle.main.object(forInfoDictionaryKey: "BmsLabAutoStart") as? Bool) == true else { return }
        presented = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak vc] in
            guard let vc else { return }
            let lab = BmsLabViewController(onLog: onLog)
            lab.modalPresentationStyle = .fullScreen
            vc.present(lab, animated: true)
        }
    }
}

extension Data {
    init?(hex: String) {
        let s = hex.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
        guard s.count % 2 == 0, !s.isEmpty else { return nil }
        var out = [UInt8](); out.reserveCapacity(s.count / 2)
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            guard let b = UInt8(s[i..<j], radix: 16) else { return nil }
            out.append(b); i = j
        }
        self = Data(out)
    }
}
