import Foundation
import DLNACore

@main
enum DLNACoreSmoke {
    static func main() {
        var failures = 0

        func check(_ name: String, _ condition: () -> Bool) {
            if condition() {
                print("PASS  \(name)")
            } else {
                failures += 1
                print("FAIL  \(name)")
            }
        }

        check("no header is entire file") {
            ByteRange.parse(header: nil, fileSize: 1000) == .entireFile
                && ByteRange.parse(header: "", fileSize: 1000) == .entireFile
        }

        let closed = ByteRange.parse(header: "bytes=0-499", fileSize: 1000)
        check("closed range") { closed == .partial(ByteRange(start: 0, end: 499, total: 1000)) }
        if case .partial(let range) = closed {
            check("closed range length") { range.length == 500 }
            check("content-range header") { range.contentRangeHeader == "bytes 0-499/1000" }
        } else {
            check("closed range length") { false }
            check("content-range header") { false }
        }

        check("open-ended range") {
            ByteRange.parse(header: "bytes=500-", fileSize: 1000)
                == .partial(ByteRange(start: 500, end: 999, total: 1000))
        }
        check("suffix range") {
            ByteRange.parse(header: "bytes=-100", fileSize: 1000)
                == .partial(ByteRange(start: 900, end: 999, total: 1000))
        }
        check("range clamped to size") {
            ByteRange.parse(header: "bytes=0-9999", fileSize: 1000)
                == .partial(ByteRange(start: 0, end: 999, total: 1000))
        }
        check("unsatisfiable past EOF") {
            ByteRange.parse(header: "bytes=1000-2000", fileSize: 1000) == .unsatisfiable
        }
        check("empty file ignores range") {
            ByteRange.parse(header: "bytes=0-10", fileSize: 0) == .entireFile
        }

        check("root object id") {
            MediaLibrary.encodeID(relativePath: "", isDirectory: true) == "0"
                && MediaLibrary.decodeID("0")?.relativePath == ""
                && MediaLibrary.decodeID("0")?.isDirectory == true
        }

        let fileID = MediaLibrary.encodeID(relativePath: "Movies/Film.mkv", isDirectory: false)
        check("file object id") {
            fileID.hasPrefix("i-")
                && MediaLibrary.decodeID(fileID)?.relativePath == "Movies/Film.mkv"
                && MediaLibrary.decodeID(fileID)?.isDirectory == false
        }

        let dirID = MediaLibrary.encodeID(relativePath: "Shows", isDirectory: true)
        check("directory object id") {
            dirID.hasPrefix("c-")
                && MediaLibrary.decodeID(dirID)?.relativePath == "Shows"
                && MediaLibrary.decodeID(dirID)?.isDirectory == true
        }

        check("xml escape") {
            XMLUtil.escape(#"a&b<c>"d"'e"#) == "a&amp;b&lt;c&gt;&quot;d&quot;&apos;e"
        }

        let xml = """
        <u:Browse xmlns:u="urn:schemas-upnp-org:service:ContentDirectory:1">
          <ObjectID>0</ObjectID>
          <BrowseFlag>BrowseDirectChildren</BrowseFlag>
          <StartingIndex>10</StartingIndex>
        </u:Browse>
        """
        check("xml extract") {
            XMLUtil.extract(tag: "ObjectID", from: xml) == "0"
                && XMLUtil.extract(tag: "BrowseFlag", from: xml) == "BrowseDirectChildren"
                && XMLUtil.extractInt(tag: "StartingIndex", from: xml, default: 0) == 10
        }

        check("mime types") {
            MediaLibrary.mimeType(for: URL(fileURLWithPath: "/a/b.mkv")) == "video/x-matroska"
                && MediaLibrary.mimeType(for: URL(fileURLWithPath: "/a/b.mp4")) == "video/mp4"
                && MediaLibrary.mimeType(for: URL(fileURLWithPath: "/a/b.mp3")) == "audio/mpeg"
                && MediaLibrary.mimeType(for: URL(fileURLWithPath: "/a/b.txt")) == nil
        }

        if LocalIPv4.primary() != nil {
            do {
                try runHTTPIntegration(&failures)
            } catch {
                failures += 1
                print("FAIL  http integration (\(error.localizedDescription))")
            }
        } else {
            print("SKIP  http integration (no LAN IPv4)")
        }

        if failures > 0 {
            fputs("\(failures) check(s) failed\n", stderr)
            exit(1)
        }
        print("All checks passed.")
    }

    static func runHTTPIntegration(_ failures: inout Int) throws {
        func check(_ name: String, _ condition: () -> Bool) {
            if condition() {
                print("PASS  \(name)")
            } else {
                failures += 1
                print("FAIL  \(name)")
            }
        }

        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("dlna-smoke-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        var payload = Data(count: 4096)
        for i in 0..<payload.count { payload[i] = UInt8(i % 256) }
        try payload.write(to: dir.appendingPathComponent("clip.mp4"))

        let server = DLNAServer(port: 0)
        let started = DispatchSemaphore(value: 0)
        var startError: Error?
        Task {
            do {
                try await server.start(rootFolder: dir)
            } catch {
                startError = error
            }
            started.signal()
        }
        started.wait()
        if let startError { throw startError }
        defer { server.stop() }

        let base = server.baseURL
        let desc = try Data(contentsOf: URL(string: "\(base)/description.xml")!)
        let descText = String(data: desc, encoding: .utf8) ?? ""
        check("description.xml") {
            descText.contains("urn:schemas-upnp-org:device:MediaServer:1")
                && descText.contains("Mac DLNA Server")
        }

        let objectID = MediaLibrary.encodeID(relativePath: "clip.mp4", isDirectory: false)
        var rangeRequest = URLRequest(url: URL(string: "\(base)/media/\(objectID)")!)
        rangeRequest.setValue("bytes=100-199", forHTTPHeaderField: "Range")

        let box = HTTPBox()
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: rangeRequest) { data, response, error in
            box.data = data
            box.response = response as? HTTPURLResponse
            box.error = error
            sem.signal()
        }.resume()
        sem.wait()

        check("range request 206") {
            box.error == nil
                && box.response?.statusCode == 206
                && box.response?.value(forHTTPHeaderField: "Content-Range") == "bytes 100-199/4096"
                && box.data == payload.subdata(in: 100..<200)
        }

        // Nested relative paths used to be stored as a single path component.
        let movies = dir.appendingPathComponent("Movies", isDirectory: true)
        try fm.createDirectory(at: movies, withIntermediateDirectories: true)
        try payload.write(to: movies.appendingPathComponent("nested.mp4"))
        let nestedID = MediaLibrary.encodeID(relativePath: "Movies/nested.mp4", isDirectory: false)
        let nestedBox = fetch(URLRequest(url: URL(string: "\(base)/media/\(nestedID)")!))
        check("nested media path") {
            nestedBox.error == nil
                && nestedBox.response?.statusCode == 200
                && nestedBox.data == payload
        }

        var browse = URLRequest(url: URL(string: "\(base)/ContentDirectory/control")!)
        browse.httpMethod = "POST"
        browse.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        browse.setValue("\"urn:schemas-upnp-org:service:ContentDirectory:1#Browse\"", forHTTPHeaderField: "SOAPACTION")
        browse.httpBody = Data("""
        <?xml version="1.0"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">
          <s:Body>
            <u:Browse xmlns:u="urn:schemas-upnp-org:service:ContentDirectory:1">
              <ObjectID></ObjectID>
              <BrowseFlag>BrowseDirectChildren</BrowseFlag>
              <Filter>*</Filter>
              <StartingIndex>0</StartingIndex>
              <RequestedCount>0</RequestedCount>
              <SortCriteria></SortCriteria>
            </u:Browse>
          </s:Body>
        </s:Envelope>
        """.utf8)
        let browseBox = fetch(browse)
        let browseText = String(data: browseBox.data ?? Data(), encoding: .utf8) ?? ""
        check("browse empty ObjectID as root") {
            browseBox.response?.statusCode == 200
                && browseText.contains("clip.mp4")
                && browseText.contains("Movies")
        }

        var missing = URLRequest(url: URL(string: "\(base)/ContentDirectory/control")!)
        missing.httpMethod = "POST"
        missing.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        missing.setValue("\"urn:schemas-upnp-org:service:ContentDirectory:1#Browse\"", forHTTPHeaderField: "SOAPACTION")
        missing.httpBody = Data("""
        <?xml version="1.0"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">
          <s:Body>
            <u:Browse xmlns:u="urn:schemas-upnp-org:service:ContentDirectory:1">
              <ObjectID>does-not-exist</ObjectID>
              <BrowseFlag>BrowseMetadata</BrowseFlag>
              <Filter>*</Filter>
              <StartingIndex>0</StartingIndex>
              <RequestedCount>0</RequestedCount>
              <SortCriteria></SortCriteria>
            </u:Browse>
          </s:Body>
        </s:Envelope>
        """.utf8)
        let missingBox = fetch(missing)
        let missingText = String(data: missingBox.data ?? Data(), encoding: .utf8) ?? ""
        check("browse missing object is SOAP 500") {
            missingBox.response?.statusCode == 500
                && missingText.contains("701")
        }
    }

    fileprivate static func fetch(_ request: URLRequest) -> HTTPBox {
        let box = HTTPBox()
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, error in
            box.data = data
            box.response = response as? HTTPURLResponse
            box.error = error
            sem.signal()
        }.resume()
        sem.wait()
        return box
    }
}

private final class HTTPBox: @unchecked Sendable {
    var data: Data?
    var response: HTTPURLResponse?
    var error: Error?
}
