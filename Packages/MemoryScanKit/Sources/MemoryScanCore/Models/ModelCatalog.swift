import Foundation

public enum ModelRole: String, Codable, Sendable, CaseIterable {
    case detector, recognizer
}

/// Beschreibt ein Modellartefakt unveränderlich: Quelle, Größe und Prüfsumme gehören zusammen.
public struct ModelDescriptor: Sendable, Equatable, Identifiable {
    public let role: ModelRole
    public let name: String
    public let version: String
    public let fileName: String
    public let url: URL
    public let byteCount: Int64
    public let sha256: String
    public let license: String
    public let licenseURL: URL
    public let sourceURL: URL

    public var id: String { "\(role.rawValue)-\(version)" }

    public init(role: ModelRole, name: String, version: String, fileName: String, url: URL, byteCount: Int64,
                sha256: String, license: String, licenseURL: URL, sourceURL: URL) {
        self.role = role
        self.name = name
        self.version = version
        self.fileName = fileName
        self.url = url
        self.byteCount = byteCount
        self.sha256 = sha256
        self.license = license
        self.licenseURL = licenseURL
        self.sourceURL = sourceURL
    }
}

public struct ModelCatalog: Sendable, Equatable {
    public let detector: ModelDescriptor
    public let recognizer: ModelDescriptor

    public init(detector: ModelDescriptor, recognizer: ModelDescriptor) {
        precondition(detector.role == .detector && recognizer.role == .recognizer)
        self.detector = detector
        self.recognizer = recognizer
    }

    public var all: [ModelDescriptor] { [detector, recognizer] }

    public subscript(role: ModelRole) -> ModelDescriptor { role == .detector ? detector : recognizer }

    /// Stand von opencv_zoo, auf den alle Adressen zeigen. Ein Commit ist unveränderlich, ein Branch nicht.
    public static let zooCommit = "48b10fa505aeb51fbd127fc60a5c660040e823b7"

    /// Größen und Prüfsummen stammen aus den Git-LFS-Zeigern dieses Commits.
    public static let official: ModelCatalog = {
        let media = "https://media.githubusercontent.com/media/opencv/opencv_zoo/\(zooCommit)/models"
        let pages = "https://github.com/opencv/opencv_zoo/blob/\(zooCommit)/models"
        func link(_ text: String) -> URL { URL(string: text)! }
        return ModelCatalog(
            detector: ModelDescriptor(
                role: .detector, name: "YuNet", version: "2023mar", fileName: "face_detection_yunet_2023mar.onnx",
                url: link("\(media)/face_detection_yunet/face_detection_yunet_2023mar.onnx"),
                byteCount: 232_589, sha256: "8f2383e4dd3cfbb4553ea8718107fc0423210dc964f9f4280604804ed2552fa4",
                license: "MIT", licenseURL: link("\(pages)/face_detection_yunet/LICENSE"),
                sourceURL: link("\(pages)/face_detection_yunet/README.md")),
            recognizer: ModelDescriptor(
                role: .recognizer, name: "SFace", version: "2021dec", fileName: "face_recognition_sface_2021dec.onnx",
                url: link("\(media)/face_recognition_sface/face_recognition_sface_2021dec.onnx"),
                byteCount: 38_696_353, sha256: "0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79",
                license: "Apache 2.0", licenseURL: link("\(pages)/face_recognition_sface/LICENSE"),
                sourceURL: link("\(pages)/face_recognition_sface/README.md")))
    }()
}
