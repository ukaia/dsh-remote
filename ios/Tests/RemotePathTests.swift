import Foundation
import Testing
@testable import DSHRemote

@Suite("Remote paths") struct RemotePathTests {
    @Test(arguments: [
        ("/Users/me/App", "", RemotePath.Style.posix),
        ("/", "", .posix),
        (#"C:\Users\me\App"#, "", .windows),
        (#"D:\Projects"#, "darwin", .windows),
        (#"\\server\share"#, "", .windows),
        (#"\\server\share\dir"#, "", .windows),
        (#"\Windows"#, "", .windows),
        ("C:", "", .windows),
        (#"relative\file"#, "win32", .windows),
        ("relative/file", "", .posix),
    ])
    func detectsStyle(path: String, platform: String, expected: RemotePath.Style) {
        #expect(RemotePath.style(of: path, platform: platform) == expected)
    }

    @Test(arguments: [
        ("/Users/me/Developer/App", "", "App"),
        ("/Users/me/Developer/App/", "", "App"),
        ("/", "", "/"),
        ("/Users/me/with space", "", "with space"),
        ("relative/file.txt", "", "file.txt"),
        (#"/Users/me/back\slash"#, "", #"back\slash"#),
        (#"C:\Users\me\App"#, "", "App"),
        ("C:\\Users\\me\\App\\", "", "App"),
        ("C:\\", "", "C:\\"),
        ("D:/Projects/App", "", "App"),
        ("D:\\", "", "D:\\"),
        (#"\\server\share"#, "", "share"),
        ("\\\\server\\share\\", "", "share"),
        (#"\\server\share\Projects\App"#, "", "App"),
        (#"\\server"#, "", "server"),
        (#"C:relative"#, "", "relative"),
        (#"src\Components\View.swift"#, "win32", "View.swift"),
        (#"src\Components\View.swift"#, "", #"src\Components\View.swift"#),
    ])
    func lastComponent(path: String, platform: String, expected: String) {
        #expect(RemotePath.lastComponent(of: path, platform: platform) == expected)
    }

    @Test(arguments: [
        ("/Users/me/App", "src", "", "/Users/me/App/src"),
        ("/", "etc", "", "/etc"),
        ("/Users/me/App/", "src", "", "/Users/me/App/src"),
        ("/Users/me/App", "src/Components/View.swift", "", "/Users/me/App/src/Components/View.swift"),
        (#"C:\Projects\App"#, "src", "", #"C:\Projects\App\src"#),
        (#"C:\"#, "Windows", "", #"C:\Windows"#),
        (#"D:\"#, #"Data\notes"#, "", #"D:\Data\notes"#),
        (#"\\server\share"#, "folder", "", #"\\server\share\folder"#),
        (#"\\server\share\"#, "folder", "", #"\\server\share\folder"#),
        (#"\\server\share\folder"#, "src/main.swift", "", #"\\server\share\folder\src\main.swift"#),
        (#"C:\Projects\App"#, "src/", "", #"C:\Projects\App\src"#),
        ("C:/", "Windows", "", #"C:\Windows"#),
        ("/Users/me/App", #"weird\name"#, "", #"/Users/me/App/weird\name"#),
    ])
    func joinsWithTheBasesSeparator(base: String, component: String, platform: String, expected: String) {
        #expect(RemotePath.join(base, component, platform: platform) == expected)
    }

    @Test func joiningNothingLeavesTheBaseAlone() {
        #expect(RemotePath.join("C:\\Projects\\", "", platform: "win32") == "C:\\Projects\\")
        #expect(RemotePath.join("/Users/me/App/", "/", platform: "darwin") == "/Users/me/App/")
        #expect(RemotePath.join("", "relative/file", platform: "darwin") == "relative/file")
    }

    @Test func showsSearchMatchesRelativeToTheBase() {
        #expect(RemotePath.relative("/Users/me/App/src/Components/View.swift", under: "/Users/me/App", platform: "darwin") == "src/Components/View.swift")
        #expect(RemotePath.relative("/Users/me/App/src/View.swift", under: "/Users/me/App/", platform: "darwin") == "src/View.swift")
        #expect(RemotePath.relative("/etc/hosts", under: "/", platform: "darwin") == "etc/hosts")
        #expect(RemotePath.relative(#"C:\Projects\App\src\View.swift"#, under: #"C:\Projects\App"#, platform: "win32") == #"src\View.swift"#)
        #expect(RemotePath.relative(#"c:\projects\app\src\a.swift"#, under: #"C:\Projects\App"#, platform: "win32") == #"src\a.swift"#)
        #expect(RemotePath.relative(#"\\server\share\App\src\a.swift"#, under: #"\\server\share\App"#, platform: "win32") == #"src\a.swift"#)
    }

    @Test func leavesPathsOutsideTheBaseWhole() {
        #expect(RemotePath.relative(#"C:\Projects\App2\a.swift"#, under: #"C:\Projects\App"#, platform: "win32") == #"C:\Projects\App2\a.swift"#)
        #expect(RemotePath.relative("/Users/me/App2/a.swift", under: "/Users/me/App", platform: "darwin") == "/Users/me/App2/a.swift")
        #expect(RemotePath.relative("/Users/me/App", under: "/Users/me/App", platform: "darwin") == "/Users/me/App")
        #expect(RemotePath.relative(#"src\a.swift"#, under: #"C:\Projects\App"#, platform: "win32") == #"src\a.swift"#)
    }

    @Test(arguments: [
        ("/Users/me/Developer/App", "/Users/me", "", "~/Developer/App"),
        ("/Users/me", "/Users/me", "", "~"),
        ("/Users/me/", "/Users/me/", "", "~"),
        ("/Users/me/Developer/App", "/Users/me/", "", "~/Developer/App"),
        ("/Users/me2/App", "/Users/me", "", "/Users/me2/App"),
        ("/opt/app", "/Users/me", "", "/opt/app"),
        ("/Users/me", "", "", "/Users/me"),
        ("/", "/", "", "/"),
        (#"C:\Users\Me\Projects\App"#, #"C:\Users\Me"#, "", #"~\Projects\App"#),
        (#"c:\users\me\docs"#, #"C:\Users\Me"#, "", #"~\docs"#),
        (#"C:\Users\Me2\App"#, #"C:\Users\Me"#, "", #"C:\Users\Me2\App"#),
        (#"D:\Work\App"#, #"C:\Users\Me"#, "", #"D:\Work\App"#),
        (#"\\server\home\me\proj"#, #"\\server\home\me"#, "", #"~\proj"#),
        (#"C:\Users\Me\App"#, "C:\\", "", #"C:\Users\Me\App"#),
        (#"/Users/me/weird\name"#, "/Users/me", "", #"~/weird\name"#),
    ])
    func shortensHomeOnlyAtAComponentBoundary(path: String, home: String, platform: String, expected: String) {
        #expect(RemotePath.shortening(path, home: home, platform: platform) == expected)
    }

    @Test(arguments: [
        ("View.swift", "", "swift"),
        ("photo.PNG", "", "PNG"),
        ("archive.tar.gz", "", "gz"),
        (".gitignore", "", ""),
        ("README", "", ""),
        ("..", "", ""),
        ("src/View.swift", "", "swift"),
        ("C:\\Art\\Photo.PNG", "win32", "PNG"),
        (#"src\View.swift"#, "win32", "swift"),
        (#"src\View.swift"#, "darwin", "swift"),
    ])
    func readsTheExtension(name: String, platform: String, expected: String) {
        #expect(RemotePath.pathExtension(of: name, platform: platform) == expected)
    }
}
