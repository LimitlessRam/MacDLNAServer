import Foundation

enum UPnPErrorCode: Int {
    case invalidAction = 401
    case invalidArgs = 402
    case actionFailed = 501
    case noSuchObject = 701

    var descriptionText: String {
        switch self {
        case .invalidAction: return "Invalid Action"
        case .invalidArgs: return "Invalid Args"
        case .actionFailed: return "Action Failed"
        case .noSuchObject: return "No such object"
        }
    }
}

enum SOAP {
    static func envelope(serviceType: String, action: String, body: String) -> String {
        """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
          <s:Body>
            <u:\(action)Response xmlns:u="\(serviceType)">
        \(body)
            </u:\(action)Response>
          </s:Body>
        </s:Envelope>
        """
    }

    static func fault(_ code: UPnPErrorCode) -> String {
        """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
          <s:Body>
            <s:Fault>
              <faultcode>s:Client</faultcode>
              <faultstring>UPnPError</faultstring>
              <detail>
                <UPnPError xmlns="urn:schemas-upnp-org:control-1-0">
                  <errorCode>\(code.rawValue)</errorCode>
                  <errorDescription>\(code.descriptionText)</errorDescription>
                </UPnPError>
              </detail>
            </s:Fault>
          </s:Body>
        </s:Envelope>
        """
    }

    static func arg(_ name: String, _ value: String, escape: Bool = true) -> String {
        let inner = escape ? XMLUtil.escape(value) : value
        return "      <\(name)>\(inner)</\(name)>"
    }
}

enum DIDLLite {
    static func wrap(_ inner: String) -> String {
        """
        <DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/" xmlns:dlna="urn:schemas-dlna-org:metadata-1-0/">
        \(inner)
        </DIDL-Lite>
        """
    }

    static func container(_ object: MediaObject) -> String {
        let date = object.modified.map { isoDate($0) } ?? ""
        let dateTag = date.isEmpty ? "" : "    <dc:date>\(date)</dc:date>\n"
        return """
          <container id="\(XMLUtil.escape(object.id))" parentID="\(XMLUtil.escape(object.parentID))" restricted="1" searchable="0" childCount="\(object.childCount)">
            <dc:title>\(XMLUtil.escape(object.title))</dc:title>
            <upnp:class>\(object.upnpClass)</upnp:class>
        \(dateTag)  </container>
        """
    }

    static func item(_ object: MediaObject, mediaURI: String) -> String {
        let mime = object.mimeType ?? "application/octet-stream"
        let protocolInfo = UPnPDocuments.protocolInfo(mime: mime)
        let date = object.modified.map { isoDate($0) } ?? ""
        let dateTag = date.isEmpty ? "" : "    <dc:date>\(date)</dc:date>\n"
        return """
          <item id="\(XMLUtil.escape(object.id))" parentID="\(XMLUtil.escape(object.parentID))" restricted="1">
            <dc:title>\(XMLUtil.escape(object.title))</dc:title>
            <upnp:class>\(object.upnpClass)</upnp:class>
        \(dateTag)    <res protocolInfo="\(protocolInfo)" size="\(object.fileSize)">\(XMLUtil.escape(mediaURI))</res>
          </item>
        """
    }

    static func isoDate(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate]
        return f.string(from: date)
    }
}
