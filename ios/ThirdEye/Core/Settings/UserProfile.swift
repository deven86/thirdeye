import Foundation
import Observation
import UIKit

/// The user's own details, kept only on this iPhone (never sent to an AI provider, the PC or anyone else).
@Observable
final class UserProfile {
    var firstName: String { didSet { save() } }
    var lastName: String { didSet { save() } }
    var email: String { didSet { save() } }
    var phone: String { didSet { save() } }
    private(set) var photo: UIImage?

    private static let key = "profile.v1"
    private static var photoURL: URL {
        let dir = URL.applicationSupportDirectory.appending(path: "profile", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "photo.jpg")
    }

    init() {
        let d = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: String] ?? [:]
        firstName = d["first"] ?? ""
        lastName = d["last"] ?? ""
        email = d["email"] ?? ""
        phone = d["phone"] ?? ""
        photo = (try? Data(contentsOf: Self.photoURL)).flatMap(UIImage.init(data:))
    }

    var fullName: String { [firstName, lastName].filter { !$0.isEmpty }.joined(separator: " ") }
    var initials: String {
        let s = [firstName.first, lastName.first].compactMap { $0 }.map(String.init).joined()
        return s.isEmpty ? "?" : s.uppercased()
    }

    /// Stored small (square, 600 px) and protected like the rest of the app's files.
    func setPhoto(_ data: Data?) {
        guard let data, let image = UIImage(data: data) else {
            photo = nil
            try? FileManager.default.removeItem(at: Self.photoURL)
            return
        }
        let side = min(image.size.width, image.size.height)
        let crop = CGRect(x: (image.size.width - side) / 2, y: (image.size.height - side) / 2, width: side, height: side)
        let target = CGSize(width: 600, height: 600)
        let small = UIGraphicsImageRenderer(size: target).image { _ in
            image.draw(in: CGRect(x: -crop.minX * 600 / side, y: -crop.minY * 600 / side,
                                  width: image.size.width * 600 / side, height: image.size.height * 600 / side))
        }
        photo = small
        try? small.jpegData(compressionQuality: 0.85)?.write(to: Self.photoURL, options: [.atomic, .completeFileProtection])
    }

    private func save() {
        UserDefaults.standard.set(["first": firstName, "last": lastName, "email": email, "phone": phone], forKey: Self.key)
    }
}
