import Cocoa
import PDFKit
import PocketCore
import PocketSketch
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Window content

/// The document first: its pages to arrange (or the document itself to read), page actions only when
/// pages are selected, and the few save options as a short summary on the side.
struct PDFStudioView: View {
    @ObservedObject var model: PDFStudioModel
    var addFiles: () -> Void
    var close: () -> Void
    static let sideWidth: CGFloat = 272

    private var reading: Bool { model.mode == .read }

    var body: some View {
        ZStack {
            Color(nsColor: PDFStudioView.backdrop).ignoresSafeArea()
            Group {
                if reading {
                    // The document in a panel of its own, the save options still beside it.
                    PDFReader(model: model, document: model.assembled)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.08)))
                        .padding(.top, 44)
                        .padding([.leading, .bottom], 12)
                        .padding(.trailing, Self.sideWidth + 24)
                } else {
                    PageGrid(model: model)
                        .padding(.top, 38)
                        .padding(.trailing, Self.sideWidth + 12)
                }
            }
            .ignoresSafeArea(.container, edges: .top)
            PDFTopBar(model: model, addFiles: addFiles, close: close)
                .padding(.leading, 78)
                .padding(.trailing, 12)
                .frame(height: 32)
                .frame(maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea(.container, edges: .top)
            SaveOptionsPanel(model: model)
                .padding(.trailing, 12)
                .padding(.top, 44)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .ignoresSafeArea(.container, edges: .top)
            if !reading {
                Group {
                    if model.selection.isEmpty {
                        GridBar(model: model, addFiles: addFiles)
                    } else {
                        SelectionBar(model: model)
                    }
                }
                .padding(.bottom, 16)
                .padding(.trailing, Self.sideWidth + 12)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .transition(.opacity)
            }
            ScannedBanner(model: model)
                .padding(.top, reading ? 56 : 46)
                .padding(.trailing, Self.sideWidth + 12)
                .frame(maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea(.container, edges: .top)
            if let note = model.busy ?? model.toast {
                HStack(spacing: 8) {
                    if model.busy != nil { ProgressView().controlSize(.small) }
                    Text(note).font(.system(size: 13, weight: .medium))
                }
                .padding(.horizontal, 14)
                .frame(height: 32)
                .pocketGlass(in: Capsule())
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 64)
                .padding(.trailing, Self.sideWidth)
                .allowsHitTesting(false)
            }
        }
        .animation(.snappy(duration: 0.2), value: model.busy ?? model.toast)
        .animation(.snappy(duration: 0.2), value: model.selection.isEmpty)
        .animation(.snappy(duration: 0.2), value: model.mode)
        .sheet(isPresented: $model.showingSplit) { SplitSheet(model: model) }
        .frame(minWidth: 760, minHeight: 520)
    }

    static let backdrop = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.085, alpha: 1) : NSColor(white: 0.925, alpha: 1)
    }
}

/// The document as one continuous scroll, with selectable text, like any PDF viewer.
struct PDFReader: NSViewRepresentable {
    @ObservedObject var model: PDFStudioModel
    let document: PDFDocument

    final class Coordinator: NSObject {
        var jump = -1
        var stamps: StampKey?
        weak var model: PDFStudioModel?

        /// Keeps the sidebar on the page being read.
        @MainActor @objc func pageChanged(_ note: Notification) {
            guard let view = note.object as? PDFView, let page = view.currentPage, let document = view.document else { return }
            let index = document.index(for: page)
            if model?.readPage != index { model?.readPage = index }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.pageBreakMargins = NSEdgeInsets(top: 12, left: 24, bottom: 12, right: 24)
        view.pageShadowsEnabled = true
        view.backgroundColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.14, alpha: 1) : NSColor(white: 0.86, alpha: 1)
        }
        context.coordinator.model = model
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.pageChanged(_:)),
                                               name: .PDFViewPageChanged, object: view)
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        context.coordinator.model = model
        if view.document !== document {
            view.document = document
            context.coordinator.jump = -1
            DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        }
        // Page numbers and the watermark drawn over the pages, as they'll be saved.
        let stamps = StampKey(numbering: model.numberingOn ? model.numbering : nil,
                              watermark: model.watermarkOn && !model.watermark.text.isEmpty ? model.watermark : nil)
        if context.coordinator.stamps != stamps {
            context.coordinator.stamps = stamps
            StampPreview.apply(stamps, to: document)
        }
        if context.coordinator.jump != model.jump, let page = document.page(at: min(model.readFrom, max(0, document.pageCount - 1))) {
            context.coordinator.jump = model.jump
            DispatchQueue.main.async { view.go(to: page) }
        }
    }
}

