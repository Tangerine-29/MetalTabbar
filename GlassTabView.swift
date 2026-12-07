// Copyright (c) 2026 SHTM
// SPDX-License-Identifier: MIT

import SwiftUI
import UIKit

public struct GlassTabItem<ID: Hashable>: Identifiable {
    public let id: ID
    public let title: String
    public let systemImage: String
    public let isSearch: Bool

    public init(_ title: String, systemImage: String, value: ID, isSearch: Bool = false) {
        self.id = value
        self.title = title
        self.systemImage = systemImage
        self.isSearch = isSearch
    }
}

/// A tab view with a floating glass bar on iOS 15 and later.
/// Metal refraction uses a backdrop image or the nearest GlassBackdrop texture.
public struct GlassTabView<ID: Hashable, Content: View>: View {
    @Binding private var selection: ID
    @Environment(\.glassRenderingMode) private var renderingMode
    @Environment(\.glassBackdrop) private var sharedBackdrop
    @Namespace private var backdropSpace
    @State private var visited: Set<ID>

    private let items: [GlassTabItem<ID>]
    private let backdrop: UIImage?
    private let content: (ID) -> Content

    public init(selection: Binding<ID>, items: [GlassTabItem<ID>], backdrop: UIImage? = nil,
                @ViewBuilder content: @escaping (ID) -> Content) {
        self._selection = selection
        self._visited = State(initialValue: [selection.wrappedValue])
        self.items = items
        self.backdrop = backdrop
        self.content = content
    }

