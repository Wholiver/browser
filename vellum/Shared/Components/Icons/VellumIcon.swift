import SwiftUI

// MARK: - Size

enum VellumIconSize {
    case xs, sm, md, lg, xl
    case custom(CGFloat)

    var dimension: CGFloat {
        switch self {
        case .xs: 10
        case .sm: 12
        case .md: 16
        case .lg: 20
        case .xl: 24
        case let .custom(value): value
        }
    }
}

// MARK: - Type-erased shape wrapper

struct AnyVellumShape: Shape {
    private let _path: @Sendable (CGRect) -> Path

    init(_ shape: some Shape & Sendable) {
        _path = { shape.path(in: $0) }
    }

    func path(in rect: CGRect) -> Path {
        _path(rect)
    }
}

// MARK: - Icon registry

enum VellumIconType {
    case star
    case circle
    case spaceCards
    case spaceCardsDelete
    case spaceCardsEdit
    case autofill
    case copy
    case brush1
    case brush2
    case downloadBox
    case downloadBox2
    case shieldLock
    case shieldBan
    case custom(AnyVellumShape)

    var shape: AnyVellumShape {
        switch self {
        case .star:             AnyVellumShape(StarIcon())
        case .circle:           AnyVellumShape(Circle())
        case .spaceCards:       AnyVellumShape(SpaceCardsIcon())
        case .spaceCardsDelete: AnyVellumShape(SpaceCardsDeleteIcon())
        case .spaceCardsEdit:   AnyVellumShape(SpaceCardsEditIcon())
        case .autofill:         AnyVellumShape(AutofillIcon())
        case .copy:             AnyVellumShape(CopyIcon())
        case .brush1:           AnyVellumShape(Brush1())
        case .brush2:           AnyVellumShape(Brush2())
        case .downloadBox:      AnyVellumShape(DownloadBox())
        case .downloadBox2:     AnyVellumShape(DownloadBox2())
        case .shieldLock:       AnyVellumShape(ShieldLockIcon())
        case .shieldBan:        AnyVellumShape(ShieldBanIcon())
        case let .custom(shape): shape
        }
    }
}

// MARK: - View

struct VellumIcons: View {
    let icon: VellumIconType
    var size: VellumIconSize = .md
    var color: Color?

    @Environment(\.theme) private var theme

    var body: some View {
        icon.shape
            .fill(color ?? theme.foreground)
            .frame(width: size.dimension, height: size.dimension)
    }
}

// MARK: - Built-in icon shapes

private struct StarIcon: Shape {
    func path(in rect: CGRect) -> Path {
        let centerX = rect.midX
        let centerY = rect.midY
        let outer = min(rect.width, rect.height) / 2
        let inner = outer * 0.4
        var path = Path()
        for index in 0 ..< 10 {
            let angle = (Double(index) * .pi / 5) - .pi / 2
            let radius = index.isMultiple(of: 2) ? outer : inner
            let point = CGPoint(
                x: centerX + CGFloat(cos(angle)) * radius,
                y: centerY + CGFloat(sin(angle)) * radius
            )
            if index == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        path.closeSubpath()
        return path
    }
}

// MARK: - Preview

#Preview {
    VStack(spacing: 20) {
        HStack(spacing: 16) {
            VellumIcons(icon: .star, size: .xs)
            VellumIcons(icon: .star, size: .sm)
            VellumIcons(icon: .star, size: .md)
            VellumIcons(icon: .star, size: .lg)
            VellumIcons(icon: .star, size: .xl)
        }
        HStack(spacing: 16) {
            VellumIcons(icon: .circle, size: .xl)
            VellumIcons(icon: .star, size: .xl, color: .orange)
            VellumIcons(icon: .custom(AnyVellumShape(RoundedRectangle(cornerRadius: 4))), size: .xl)
        }
    }
    .padding(40)
    .withTheme()
}
