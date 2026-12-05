import BitChordCore
import SwiftUI

// Liquid Glass for the app's own floating controls. The system draws the tab bar, navigation bars
// and sheets as glass from iOS 26 by itself; this file is for what the app draws: the mini player,
// round and pill buttons over artwork, chips, toasts and text buttons.
//
// The app still runs on iOS 17, so each helper takes the look it had before as `fallback`. That
// look is also what "Reduce dynamic blur" (Settings) keeps on every version: with the setting on
// nothing here turns into glass.
//
// Glass is for the controls that float over content, never for the content itself (rows, cards,
// lists), and a glass shape is not put on top of another glass shape.

extension View {
    /// `shape` filled with Liquid Glass on iOS 26 and later, with `fallback` before that or when
    /// "Reduce dynamic blur" is on. `tint` colours the glass (the "selected" state of a button);
    /// `interactive` makes it answer touches, for a control that is tapped. `visible: false` draws
    /// no background at all, for a control whose disc only shows while it is selected.
    func glassSurface<S: Shape>(
        in shape: S,
        fallback: Material,
        tint: Color? = nil,
        interactive: Bool = false,
        visible: Bool = true
    ) -> some View {
        modifier(GlassSurface(shape: shape, fallback: AnyShapeStyle(fallback), tint: tint, interactive: interactive, visible: visible))
    }

    /// The same with a plain colour as the fallback.
    func glassSurface<S: Shape>(
        in shape: S,
        fallback: Color,
        tint: Color? = nil,
        interactive: Bool = false,
        visible: Bool = true
    ) -> some View {
        modifier(GlassSurface(shape: shape, fallback: AnyShapeStyle(fallback), tint: tint, interactive: interactive, visible: visible))
    }

    /// The same with a fallback chosen at run time, one that is a material or a colour by turns.
    func glassSurface<S: Shape>(
        in shape: S,
        fallback: AnyShapeStyle,
        tint: Color? = nil,
        interactive: Bool = false,
        visible: Bool = true
    ) -> some View {
        modifier(GlassSurface(shape: shape, fallback: fallback, tint: tint, interactive: interactive, visible: visible))
    }

    /// A text button as glass on iOS 26 and later, as the bordered capsule it was before that.
    /// `prominent` is the filled, accent-coloured one (`borderedProminent`).
    @ViewBuilder
    func glassButtonStyle(prominent: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else if prominent {
            buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        } else {
            buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
    }

    /// A sheet's own background: the system's Liquid Glass sheet on iOS 26 and later, `fallback`
    /// before that. (A `presentationBackground` of any kind replaces the glass.) `solid`, when
    /// given, is used on every version instead, for "Reduce dynamic blur".
    @ViewBuilder
    func glassSheetBackground(_ fallback: Material, solid: Color? = nil) -> some View {
        if let solid {
            presentationBackground(solid)
        } else if #available(iOS 26.0, *) {
            self
        } else {
            presentationBackground(fallback)
        }
    }
}

private struct GlassSurface<S: Shape>: ViewModifier {
    let shape: S
    let fallback: AnyShapeStyle
    let tint: Color?
    let interactive: Bool
    let visible: Bool

    @Environment(AppSettings.self) private var settings: AppSettings?

    func body(content: Content) -> some View {
        if !visible {
            content
        } else if #available(iOS 26.0, *), settings?.reduceDynamicBlur != true {
            content.glassEffect(glass, in: shape)
        } else {
            content.background(fallback, in: shape)
        }
    }

    @available(iOS 26.0, *)
    private var glass: Glass {
        var glass = Glass.regular
        if let tint { glass = glass.tint(tint) }
        if interactive { glass = glass.interactive() }
        return glass
    }
}
