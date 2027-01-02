import AppKit
import Foundation
import Testing
import os

@testable import AinkradMac

@MainActor
struct WallpapersTests {
    private let scratch = Scratch()

    private func wallpapers(
        fetch: @escaping @Sendable (URL) async throws -> Data = { _ in throw URLError(.notConnectedToInternet) }
    ) -> Wallpapers {
        Wallpapers(defaults: scratch.defaults, folder: scratch.folder, fetch: fetch)
    }

    private nonisolated static let png: Data = {
        let image = NSImage(size: NSSize(width: 2, height: 2))
        image.lockFocus()
        NSColor.blue.setFill()
        NSRect(x: 0, y: 0, width: 2, height: 2).fill()
        image.unlockFocus()
        let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
        return bitmap.representation(using: .png, properties: [:])!
    }()

    private func pictureFile() throws -> URL {
        let file = scratch.folder.deletingLastPathComponent().appending(path: "\(UUID().uuidString).png")
        try Self.png.write(to: file)
        return file
    }

    @Test func onlyDigitPhotoIDsAreAccepted() {
        let page = URL(string: "https://unsplash.com/photos/x")!
        #expect(OnlinePhoto(id: "1043", author: "A", url: page).hasValidID)
        for id in ["", "../x", "12/3", "1 2", "٣"] { #expect(!OnlinePhoto(id: id, author: "A", url: page).hasValidID) }
    }

    @Test func startsOnTide() {
        let wallpapers = wallpapers()
        #expect(wallpapers.choice == .builtIn(.tide))
        #expect(wallpapers.ready.contains(.tide) && wallpapers.ready.contains(.plain))
        #expect(!wallpapers.ready.contains(.aurora))
    }

    @Test func pickingDownloadsNightAndDayThenSticks() async {
        let wallpapers = wallpapers { _ in Self.png }
        await wallpapers.pick(.aurora)
        #expect(wallpapers.choice == .builtIn(.aurora) && wallpapers.ready.contains(.aurora))
        #expect(wallpapers.image(for: .night) != nil && wallpapers.image(for: .day) != nil)
        #expect(scratch.defaults.string(forKey: "mac.wallpaper") == "aurora")
        #expect(Wallpapers(defaults: scratch.defaults, folder: scratch.folder).choice == .builtIn(.aurora))
    }

    @Test func aNewPickDrawsTheNewWallpaper() async {
        let wallpapers = wallpapers { _ in Self.png }
        await wallpapers.pick(.aurora)
        let first = wallpapers.image(for: .night)
        await wallpapers.pick(.glacier)
        #expect(wallpapers.image(for: .night) !== first)
    }

    @Test func aFailedDownloadKeepsTheDesktopAndSaysWhy() async {
        let wallpapers = wallpapers()
        await wallpapers.pick(.aurora)
        #expect(wallpapers.choice == .builtIn(.tide) && !wallpapers.ready.contains(.aurora))
        #expect(wallpapers.problem != nil && wallpapers.downloading == nil)
    }

    @Test func notAnImageIsRefused() async {
        let wallpapers = wallpapers { _ in Data("<html>".utf8) }
        await wallpapers.pick(.glacier)
        #expect(wallpapers.choice == .builtIn(.tide) && !wallpapers.ready.contains(.glacier))
    }

    @Test func aPickWaitsForTheDownloadUnderway() async {
        // The download says when it has started, so the second pick lands while it runs, on any machine speed.
        let (started, didStart) = AsyncStream.makeStream(of: Void.self)
        let wallpapers = wallpapers { _ in
            didStart.yield()
            try await Task.sleep(for: .milliseconds(100))
            return Self.png
        }
        async let first: Void = wallpapers.pick(.aurora)
        for await _ in started { break }
        await wallpapers.pick(.glacier)
        await first
        #expect(wallpapers.choice == .builtIn(.aurora) && !wallpapers.ready.contains(.glacier))
    }

    @Test func aMissingDownloadFallsBackToTide() {
        scratch.defaults.set("aurora", forKey: "mac.wallpaper")
        #expect(wallpapers().choice == .builtIn(.tide))
    }

    @Test func pickingAPhotoDownloadsItAndRemembersTheCredit() async {
        let wallpapers = wallpapers { _ in Self.png }
        let photo = OnlinePhoto(id: "10", author: "A. Person", url: URL(string: "https://unsplash.com/photos/x")!)
        await wallpapers.pick(photo)
        #expect(wallpapers.choice == .photo && wallpapers.photo == photo)
        #expect(wallpapers.image(for: .night) != nil)
        let again = Wallpapers(defaults: scratch.defaults, folder: scratch.folder)
        #expect(again.choice == .photo && again.photo?.author == "A. Person")
    }

    @Test func aNewPhotoReplacesTheOldFile() async {
        let wallpapers = wallpapers { _ in Self.png }
        let old = OnlinePhoto(id: "1", author: "A", url: URL(string: "https://unsplash.com/photos/a")!)
        await wallpapers.pick(old)
        await wallpapers.pick(OnlinePhoto(id: "2", author: "B", url: URL(string: "https://unsplash.com/photos/b")!))
        #expect(!FileManager.default.fileExists(atPath: scratch.folder.appending(path: old.file).path))
        #expect(wallpapers.photo?.id == "2")
    }

    @Test func aPictureReplacesTheOneBeforeAndComesBack() throws {
        let wallpapers = wallpapers()
        wallpapers.choose(try pictureFile())
        let first = try #require(scratch.defaults.string(forKey: "mac.wallpaper.custom"))
        wallpapers.choose(try pictureFile())
        #expect(!FileManager.default.fileExists(atPath: scratch.folder.appending(path: first).path))
        #expect(wallpapers.choice == .picture && wallpapers.problem == nil)
        wallpapers.choose(URL(filePath: "/nowhere.txt"))
        wallpapers.usePicture()
        #expect(wallpapers.choice == .picture && wallpapers.picture != nil)
    }

    @Test func unreadablePictureIsRefusedAndTideStays() throws {
        let wallpapers = wallpapers()
        let junk = scratch.folder.deletingLastPathComponent().appending(path: "\(UUID().uuidString).png")
        try Data("not an image".utf8).write(to: junk)
        wallpapers.choose(junk)
        #expect(wallpapers.picture == nil && wallpapers.choice == .builtIn(.tide) && wallpapers.problem != nil)
        #expect(scratch.defaults.string(forKey: "mac.wallpaper.custom") == nil)
    }

    @Test func thePhotoListKeepsLandscapePhotosOnly() async {
        let list = Data(
            """
            [{"id":"1","author":"Wide","width":3000,"height":2000,"url":"https://unsplash.com/photos/1"},
             {"id":"2","author":"Tall","width":2000,"height":3000,"url":"https://unsplash.com/photos/2"}]
            """.utf8)
        let wallpapers = wallpapers { _ in list }
        await wallpapers.loadMorePhotos()
        #expect(wallpapers.photos.map(\.author) == ["Wide"] && !wallpapers.photosFailed)
        await wallpapers.loadMorePhotos()
        #expect(wallpapers.photos.count == 2)
    }

    @Test func aPreviewThatFailsOnceIsAskedForAgain() async {
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let wallpapers = wallpapers { _ in
            let first = asked.withLock { count in
                count += 1
                return count == 1
            }
            if first { throw URLError(.timedOut) }
            return Self.png
        }
        #expect(await wallpapers.thumbnail("1", wait: .zero) != nil)
        #expect(await self.wallpapers().thumbnail("1", wait: .zero) == nil)
    }

    @Test func aFailedPhotoListCanBeTriedAgain() async {
        let wallpapers = wallpapers()
        await wallpapers.loadMorePhotos()
        #expect(wallpapers.photosFailed && wallpapers.photos.isEmpty && !wallpapers.photosLoading)
    }
}