struct StampKey: Equatable {
    var numbering: PageNumbering?
    var watermark: Watermark?
}

/// Draws the page number and watermark on a page while reading, as they'll look in the saved PDF. Only
/// on the reading copy: the saved file is made from the opened files, not from this.
final class StampPreview: PDFAnnotation {
    var stamps = StampKey()
    var number = 1
    var total = 1

    static func apply(_ stamps: StampKey, to document: PDFDocument) {
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            for old in page.annotations where old is StampPreview { page.removeAnnotation(old) }
            guard stamps.numbering != nil || stamps.watermark != nil else { continue }
            let preview = StampPreview(bounds: page.bounds(for: .mediaBox), forType: .stamp, withProperties: nil)
            preview.stamps = stamps
            preview.number = index + 1
            preview.total = document.pageCount
            preview.isReadOnly = true
            page.addAnnotation(preview)
        }
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let page else { return }
        let bounds = page.bounds(for: box)
        context.saveGState()
        context.translateBy(x: bounds.minX, y: bounds.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let rect = CGRect(origin: .zero, size: bounds.size)
        if let watermark = stamps.watermark { PDFStudio.drawWatermark(watermark, in: rect) }
        if let numbering = stamps.numbering, !(numbering.skipFirst && number == 1) {
            PDFStudio.drawNumber(numbering.text(page: number, of: total), numbering, in: rect)
        }
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()
    }
}

struct PDFTopBar: View {
    @ObservedObject var model: PDFStudioModel
    var addFiles: () -> Void
    var close: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                Button("Add PDFs or Pictures…") { addFiles() }
                Divider()
                Button("Close") { close() }
            } label: {
                Text(model.name).lineLimit(1).truncationMode(.middle)
            }
            .menuStyle(.button)
            .fixedSize()
            Text(model.status)
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Picker("", selection: $model.mode) {
                Text("Pages").tag(PDFStudioModel.Mode.pages)
                Text("Read").tag(PDFStudioModel.Mode.read)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Arrange pages, or read the document (double-click a page)")
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .help("Undo (⌘Z)").disabled(!model.canUndo)
                Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .help("Redo (⇧⌘Z)").disabled(!model.canRedo)
            }
            exportMenu
            Button { model.save() } label: { Text("Save PDF") }
                .buttonStyle(.glassProminent)
                .help("Save as a new PDF (⌘S)")
                .disabled(model.isEmpty || model.busy != nil)
        }
        .buttonStyle(.glass)
        .background(PDFWindowDragArea())
    }

    private var exportMenu: some View {
        Menu {
            Button("Save PDF…") { model.save() }
            Button("Save Selected Pages…") { model.extractSelected() }.disabled(model.selection.isEmpty)
            Button("Split into Files…") { model.showingSplit = true }.disabled(model.pages.count < 2)
            Divider()
            Menu("Pages as Pictures") {
                Button("PNG, 150 dpi") { model.exportImages(dpi: 150, jpeg: false) }
                Button("PNG, 300 dpi") { model.exportImages(dpi: 300, jpeg: false) }
                Button("JPEG, 150 dpi") { model.exportImages(dpi: 150, jpeg: true) }
                Button("JPEG, 300 dpi") { model.exportImages(dpi: 300, jpeg: true) }
            }
            Menu("Text") {
                Button("Save as Text File…") { model.exportText() }
                Button("Copy Text") { model.copyText() }
            }
            if model.scannedCount > 0 {
                Divider()
                Button("Make Text Selectable") { model.makeTextSelectable() }
            }
        } label: {
            Image(systemName: "square.and.arrow.up")
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Export, split, pictures and text")
    }
}

