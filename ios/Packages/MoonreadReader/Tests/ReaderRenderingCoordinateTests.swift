import MoonreadCoreBindings
import MoonreadDataTypes
import Observation
import SQLite3
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import MoonreadData
@testable import MoonreadReader

final class ReadingFoldLayoutTests: XCTestCase {
    @MainActor func testSplitReaderProtectsTheVerticalControlsOnTheirActualSide() {
        let frame = CGRect(x: 0, y: 0, width: 469, height: 669)
        let display = CGSize(width: 951, height: 669)
        let cover = CGSize(width: 466, height: 678)
        XCTAssertTrue(ReadingContainerRegions.isSplitPhone(window: frame.size, display: display))
        XCTAssertFalse(ReadingContainerRegions.isSplitPhone(window: cover, display: cover))
        XCTAssertFalse(ReadingContainerRegions.isSplitPhone(window: display, display: CGSize(width: 669, height: 951)))
        let status = CGRect(x: 385, y: 0, width: 84, height: 124)
        let bar = CGRect(x: 0, y: 24, width: 469, height: 58)
        for left in [true, false] {
            let corner = ReadingContainerRegions.navigationCorner(in: frame, bar: bar, onLeft: left, occlusions: [status])
            let details = CGRect(x: left ? 29 : 402, y: left ? 89 : 189, width: 38, height: 38)
            XCTAssertTrue(corner.contains(details))
            XCTAssertTrue(corner.contains(details.offsetBy(dx: 0, dy: -60)))
            XCTAssertFalse(corner.contains(CGPoint(x: frame.midX, y: details.midY)))
            XCTAssertFalse(corner.contains(CGPoint(x: details.midX, y: details.maxY + 35)))
        }
    }

    func testMoonKeepsFullHitCanvasOnNearestSideUsingDragOriginForTies() {
        let size = CGSize(width: 720, height: 720)
        for vertical in [true, false] {
            let obstacle = vertical ? CGRect(x: 340, y: 0, width: 40, height: 720) : CGRect(x: 0, y: 340, width: 720, height: 40)
            let layout = MoonPlacement(size: size, reservedBottom: 120, obstacles: [obstacle])
            func point(_ value: CGFloat) -> CGPoint { vertical ? CGPoint(x: value, y: 280) : CGPoint(x: 280, y: value) }
            for (requested, start, expected) in [(360, 250, 312), (360, 490, 408), (361, 250, 408), (359, 490, 312), (480, 250, 480)] {
                let result = layout.nearest(point(CGFloat(requested)), from: point(CGFloat(start)))
                XCTAssertEqual(result, point(CGFloat(expected)))
                XCTAssertFalse(obstacle.intersects(CGRect(x: result.x - 28, y: result.y - 28, width: 56, height: 56)))
            }
        }
    }

    func testMoonResolvesRoundedCenterInFavorOfOriginalSide() {
        let placement = MoonPlacement(
            size: CGSize(width: 951, height: 669), reservedBottom: 120,
            obstacles: [CGRect(x: 455.5, y: 0, width: 40, height: 669)])
        for x in [475.0, 475.5, 476.0] {
            let target = CGPoint(x: x, y: 210)
            XCTAssertEqual(placement.nearest(target, from: CGPoint(x: 420, y: 210)).x, 427)
            XCTAssertEqual(placement.nearest(target, from: CGPoint(x: 550, y: 210)).x, 524)
        }
    }

    func testMoonReclampsInSmallerWindowAndAvoidsStatusCluster() {
        let layout = MoonPlacement(
            size: CGSize(width: 420, height: 600), reservedBottom: 210,
            obstacles: [CGRect(x: 330, y: 0, width: 90, height: 160)])
        let prior = CGPoint(x: 800, y: 720)
        XCTAssertEqual(layout.nearest(prior, from: prior), CGPoint(x: 386, y: 346))
        XCTAssertEqual(layout.nearest(CGPoint(x: 312, y: 120), from: prior), CGPoint(x: 302, y: 120))
    }

    @MainActor func testHorizontalCoverProtectsBothButtonsAndReservesTheCameraOnlyOnce() {
        let bounds = CGRect(x: 0, y: 0, width: 678, height: 466)
        let bar = CGRect(x: 0, y: 24, width: 678, height: 58)
        let lower = CGRect(x: 594, y: 384, width: 84, height: 82)
        let upper = CGRect(x: 0, y: 0, width: 82, height: 84)
        let cap = ReaderToolSheet.coverHeightLimit(in:bar:bottom:corners:)
        let right = cap(bounds, bar, 34, [lower])
        let left = cap(bounds, bar, 34, [upper])
        XCTAssertEqual(right, cap(bounds, bar, 82, [lower]))
        XCTAssertEqual(right, 236)
        XCTAssertEqual(left, 226)
        XCTAssertGreaterThanOrEqual(bounds.height - 8 - 82 - right, 132)
        XCTAssertGreaterThanOrEqual(bounds.height - 8 - 34 - left, 190)
    }

    @MainActor func testFooterUsesActualSheetReserveWhenSourceReservesASide() {
        let inset = ReaderToolSheet.footerInset(reserve:windowBottom:sheetBottom:)
        XCTAssertEqual(inset(310 - 228, 34, 82), 82, "右下镜头，底栏在进度下方")
        XCTAssertEqual(inset(260 - 226, 34, 34), 34, "左上镜头")
        XCTAssertEqual(inset(34, 34, 0), 34, "入场阶段面板安全区尚未更新")
        XCTAssertEqual(inset(0, 34, 82), 0, "无底部余量时不重复扣除")
        XCTAssertNil(inset(120, 34, 82), "过渡帧不采用超出两者的旧余量")
    }

    @MainActor func testCoverQuickToolsFollowCornerCameraAcrossRotationsAndStatusChanges() {
        let portrait = CGRect(x: 0, y: 0, width: 466, height: 678)
        let lens = CGRect(x: 399.67, y: 29.33, width: 37, height: 37)
        let status = CGRect(x: 382, y: 0, width: 84, height: 82)
        for corner in [status, CGRect(x: 266, y: 0, width: 200, height: 82), CGRect(x: 382, y: 0, width: 84, height: 174)] {
            XCTAssertTrue(
                ReaderToolSheet.usesCoverQuickTools(
                    in: portrait, idiom: .phone, verticalBar: true, divided: false, occlusions: [lens, corner]))
        }
        XCTAssertTrue(
            ReaderToolSheet.usesCoverQuickTools(
                in: CGRect(x: 0, y: 0, width: 678, height: 466), idiom: .phone, verticalBar: true, divided: false,
                occlusions: [CGRect(x: 0, y: 0, width: 82, height: 84), CGRect(x: 29.33, y: 29.33, width: 37, height: 37)]))
    }

