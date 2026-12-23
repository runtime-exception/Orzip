import SwiftUI

/// Both view modes use the same selection and hover treatment.
struct BrowserHighlight: ViewModifier {
    let selected: Bool
    @State private var hovered = false
    @Environment(\.controlActiveState) private var activity

    private var color: Color {
        if selected {
            return activity == .inactive ? OrzipDesign.Palette.inactiveSelection : OrzipDesign.Palette.selection
        }
        return hovered ? OrzipDesign.Palette.hover : .clear
    }

    func body(content: Content) -> some View {
        content
            .background(color, in: RoundedRectangle(cornerRadius: OrzipDesign.Size.corner, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct BrowserIcon: View {
    let item: ArchiveBrowserItem
    let image: NSImage?
    let size: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    .scaleEffect(BrowserProjection.isApplication(item.entry) && size == OrzipDesign.Size.icon ? 1.2 : 1)
            } else if item.fileExtension == "webloc" && !item.entry.isDirectory {
                ZStack {
                    Image(systemName: "doc.fill").resizable().scaledToFit().foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.24), radius: 1, y: 1)
                    Image(systemName: "doc").resizable().scaledToFit().fontWeight(.ultraLight).foregroundStyle(.gray.opacity(0.45))
                    Image(systemName: "globe").font(.system(size: size * 0.49)).foregroundStyle(.blue)
                        .offset(y: size * 0.07)
                }
            } else {
                Image(nsImage: NSWorkspace.shared.icon(for: item.contentType)).resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Use one set of widths for the pinned header and lazy rows, even with the inspector open.
struct BrowserColumns {
    typealias Column = BrowserSort.Column
    let width: CGFloat

    var visible: [Column] {
        if width >= 630 { return Column.allCases }
        if width >= 440 { return [.name, .kind, .size] }
        return width >= 310 ? [.name, .size] : [.name]
    }

    func width(for column: Column) -> CGFloat? {
        switch column {
        case .name: return nil
        case .kind: return max(108, width * 0.185)
        case .size: return max(84, width * 0.13)
        case .modified: return max(150, width * 0.205)
        }
    }

    func layout<Cell: View>(@ViewBuilder cell: @escaping (Column) -> Cell) -> some View {
        HStack(spacing: 0) {
            ForEach(visible, id: \.self) { column in
                cell(column)
                    .padding(.trailing, column == visible.last ? 0 : 10)
                    .frame(width: width(for: column), alignment: .leading)
                    .frame(maxWidth: column == .name ? .infinity : nil, alignment: .leading)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 8)
    }
}

struct ArchiveListView<Row: View>: View {
    let items: [ArchiveBrowserItem]
    let columns: BrowserColumns
    @Binding var sort: BrowserSort
    let clearSelection: () -> Void
    @ViewBuilder let row: (ArchiveBrowserItem, BrowserColumns) -> Row

    var body: some View {
        VStack(spacing: 0) {
            columns.layout { column in
                Button { sort.select(column) } label: {
                    HStack(spacing: 6) {
                        Text(L10n.text(column.rawValue))
                        if sort.column == column {
                            Image(systemName: sort.order == .forward ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                                .font(.system(size: 8)).foregroundStyle(OrzipDesign.Palette.accent)
                                .accessibilityLabel(L10n.text(sort.order == .forward ? "升序" : "降序"))
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(.isHeader)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(OrzipDesign.Palette.detail)
            .padding(.horizontal, OrzipDesign.Space.lg)
            Rectangle().fill(OrzipDesign.Palette.rule).frame(height: 1).padding(.horizontal, 20)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in row(item, columns) }
                }
                .padding(.vertical, 8).padding(.horizontal, OrzipDesign.Space.lg)
            }
            .scrollContentBackground(.hidden)
            .background(Color.clear.contentShape(Rectangle()).onTapGesture(perform: clearSelection))
        }
    }
}

struct ArchiveListRow: View {
    let item: ArchiveBrowserItem
    let columns: BrowserColumns
    let icon: NSImage?
    let sizeText: String
    let searching: Bool
    let selected: Bool

    var body: some View {
        columns.layout { column in
            switch column {
            case .name:
                HStack(spacing: 12) {
                    BrowserIcon(item: item, image: icon, size: OrzipDesign.Size.icon)
                    Text(verbatim: searching ? item.id : item.name)
                        .font(.system(size: 14, weight: selected ? .medium : .regular))
                        .truncationMode(.middle)
                }
                .foregroundStyle(OrzipDesign.Palette.text)
            case .kind: Text(item.kind)
            case .size: Text(sizeText).monospacedDigit()
            case .modified: Text(item.entry.modified?.formatted(date: .abbreviated, time: .shortened) ?? "—")
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(selected ? OrzipDesign.Palette.text.opacity(0.82) : OrzipDesign.Palette.detail)
        .frame(height: OrzipDesign.Size.row)
        .modifier(BrowserHighlight(selected: selected))
        .accessibilityElement(children: .combine)
        .help(item.id)
    }
}