/// Lets the title-bar row move the window.
struct PDFWindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// Nothing selected: add files, and page size.
struct GridBar: View {
    @ObservedObject var model: PDFStudioModel
    var addFiles: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: addFiles) { Label("Add Files", systemImage: "plus").font(.system(size: 12.5, weight: .medium)) }
                .buttonStyle(.plain)
                .help("Add PDFs or pictures (or drop them on the pages)")
            Divider().frame(height: 16)
            Image(systemName: "minus.magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
            Slider(value: $model.thumbSize, in: 90...320).frame(width: 120).controlSize(.small)
            Image(systemName: "plus.magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .frame(height: 38)
        .pocketGlass(in: Capsule())
    }
}

/// Pages selected: what can be done to them, right there.
struct SelectionBar: View {
    @ObservedObject var model: PDFStudioModel

    var body: some View {
        HStack(spacing: 4) {
            Text("\(model.selection.count) selected")
                .font(.system(size: 12.5, weight: .medium))
                .monospacedDigit()
                .padding(.leading, 6)
                .padding(.trailing, 6)
            button("rotate.left", "Rotate left (⌘L)") { model.rotate(clockwise: false) }
            button("rotate.right", "Rotate right (⌘R)") { model.rotate(clockwise: true) }
            button("plus.square.on.square", "Duplicate (⌘D)") { model.duplicateSelected() }
            button("doc.badge.plus", "Insert a blank page after") { model.insertBlank() }
            button("arrow.up.doc", "Save these pages as a PDF") { model.extractSelected() }
            button("eye", "Read from here (Space)") { model.read() }
            button("trash", "Delete (⌫)") { model.deleteSelected() }
            Divider().frame(height: 16).padding(.horizontal, 2)
            button("xmark", "Deselect (Esc)") { model.selection = [] }
        }
        .padding(.horizontal, 8)
        .frame(height: 40)
        .pocketGlass(in: Capsule())
    }

    private func button(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13)).frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Scanned pages: their text can't be selected until it's read.
struct ScannedBanner: View {
    @ObservedObject var model: PDFStudioModel

    var body: some View {
        let scanned = model.scannedCount
        if let progress = model.recognizing {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(progress == 0 ? "Reading the text on \(model.recognizingPages == 1 ? "the scanned page" : "\(model.recognizingPages) scanned pages") so it can be selected…"
                                   : "Reading page \(min(model.recognizingPages, Int(progress * Double(model.recognizingPages)) + 1)) of \(model.recognizingPages) so its text can be selected…")
                    .font(.system(size: 12.5)).monospacedDigit()
                Button("Stop") { model.cancelRecognition() }.buttonStyle(.plain).foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
            .pocketGlass(in: Capsule())
        } else if scanned > 0 {
            HStack(spacing: 10) {
                Image(systemName: "doc.text.viewfinder").foregroundStyle(.secondary)
                Text(scanned == 1 ? "One page is a photo of paper: its text is still a picture"
                                  : "\(scanned) pages are photos of paper: their text is still a picture")
                    .font(.system(size: 12.5))
                Button("Read the Text") { model.makeTextSelectable() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
            .pocketGlass(in: Capsule())
        }
    }
}

struct PageGrid: View {
    @ObservedObject var model: PDFStudioModel
    @State private var dropping = false

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: model.thumbSize + 16, maximum: model.thumbSize + 56), spacing: 16)], spacing: 18) {
                ForEach(Array(model.pages.enumerated()), id: \.element.id) { number, ref in
                    PageTile(model: model, ref: ref, number: number + 1)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, model.scannedCount > 0 || model.recognizing != nil ? 52 : 20)
            .padding(.bottom, 80)
        }
        .background {
            // Clicking empty space clears the selection.
            Color.clear.contentShape(Rectangle()).onTapGesture { model.selection = [] }
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for provider in providers {
                    if let data = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? Data,
                       let url = URL(dataRepresentation: data, relativeTo: nil) { urls.append(url) }
                }
                model.add(urls)
            }
            return true
        }
    }
}

