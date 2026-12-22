import AppKit
import Security

/// Confronta l'ultima release GitHub con la versione in uso e offre di installarla:
/// scarica lo zip, verifica la firma, sostituisce il bundle e riavvia. Controllo automatico una volta al giorno.
@MainActor enum Updater {
  /// Sostituibile da Info.plist (chiave TIUpdateURL), per fork e prove.
  static var endpoint: String {
    Bundle.main.object(forInfoDictionaryKey: "TIUpdateURL") as? String ?? "https://api.github.com/repos/Swallow74/translateit/releases/latest"
  }
  static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
  static var automatic: Bool {
    get { UserDefaults.standard.object(forKey: "updateAuto") as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: "updateAuto") }
  }
  /// Release più recente trovata: resta proposta nel menu anche dopo "Più tardi".
  private(set) static var available: Release?
  private(set) static var installing = false
  private static var checking = false

  struct Release {
    let tag: String, page: URL
    let zip: URL?
    init?(_ json: [String: Any]) {
      guard let tag = json["tag_name"] as? String, let page = (json["html_url"] as? String).flatMap(URL.init(string:)) else { return nil }
      self.tag = tag; self.page = page
      zip = (json["assets"] as? [[String: Any]] ?? []).first { ($0["name"] as? String)?.hasSuffix(".zip") == true }
        .flatMap { ($0["browser_download_url"] as? String).flatMap(URL.init(string:)) }
    }
  }

  /// "v1.2.0" > "1.1". Numerico, separato da punti; le parti mancanti valgono 0.
  nonisolated static func isNewer(_ remote: String, than local: String) -> Bool {
    func parts(_ s: String) -> [Int] {
      s.trimmingCharacters(in: CharacterSet(charactersIn: "vV")).split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
    }
    var (r, l) = (parts(remote), parts(local))
    while r.count < l.count { r.append(0) }
    while l.count < r.count { l.append(0) }
    return l.lexicographicallyPrecedes(r)
  }

  /// All'avvio e poi ogni ora; il limite di un controllo al giorno è in `checkIfDue`.
  static func start() {
    Task { try? await Task.sleep(for: .seconds(3)); await checkIfDue() }
    let t = Timer(timeInterval: 3600, repeats: true) { _ in Task { @MainActor in await checkIfDue() } }
    RunLoop.main.add(t, forMode: .common)
  }

  private static func checkIfDue() async {
    let last = UserDefaults.standard.object(forKey: "updateLastCheck") as? Date ?? .distantPast
    if automatic, Date().timeIntervalSince(last) >= 86_400 { await check(manual: false) }
  }

  static func check(manual: Bool) async {
    guard !checking, !installing, let url = URL(string: endpoint) else { return }
    checking = true; defer { checking = false }
    var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let r = Release(json) else {
      log("aggiornamenti: controllo fallito")
      if manual { alert(L("Impossibile controllare gli aggiornamenti", "Couldn't check for updates"),
                        L("Nessuna release trovata o GitHub non raggiungibile.", "No release found or GitHub is unreachable.")) }
      return
    }
    UserDefaults.standard.set(Date(), forKey: "updateLastCheck")
    guard isNewer(r.tag, than: current) else {
      available = nil
      if manual { alert(L("Nessun aggiornamento", "You're up to date"),
                        L("TranslateIt \(current) è l'ultima versione.", "TranslateIt \(current) is the latest version.")) }
      return
    }
    log("aggiornamenti: disponibile \(r.tag)")
    available = r
    if !manual {
      if UserDefaults.standard.string(forKey: "updateSkipped") == r.tag { return }
      // Mai rubare il focus a chi sta scrivendo: un Invio confermerebbe l'installazione.
      while CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 10 { try? await Task.sleep(for: .seconds(3)) }
    }
    await offer(r)
  }

  static func offer(_ r: Release) async {
    let auto = r.zip != nil && canSelfUpdate
    let choice = alert(L("È disponibile TranslateIt \(r.tag)", "TranslateIt \(r.tag) is available"),
                       L("Versione in uso: \(current).", "You have \(current)."),
                       buttons: (auto ? [L("Installa e riavvia", "Install and Restart")] : [])
                         + [L("Pagina di download", "Download Page"), L("Più tardi", "Later"), L("Salta questa versione", "Skip This Version")])
    switch choice + (auto ? 0 : 1) {
    case 0: await install(r)
    case 1: NSWorkspace.shared.open(r.page)
    case 3: UserDefaults.standard.set(r.tag, forKey: "updateSkipped")
    default: break
    }
  }

  // MARK: firma
  private static var own: SecStaticCode? {
    var code: SecCode?, st: SecStaticCode?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code, SecCodeCopyStaticCode(code, [], &st) == errSecSuccess else { return nil }
    return st
  }

  /// Requisito che l'aggiornamento deve soddisfare: stesso identificatore e stesso Team ID di questa copia.
  /// nil se è una build ad-hoc: senza identità non c'è nulla con cui confrontare, resta la pagina di download.
  private static var requirement: SecRequirement? {
    var info: CFDictionary?, req: SecRequirement?
    guard let own, SecCodeCopySigningInformation(own, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] != nil,
          SecCodeCopyDesignatedRequirement(own, [], &req) == errSecSuccess else { return nil }
    return req
  }

  /// Sostituibile sul posto: bundle .app firmato, in una cartella scrivibile (non immagine disco né copia traslocata).
  static var canSelfUpdate: Bool {
    let b = Bundle.main.bundleURL
    return b.pathExtension == "app" && FileManager.default.isWritableFile(atPath: b.deletingLastPathComponent().path) && requirement != nil
  }

  static func isTrusted(_ app: URL) -> Bool {
    var code: SecStaticCode?
    guard let requirement, SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
    let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
    return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
  }

  // MARK: installazione
  private struct Failure: Error { let why: String }

  private static func install(_ r: Release) async {
    guard let zip = r.zip, !installing else { return }
    installing = true; defer { installing = false }
    let fm = FileManager.default
    let work = fm.temporaryDirectory.appendingPathComponent("TranslateItUpdate-\(UUID().uuidString)")
    do {
      guard let (tmp, resp) = try? await URLSession.shared.download(from: zip), (resp as? HTTPURLResponse)?.statusCode == 200
      else { throw Failure(why: L("Download fallito.", "Download failed.")) }
      let archive = work.appendingPathComponent("update.zip"), out = work.appendingPathComponent("x")
      try fm.createDirectory(at: out, withIntermediateDirectories: true)
      try fm.moveItem(at: tmp, to: archive)
      let unzip = await Task.detached { () -> Int32 in
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto"); p.arguments = ["-x", "-k", archive.path, out.path]
        do { try p.run(); p.waitUntilExit() } catch { return -1 }
        return p.terminationStatus
      }.value
      guard unzip == 0,
            let app = try fm.contentsOfDirectory(at: out, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }),
            let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
            info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
            let v = info["CFBundleShortVersionString"] as? String, isNewer(v, than: current), isTrusted(app)
      else { throw Failure(why: L("L'aggiornamento scaricato non ha superato la verifica.", "The downloaded update didn't pass verification.")) }

      // Lo script sopravvive all'app: ne attende l'uscita, scambia i bundle (ripristina il vecchio se la copia fallisce) e riapre.
      let script = work.appendingPathComponent("swap.sh")
      try """
      #!/bin/bash
      while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
      if mv "$2" "$4"; then
        if ditto "$3" "$2"; then rm -rf "$4"; else rm -rf "$2"; mv "$4" "$2"; fi
      fi
      xattr -dr com.apple.quarantine "$2" 2>/dev/null
      open "$2"
      # Se il ripristino fosse fallito, la vecchia copia è ancora qui: non cancellarla.
      [ -e "$4" ] || rm -rf "$5"
      """.write(to: script, atomically: true, encoding: .utf8)
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/bin/bash")
      p.arguments = [script.path, String(getpid()), Bundle.main.bundlePath, app.path, work.appendingPathComponent("old.app").path, work.path]
      p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
      try p.run()
      log("aggiornamenti: installo \(v)")
      NSApp.terminate(nil)
    } catch {
      try? fm.removeItem(at: work)
      let why = (error as? Failure)?.why ?? error.localizedDescription
      log("aggiornamenti: \(why)")
      alert(L("Aggiornamento non riuscito", "Update failed"), why + " " + L("Apro la pagina di download.", "Opening the download page instead."))
      NSWorkspace.shared.open(r.page)
    }
  }
}
