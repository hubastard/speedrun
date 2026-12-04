import Photos
import UIKit

// The iOS regression app (dev/regressions/ios.sh): a counter to show the agent still answers,
// the Photos authorization as the app sees it at launch, without asking (issue #31), and,
// launched with `-mode far`, an accessibility element whose frame is finite but beyond Int's
// range, as XCTest reports for some off-screen React Native views (issue #30).
final class ViewController: UIViewController {
    let photos = UILabel()
    let taps = UILabel()
    var count = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let title = UILabel()
        title.text = "Regression test"
        photos.accessibilityIdentifier = "photos"
        taps.text = "Taps: 0"
        taps.accessibilityIdentifier = "taps"
        let tap = UIButton(type: .system)
        tap.setTitle("Count", for: .normal)
        tap.addTarget(self, action: #selector(tapped), for: .touchUpInside)
        var views: [UIView] = [title, photos, taps, tap]
        if UserDefaults.standard.string(forKey: "mode") == "far" {
            let mode = UILabel()
            mode.text = "Far element shown"
            views.append(mode)
            views.append(FarView())
        }
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                                     stack.centerYAnchor.constraint(equalTo: view.centerYAnchor)])
        showPhotos()
        NotificationCenter.default.addObserver(self, selector: #selector(showPhotos),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    @objc func tapped() {
        count += 1
        taps.text = "Taps: \(count)"
    }

    @objc func showPhotos() {
        let s: String
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: s = "authorized"
        case .limited: s = "limited"
        case .denied: s = "denied"
        case .restricted: s = "restricted"
        case .notDetermined: s = "not determined"
        @unknown default: s = "unknown"
        }
        photos.text = "Photos: \(s)"
    }
}

// A view whose one accessibility element sits at -1e19: finite, far below Int.min.
final class FarView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        let far = UIAccessibilityElement(accessibilityContainer: self)
        far.accessibilityLabel = "Far away"
        far.accessibilityIdentifier = "far"
        far.accessibilityFrame = CGRect(x: -1e19, y: -1e19, width: 10, height: 10)
        accessibilityElements = [far]
        heightAnchor.constraint(equalToConstant: 10).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
}

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        window = UIWindow(frame: UIScreen.main.bounds)
        window?.rootViewController = ViewController()
        window?.makeKeyAndVisible()
        return true
    }
}
