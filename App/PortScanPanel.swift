import UIKit

/// 扫描车辆端口时的浮层：实时显示进度与已发现端口，完成后可复制结果。
final class PortScanViewController: UIViewController {
    private let host: String
    private var logHandler: ((String) -> Void)?

    private let card = UIView()
    private let titleLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let progressLabel = UILabel()
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let foundLabel = UILabel()
    private let actionButton = UIButton(type: .system)
    private var finished = false
    private var resultText = ""

    init(host: String, log: @escaping (String) -> Void) {
        self.host = host
        self.logHandler = log
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.45)

        card.backgroundColor = .secondarySystemBackground
        card.layer.cornerRadius = 16
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        titleLabel.text = CWL("扫描车辆端口")
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        spinner.startAnimating()
        spinner.translatesAutoresizingMaskIntoConstraints = false

        progressLabel.text = CWL("准备中…")
        progressLabel.font = .preferredFont(forTextStyle: .subheadline)
        progressLabel.numberOfLines = 2
        progressLabel.translatesAutoresizingMaskIntoConstraints = false

        progressBar.progress = 0
        progressBar.translatesAutoresizingMaskIntoConstraints = false

        foundLabel.text = CWL("目标 \(host)\n已发现：—")
        foundLabel.font = .preferredFont(forTextStyle: .footnote)
        foundLabel.textColor = .secondaryLabel
        foundLabel.numberOfLines = 4
        foundLabel.translatesAutoresizingMaskIntoConstraints = false

        actionButton.setTitle(CWL("取消"), for: .normal)
        actionButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        actionButton.addTarget(self, action: #selector(primaryTapped), for: .touchUpInside)
        actionButton.translatesAutoresizingMaskIntoConstraints = false

        [titleLabel, spinner, progressLabel, progressBar, foundLabel, actionButton].forEach { card.addSubview($0) }

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            card.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.86),

            titleLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 20),
            titleLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),

            spinner.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            spinner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),

            progressLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 14),
            progressLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            progressLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),

            progressBar.topAnchor.constraint(equalTo: progressLabel.bottomAnchor, constant: 10),
            progressBar.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            progressBar.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),

            foundLabel.topAnchor.constraint(equalTo: progressBar.bottomAnchor, constant: 12),
            foundLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            foundLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),

            actionButton.topAnchor.constraint(equalTo: foundLabel.bottomAnchor, constant: 16),
            actionButton.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            actionButton.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18)
        ])

        beginScan()
    }

    private func beginScan() {
        logHandler?("端口扫描：浮层已打开 · 目标 \(host)")
        PortScanner.shared.onProgress = { [weak self] scanned, total, ports in
            guard let self, !self.finished else { return }
            let percent = Int((Double(scanned) / Double(max(total, 1))) * 100)
            self.progressLabel.text = CWL("已扫描 \(scanned.formattedGrouped) / \(total.formattedGrouped)（\(percent)%）")
            self.progressBar.progress = Float(scanned) / Float(max(total, 1))
            let list = ports.isEmpty ? "—" : ports.map(String.init).joined(separator: "、")
            self.foundLabel.text = CWL("目标 \(self.host)\n已发现 \(ports.count) 个：\(list)")
        }
        PortScanner.shared.onFinish = { [weak self] summary, findings in
            guard let self else { return }
            self.finish(summary: summary, findings: findings.map { ($0.port, PortScanner.serviceName($0.port), $0.latencyMs, $0.banner) })
        }
        PortScanner.shared.start(host: host) { [weak self] text in
            self?.logHandler?(text)
        }
    }

    private func finish(summary: String, findings: [(port: Int, service: String, latency: Int, banner: String?)]) {
        finished = true
        spinner.stopAnimating()
        progressBar.progress = 1
        progressLabel.text = summary
        if findings.isEmpty {
            foundLabel.text = CWL("目标 \(host)\n没有发现开放端口")
        } else {
            let lines = findings.map { item in
                var line = "\(item.port) \(item.service) · \(item.latency)ms"
                if let banner = item.banner, !banner.isEmpty { line += " · \(banner)" }
                return line
            }
            foundLabel.text = CWL("目标 \(host)\n") + lines.joined(separator: "\n")
            resultText = findings.map { "\($0.port)\t\($0.service)\t\($0.latency)ms\t\($0.banner ?? "")" }.joined(separator: "\n")
        }
        actionButton.setTitle(CWL("复制并关闭"), for: .normal)
        actionButton.addTarget(self, action: #selector(copyAndClose), for: .touchUpInside)
    }

    @objc private func primaryTapped() {
        if finished {
            copyAndClose()
            return
        }
        PortScanner.shared.cancel()
        progressLabel.text = CWL("正在停止…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.dismiss(animated: true)
        }
    }

    @objc private func copyAndClose() {
        if !resultText.isEmpty {
            UIPasteboard.general.string = resultText
        }
        dismiss(animated: true)
    }
}

private extension Int {
    var formattedGrouped: String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: self)) ?? "\(self)"
    }
}
