import SwiftUI

/// 器材品类/子类扁平矢量水印剪影（纯 SwiftUI Path，自适应浅色/深色模式）
struct GearSilhouetteView: View {
    @Environment(\.colorScheme) private var scheme

    let category: GearCategory
    var razorType: RazorType? = nil
    var bladeType: BladeType? = nil
    var size: CGFloat = 60

    var body: some View {
        GearSilhouetteShape(
            category: category,
            razorType: razorType,
            bladeType: bladeType
        )
        .fill(
            scheme == .dark ? Color.white.opacity(0.17) : Color.primary.opacity(0.15),
            style: FillStyle(eoFill: true)
        )
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct GearSilhouetteShape: Shape {
    let category: GearCategory
    let razorType: RazorType?
    let bladeType: BladeType?

    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 100.0
        let sy = rect.height / 100.0
        let scale = min(sx, sy)
        let ox = rect.minX + (rect.width - 100.0 * scale) * 0.5
        let oy = rect.minY + (rect.height - 100.0 * scale) * 0.5

        let raw: Path
        switch category {
        case .blade:
            raw = bladePath(type: bladeType)
        case .razor:
            raw = appLogoStraightRazorPath()
        case .brush:
            raw = chubbyBrushPath()
        case .soap:
            raw = soapTinPath()
        case .preShave:
            raw = preShaveDropperPath()
        case .afterShave:
            raw = vintageSplashBottlePath()
        case .bowl:
            raw = latherBowlPath()
        }

        let transform = CGAffineTransform(translationX: ox, y: oy)
            .scaledBy(x: scale, y: scale)
        return raw.applying(transform)
    }

    // MARK: - 剃须刀：1:1 复刻 App Logo 经典折叠直剃剪影

    private func appLogoStraightRazorPath() -> Path {
        var p = Path()

        // 上方展开刀身（圆角刀头 + 利落刀脊/刀刃 + 收肩细颈 + 优雅弯曲唐尾）
        p.move(to: CGPoint(x: 34.5, y: 17.5))
        p.addQuadCurve(to: CGPoint(x: 45.5, y: 14.5), control: CGPoint(x: 40.5, y: 12.0))
        p.addQuadCurve(to: CGPoint(x: 49.5, y: 19.0), control: CGPoint(x: 48.0, y: 16.0))
        // 刀脊向右下方斜伸
        p.addLine(to: CGPoint(x: 70.5, y: 49.0))
        p.addQuadCurve(to: CGPoint(x: 71.5, y: 52.5), control: CGPoint(x: 71.6, y: 50.6))
        // 细颈伸向枢轴
        p.addLine(to: CGPoint(x: 80.2, y: 66.2))
        // 留出与护柄的极细负空间后，唐尾从枢轴后下方优雅勾起
        p.addLine(to: CGPoint(x: 74.6, y: 65.4))
        p.addLine(to: CGPoint(x: 66.2, y: 53.5))
        // 刀跟内收肩部
        p.addQuadCurve(to: CGPoint(x: 59.0, y: 55.2), control: CGPoint(x: 63.0, y: 53.0))
        p.addQuadCurve(to: CGPoint(x: 55.0, y: 52.2), control: CGPoint(x: 56.5, y: 55.5))
        // 刀刃回拉至圆头
        p.addLine(to: CGPoint(x: 32.8, y: 24.0))
        p.addQuadCurve(to: CGPoint(x: 34.5, y: 17.5), control: CGPoint(x: 30.2, y: 20.6))
        p.closeSubpath()

        // 弯曲唐尾（从枢轴右下方优雅外弯）
        p.move(to: CGPoint(x: 84.0, y: 74.2))
        p.addQuadCurve(to: CGPoint(x: 92.8, y: 80.8), control: CGPoint(x: 87.2, y: 79.8))
        p.addQuadCurve(to: CGPoint(x: 91.8, y: 83.4), control: CGPoint(x: 94.2, y: 82.0))
        p.addQuadCurve(to: CGPoint(x: 79.5, y: 76.2), control: CGPoint(x: 85.0, y: 84.0))
        p.closeSubpath()

        // 下方弧形护柄（优雅弧度，左宽圆尾 → 右侧枢轴圆端）
        p.move(to: CGPoint(x: 11.5, y: 52.0))
        p.addQuadCurve(to: CGPoint(x: 18.8, y: 46.8), control: CGPoint(x: 13.5, y: 46.8))
        p.addCurve(
            to: CGPoint(x: 81.2, y: 67.6),
            control1: CGPoint(x: 36.5, y: 50.8),
            control2: CGPoint(x: 56.5, y: 64.5)
        )
        p.addQuadCurve(to: CGPoint(x: 84.8, y: 72.2), control: CGPoint(x: 84.8, y: 68.8))
        p.addQuadCurve(to: CGPoint(x: 79.2, y: 76.4), control: CGPoint(x: 84.5, y: 76.2))
        p.addCurve(
            to: CGPoint(x: 14.2, y: 58.6),
            control1: CGPoint(x: 52.0, y: 76.0),
            control2: CGPoint(x: 28.0, y: 67.0)
        )
        p.addQuadCurve(to: CGPoint(x: 11.5, y: 52.0), control: CGPoint(x: 9.8, y: 55.6))
        p.closeSubpath()

        // 枢轴铆钉圆孔（even-odd 镂空）
        p.addEllipse(in: CGRect(x: 77.6, y: 69.8, width: 3.8, height: 3.8))
        return p
    }

    // MARK: - 剃须刷：经典传统扇形大毛结 + 车床束腰底座（参考 Simpson / Semogue 经典轮廓）

    private func chubbyBrushPath() -> Path {
        var p = Path()

        // 上半部：经典上阔下收的扇形蓬松毛结（一眼识别为剃须刷毛，绝不似蘑菇）
        p.move(to: CGPoint(x: 34.0, y: 49.0))
        // 左侧斜向外展至毛结肩部
        p.addCurve(
            to: CGPoint(x: 20.5, y: 20.5),
            control1: CGPoint(x: 27.5, y: 40.5),
            control2: CGPoint(x: 19.5, y: 31.0)
        )
        // 宽阔柔弧刷毛顶面（典型扇形/混合毛型）
        p.addCurve(
            to: CGPoint(x: 50.0, y: 11.5),
            control1: CGPoint(x: 22.0, y: 13.5),
            control2: CGPoint(x: 35.0, y: 11.5)
        )
        p.addCurve(
            to: CGPoint(x: 79.5, y: 20.5),
            control1: CGPoint(x: 65.0, y: 11.5),
            control2: CGPoint(x: 78.0, y: 13.5)
        )
        // 右侧斜向收拢至毛结根部
        p.addCurve(
            to: CGPoint(x: 66.0, y: 49.0),
            control1: CGPoint(x: 80.5, y: 31.0),
            control2: CGPoint(x: 72.5, y: 40.5)
        )
        p.closeSubpath()

        // 两条纵向细微刷毛纹理镂空（自顶向根收拢，立刻强化「毛束」质感）
        p.move(to: CGPoint(x: 39.5, y: 17.0))
        p.addQuadCurve(to: CGPoint(x: 42.5, y: 42.5), control: CGPoint(x: 40.0, y: 30.0))
        p.addQuadCurve(to: CGPoint(x: 44.2, y: 42.5), control: CGPoint(x: 43.3, y: 43.2))
        p.addQuadCurve(to: CGPoint(x: 41.8, y: 17.0), control: CGPoint(x: 42.0, y: 30.0))
        p.closeSubpath()

        p.move(to: CGPoint(x: 58.2, y: 17.0))
        p.addQuadCurve(to: CGPoint(x: 55.8, y: 42.5), control: CGPoint(x: 58.0, y: 30.0))
        p.addQuadCurve(to: CGPoint(x: 57.5, y: 42.5), control: CGPoint(x: 56.7, y: 43.2))
        p.addQuadCurve(to: CGPoint(x: 60.5, y: 17.0), control: CGPoint(x: 60.0, y: 30.0))
        p.closeSubpath()

        // 下半部：经典车床旋制束腰手柄（领口环 + 优雅收腰 + 宽稳底座）
        p.addRoundedRect(in: CGRect(x: 32.5, y: 52.0, width: 35.0, height: 5.0), cornerSize: CGSize(width: 2.5, height: 2.5))

        p.move(to: CGPoint(x: 35.5, y: 58.5))
        p.addLine(to: CGPoint(x: 64.5, y: 58.5))
        // 右侧优雅内收腰线 → 外展饱满底托
        p.addCurve(
            to: CGPoint(x: 70.5, y: 84.0),
            control1: CGPoint(x: 58.0, y: 67.5),
            control2: CGPoint(x: 72.5, y: 74.5)
        )
        p.addQuadCurve(to: CGPoint(x: 65.5, y: 89.5), control: CGPoint(x: 70.5, y: 89.5))
        p.addLine(to: CGPoint(x: 34.5, y: 89.5))
        p.addQuadCurve(to: CGPoint(x: 29.5, y: 84.0), control: CGPoint(x: 29.5, y: 89.5))
        p.addCurve(
            to: CGPoint(x: 35.5, y: 58.5),
            control1: CGPoint(x: 27.5, y: 74.5),
            control2: CGPoint(x: 42.0, y: 67.5)
        )
        p.closeSubpath()

        return p
    }

    // MARK: - 刀片子类（DE / AC / GEM / Injector / 盒刀头 / 其他）

    private func bladePath(type: BladeType?) -> Path {
        switch type {
        case .ac:
            return acBladePath()
        case .gem:
            return gemBladePath()
        case .injector:
            return injectorBladePath()
        case .cartridge:
            return cartridgeBladePath()
        case .other:
            return genericSingleEdgeBladePath()
        case .de, .none:
            return deBladePath()
        }
    }

    /// 经典 DE 双面刀片：比例饱满舒展、清晰四角内切 + 大面积标准定位中槽
    private func deBladePath() -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 16, y: 23))
        p.addLine(to: CGPoint(x: 84, y: 23))
        p.addLine(to: CGPoint(x: 84, y: 31))
        p.addLine(to: CGPoint(x: 92, y: 31))
        p.addLine(to: CGPoint(x: 92, y: 44))
        p.addLine(to: CGPoint(x: 86, y: 44))
        p.addLine(to: CGPoint(x: 86, y: 56))
        p.addLine(to: CGPoint(x: 92, y: 56))
        p.addLine(to: CGPoint(x: 92, y: 69))
        p.addLine(to: CGPoint(x: 84, y: 69))
        p.addLine(to: CGPoint(x: 84, y: 77))
        p.addLine(to: CGPoint(x: 16, y: 77))
        p.addLine(to: CGPoint(x: 16, y: 69))
        p.addLine(to: CGPoint(x: 8, y: 69))
        p.addLine(to: CGPoint(x: 8, y: 56))
        p.addLine(to: CGPoint(x: 14, y: 56))
        p.addLine(to: CGPoint(x: 14, y: 44))
        p.addLine(to: CGPoint(x: 8, y: 44))
        p.addLine(to: CGPoint(x: 8, y: 31))
        p.addLine(to: CGPoint(x: 16, y: 31))
        p.closeSubpath()

        // 清晰的一体式中轴镂空槽（不互相重叠导致 even-odd 反转）
        p.move(to: CGPoint(x: 24, y: 46))
        p.addLine(to: CGPoint(x: 31, y: 46))
        p.addLine(to: CGPoint(x: 31, y: 42))
        p.addLine(to: CGPoint(x: 41, y: 42))
        p.addLine(to: CGPoint(x: 41, y: 46))
        p.addLine(to: CGPoint(x: 45, y: 46))
        p.addLine(to: CGPoint(x: 45, y: 39))
        p.addLine(to: CGPoint(x: 55, y: 39))
        p.addLine(to: CGPoint(x: 55, y: 46))
        p.addLine(to: CGPoint(x: 59, y: 46))
        p.addLine(to: CGPoint(x: 59, y: 42))
        p.addLine(to: CGPoint(x: 69, y: 42))
        p.addLine(to: CGPoint(x: 69, y: 46))
        p.addLine(to: CGPoint(x: 76, y: 46))
        p.addLine(to: CGPoint(x: 76, y: 54))
        p.addLine(to: CGPoint(x: 69, y: 54))
        p.addLine(to: CGPoint(x: 69, y: 58))
        p.addLine(to: CGPoint(x: 59, y: 58))
        p.addLine(to: CGPoint(x: 59, y: 54))
        p.addLine(to: CGPoint(x: 55, y: 54))
        p.addLine(to: CGPoint(x: 55, y: 61))
        p.addLine(to: CGPoint(x: 45, y: 61))
        p.addLine(to: CGPoint(x: 45, y: 54))
        p.addLine(to: CGPoint(x: 41, y: 54))
        p.addLine(to: CGPoint(x: 41, y: 58))
        p.addLine(to: CGPoint(x: 31, y: 58))
        p.addLine(to: CGPoint(x: 31, y: 54))
        p.addLine(to: CGPoint(x: 24, y: 54))
        p.closeSubpath()
        return p
    }

    /// AC 艺术家单刃刀片：修长斜肩 + 三个醒目定位槽孔
    private func acBladePath() -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 11, y: 38))
        p.addQuadCurve(to: CGPoint(x: 18, y: 34), control: CGPoint(x: 11, y: 34))
        p.addLine(to: CGPoint(x: 82, y: 34))
        p.addQuadCurve(to: CGPoint(x: 89, y: 38), control: CGPoint(x: 89, y: 34))
        p.addLine(to: CGPoint(x: 92, y: 65))
        p.addLine(to: CGPoint(x: 8, y: 65))
        p.closeSubpath()

        p.addRoundedRect(in: CGRect(x: 20, y: 44, width: 12, height: 8), cornerSize: CGSize(width: 4, height: 4))
        p.addRoundedRect(in: CGRect(x: 42, y: 44, width: 16, height: 8), cornerSize: CGSize(width: 4, height: 4))
        p.addRoundedRect(in: CGRect(x: 68, y: 44, width: 12, height: 8), cornerSize: CGSize(width: 4, height: 4))
        return p
    }

    /// GEM 单刃刀片：厚背脊包边 + 两侧标准梯形缺口 + 清晰圆孔
    private func gemBladePath() -> Path {
        var p = Path()
        p.addRoundedRect(in: CGRect(x: 10, y: 24, width: 80, height: 14), cornerSize: CGSize(width: 4, height: 4))
        p.move(to: CGPoint(x: 14, y: 41))
        p.addLine(to: CGPoint(x: 86, y: 41))
        p.addLine(to: CGPoint(x: 86, y: 50))
        p.addLine(to: CGPoint(x: 80, y: 50))
        p.addLine(to: CGPoint(x: 80, y: 58))
        p.addLine(to: CGPoint(x: 88, y: 58))
        p.addLine(to: CGPoint(x: 90, y: 76))
        p.addLine(to: CGPoint(x: 10, y: 76))
        p.addLine(to: CGPoint(x: 12, y: 58))
        p.addLine(to: CGPoint(x: 20, y: 58))
        p.addLine(to: CGPoint(x: 20, y: 50))
        p.addLine(to: CGPoint(x: 14, y: 50))
        p.closeSubpath()
        p.addEllipse(in: CGRect(x: 44, y: 49, width: 12, height: 12))
        return p
    }

    /// Injector 注射式单刃刀片：长条刃身 + 中央狭长定位槽
    private func injectorBladePath() -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 10, y: 38))
        p.addLine(to: CGPoint(x: 90, y: 38))
        p.addLine(to: CGPoint(x: 92, y: 46))
        p.addLine(to: CGPoint(x: 87, y: 46))
        p.addLine(to: CGPoint(x: 87, y: 54))
        p.addLine(to: CGPoint(x: 92, y: 54))
        p.addLine(to: CGPoint(x: 90, y: 63))
        p.addLine(to: CGPoint(x: 10, y: 63))
        p.addLine(to: CGPoint(x: 8, y: 54))
        p.addLine(to: CGPoint(x: 13, y: 54))
        p.addLine(to: CGPoint(x: 13, y: 46))
        p.addLine(to: CGPoint(x: 8, y: 46))
        p.closeSubpath()
        p.addRoundedRect(in: CGRect(x: 24, y: 47, width: 52, height: 6.5), cornerSize: CGSize(width: 3.25, height: 3.25))
        return p
    }

    /// 盒刀头：多刃平行刀缝 + 底部卡扣
    private func cartridgeBladePath() -> Path {
        var p = Path()
        p.addRoundedRect(in: CGRect(x: 12, y: 24, width: 76, height: 42), cornerSize: CGSize(width: 9, height: 9))
        p.addRoundedRect(in: CGRect(x: 20, y: 33, width: 60, height: 5), cornerSize: CGSize(width: 2.5, height: 2.5))
        p.addRoundedRect(in: CGRect(x: 20, y: 42.5, width: 60, height: 5), cornerSize: CGSize(width: 2.5, height: 2.5))
        p.addRoundedRect(in: CGRect(x: 20, y: 52, width: 60, height: 5), cornerSize: CGSize(width: 2.5, height: 2.5))
        p.addRoundedRect(in: CGRect(x: 40, y: 69, width: 20, height: 10), cornerSize: CGSize(width: 3.5, height: 3.5))
        return p
    }

    /// 其他单刃刀片
    private func genericSingleEdgeBladePath() -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 14, y: 32))
        p.addLine(to: CGPoint(x: 86, y: 32))
        p.addLine(to: CGPoint(x: 91, y: 68))
        p.addLine(to: CGPoint(x: 9, y: 68))
        p.closeSubpath()
        p.addEllipse(in: CGRect(x: 44, y: 44, width: 12, height: 12))
        return p
    }

    // MARK: - 剃须皂：经典扁圆手作剃须皂罐（螺旋宽盖沿 + 矮胖圆罐体 + 椭圆铭牌与起泡微点）

    private func soapTinPath() -> Path {
        var p = Path()

        // 顶部经典微旋开的扁圆螺旋盖（清晰完整圆盘顶面 + 螺纹厚盖沿）
        p.addRoundedRect(in: CGRect(x: 11, y: 27, width: 78, height: 15), cornerSize: CGSize(width: 6.5, height: 6.5))
        // 盖顶装饰凹槽线（强化「旋盖皂罐」立体结构）
        p.addRoundedRect(in: CGRect(x: 20, y: 32, width: 60, height: 4.5), cornerSize: CGSize(width: 2.25, height: 2.25))

        // 矮胖厚实的圆润皂罐主体（与盖沿留 3pt 清晰旋口缝）
        p.move(to: CGPoint(x: 14.5, y: 45))
        p.addLine(to: CGPoint(x: 85.5, y: 45))
        p.addLine(to: CGPoint(x: 83.5, y: 74))
        p.addQuadCurve(to: CGPoint(x: 73.0, y: 84), control: CGPoint(x: 83.0, y: 84))
        p.addLine(to: CGPoint(x: 27.0, y: 84))
        p.addQuadCurve(to: CGPoint(x: 16.5, y: 74), control: CGPoint(x: 17.0, y: 84))
        p.closeSubpath()

        // 正面经典手作皂复古椭圆铭牌镂空（带居中实心皂徽圆）
        p.addEllipse(in: CGRect(x: 28, y: 53, width: 44, height: 22))
        p.addEllipse(in: CGRect(x: 34, y: 57, width: 32, height: 14))

        // 右上角轻盈双气泡点缀（柔和提示「起泡剃须皂」而非普通铁盒）
        p.addEllipse(in: CGRect(x: 68, y: 12, width: 11, height: 11))
        p.addEllipse(in: CGRect(x: 81, y: 17, width: 6.5, height: 6.5))
        return p
    }

    // MARK: - 须前：精致药剂精油滴管瓶（橡胶吸头 + 螺纹环 + 圆肩玻璃瓶 + 醒目油滴镂空）

    private func preShaveDropperPath() -> Path {
        var p = Path()

        // 顶部滴管胶头
        p.move(to: CGPoint(x: 43.5, y: 25.0))
        p.addLine(to: CGPoint(x: 43.5, y: 15.5))
        p.addCurve(
            to: CGPoint(x: 56.5, y: 15.5),
            control1: CGPoint(x: 43.5, y: 9.5),
            control2: CGPoint(x: 56.5, y: 9.5)
        )
        p.addLine(to: CGPoint(x: 56.5, y: 25.0))
        p.closeSubpath()

        // 螺纹瓶盖环
        p.addRoundedRect(in: CGRect(x: 36.5, y: 27.5, width: 27.0, height: 8.0), cornerSize: CGSize(width: 3.0, height: 3.0))

        // 经典圆肩药剂瓶身
        p.move(to: CGPoint(x: 40.0, y: 38.0))
        p.addLine(to: CGPoint(x: 60.0, y: 38.0))
        p.addCurve(
            to: CGPoint(x: 74.0, y: 55.0),
            control1: CGPoint(x: 70.0, y: 41.0),
            control2: CGPoint(x: 74.0, y: 47.0)
        )
        p.addLine(to: CGPoint(x: 74.0, y: 82.0))
        p.addQuadCurve(to: CGPoint(x: 66.0, y: 90.0), control: CGPoint(x: 74.0, y: 90.0))
        p.addLine(to: CGPoint(x: 34.0, y: 90.0))
        p.addQuadCurve(to: CGPoint(x: 26.0, y: 82.0), control: CGPoint(x: 26.0, y: 90.0))
        p.addLine(to: CGPoint(x: 26.0, y: 55.0))
        p.addCurve(
            to: CGPoint(x: 40.0, y: 38.0),
            control1: CGPoint(x: 26.0, y: 47.0),
            control2: CGPoint(x: 30.0, y: 41.0)
        )
        p.closeSubpath()

        // 居中清晰精油水滴镂空
        p.move(to: CGPoint(x: 50.0, y: 51.0))
        p.addCurve(
            to: CGPoint(x: 60.0, y: 69.5),
            control1: CGPoint(x: 56.5, y: 59.5),
            control2: CGPoint(x: 60.0, y: 64.5)
        )
        p.addArc(
            center: CGPoint(x: 50.0, y: 69.5),
            radius: 10.0,
            startAngle: .degrees(0),
            endAngle: .degrees(180),
            clockwise: false
        )
        p.addCurve(
            to: CGPoint(x: 50.0, y: 51.0),
            control1: CGPoint(x: 40.0, y: 64.5),
            control2: CGPoint(x: 43.5, y: 59.5)
        )
        p.closeSubpath()
        return p
    }

    // MARK: - 须后：复古理发店收腰须后水玻璃瓶（参考 Floid / Clubman 经典小蛮腰酒瓶）

    private func vintageSplashBottlePath() -> Path {
        var p = Path()

        // 复古螺纹高盖帽
        p.addRoundedRect(in: CGRect(x: 41.0, y: 10.0, width: 18.0, height: 11.5), cornerSize: CGSize(width: 3.5, height: 3.5))

        // 细瓶颈 + 玻璃领环
        p.addRoundedRect(in: CGRect(x: 43.0, y: 23.5, width: 14.0, height: 4.0), cornerSize: CGSize(width: 2.0, height: 2.0))
        p.addRect(CGRect(x: 44.5, y: 28.0, width: 11.0, height: 6.5))

        // 标志性复古阔肩 + 优雅收腰 + 稳重厚玻璃底座
        p.move(to: CGPoint(x: 43.5, y: 35.5))
        p.addLine(to: CGPoint(x: 56.5, y: 35.5))
        // 右侧阔肩
        p.addCurve(
            to: CGPoint(x: 78.0, y: 49.5),
            control1: CGPoint(x: 70.0, y: 36.5),
            control2: CGPoint(x: 78.0, y: 41.5)
        )
        // 右侧小蛮腰收弧 → 底部微外扩
        p.addCurve(
            to: CGPoint(x: 73.5, y: 68.0),
            control1: CGPoint(x: 78.0, y: 56.5),
            control2: CGPoint(x: 73.5, y: 61.5)
        )
        p.addCurve(
            to: CGPoint(x: 76.5, y: 84.0),
            control1: CGPoint(x: 73.5, y: 74.5),
            control2: CGPoint(x: 77.0, y: 79.0)
        )
        p.addQuadCurve(to: CGPoint(x: 70.0, y: 90.0), control: CGPoint(x: 76.5, y: 90.0))
        p.addLine(to: CGPoint(x: 30.0, y: 90.0))
        p.addQuadCurve(to: CGPoint(x: 23.5, y: 84.0), control: CGPoint(x: 23.5, y: 90.0))
        p.addCurve(
            to: CGPoint(x: 26.5, y: 68.0),
            control1: CGPoint(x: 23.0, y: 79.0),
            control2: CGPoint(x: 26.5, y: 74.5)
        )
        p.addCurve(
            to: CGPoint(x: 22.0, y: 49.5),
            control1: CGPoint(x: 26.5, y: 61.5),
            control2: CGPoint(x: 22.0, y: 56.5)
        )
        p.addCurve(
            to: CGPoint(x: 43.5, y: 35.5),
            control1: CGPoint(x: 22.0, y: 41.5),
            control2: CGPoint(x: 30.0, y: 36.5)
        )
        p.closeSubpath()

        // 复古拱顶标牌镂空
        p.move(to: CGPoint(x: 35.0, y: 56.5))
        p.addQuadCurve(to: CGPoint(x: 50.0, y: 49.5), control: CGPoint(x: 41.0, y: 49.5))
        p.addQuadCurve(to: CGPoint(x: 65.0, y: 56.5), control: CGPoint(x: 59.0, y: 49.5))
        p.addLine(to: CGPoint(x: 65.0, y: 74.5))
        p.addQuadCurve(to: CGPoint(x: 61.0, y: 78.5), control: CGPoint(x: 65.0, y: 78.5))
        p.addLine(to: CGPoint(x: 39.0, y: 78.5))
        p.addQuadCurve(to: CGPoint(x: 35.0, y: 74.5), control: CGPoint(x: 35.0, y: 78.5))
        p.closeSubpath()
        return p
    }

    // MARK: - 剃须碗：经典带大拇指套环的宽口起泡碗 + 柔和绵密起泡云顶

    private func latherBowlPath() -> Path {
        var p = Path()

        // 碗口上方柔和连贯的绵密起泡云顶（一眼区分于茶杯/汤碗）
        p.move(to: CGPoint(x: 22.0, y: 36.5))
        p.addCurve(
            to: CGPoint(x: 38.0, y: 24.5),
            control1: CGPoint(x: 22.0, y: 28.5),
            control2: CGPoint(x: 29.0, y: 24.5)
        )
        p.addCurve(
            to: CGPoint(x: 56.5, y: 25.5),
            control1: CGPoint(x: 43.0, y: 18.5),
            control2: CGPoint(x: 53.0, y: 19.0)
        )
        p.addCurve(
            to: CGPoint(x: 68.0, y: 36.5),
            control1: CGPoint(x: 63.5, y: 26.0),
            control2: CGPoint(x: 68.0, y: 30.5)
        )
        p.closeSubpath()

        // 外翻宽口碗沿
        p.addRoundedRect(in: CGRect(x: 9.0, y: 39.5, width: 70.0, height: 7.5), cornerSize: CGSize(width: 3.8, height: 3.8))

        // 深弧宽肚起泡碗主体
        p.move(to: CGPoint(x: 13.0, y: 49.5))
        p.addLine(to: CGPoint(x: 75.0, y: 49.5))
        p.addCurve(
            to: CGPoint(x: 59.5, y: 79.0),
            control1: CGPoint(x: 74.0, y: 66.5),
            control2: CGPoint(x: 67.5, y: 75.5)
        )
        p.addLine(to: CGPoint(x: 28.5, y: 79.0))
        p.addCurve(
            to: CGPoint(x: 13.0, y: 49.5),
            control1: CGPoint(x: 20.5, y: 75.5),
            control2: CGPoint(x: 14.0, y: 66.5)
        )
        p.closeSubpath()

        // 稳重碗底圈足
        p.addRoundedRect(in: CGRect(x: 28.0, y: 81.5, width: 32.0, height: 6.5), cornerSize: CGSize(width: 3.2, height: 3.2))

        // 右侧标志性拇指套环（外环与内孔分开，不与碗身重叠导致 even-odd 反转）
        p.move(to: CGPoint(x: 76.5, y: 50.5))
        p.addCurve(
            to: CGPoint(x: 92.5, y: 61.5),
            control1: CGPoint(x: 86.5, y: 49.5),
            control2: CGPoint(x: 92.5, y: 54.5)
        )
        p.addCurve(
            to: CGPoint(x: 73.5, y: 72.5),
            control1: CGPoint(x: 92.5, y: 68.5),
            control2: CGPoint(x: 84.5, y: 73.5)
        )
        p.addLine(to: CGPoint(x: 75.0, y: 67.0))
        p.addCurve(
            to: CGPoint(x: 86.5, y: 61.2),
            control1: CGPoint(x: 81.5, y: 67.0),
            control2: CGPoint(x: 86.5, y: 64.5)
        )
        p.addCurve(
            to: CGPoint(x: 76.5, y: 55.8),
            control1: CGPoint(x: 86.5, y: 57.5),
            control2: CGPoint(x: 82.0, y: 55.5)
        )
        p.closeSubpath()
        return p
    }
}
