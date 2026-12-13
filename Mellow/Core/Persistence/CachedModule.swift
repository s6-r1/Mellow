import Foundation
import SwiftData

@Model
final class CachedModule {
    @Attribute(.unique) var compositeID: String
    var accountID: String
    var courseID: Int
    var sectionID: Int
    var moduleID: Int
    var name: String
    var moduleType: String
    var moduleDescription: String
    var webURLString: String?
    var fileURLString: String?
    var fileName: String?
    var mimeType: String?
    var fileSize: Int?
    var localCachedPath: String?
    var isCompleted: Bool
    var sortOrder: Int

    var section: CachedSection?

    init(
        accountID: String,
        courseID: Int,
        sectionID: Int,
        moduleID: Int,
        name: String,
        moduleType: String,
        moduleDescription: String = "",
        webURLString: String? = nil,
        fileURLString: String? = nil,
        fileName: String? = nil,
        mimeType: String? = nil,
        fileSize: Int? = nil,
        localCachedPath: String? = nil,
        isCompleted: Bool = false,
        sortOrder: Int = 0
    ) {
        self.compositeID = "\(accountID)::\(moduleID)"
        self.accountID = accountID
        self.courseID = courseID
        self.sectionID = sectionID
        self.moduleID = moduleID
        self.name = name
        self.moduleType = moduleType
        self.moduleDescription = moduleDescription
        self.webURLString = webURLString
        self.fileURLString = fileURLString
        self.fileName = fileName
        self.mimeType = mimeType
        self.fileSize = fileSize
        self.localCachedPath = localCachedPath
        self.isCompleted = isCompleted
        self.sortOrder = sortOrder
    }

    var isPDFResource: Bool {
        if mimeType?.lowercased() == "application/pdf" {
            return true
        }
        return fileName?.lowercased().hasSuffix(".pdf") ?? false
    }

    var requiresWebFallback: Bool {
        ["quiz", "h5pactivity", "lti", "scorm", "workshop"].contains(moduleType.lowercased())
    }
}