struct PageTile: View {
    @ObservedObject var model: PDFStudioModel
    var ref: PageRef
    var number: Int

    var body: some View {
        let selected = model.selection.contains(ref.id)
        let side = model.thumbSize
        VStack(spacing: 8) {
            ZStack {
                if let image = model.thumbnail(ref) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .rotationEffect(.degrees(Double(ref.turns) * 90))
                        .shadow(color: .black.opacity(0.3), radius: 5, y: 2)
                } else {
                    RoundedRectangle(cornerRadius: 3).fill(.white.opacity(0.85)).frame(width: side * 0.72, height: side * 0.94)
                }
                watermarkPreview
                numberPreview
            }
            .frame(width: side, height: side * 1.3)
            .padding(8)
            .background(selected ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2)
            }
            Text("\(number)")
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(selected ? Color.accentColor : .secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            // A double-click opens the page to read, like any PDF viewer.
            if NSApp.currentEvent?.clickCount == 2 {
                model.read(ref)
                return
            }
            let flags = NSEvent.modifierFlags
            model.click(ref.id, command: flags.contains(.command), shift: flags.contains(.shift))
        }
        .contextMenu {
            Button("Read from Here") { model.read(ref) }
            Divider()
            Button("Rotate Right") { selectIfNeeded(); model.rotate(clockwise: true) }
            Button("Rotate Left") { selectIfNeeded(); model.rotate(clockwise: false) }
            Button("Duplicate") { selectIfNeeded(); model.duplicateSelected() }
            Button("Insert Blank Page After") { selectIfNeeded(); model.insertBlank() }
            Button("Save as PDF…") { selectIfNeeded(); model.extractSelected() }
            Divider()
            Button("Delete", role: .destructive) { selectIfNeeded(); model.deleteSelected() }
        }
        .draggable(ref.id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            guard let dragged = items.first.flatMap(UUID.init(uuidString:)), dragged != ref.id else { return false }
            model.move(dragged, before: ref.id)
            return true
        }
        .accessibilityElement()
        .accessibilityLabel("Page \(number)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private func selectIfNeeded() {
        if !model.selection.contains(ref.id) { model.selection = [ref.id] }
    }

    /// The watermark as it'll be stamped, shown on the thumbnail while it's on.
    @ViewBuilder private var watermarkPreview: some View {
        let watermark = model.watermark
        if model.watermarkOn, !watermark.text.isEmpty, let image = model.thumbnail(ref) {
            let side = model.thumbSize
            let fit = min(side / image.size.width, side * 1.3 / image.size.height)
            let page = CGSize(width: image.size.width * fit, height: image.size.height * fit)
            Text(watermark.text)
                .font(.system(size: max(4, min(page.width, page.height) * watermark.size), weight: .bold))
                .foregroundStyle(Color(nsColor: watermark.color).opacity(watermark.opacity))
                .lineLimit(1)
                .fixedSize()
                .rotationEffect(.radians(watermark.diagonal ? -atan2(page.height, page.width) : 0))
                .frame(width: page.width, height: page.height)
                .allowsHitTesting(false)
        }
    }