    @MainActor func testStandardQuickToolsOnInnerDisplaySplitAndOtherWindows() {
        let status = CGRect(x: 0, y: 0, width: 84, height: 124)
        let lens = CGRect(x: 29, y: 29, width: 37, height: 37)
        let narrow = CGRect(x: 0, y: 0, width: 420, height: 669)
        let wide = CGRect(x: 0, y: 0, width: 951, height: 669)
        let tall = CGRect(x: 0, y: 0, width: 669, height: 951)
        let usesCover = ReaderToolSheet.usesCoverQuickTools(in:idiom:verticalBar:divided:occlusions:)
        XCTAssertFalse(usesCover(wide, .phone, true, false, [status]), "内屏全开")
        XCTAssertFalse(usesCover(wide, .phone, true, true, [status, lens]), "左右半折优先排除分隔")
        XCTAssertFalse(usesCover(tall, .phone, true, true, [status]), "上下半折")
        XCTAssertFalse(usesCover(narrow, .phone, true, false, [status]), "内屏并排窄窗带竖栏")
        XCTAssertFalse(usesCover(narrow, .phone, true, false, [lens]), "孤立的遮挡不能确定外屏")
        XCTAssertFalse(usesCover(narrow, .phone, true, false, [status, lens.offsetBy(dx: 100, dy: 0)]))
        XCTAssertFalse(usesCover(narrow, .phone, false, false, [status, lens]), "普通手机")
        XCTAssertFalse(usesCover(narrow, .pad, true, false, [status, lens]), "iPad 窄窗")
    }

    func testTabletopPrefersTopEvenAfterReadingBelowAndFallsBackWhenTooShort() {
        let canvas = CGRect(x: 0, y: 42, width: 669, height: 909)
        let fold = CGRect(x: 0, y: 455.5, width: 669, height: 40)
        let regions = ReadingContainerRegions.available(canvas, blocked: [fold])
        XCTAssertEqual(regions.count, 2)
        let chosen = ReadingContainerRegions.preferred(regions, previous: regions.last, horizontalDivision: fold, minimumHeight: 44)
        XCTAssertEqual(chosen?.minY, 42)
        XCTAssertEqual(chosen?.maxY, fold.minY)
        XCTAssertEqual(
            ReadingContainerRegions.preferred(regions, previous: chosen, horizontalDivision: fold, minimumHeight: 430),
            regions.last)
    }

    func testVerticalFoldKeepsBothLeavesAndActiveColumn() {
        let canvas = CGRect(x: 0, y: 0, width: 951, height: 669)
        let fold = CGRect(x: 455.5, y: 0, width: 40, height: 669)
        let status = CGRect(x: 867, y: 0, width: 84, height: 124)
        XCTAssertTrue(ReadingContainerRegions.isStatusCorner(status, in: canvas))
        XCTAssertFalse(ReadingContainerRegions.isStatusCorner(status.offsetBy(dx: -25, dy: 14), in: canvas))
        XCTAssertFalse(ReadingContainerRegions.isStatusCorner(fold, in: canvas))
        let regions = ReadingContainerRegions.available(canvas, blocked: [fold])
        XCTAssertEqual(regions.map(\.width), [455.5, 455.5])
        XCTAssertEqual(regions.last?.minX, fold.maxX)
        for region in regions {
            XCTAssertEqual(
                ReadingContainerRegions.preferred(regions, previous: region, horizontalDivision: nil, minimumHeight: 44), region)
        }
    }
}

final class ReadingTopCornerTests: XCTestCase {
    func testReturningToRecommendedMarginClearsOnlyThatFieldAndFollowsWindowAgain() throws {
        let phone = ReadingPageMargins(group: .portrait, top: 47, bottom: 34)
        let island = ReadingPageMargins(group: .portrait, top: 62, bottom: 34)
        let landscape = ReadingPageMargins(group: .landscape, top: 0, bottom: 21)
        let large = ReadingPageMargins(group: .large, top: 0, bottom: 25)
        let folded = ReadingPageMargins(group: .large, top: 20, bottom: 0)
        var settings = landscape.editing(defaultReaderSettings(), \.bottom, to: 0)
        settings = large.editing(settings, \.bottom, to: 22)
        let original = settings
        settings = phone.editing(settings, \.withInfo, to: 14)
        settings = phone.editing(settings, \.withoutInfo, to: 0)
        settings = phone.editing(settings, \.bottom, to: 22)
        settings = phone.editing(settings, \.bottom, to: 20)
        XCTAssertEqual(settings.portraitMargins, PageMarginOverrides(withInfo: 14, withoutInfo: 0, bottom: nil))
        settings = phone.editing(settings, \.withInfo, to: 12)
        XCTAssertNotEqual(phone.resolving(settings), phone)
        settings = phone.editing(settings, \.withoutInfo, to: 48)
        XCTAssertEqual(settings, original)
        settings = large.editing(settings, \.bottom, to: 20)
        settings = try decodeReaderSettings(json: encodeReaderSettings(value: settings))
        XCTAssertNil(settings.portraitMargins)
        XCTAssertNil(settings.largeMargins)
        XCTAssertEqual(island.resolving(settings).withoutInfo, 62)
        XCTAssertEqual(folded.resolving(settings).bottom, 12)
        XCTAssertEqual(landscape.resolving(settings).bottom, 0)
    }