    public var body: some View {
        if #available(iOS 26, *), renderingMode.usesNativeGlass {
            nativeTabs
        } else {
            replicaTabs
        }
    }

    @available(iOS 26, *)
    private var nativeTabs: some View {
        TabView(selection: $selection) {
            ForEach(items) { item in
                if item.isSearch {
                    Tab(value: item.id, role: .search) { nativePage(item.id) }
                } else {
                    Tab(item.title, systemImage: item.systemImage, value: item.id) { nativePage(item.id) }
                }
            }
        }
        .tabBarMinimizeBehavior(.never)
    }

    private func nativePage(_ id: ID) -> some View {
        content(id)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { backdropImage }
    }

    private var replicaTabs: some View {
        GeometryReader { geometry in
            let safeArea = geometry.safeAreaInsets
            let width = geometry.size.width
            let shared = backdrop == nil ? sharedBackdrop : nil
            ZStack {
                ForEach(items) { item in
                    if item.id == selection || visited.contains(item.id) {
                        content(item.id)
                            .opacity(item.id == selection ? 1 : 0)
                            .allowsHitTesting(item.id == selection)
                            .accessibilityHidden(item.id != selection)
                            .zIndex(item.id == selection ? 1 : 0)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !items.isEmpty, width > 0 {
                    FloatingGlassTabBar(items: items, selection: $selection,
                                        backdrop: shared?.input ?? backdrop.map(BackdropInput.image),
                                        space: shared?.space ?? backdropSpace,
                                        backdropSize: shared?.size ?? CGSize(
                                            width: width + safeArea.leading + safeArea.trailing,
                                            height: geometry.size.height + safeArea.top + safeArea.bottom
                                        ),
                                        backdropOffset: shared == nil ? CGPoint(x: safeArea.leading, y: safeArea.top) : .zero)
                        .frame(width: width * 0.9, height: FloatingGlassTabBar<ID>.height)
                        .padding(.bottom, (safeArea.bottom >= 21 ? 21 : 8) - safeArea.bottom)
                }
            }
            .background { backdropImage }
            .coordinateSpace(name: backdropSpace)
        }
        .onChange(of: selection) { visited.insert($0) }
    }

    @ViewBuilder
    private var backdropImage: some View {
        if let backdrop {
            Image(uiImage: backdrop)
                .resizable()
                .ignoresSafeArea(.container)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }
}

public extension View {
    /// Adds a glass tab bar. Drive the receiver's content with the same selection binding.
    func glassTabBar<ID: Hashable>(selection: Binding<ID>, items: [GlassTabItem<ID>]) -> GlassTabView<ID, Self> {
        GlassTabView(selection: selection, items: items) { _ in self }
    }
}

private struct FloatingGlassTabBar<ID: Hashable>: View {
    static var height: CGFloat { 62 }
    private let inset: CGFloat = 4
    private let selectionOverlap: CGFloat = 8.25

    private struct Contact {
        var position: CGPoint
        let start: CGPoint
        let slot: CGFloat
        var tracking: Bool

        var translation: CGPoint {
            CGPoint(x: position.x - start.x, y: position.y - start.y)
        }
    }

    let items: [GlassTabItem<ID>]
    @Binding var selection: ID
    let backdrop: BackdropInput?
    let space: Namespace.ID
    let backdropSize: CGSize
    let backdropOffset: CGPoint

    @State private var contact: Contact?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let lensHeight = size.height - 2 * inset
            let step = max(0, (size.width - 2 * inset - selectionOverlap) / CGFloat(items.count))
            let lensWidth = min(max(0, size.width - 2 * inset), step + selectionOverlap)
            let first = inset + lensWidth * 0.5
            let last = size.width - first
            let down = scenePhase == .active ? contact : nil
            let touch = down?.tracking == true ? down : nil
            let dragX = touch.map {
                TabThumbMotion.trackingCenter(finger: $0.position.x, start: $0.start.x, slot: $0.slot,
                                             first: first, last: last)
            }
            let selectedIndex = items.firstIndex(where: { $0.id == selection })
            let index = touch.flatMap { nearestTab(to: $0.position.x, first: first, step: step) } ?? selectedIndex
            let slot = index.map { horizontalPosition(of: $0, first: first, step: step) }
            let lensSize = CGSize(width: snapped(lensWidth), height: lensHeight)
            let target = slot.map { center in
                TabThumbMotion.Target(center: reduceMotion ? center : (dragX ?? center),
                                      size: lensSize, active: touch != nil)
            }
            let renderer = reduceTransparency ? nil : TabThumbRenderer.shared
            let frame = geometry.frame(in: .named(space))

            ZStack {
                if renderer == nil { materialShell }

                if let renderer {
                    let padding = TabThumbSurface.padding
                    TabThumbSurface(renderer: renderer, barSize: size, backdrop: backdrop, sourceSize: backdropSize,
                                    barOrigin: CGPoint(x: frame.minX + backdropOffset.x, y: frame.minY + backdropOffset.y),
                                    glyphs: items.enumerated().map { index, item in
                                        TabThumbGlyph(title: item.title, symbol: item.systemImage,
                                                      center: horizontalPosition(of: index, first: first, step: step))
                                    }, spacing: step, target: target, contact: down?.translation,
                                    selectedIndex: selectedIndex,
                                    dark: colorScheme == .dark, reduceMotion: reduceMotion)
                        .frame(width: size.width + 2 * padding, height: size.height + 2 * padding)
                        .position(x: size.width / 2, y: size.height / 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                } else if let target {
                    selectionCapsule(active: target.active)
                        .frame(width: lensSize.width, height: lensHeight)
                        .position(x: snapped(min(last, max(first, target.center))), y: size.height / 2)
                        .animation(reduceMotion ? nil : .spring(response: TabThumbMotion.tapResponse,
                                                               dampingFraction: TabThumbMotion.tapDamping),
                                   value: selection)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                ForEach(Array(items.enumerated()), id: \.element.id) { indexInBar, item in
                    tabButton(item, highlighted: index == indexInBar, drawsLabel: renderer == nil)
                        .frame(width: step, height: lensHeight)
                        .position(x: horizontalPosition(of: indexInBar, first: first, step: step),
                                  y: size.height * 0.5)
                        .accessibilitySortPriority(Double(items.count - indexInBar))
                }
            }
            .frame(width: size.width, height: size.height)
            .overlay {
                TabBarTouchSurface { event in
                    switch event {
                    case .began(let point):
                        guard scenePhase == .active,
                              let index = nearestTab(to: point.x, first: first, step: step) else { return }
                        let center = horizontalPosition(of: index, first: first, step: step)
                        contact = Contact(position: point, start: point, slot: center,
                                          tracking: items[index].id == selection)
                    case .held:
                        contact?.tracking = true
                    case .moved(let point):
                        if var moved = contact {
                            moved.position = point
                            moved.tracking = moved.tracking || abs(moved.translation.x) >= 4
                            contact = moved
                        }
                    case .ended(let x):
                        defer { contact = nil }
                        guard scenePhase == .active, contact != nil,
                              let index = nearestTab(to: x, first: first, step: step) else { return }
                        selection = items[index].id
                    case .cancelled:
                        contact = nil
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .onChange(of: scenePhase) { if $0 != .active { contact = nil } }
        .accessibilityElement(children: .contain)
    }

    private func tabButton(_ item: GlassTabItem<ID>, highlighted: Bool, drawsLabel: Bool) -> some View {
        Button {
            selection = item.id
        } label: {
            VStack(spacing: 1) {
                Image(systemName: item.systemImage)
                    .font(.system(size: 24, weight: .regular))
                    .frame(width: 34, height: 28)
                Text(item.title)
                    .font(.system(size: 10, weight: highlighted ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(height: 12)
            }
            .foregroundStyle(highlighted ? selectionColor : labelColor)
            .opacity(drawsLabel ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .offset(y: -0.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(item.id == selection ? .isSelected : [])
    }

    private var selectionColor: Color {
        colorScheme == .dark ? Color(red: 0.263, green: 0.584, blue: 0.992)
            : Color(red: 0.224, green: 0.514, blue: 0.957)
    }

    private var labelColor: Color {
        Color(white: colorScheme == .dark ? 0.976 : 0.071)
    }

    @ViewBuilder
    private var materialShell: some View {
        if reduceTransparency {
            Capsule().fill(Color(uiColor: .secondarySystemBackground))
        } else {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay { Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 1 / displayScale) }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func selectionCapsule(active: Bool) -> some View {
        let dark = colorScheme == .dark
        let top = dark ? 0.72 : 0.052
        let bottom = dark ? 0.72 : 0.034
        let gain = active ? 0.62 : 1.0
        return Capsule()
            .fill(LinearGradient(colors: [.black.opacity(top * gain), .black.opacity(bottom * gain)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay { Capsule().strokeBorder(.white.opacity(active ? 0.20 : 0), lineWidth: 1 / displayScale) }
            .scaleEffect(active && !reduceMotion ? 1.08 : 1)
    }

    private func horizontalPosition(of index: Int, first: CGFloat, step: CGFloat) -> CGFloat {
        let visualIndex = layoutDirection == .leftToRight ? index : items.count - 1 - index
        return first + CGFloat(visualIndex) * step
    }

    private func nearestTab(to x: CGFloat, first: CGFloat, step: CGFloat) -> Int? {
        guard step > 0, x.isFinite else { return nil }
        let visualIndex = Int(min(max(0, ((x - first) / step).rounded()), CGFloat(items.count - 1)))
        return layoutDirection == .leftToRight ? visualIndex : items.count - 1 - visualIndex
    }

    private func snapped(_ value: CGFloat) -> CGFloat {
        (value * displayScale).rounded() / displayScale
    }
}

private struct TabBarTouchSurface: UIViewRepresentable {
    enum Event {
        case began(CGPoint), held, moved(CGPoint), ended(CGFloat), cancelled
    }
    let onEvent: (Event) -> Void

    func makeUIView(context: Context) -> Surface { Surface() }

    func updateUIView(_ view: Surface, context: Context) {
        view.onEvent = onEvent
    }

    final class Surface: UIView {
        var onEvent: ((Event) -> Void)?
        private var touch: UITouch?
        private var hold: Task<Void, Never>?

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            !UIAccessibility.isVoiceOverRunning && super.point(inside: point, with: event)
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard touch == nil, let first = touches.first else { return }
            touch = first
            onEvent?(.began(first.location(in: self)))
            hold = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled else { return }
                self?.onEvent?(.held)
            }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch, touches.contains(touch) else { return }
            onEvent?(.moved(touch.location(in: self)))
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch, touches.contains(touch) else { return }
            self.touch = nil
            hold?.cancel()
            hold = nil
            onEvent?(.ended(touch.location(in: self).x))
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch, touches.contains(touch) else { return }
            self.touch = nil
            hold?.cancel()
            hold = nil
            onEvent?(.cancelled)
        }
    }
}