    /// Where the page number will be stamped, shown on the thumbnail while numbering is on.
    @ViewBuilder private var numberPreview: some View {
        let numbering = model.numbering
        if model.numberingOn, !(numbering.skipFirst && number == 1), let image = model.thumbnail(ref) {
            let side = model.thumbSize
            let fit = min(side / image.size.width, side * 1.3 / image.size.height)
            let page = CGSize(width: image.size.width * fit, height: image.size.height * fit)
            let top = [.topCenter, .topLeft, .topRight].contains(numbering.position)
            let alignment: Alignment = switch numbering.position {
            case .bottomCenter: .bottom
            case .bottomLeft: .bottomLeading
            case .bottomRight: .bottomTrailing
            case .topCenter: .top
            case .topLeft: .topLeading
            case .topRight: .topTrailing
            }
            Text(numbering.text(page: number, of: model.pages.count))
                .font(.system(size: max(6, side * 0.045), weight: .medium))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, page.width * 0.06)
                .padding(top ? .top : .bottom, page.height * 0.035)
                .frame(width: page.width, height: page.height, alignment: alignment)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Save options

/// What happens when the PDF is saved, as a short list: each row says how it's set and opens to change it.
struct SaveOptionsPanel: View {
    @ObservedObject var model: PDFStudioModel
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 2) {
            VStack(alignment: .leading, spacing: 2) {
                Text("When Saving").font(.system(size: 13, weight: .semibold))
                Text("Applied to the PDF you save; the pages here don’t change.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 8)
            ForEach(PDFStudioModel.SaveOption.allCases) { option in
                row(option)
                if model.openOption == option {
                    editor(option)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                        .padding(.top, 2)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 6)
        }
        .padding(.bottom, 8)
        .frame(width: PDFStudioView.sideWidth, alignment: .leading)
        ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: PDFStudioView.sideWidth)
        .frame(maxHeight: contentHeight > 0 ? contentHeight : .infinity)
        .pocketGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
        .animation(.snappy(duration: 0.2), value: model.openOption)
        .disabled(model.busy != nil)
    }

    private func row(_ option: PDFStudioModel.SaveOption) -> some View {
        let open = model.openOption == option
        let on = model.isOn(option)
        return Button {
            model.openOption = open ? nil : option
        } label: {
            HStack(spacing: 10) {
                Image(systemName: option.symbol)
                    .font(.system(size: 13))
                    .frame(width: 20)
                    .foregroundStyle(on ? Color.accentColor : .secondary)
                Text(option.rawValue).font(.system(size: 13)).lineLimit(1).fixedSize()
                Spacer(minLength: 6)
                Text(model.summary(option))
                    .font(.system(size: 12))
                    .foregroundStyle(on ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            .padding(.horizontal, 8)
            .frame(height: 36)
            .background(open ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func editor(_ option: PDFStudioModel.SaveOption) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            switch option {
            case .numbers:
                Toggle("Number the pages", isOn: $model.numberingOn).toggleStyle(.switch)
                if model.numberingOn {
                    Picker("Style", selection: $model.numbering.format) {
                        ForEach(PageNumbering.Format.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Where", selection: $model.numbering.position) {
                        ForEach(PageNumbering.Position.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Stepper("Start at \(model.numbering.start)", value: $model.numbering.start, in: 0...9999)
                    Toggle("Leave the first page unnumbered", isOn: $model.numbering.skipFirst).toggleStyle(.checkbox)
                }
            case .watermark:
                Toggle("Stamp text across pages", isOn: $model.watermarkOn).toggleStyle(.switch)
                if model.watermarkOn {
                    TextField("Text", text: $model.watermark.text).textFieldStyle(.roundedBorder)
                    LabeledContent("Opacity") { Slider(value: $model.watermark.opacity, in: 0.05...0.6) }
                    LabeledContent("Size") { Slider(value: $model.watermark.size, in: 0.04...0.25) }
                    HStack {
                        Toggle("Diagonal", isOn: $model.watermark.diagonal).toggleStyle(.checkbox)
                        Spacer()
                        ColorPicker("Colour", selection: Binding(get: { Color(nsColor: model.watermark.color) },
                                                                 set: { model.watermark.color = NSColor($0) }), supportsOpacity: false)
                    }
                }
            case .password:
                SecureField("Needed to open (optional)", text: $model.protection.openPassword).textFieldStyle(.roundedBorder)
                SecureField("Needed to change permissions", text: $model.protection.ownerPassword).textFieldStyle(.roundedBorder)
                if !model.protection.ownerPassword.isEmpty {
                    HStack(spacing: 14) {
                        Toggle("Allow printing", isOn: $model.protection.allowPrinting).toggleStyle(.checkbox)
                        Toggle("Allow copying", isOn: $model.protection.allowCopying).toggleStyle(.checkbox)
                    }
                }
                Text("Protected PDFs you open are saved without their old password.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .compression:
                Picker("Level", selection: $model.compression) {
                    Text("Off").tag(CompressionLevel?.none)
                    Divider()
                    Text("Best Quality").tag(CompressionLevel?.some(.best))
                    Text("Balanced").tag(CompressionLevel?.some(.balanced))
                    Text("Smallest").tag(CompressionLevel?.some(.smallest))
                }
                .pickerStyle(.menu)
                Text("Pictures inside get smaller; text stays text.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            case .info:
                TextField("Title", text: $model.title).textFieldStyle(.roundedBorder)
                TextField("Author", text: $model.author).textFieldStyle(.roundedBorder)
                Toggle("Remove the creator and dates", isOn: $model.stripMetadata).toggleStyle(.checkbox)
            }
        }
        .font(.system(size: 12))
        .controlSize(.small)
    }
}

/// Split: every N pages, or ranges typed out.
struct SplitSheet: View {
    @ObservedObject var model: PDFStudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var byRanges = false

    private var fileCount: Int? {
        if byRanges { return PDFStudio.ranges(model.splitRanges, in: model.pages)?.count }
        return PDFStudio.chunks(model.pages, every: model.splitEvery).count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Split into Files").font(.system(size: 15, weight: .semibold))
            Picker("", selection: $byRanges) {
                Text("Every few pages").tag(false)
                Text("By page ranges").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if byRanges {
                TextField("1-3, 5, 8-", text: $model.splitRanges).textFieldStyle(.roundedBorder)
                Text("Each range becomes a file. “8-” runs to the end.").font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                Stepper("A new file every \(model.splitEvery) page\(model.splitEvery == 1 ? "" : "s")", value: $model.splitEvery,
                        in: 1...max(1, model.pages.count - 1))
            }
            HStack {
                Text(fileCount.map { "Makes \($0) file\($0 == 1 ? "" : "s")" } ?? "Use page numbers 1 to \(model.pages.count)")
                    .font(.system(size: 12)).foregroundStyle(fileCount == nil ? .orange : .secondary).monospacedDigit()
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Split…") {
                    if !byRanges { model.splitRanges = "" }
                    dismiss()
                    DispatchQueue.main.async { model.split() }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .disabled(fileCount == nil || fileCount == 0)
            }
        }
        .padding(22)
        .frame(width: 400)
    }
}

// MARK: - Start

@MainActor
final class PDFChooserModel: ObservableObject {
    @Published var dropping = false
    var open: () -> Void = {}
    var paste: () -> Void = {}
    var openFiles: ([URL]) -> Void = { _ in }
}

struct PDFChooserView: View {
    @ObservedObject var model: PDFChooserModel
    var keys = SpotlightKeyRouter()
    @State var selection = 0

    var items: [SpotlightItem] {
        [SpotlightItem(id: "open", symbol: "doc", title: "Open…", detail: "PDFs or pictures, one or many", action: model.open),
         SpotlightItem(id: "paste", symbol: "doc.on.clipboard", title: "Paste", detail: "files copied in Finder", action: model.paste)]
    }

    var body: some View {
        VStack(spacing: Spot.gap) {
            SpotlightBar(symbol: "doc.richtext") {
                SpotlightBarText(text: model.dropping ? "Drop to open" : "Merge, split and edit PDFs")
                    .foregroundStyle(.secondary)
            }
            SpotlightList { SpotlightItems(items: items, selection: $selection) }
        }
        .spotlightMotion(selection)
        .fileDrop(isTargeted: $model.dropping) { model.openFiles($0) }
        .onAppear {
            keys.handler = { key in
                switch key {
                case .command("o"): model.open()
                case .command("v"): model.paste()
                default:
                    var selected = selection
                    let used = items.handle(key, selection: &selected)
                    selection = selected
                    return used
                }
                return true
            }
        }
    }
}

// MARK: - Panel

/// PDF's two windows: a Spotlight start until files are open, then the pages.
final class PDFStudioPanel: Panel, NSWindowDelegate {
    private var model = PDFStudioModel()
    private let chooserModel = PDFChooserModel()
    private var keyMonitor: Any?
    private var showing = false

    private lazy var chooser: SpotlightPanel = {
        let keys = SpotlightKeyRouter()
        let chooser = SpotlightPanel(PDFChooserView(model: chooserModel, keys: keys))
        chooser.onKey = { keys.handler($0) }
        chooser.onClose = { [weak self] in if self?.model.isEmpty == true { self?.showing = false } }
        return chooser
    }()

    init() {
        super.init(title: "PDF", size: NSSize(width: 1120, height: 760), resizable: true)
        window?.delegate = self
        window?.hidesOnDeactivate = false
        window?.titlebarAppearsTransparent = true
        window?.titleVisibility = .hidden
        window?.styleMask.insert(.fullSizeContentView)
        window?.collectionBehavior.insert(.fullScreenPrimary)
        window?.setFrameAutosaveName("PocketPDF")
        chooserModel.open = { [weak self] in self?.chooseFiles() }
        chooserModel.paste = { [weak self] in self?.pasteFiles() }
        chooserModel.openFiles = { [weak self] urls in self?.open(urls) }
        installContent()
    }

    private func installContent() {
        setContent(host(PDFStudioView(model: model, addFiles: { [weak self] in self?.chooseFiles() },
                                      close: { [weak self] in self?.closeDocument() })))
    }

    override func present() {
        showing = true
        if model.isEmpty {
            chooser.present()
        } else {
            super.present()
            startKeys()
        }
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .image]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        open(panel.urls)
    }

    func pasteFiles() {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty else {
            return Dialogs.showError(PocketError("Copy PDFs or pictures in Finder, then paste them here."))
        }
        open(urls)
    }

    /// Opens files: into the document when one is open (added at the end), else as a new one.
    func open(_ urls: [URL]) {
        model.add(urls)
        guard !model.isEmpty else { return }
        if chooser.isVisible { chooser.close() }
        showing = true
        super.present()
        startKeys()
        #if DEBUG
        // For checking the window by eye: POCKET_PDF_STATE=select, read or ocr.
        switch ProcessInfo.processInfo.environment["POCKET_PDF_STATE"] {
        case "select": model.selection = Set(model.pages.dropFirst(2).prefix(2).map(\.id))
        case "read": model.read(model.pages.first)
        case "ocr": model.makeTextSelectable()
        case "options": model.openOption = .numbers; model.numberingOn = true
        case "watermark": model.openOption = .compression; model.watermarkOn = true; model.numberingOn = true
        case "watermark-read": model.watermarkOn = true; model.numberingOn = true; model.read(model.pages.first)
        default: break
        }
        #endif
    }

    private func closeDocument() {
        model.cancelRecognition()
        model = PDFStudioModel()
        installContent()
        window?.orderOut(nil)
        chooser.present()
    }

    func windowWillClose(_ notification: Notification) {
        showing = false
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private func startKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.handle(event) else { return event }
            return nil
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, window.attachedSheet == nil else { return false }
        let typing = window.firstResponder is NSText
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if modifiers.isEmpty, !typing, model.mode == .pages, event.keyCode == 51 || event.keyCode == 117 {
            model.deleteSelected()
            return true
        }
        if modifiers.isEmpty, event.keyCode == 53 {
            // Esc: back from reading, else clear the selection.
            if model.mode == .read { model.mode = .pages } else if !typing { model.selection = [] } else { return false }
            return true
        }
        if modifiers.isEmpty, !typing, event.keyCode == 49, model.mode == .pages {
            model.read()
            return true
        }
        guard modifiers.contains(.command), modifiers.isSubset(of: [.command, .shift]) else { return false }
        switch key {
        case "z" where !typing: modifiers.contains(.shift) ? model.redo() : model.undo()
        case "a" where !typing: model.selectAll()
        case "r": model.rotate(clockwise: true)
        case "l": model.rotate(clockwise: false)
        case "d": model.duplicateSelected()
        case "s": model.save()
        case "o": chooseFiles()
        case "w": window.performClose(nil)
        default: return false
        }
        return true
    }
}