    @MainActor func testPreviewUsesHostWindowGroupEvenWhenItsOwnBoundsStayNarrow() {
        let text = ReadingPreviewTextView()
        text.frame = CGRect(x: 0, y: 0, width: 320, height: 360)
        let portrait = ReadingPageMargins(group: .portrait, top: 62, bottom: 34)
        let wide = ReadingPageMargins(group: .large, top: 0, bottom: 25)
        var settings = defaultReaderSettings()
        settings.mode = .pages
        settings.showReadingInfo = false
        func check(_ window: ReadingPageMargins, _ top: CGFloat, _ bottom: CGFloat) {
            text.configure(source: .sample, settings: settings, surface: .initial, typeSize: .large, pageDefaults: window)
            text.layoutIfNeeded()
            XCTAssertEqual(text.textContainerInset.top, top)
            XCTAssertEqual(text.textContainerInset.bottom, bottom)
        }
        check(portrait, 62, 20)
        settings = portrait.editing(settings, \.withoutInfo, to: 0)
        settings = portrait.editing(settings, \.bottom, to: 0)
        check(portrait, 0, 0)
        check(wide, 16, 20)
        check(portrait, 0, 0)
        settings = portrait.resetting(settings)
        check(portrait, 62, 20)
        settings.showReadingInfo = true
        check(portrait, 12, 20)
    }

    @MainActor func testWindowResolvesOnlyMissingPageMargins() throws {
        let phone = ReadingPageMargins(group: .portrait, top: 47, bottom: 34)
        let island = ReadingPageMargins(group: .portrait, top: 62, bottom: 34)
        let cover = ReadingPageMargins(group: .portrait, top: 66.33, bottom: 34, cover: true)
        let landscape = ReadingPageMargins(group: .landscape, top: 0, bottom: 21)
        let large = ReadingPageMargins(group: .large, top: 0, bottom: 25)
        let folded = ReadingPageMargins(group: .large, top: 20, bottom: 0)
        var settings = defaultReaderSettings()
        settings.mode = .pages
        func values(_ window: ReadingPageMargins) -> [Double] {
            let margins = window.resolving(settings)
            return [margins.withInfo, margins.withoutInfo, margins.bottom]
        }
        XCTAssertEqual(values(.unobstructed), [12, 12, 12])
        XCTAssertEqual(values(phone), [12, 48, 20])
        XCTAssertEqual(values(island), [12, 62, 20])
        XCTAssertEqual(values(cover), [16, 74, 20])
        XCTAssertEqual(values(landscape), [8, 8, 16])
        XCTAssertEqual(values(large), [12, 16, 20])
        XCTAssertEqual(values(folded), [12, 16, 12])
        settings = phone.editing(settings, \.withoutInfo, to: 0)
        settings = landscape.editing(settings, \.bottom, to: 0)
        settings = large.editing(settings, \.withInfo, to: 48)
        settings = try decodeReaderSettings(json: encodeReaderSettings(value: settings))
        XCTAssertEqual(values(cover), [16, 0, 20])
        XCTAssertEqual(values(landscape), [8, 8, 0])
        XCTAssertEqual(values(folded), [48, 16, 12])
        settings = cover.resetting(settings)
        XCTAssertNil(settings.portraitMargins)
        XCTAssertEqual(values(phone), [12, 48, 20])
        XCTAssertEqual(values(cover), [16, 74, 20])
        XCTAssertEqual(values(landscape), [8, 8, 0])
        XCTAssertEqual(values(large), [48, 16, 20])
        settings.mode = .scroll
        let scrolling = ReadingTypography.insets(settings, width: 390, defaults: large)
        XCTAssertEqual(scrolling, UIEdgeInsets(top: 16, left: 16, bottom: 4, right: 16))
    }

    @MainActor func testReadingInfoLayoutAndSafeAreaFade() throws {
        for mode in [ReadingMode.scroll, .pages] {
            var shown = defaultReaderSettings()
            shown.mode = mode
            XCTAssertTrue(shown.showReadingInfo)
            var hidden = shown
            hidden.showReadingInfo = false
            XCTAssertFalse(shown.hasSameLayout(as: hidden))
            var expected = ReadingTypography.insets(shown, width: 390)
            XCTAssertEqual(expected.top, mode == .pages ? 12 : 16)
            expected.top = mode == .pages ? 12 : 0
            XCTAssertEqual(ReadingTypography.insets(hidden, width: 390), expected)
        }
        XCTAssertNil(ReadingScrollFade.aboveText(safeTop: 0))
        let fade = try XCTUnwrap(ReadingScrollFade.aboveText(safeTop: 62))
        XCTAssertEqual(fade.height, 62)
        XCTAssertEqual(fade.firstLineInset, fade.height)
        XCTAssertEqual(fade.anchorInset, fade.height)
        XCTAssertNil(fade.lens)
    }

