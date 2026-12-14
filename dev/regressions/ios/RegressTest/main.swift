import Contacts
import EventKit
import Photos
import UIKit

// The iOS regression app (dev/regressions/ios.sh): a counter to show the agent still answers,
// the Photos, Contacts and Calendar authorizations as the app sees them, without asking (issue
// #31), and,
// launched with `-mode far`, an accessibility element whose frame is finite but beyond Int's
// range, as XCTest reports for some off-screen React Native views (issue #30); launched with
// `-mode below`, a button whose center is below the screen, where the hit test fails (issue #37).
final class ViewController: UIViewController {
    let photos = UILabel()
    let contacts = UILabel()
    let calendar = UILabel()
    let taps = UILabel()
    var count = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let title = UILabel()
        title.text = "Regression test"
        photos.accessibilityIdentifier = "photos"
        contacts.accessibilityIdentifier = "contacts"
        calendar.accessibilityIdentifier = "calendar"
        taps.text = "Taps: 0"
        taps.accessibilityIdentifier = "taps"
        let tap = UIButton(type: .system)
        tap.setTitle("Count", for: .normal)
        tap.addTarget(self, action: #selector(tapped), for: .touchUpInside)
        var views: [UIView] = [title, photos, contacts, calendar, taps, tap]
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
        if UserDefaults.standard.string(forKey: "mode") == "below" {
            // 170 points of its 900 on the screen: enough to be tapped, its center well below.
            let below = UIButton(type: .system)
            below.setTitle("Below the screen", for: .normal)
            below.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(below)
            NSLayoutConstraint.activate([below.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                                         below.topAnchor.constraint(equalTo: view.bottomAnchor, constant: -170),
                                         below.heightAnchor.constraint(equalToConstant: 900)])
        }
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
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: contacts.text = "Contacts: authorized"
        case .notDetermined: contacts.text = "Contacts: not determined"
        default: contacts.text = "Contacts: other"
        }
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: calendar.text = "Calendar: full access"
        case .notDetermined: calendar.text = "Calendar: not determined"
        default: calendar.text = "Calendar: other"
        }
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

// A scene of its own: iOS 27 ends an app that adopts no scene lifecycle as it starts.
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        window = UIWindow(windowScene: scene)
        window?.rootViewController = ViewController()
        window?.makeKeyAndVisible()
    }
}
