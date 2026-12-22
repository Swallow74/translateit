import AppKit

/// Finestrella con la traduzione di un testo selezionato (anche non modificabile). Non ruba il focus; un clic fuori la chiude.
@MainActor final class ReadPanel: NSObject {
  private var panel: NSPanel?
  private var clicks: Any?
  private var text = ""

  func show(_ s: String, title: String) {
    close()
    text = s
    let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 200),
                    styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
    p.title = title; p.level = .floating; p.isReleasedWhenClosed = false; p.hidesOnDeactivate = false
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    let scroll = NSTextView.scrollableTextView(), tv = scroll.documentView as! NSTextView
    tv.string = s; tv.isEditable = false; tv.font = .systemFont(ofSize: 14); tv.textContainerInset = NSSize(width: 8, height: 8)
    let copy = NSButton(title: L("Copia", "Copy"), target: self, action: #selector(copyText))
    let box = NSView()
    for v in [scroll, copy] { v.translatesAutoresizingMaskIntoConstraints = false; box.addSubview(v) }
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: box.topAnchor), scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor), scroll.bottomAnchor.constraint(equalTo: copy.topAnchor, constant: -8),
      copy.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10), copy.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
    ])
    p.contentView = box
    // Altezza secondo il testo, posizione accanto al mouse ma dentro lo schermo.
    let h = (s as NSString).boundingRect(with: NSSize(width: 384, height: 10_000), options: .usesLineFragmentOrigin,
                                         attributes: [.font: NSFont.systemFont(ofSize: 14)]).height
    p.setContentSize(NSSize(width: 420, height: min(max(h + 70, 100), 420)))
    let m = NSEvent.mouseLocation
    if let v = (NSScreen.screens.first { $0.frame.contains(m) } ?? NSScreen.main)?.visibleFrame {
      p.setFrameOrigin(NSPoint(x: min(max(m.x + 10, v.minX), v.maxX - p.frame.width),
                               y: min(max(m.y - p.frame.height - 10, v.minY), v.maxY - p.frame.height)))
    }
    p.orderFrontRegardless()
    panel = p
    clicks = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in MainActor.assumeIsolated { self?.close() } }
  }

  func close() {
    if let clicks { NSEvent.removeMonitor(clicks) }
    clicks = nil; panel?.close(); panel = nil
  }

  @objc private func copyText() {
    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
    close()
  }
}
