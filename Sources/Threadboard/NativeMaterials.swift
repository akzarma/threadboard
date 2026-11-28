#if os(macOS)
import SwiftUI

struct BoardGlassGroup<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: 4) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private struct BoardGlassSurface: ViewModifier {
    var selected: Bool
    var radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(selected ? BoardColors.accent.opacity(0.16) : BoardColors.surface, in: RoundedRectangle(cornerRadius: radius))
                .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(BoardColors.line, lineWidth: 1))
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                content.glassEffect(
                    .regular.tint(selected ? BoardColors.accent.opacity(0.18) : .clear).interactive(),
                    in: RoundedRectangle(cornerRadius: radius)
                )
            } else {
                fallback(content)
            }
            #else
            fallback(content)
            #endif
        }
    }

    private func fallback(_ content: Content) -> some View {
        content
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius))
            .background(selected ? BoardColors.accent.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(
                LinearGradient(colors: [.white.opacity(0.45), BoardColors.line], startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 1
            ))
    }
}

extension View {
    func boardGlass(selected: Bool = false, radius: CGFloat = 10) -> some View {
        modifier(BoardGlassSurface(selected: selected, radius: radius))
    }
}

struct BoardBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        BoardColors.canvas.overlay {
            if !reduceTransparency {
                LinearGradient(
                    colors: [BoardColors.accent.opacity(0.045), .clear, Color.purple.opacity(0.025)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            }
        }
        .ignoresSafeArea()
    }
}
#endif