    @MainActor func testHiddenInfoDoesNotReintroduceHeadingSpacingAfterTheCover() throws {
        let window = ReadingPreviewSource.sample.window
        for visible in [true, false] {
            var settings = defaultReaderSettings()
            settings.showReadingInfo = visible
            let text = ReadingTypography.prepare(window, settings: settings, ink: .black).attributedText
            let style = try XCTUnwrap(text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
            XCTAssertEqual(style.paragraphSpacingBefore > 0, visible)
            XCTAssertGreaterThan(style.paragraphSpacing, 0)
        }
    }

    func testNestedCameraAndChangingStatusRegionKeepTheReadingSurfaceFixed() throws {
        let canvas = CGRect(x: 0, y: 0, width: 466, height: 678)
        let camera = CGRect(x: 399.6667, y: 29.3333, width: 37, height: 37)
        let quiet = CGRect(x: 382, y: 0, width: 84, height: 82)
        let status = CGRect(x: 266, y: 0, width: 200, height: 82)
        let transition = CGRect(x: 382, y: 0, width: 84, height: 174)
        for bottom in [0, 34] {
            let safe = CGRect(x: 0, y: 82, width: 466, height: 596 - bottom)
            for region in [quiet, transition, status, quiet] {
                for frames in [[camera, region], [region, camera]] {
                    let layout = try XCTUnwrap(
                        ReadingContainerRegions.topCorner(in: canvas, safeArea: safe, occlusions: frames, headerHeight: 22))
                    XCTAssertEqual(layout.body, safe)
                    XCTAssertEqual(layout.header.midY, camera.midY, accuracy: 0.001)
                    XCTAssertEqual(layout.header.maxX, region.minX)
                    XCTAssertLessThanOrEqual(layout.header.maxY, layout.body.minY)
                    XCTAssertFalse(layout.header.intersects(camera))
                    let verticalSafe = CGRect(x: 0, y: 20, width: 382, height: 658 - bottom)
                    let vertical = try XCTUnwrap(
                        ReadingContainerRegions.topCorner(in: canvas, safeArea: verticalSafe, occlusions: frames, headerHeight: 22))
                    XCTAssertEqual(vertical.body.minY, camera.maxY)
                    XCTAssertNil(vertical.fade)
                    XCTAssertEqual(vertical.body.maxY, verticalSafe.maxY, accuracy: 0.001)
                    XCTAssertEqual(vertical.body.minX, canvas.minX)
                    XCTAssertEqual(vertical.body.width, canvas.width)
                    XCTAssertFalse(vertical.body.intersects(camera))
                    XCTAssertEqual(vertical.header, layout.header)
                }
            }
        }
    }

    func testScrollFadeReachesHeaderWithoutStackingOnSafeArea() throws {
        let canvas = CGRect(x: 0, y: 0, width: 466, height: 678)
        let camera = CGRect(x: 399.6667, y: 29.3333, width: 37, height: 37)
        for height: CGFloat in [82, 174] {
            let status = CGRect(x: 382, y: 0, width: 84, height: height)
            for top: CGFloat in [20, 82] {
                let safe = CGRect(x: 0, y: top, width: 382, height: canvas.height - top)
                let layout = try XCTUnwrap(
                    ReadingContainerRegions.topCorner(
                        in: canvas, safeArea: safe, occlusions: [camera, status], headerHeight: 22, scrolling: true))
                XCTAssertEqual(layout.header.midY, camera.midY, accuracy: 0.001)
                XCTAssertEqual(layout.body.minY, max(top, layout.header.maxY), accuracy: 0.001)
                let fade = try XCTUnwrap(layout.fade)
                XCTAssertEqual(fade.height, top == 20 ? 27.5 : 12, accuracy: 0.001)
                XCTAssertEqual(fade.firstLineInset, top == 20 ? 31.5 : 16, accuracy: 0.001)
                let lens = try XCTUnwrap(fade.lens)
                XCTAssertEqual(lens.midX, camera.midX, accuracy: 0.001)
                XCTAssertEqual(lens.midY + layout.body.minY, camera.midY, accuracy: 0.001)
                XCTAssertEqual(layout.body.width, canvas.width)
                XCTAssertEqual(layout.body.maxY, canvas.maxY, accuracy: 0.001)
            }
        }
    }

    @MainActor func testScrollMaskFadesOnlyTheLineEndNearTheLensEarlier() throws {
        let fade = ReadingScrollFade(height: 27.5, lens: CGRect(x: 61.5, y: -29.5, width: 37, height: 37))
        var image = try XCTUnwrap(fade.maskImage(size: CGSize(width: 100, height: 50)))
        func alpha(_ x: Int, _ y: Int) throws -> UInt8 {
            let pixel = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
            let context = try XCTUnwrap(
                CGContext(
                    data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return try XCTUnwrap(context.data).load(fromByteOffset: 3, as: UInt8.self)
        }
        XCTAssertLessThan(try alpha(10, 0), 10)
        XCTAssertGreaterThan(try alpha(10, 7), 45)
        XCTAssertEqual(try alpha(80, 7), 0)
        XCTAssertGreaterThan(try alpha(80, 15), 0)
        XCTAssertLessThan(try alpha(80, 15), try alpha(10, 15))
        XCTAssertEqual(try alpha(80, 28), 255)
        let top = try XCTUnwrap(ReadingScrollFade.aboveText(safeTop: 40))
        image = try XCTUnwrap(top.maskImage(size: CGSize(width: 100, height: 50)))
        XCTAssertLessThan(try alpha(50, 0), 10)
        XCTAssertEqual(Double(try alpha(50, 20)), 128, accuracy: 5)
        XCTAssertEqual(try alpha(50, 20), try alpha(5, 20))
        XCTAssertEqual(try alpha(50, 40), 255)
        XCTAssertEqual(try alpha(50, 49), 255)
    }

    func testSeparateOcclusionsDoNotOpenTheSideOfThePage() {
        let canvas = CGRect(x: 0, y: 0, width: 420, height: 700)
        let safe = CGRect(x: 0, y: 78, width: 420, height: 600)
        let corner = CGRect(x: 330, y: 0, width: 90, height: 78)
        let separate = CGRect(x: 285, y: 22, width: 34, height: 34)
        XCTAssertNil(ReadingContainerRegions.topCorner(in: canvas, safeArea: safe, occlusions: [corner, separate], headerHeight: 22))
    }

    func testHeaderAvoidsCornerAndBothModesRecoverTheSameWidth() throws {
        let canvas = CGRect(x: 0, y: 0, width: 420, height: 700)
        let corner = CGRect(x: 340, y: 10, width: 70, height: 70)
        for bottom in [0, 26] {
            let safe = CGRect(x: 0, y: 20, width: 340, height: 680 - bottom)
            let layout = try XCTUnwrap(
                ReadingContainerRegions.topCorner(in: canvas, safeArea: safe, occlusions: [corner], headerHeight: 22))
            XCTAssertEqual(layout.header, CGRect(x: 0, y: 34, width: 340, height: 22))
            XCTAssertEqual(layout.body, CGRect(x: 0, y: 80, width: 420, height: 620 - bottom))
            let scroll = try XCTUnwrap(
                ReadingContainerRegions.topCorner(in: canvas, safeArea: safe, occlusions: [corner], headerHeight: 22, scrolling: true))
            XCTAssertEqual(scroll.body.minY, 88)
            XCTAssertEqual(scroll.fade, ReadingScrollFade(height: 12, lens: nil))
            let horizontal = try XCTUnwrap(
                ReadingContainerRegions.topCorner(
                    in: canvas, safeArea: layout.body, occlusions: [corner], headerHeight: 22))
            XCTAssertEqual(horizontal.header, layout.header)
            XCTAssertEqual(horizontal.body, layout.body)
        }
    }

    func testMirroredCornerPreservesTheOtherInsetAndClipsToWindow() throws {
        let canvas = CGRect(x: 0, y: 0, width: 400, height: 640)
        let safe = CGRect(x: 78, y: 20, width: 310, height: 600)
        let layout = try XCTUnwrap(
            ReadingContainerRegions.topCorner(
                in: canvas, safeArea: safe,
                occlusions: [CGRect(x: -5, y: -6, width: 83, height: 76), CGRect(x: 410, y: 0, width: 50, height: 70)],
                headerHeight: 22))
        XCTAssertEqual(layout.header.minX, 78)
        XCTAssertEqual(layout.header.maxX, 388)
        XCTAssertEqual(layout.body, CGRect(x: 0, y: 70, width: 388, height: 550))
    }

    func testOrdinaryWindowsAndNonCornerReservationsKeepSystemInsets() {
        let canvas = CGRect(x: 0, y: 0, width: 420, height: 700)
        let corner = CGRect(x: 340, y: 10, width: 70, height: 70)
        let rail = CGRect(x: 340, y: 0, width: 80, height: 700)
        for frames in [[], [rail], [corner, rail], [corner.offsetBy(dx: -160, dy: 0)], [corner.offsetBy(dx: 0, dy: 250)]] {
            XCTAssertNil(ReadingContainerRegions.topCorner(in: canvas, safeArea: canvas, occlusions: frames, headerHeight: 22))
        }
    }
}

final class TextCoordinatesReaderIntegrationTests: ReaderRenderingFixture {
    // The highlight hit and native selection menu use independent inputs.
    @MainActor
    func testOverlappingAnnotationsDoNotChangeNativeSelectionActions() throws {
        let controller = ReadingController()
        controller.annotations = [
            .init(id: "one", kind: .annotation, startUtf8: 0, endUtf8: 9, excerpt: "", note: "", created: 1),
            .init(id: "two", kind: .annotation, startUtf8: 3, endUtf8: 9, excerpt: "", note: "A note", created: 2),
        ]
        let text = ReadingTextView(frame: CGRect(x: 0, y: 0, width: 240, height: 100))
        text.readingText = ReadingText(text: "甲乙丙丁")
        text.text = text.readingText.text
        text.layoutManager.ensureLayout(for: text.textContainer)
        let glyph = text.layoutManager.boundingRect(forGlyphRange: NSRange(location: 1, length: 1), in: text.textContainer)
        let hit = CGPoint(x: glyph.midX + text.textContainerInset.left, y: glyph.midY + text.textContainerInset.top)
        XCTAssertEqual(controller.annotationIDs(at: hit, in: text), ["one", "two"])
        XCTAssertTrue(controller.annotationIDs(at: .zero, in: text).isEmpty)

        let menu = controller.selectionMenu(suggestedActions: []) { _ in XCTFail("Building the menu must not perform an action") }
        let primary = try XCTUnwrap(menu.children.first as? UIMenu)
        let advanced = try XCTUnwrap(menu.children.last as? UIMenu)
        XCTAssertEqual(primary.children.compactMap { ($0 as? UIAction)?.title }.first, String(localized: "标注"))
        XCTAssertEqual(advanced.children.compactMap { ($0 as? UIAction)?.title }.first, String(localized: "写批注"))
        XCTAssertEqual(text.selectedRange.length, 0)
    }

    // S398: 封面不参与正文 offset，加入/移除封面仍按同一原文锚点恢复；纯投影输入。
    func testCoverIsOutsideTextCoordinatesAcrossWindowAndLayoutChanges() throws {
        let window = ReadingWindow.preview(chunks: Array(readingChunks().prefix(2)))
        let body = ReadingText(window)
        let covered = body.prefixed("\u{fffc}\n")
        XCTAssertNil(covered.coordinates.sourcePoint(0))
        XCTAssertNil(covered.coordinates.sourcePoint(1))
        XCTAssertEqual(covered.coordinates.sourcePoint(2), body.coordinates.sourcePoint(0))
        let source = try XCTUnwrap(covered.coordinates.sourceRange(covered.selectableRange))
        XCTAssertEqual(UInt64(source.lowerBound) + covered.sourceStart, window.start)
        XCTAssertEqual(UInt64(source.upperBound) + covered.sourceStart, window.end)
        XCTAssertEqual(covered.slice(covered.selectableRange).text, body.text)
        let extended = ReadingText(ReadingWindow.preview(chunks: Array(readingChunks().prefix(3)))).prefixed(
            "\u{fffc}\n")
        XCTAssertEqual(extended.coordinates.sourcePoint(2), 0)
    }

    // S421: 更新高亮不能修改正文、用户选区或阅读锚点；纯文本存储/假 viewport，不做色值截图。
    func testHighlightChangesNeverEditTextOrMoveSelectionAndViewport() {
        let layout = ReadingLayoutManager()
        var commands = [NSRange]()
        layout.invalidatePaint = { commands.append($0) }
        let mark = ReadingLayoutManager.Decoration(
            range: NSRange(location: 2, length: 3), color: .systemPink)
        layout.setDecorations([mark])
        layout.setDecorations([mark])
        XCTAssertEqual(layout.decorations, [mark])
        XCTAssertEqual(commands.count, 1)
        layout.setDecorations([])
        XCTAssertTrue(layout.decorations.isEmpty)
        XCTAssertEqual(commands.count, 2)
        XCTAssertNil(
            layout.textStorage,
            "Paint commands require neither text replacement nor a native selection/viewport")
    }

    // S422: Swift 自有 UTF-8↔UTF-16 桥接在 ASCII/多字节/代理对边界往返，和 Rust 原文 UTF-8 校准职责不同。
    func testUTF8AndUTF16RoundTripAtEveryScalarBoundary() {
        let text = "月亮🌙，👨‍👩‍👧‍👦与e\u{301}，𠮷。\n下一行"
        for prefix in [0, 2] {
            let mapping = TextCoordinates(text, leadingUTF16: prefix)
            var bytes = 0
            var units = prefix
            XCTAssertEqual(mapping.utf16Offset(atUTF8: 0), prefix)
            for scalar in text.unicodeScalars {
                XCTAssertEqual(mapping.utf8Offset(atUTF16: units), bytes)
                XCTAssertEqual(mapping.utf16Offset(atUTF8: bytes), units)
                for interior in 1..<scalar.utf8.count {
                    XCTAssertEqual(mapping.utf16Offset(atUTF8: bytes + interior), units)
                }
                bytes += scalar.utf8.count
                units += scalar.utf16.count
            }
            XCTAssertEqual(mapping.utf8Offset(atUTF16: units), bytes)
            XCTAssertEqual(mapping.utf16Offset(atUTF8: bytes), units)
            XCTAssertEqual(mapping.utf8Offset(atUTF16: -10), 0)
            XCTAssertEqual(mapping.utf16Offset(atUTF8: bytes + 100), units)
            XCTAssertEqual(mapping.byteCount, text.utf8.count)
        }
    }

    // S423: 合成 page spans 跨窗口拼接无丢字/重复，重叠窗口保留正确边界；一个前移和一个回移，不测 TextKit。
    @MainActor func testPaginationReservesOnlyTheActiveMarginsAndReflowsCachedPages() {
        var settings = defaultReaderSettings()
        settings.mode = .pages
        let window = ReadingWindow.preview(chunks: readingChunks())
        let frame = CGRect(x: 0, y: 0, width: 320, height: 360)
        let prepared = ReadingTypography.prepare(window, settings: settings, ink: .black)
        func pages(_ settings: ReaderSettings, keeping old: [TextPage] = []) -> [TextPage] {
            TextPage.paginate(
                prepared, size: frame.size, insets: ReadingTypography.insets(settings, width: frame.width), preserving: old)
        }
        let original = pages(settings)
        var wide = settings
        wide.portraitMargins = PageMarginOverrides(withInfo: nil, withoutInfo: 2, bottom: nil)
        XCTAssertTrue(wide.hasSameLayout(as: settings))
        wide.portraitMargins?.withInfo = 48
        wide.portraitMargins?.bottom = 48
        XCTAssertFalse(wide.hasSameLayout(as: settings))
        let repaged = pages(wide, keeping: original)
        assertCoverage(repaged, window: window)
        XCTAssertGreaterThan(repaged.count, original.count)
        XCTAssertEqual(repaged.map(\.start), pages(wide).map(\.start))
        for page in repaged {
            let view = page.makeTextView(frame: frame)
            XCTAssertEqual(view.textContainerInset.top, 48)
            XCTAssertEqual(view.textContainerInset.bottom, 48)
            view.layoutManager.ensureLayout(for: view.textContainer)
            XCTAssertLessThanOrEqual(view.layoutManager.usedRect(for: view.textContainer).maxY, frame.height - 96 + 1)
        }
        wide.showReadingInfo = false
        let hidden = ReadingTypography.insets(wide, width: frame.width)
        XCTAssertEqual(hidden.top, 2)
        XCTAssertEqual(hidden.bottom, 48)
        wide.mode = .scroll
        settings.mode = .scroll
        settings.showReadingInfo = false
        XCTAssertTrue(wide.hasSameLayout(as: settings))
        XCTAssertEqual(ReadingTypography.insets(wide, width: frame.width), ReadingTypography.insets(settings, width: frame.width))
    }

    @MainActor func testLargeTypeInNarrowPageKeepsWholeLinesAcrossMarginChanges() {
        let window = ReadingWindow.preview(chunks: readingChunks())
        var settings = defaultReaderSettings()
        settings.mode = .pages
        settings.fontSize = 48
        let prepared = ReadingTypography.prepare(window, settings: settings, ink: .black)
        let frame = CGRect(x: 0, y: 0, width: 320, height: 320)
        var pages: [TextPage] = []
        for (shown, top, bottom) in [(true, 16.0, 4.0), (false, 0, 0), (false, 48, 48), (true, 16, 4)] {
            settings.showReadingInfo = shown
            settings.portraitMargins = PageMarginOverrides(withInfo: shown ? top : nil, withoutInfo: shown ? nil : top, bottom: bottom)
            let insets = ReadingTypography.insets(settings, width: frame.width)
            pages = TextPage.paginate(prepared, size: frame.size, insets: insets, preserving: pages)
            assertCoverage(pages, window: window)
            for page in pages {
                XCTAssertGreaterThan(page.lineCount, 0)
                XCTAssertFalse(page.text.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                let view = page.makeTextView(frame: frame)
                let manager = view.layoutManager
                let range = manager.glyphRange(for: view.textContainer)
                let visible = manager.characterRange(forGlyphRange: range, actualGlyphRange: nil)
                XCTAssertEqual(visible.location, 0)
                XCTAssertEqual(NSMaxRange(visible), page.text.length)
                let used = manager.usedRect(for: view.textContainer)
                XCTAssertGreaterThanOrEqual(used.minY, 0)
                XCTAssertLessThanOrEqual(used.maxY, frame.height - top - bottom + 1)
            }
        }
    }

    @MainActor func testPaginationCoversChunkWithoutMissingOrRepeatedBytes() {
        let text = String(repeating: "月🌙👨‍👩‍👧‍👦e\u{301}。\n", count: 5)
        let window = ReadingWindow.preview(chunks: [
            .init(index: 0, startUtf8: 321, endUtf8: 321 + UInt64(text.utf8.count), text: text)
        ])
        let pages = syntheticPages(window)
        XCTAssertGreaterThan(pages.count, 1)
        assertCoverage(pages, window: window)
        for page in pages {
            XCTAssertEqual(page.readingText.sourceStart, page.start)
            XCTAssertEqual(page.readingText.sourceEnd, page.end)
        }
        let chunks = readingChunks()
        let first = ReadingWindow.preview(chunks: Array(chunks.prefix(3)))
        let next = ReadingWindow.preview(chunks: Array(chunks[1...3]))
        let firstPages = syntheticPages(first)
        let forward = syntheticPages(next, preserving: firstPages)
        assertCoverage(forward, window: next)
        XCTAssertTrue(
            forward.contains { page in firstPages.contains { $0.text === page.text } }, "unchanged middle pages retain the prepared value")
        assertCoverage(syntheticPages(first, preserving: forward), window: first)
    }
}

final class ChapterPaginationTests: ReaderRenderingFixture {
    private let size = CGSize(width: 322, height: 314)
    @MainActor private var settings: ReaderSettings { ReaderSettings(mode: .pages, fontSize: 20, lineSpacing: 6) }

    private func window(_ rows: [(ParagraphKind, String)], at start: UInt64 = 0, continuing: Bool = false) -> ReadingWindow {
        var cursor = start
        var chunks: [TextChunk] = []
        var blocks: [ReadingParagraph] = []
        for (kind, text) in rows {
            let end = cursor + UInt64(text.utf8.count)
            blocks.append(.init(startUtf8: cursor, endUtf8: end, kind: kind, continuation: continuing && cursor == start, indented: false))
            chunks.append(.init(index: UInt32(chunks.count), startUtf8: cursor, endUtf8: end, text: text))
            cursor = end
        }
        return .preview(chunks: chunks, paragraphs: blocks)
    }

    @MainActor private func pages(_ window: ReadingWindow, keeping old: [TextPage] = [], size: CGSize? = nil) -> [TextPage] {
        let size = size ?? self.size
        let input = ReadingTypography.prepare(window, settings: settings, ink: .black)
        let pages = TextPage.paginate(input, size: size, insets: ReadingTypography.insets(settings, width: size.width), preserving: old)
        XCTAssertEqual(pages.map { $0.text.string }.joined(), input.readingText.text)
        XCTAssertEqual(pages.first?.start, window.start)
        XCTAssertEqual(pages.last?.end, window.end)
        for (a, b) in zip(pages, pages.dropFirst()) { XCTAssertEqual(a.end, b.start) }
        for page in pages {
            XCTAssertFalse(page.text.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            let view = page.makeTextView(frame: CGRect(origin: .zero, size: size))
            let manager = view.layoutManager
            let glyphs = manager.glyphRange(for: view.textContainer)
            let visible = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            XCTAssertEqual(visible, NSRange(location: 0, length: page.text.length))
            XCTAssertLessThanOrEqual(manager.usedRect(for: view.textContainer).maxY, size.height - page.insets.top - page.insets.bottom + 1)
        }
        return pages
    }

    @MainActor func testConfirmedGroupsOmitBlankLinesWithoutLosingSourceOffsets() throws {
        let source = window([
            (.body, "序\n"), (.volume, "卷\n"), (.blank, "\n\n"), (.heading, "甲\n"), (.body, "🌙e\u{301}\n"),
            (.volume, "乙卷\n"), (.body, "卷前序\n"), (.heading, "乙\n"), (.list, "• 条目\n"), (.heading, "尾"),
        ])
        let result = pages(source)
        XCTAssertEqual(result.map(\.start), [0, 1, 5, 7, 9].map { source.chunks[$0].startUtf8 })
        XCTAssertEqual(result[1].text.string, "卷\n甲\n🌙e\u{301}\n")
        let chapter = source.chunks[3].startUtf8
        XCTAssertEqual(ReadingNavigation().pageIndex(in: result, anchor: chapter), 1)
        XCTAssertEqual(ReadingNavigation().pageIndex(in: result, anchor: result[1].start - 1), 0)
        let text = result[1].text
        func spacing(_ index: Int) throws -> CGFloat {
            try XCTUnwrap(text.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle).paragraphSpacingBefore
        }
        XCTAssertEqual(try spacing(0), 0)
        XCTAssertGreaterThan(try spacing(2), 0)
        XCTAssertTrue(ReadingTypography.prepare(source, settings: settings, ink: .black, preview: true).chapterStarts.isEmpty)
        var scroll = settings
        scroll.mode = .scroll
        XCTAssertTrue(ReadingTypography.prepare(source, settings: scroll, ink: .black).chapterStarts.isEmpty)
    }

    @MainActor func testReverseLoadAndLateVolumeMatchForwardLayout() {
        let long = String(repeating: "行🌗 e\u{301}。", count: 130) + "\n"
        let rows: [(ParagraphKind, String)] = [(.volume, "卷\n"), (.heading, "甲\n"), (.body, long), (.heading, "乙\n"), (.body, "末行\n")]
        let full = window(rows)
        let early = pages(window(Array(rows.prefix(3))))
        let later = pages(window(Array(rows.suffix(2)), at: full.chunks[3].startUtf8))
        let direct = pages(window(Array(rows.dropFirst()), at: full.chunks[1].startUtf8))
        let forward = pages(full)
        XCTAssertGreaterThan(forward.count, 5)
        XCTAssertEqual(forward.last?.start, full.chunks[3].startUtf8)
        for partial in [early, later, direct] {
            let restored = pages(full, keeping: partial)
            XCTAssertEqual(restored.map(\.start), forward.map(\.start))
            XCTAssertEqual(restored.map(\.lineCount), forward.map(\.lineCount))
        }
        XCTAssertEqual(
            pages(full, keeping: forward, size: CGSize(width: 390, height: 440)).map(\.start),
            pages(full, size: CGSize(width: 390, height: 440)).map(\.start))
    }

    @MainActor func testCorrectingHeadingsWithIdenticalTextCannotLeaveStaleInteriorPages() {
        let a = window([(.heading, "甲\n"), (.body, "一\n"), (.heading, "乙\n"), (.body, "二\n"), (.heading, "丙\n"), (.body, "三\n")])
        let b = window([(.heading, "甲\n"), (.body, "一\n"), (.body, "乙\n"), (.body, "二\n"), (.heading, "丙\n"), (.body, "三\n")])
        let c = ReadingWindow.preview(chunks: a.chunks)
        let first = pages(a)
        XCTAssertEqual(first.count, 3)
        let corrected = pages(b, keeping: first)
        XCTAssertEqual(corrected.map(\.start), [0, a.chunks[4].startUtf8])
        let none = pages(c, keeping: corrected)
        XCTAssertEqual(none.count, 1)
        XCTAssertEqual(pages(a, keeping: none).map(\.start), first.map(\.start))
    }

    @MainActor func testChapterStartsOnceAfterAFullLeafOrOneSpareLine() throws {
        let lines: [(ParagraphKind, String)] = Array(repeating: (.body, "行\n"), count: 40)
        let capacity = try XCTUnwrap(pages(window(lines)).first).lineCount
        XCTAssertGreaterThan(capacity, 1)
        for n in [capacity - 1, capacity] {
            let source = window(Array(lines.prefix(n)) + [(.heading, "新章\n"), (.body, "第一行\n")])
            let leaves = pages(source)
            XCTAssertEqual(leaves.map(\.start), [0, source.chunks[n].startUtf8])
            XCTAssertEqual(leaves.first?.lineCount, n)
            XCTAssertEqual(leaves.last?.lineCount, 2)
        }
    }

    @MainActor func testPartialLongChapterExtendsAndRejoinsAtKnownHeading() {
        let rows: [(ParagraphKind, String)] =
            [(.heading, "甲\n")]
            + (0..<38).map { (.body, "段\($0) " + String(repeating: "文", count: 21) + "\n") }
            + [(.heading, "乙\n"), (.body, "尾\n")]
        let full = window(rows)
        let forward = pages(full)
        let mid = pages(window(Array(rows[17...]), at: full.chunks[17].startUtf8))
        let earlier = pages(window(Array(rows[6...]), at: full.chunks[6].startUtf8), keeping: mid)
        XCTAssertTrue(earlier.map(\.start).suffix(mid.count - 1).elementsEqual(mid.dropFirst().map(\.start)))
        let partial = pages(window(Array(rows.prefix(12))))
        for old in [earlier, partial] {
            let completed = pages(full, keeping: old)
            XCTAssertEqual(completed.map(\.start), forward.map(\.start))
            XCTAssertEqual(completed.last?.start, full.chunks[39].startUtf8)
        }
    }

    @MainActor func testActiveSentenceSurvivesCorrectionDuringTurnAndNarrowReflow() throws {
        let source = window([(.heading, "甲\n"), (.body, "前\n"), (.heading, "乙\n"), (.body, "后\n"), (.heading, "丙\n"), (.body, "末段\n")])
        let old = ReadingWindow.preview(chunks: source.chunks)
        let host = PortraitPhoneTestWindow(size: CGSize(width: 386, height: 660))
        let reader = ReadingController()
        host.addSubview(reader.view)
        reader.view.frame = host.bounds
        let target = source.chunks[5].startUtf8
        var moves: [UInt64] = []
        func display(_ window: ReadingWindow, _ style: ReaderSettings) {
            reader.configure(
                window: window, settings: style, anchor: target, dark: false, typeSize: .large, compactHeaderHeight: 22,
                controlsVisible: false, toggleControls: {}, readingBegan: {}, changed: { p, _ in moves.append(p) })
            reader.viewDidLayoutSubviews()
        }
        display(old, settings)
        XCTAssertNil(host.windowScene)
        XCTAssertEqual(reader.pageDefaults.group, .portrait)
        XCTAssertEqual(reader.currentLeaves.first?.page.start, 0)
        XCTAssertEqual(reader.captureViewport()?.offset, target)
        reader.pageTransitioning = true
        display(source, settings)
        XCTAssertNotNil(reader.pendingWindow)
        XCTAssertEqual(reader.currentLeaves.first?.page.start, 0)
        reader.pageTransitioning = false
        reader.pagingInteractionEnded()
        XCTAssertEqual(reader.currentLeaves.first?.page.start, source.chunks[4].startUtf8)
        var bigger = settings
        bigger.fontSize = 32
        bigger.portraitMargins = PageMarginOverrides(withInfo: 4, withoutInfo: nil, bottom: 16)
        display(source, bigger)
        XCTAssertEqual(reader.captureViewport()?.offset, target)
        XCTAssertEqual(reader.anchor, target)
        XCTAssertEqual(reader.anchorLeaf?.page.insets.top, 4)
        XCTAssertEqual(reader.anchorLeaf?.page.insets.bottom, 16)
        display(old, bigger)
        XCTAssertEqual(reader.currentLeaves.first?.page.start, 0)
        XCTAssertEqual(reader.captureViewport()?.offset, target)
        XCTAssertTrue(moves.isEmpty)
    }

    @MainActor func testRightLeafSurvivesChapterSplitAndUnpairedReverseTurn() throws {
        let source = window([(.heading, "甲\n"), (.body, "前\n"), (.heading, "乙\n"), (.body, "后\n"), (.heading, "丙\n"), (.body, "末段\n")])
        let folded = window([(.heading, "甲\n"), (.body, "前\n"), (.heading, "乙\n"), (.body, "后\n"), (.body, "丙\n"), (.body, "末段\n")])
        let host = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 670))
        let reader = ReadingController()
        host.addSubview(reader.view)
        reader.view.frame = host.bounds
        reader.contentGeometry = ReadingContentGeometry(size: host.bounds.size)
        var style = settings
        style.pageTurnEffect = .none
        var moves: [UInt64] = []
        func display(_ window: ReadingWindow, _ anchor: UInt64, _ revision: Int, restoring: ReadingViewport? = nil) {
            reader.configure(
                window: window, settings: style, anchor: anchor, dark: false, typeSize: .large, navigationRevision: revision,
                navigation: ReadingNavigation(restoring: restoring), compactHeaderHeight: 22, controlsVisible: false, toggleControls: {},
                readingBegan: {}, changed: { p, _ in moves.append(p) })
            reader.viewDidLayoutSubviews()
        }
        let target = source.chunks[5].startUtf8
        display(folded, 0, 0)
        display(folded, target, 1)
        XCTAssertEqual(reader.currentLeaves.map(\.index), [0, 1])
        XCTAssertEqual(reader.anchorLeaf?.index, 1)
        let saved = try XCTUnwrap(reader.captureViewport())
        XCTAssertEqual(saved.offset, target)
        display(source, target, 1)
        XCTAssertEqual(reader.anchorLeaf?.index, 2)
        display(source, 0, 2)
        display(source, target, 3, restoring: saved)
        XCTAssertEqual(reader.anchorLeaf?.index, 2)
        XCTAssertEqual(reader.captureViewport()?.offset, target)
        XCTAssertTrue(moves.isEmpty)
        display(source, source.chunks[2].startUtf8, 4)
        XCTAssertEqual(reader.currentLeaves.map(\.index), [1, 2])
        reader.movePage(-1)
        XCTAssertEqual(reader.currentLeaves.map(\.index), [0])
        let single = try XCTUnwrap(reader.captureViewport())
        display(source, target, 5)
        XCTAssertTrue(single.unpairedBeforeSpread)
        display(source, single.offset, 6, restoring: single)
        XCTAssertEqual(reader.currentLeaves.map(\.index), [0])
        reader.movePage(1)
        XCTAssertEqual(reader.currentLeaves.map(\.index), [1, 2])
    }

    @MainActor func testOversizedHeadingAndPartialParagraphCanMakeProgress() {
        let title = String(repeating: "卷🌙", count: 88) + "\n"
        let source = window([(.body, "开头\n"), (.heading, title), (.body, "内容\n"), (.heading, "章末\n")])
        let result = pages(source)
        XCTAssertGreaterThan(result.count, 4)
        XCTAssertEqual(result[1].start, source.chunks[1].startUtf8)
        XCTAssertEqual(result.last?.start, source.chunks[3].startUtf8)
        let tail = window([(.heading, "标题中段\n"), (.body, "续文\n"), (.heading, "新章\n")], at: 120, continuing: true)
        XCTAssertEqual(ReadingTypography.prepare(tail, settings: settings, ink: .black).chapterStarts, ["标题中段\n续文\n".utf16.count])
        XCTAssertEqual(pages(tail).count, 2)
    }
}
