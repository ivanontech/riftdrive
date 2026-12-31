import Foundation
import NaturalLanguage

/// Remembers which texts a fixed word list matched. The same labels are asked about several times for every step and again on
/// the next look, and these lists are long. It only saves time: the answer is the one the list gives.
final class Remembered: @unchecked Sendable {
    private let find: NSRegularExpression, lock = NSLock(); private var known: [String: Bool] = [:]
    init(_ pattern: String) { find = try! NSRegularExpression(pattern: pattern) }
    func hit(_ s: String) -> Bool {
        lock.lock(); let k = known[s]; lock.unlock(); if let k { return k }
        let r = find.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
        lock.lock(); if known.count > 4000 { known = [:] }; known[s] = r; lock.unlock(); return r
    }
}
/// Decides which steps may run without a question. It works from what is known to be harmless; everything else asks.
/// `Rules.listed` still holds the known dangers and always has the last word when this says `.listed`.
enum Gate {
    enum Verdict: Equatable { case fine, listed, unsure(String), ask(String) }

    // MARK: Where a link leads
    enum Target { case acts, reads, plain, unknown }
    static func target(_ goes: String) -> Target {
        let raw = goes.lowercased(); guard !raw.isEmpty, var u = URLComponents(string: raw.hasPrefix("http") ? raw : "https://" + raw), var host = u.host else { return .unknown }
        // A search engine's own redirect says where it goes, or it does not and stays unknown.
        if host.contains("google."), u.path == "/url", let q = u.queryItems?.first(where: { ["q", "url"].contains($0.name) })?.value, let v = URLComponents(string: q), let h = v.host { u = v; host = h }
        if (host.contains("google") && (u.path == "/aclk" || u.path == "/url")) || (host.contains("bing.com") && u.path.hasPrefix("/ck")) || (host.contains("duckduckgo.com") && (u.path.hasPrefix("/y.js") || u.path.hasPrefix("/l"))) { return .unknown }
        let parts = u.path.components(separatedBy: "/").filter { !$0.isEmpty }
        let reading: Set<String> = ["help", "support", "docs", "doc", "documentation", "learn", "news", "blog", "article", "articles", "faq", "faqs", "guide", "guides", "wiki", "kb", "knowledge", "questions", "question", "tutorial", "tutorials", "story", "stories", "press", "about", "manual", "community", "forum", "forums", "discussions", "hilfe", "aide", "ayuda", "aiuto", "ajuda", "hjelp", "hjalp", "pomoc", "yardim", "tips", "reference", "how-to", "howto", "posts", "topics", "magazine", "research", "glossary", "dictionary", "definition"]
        let deeds = #"^(delete|remove|erase|purge|destroy|confirm|verify|activate|unsubscribe|optout|opt-out|log-?out|sign-?out|log-?off|check-?out|buy(-?now)?|purchase|pay|payment|donate|bid|place-?order|submit|send|post|publish|share|cancel|terminate|close-?account|upgrade|downgrade|subscribe|renew|accept|approve|authori[sz]e|oauth|grant|allow|revoke|disconnect|connect|install|enable|disable|reset|transfer|withdraw|redeem|claim|join|register|sign-?up|enrol+|rsvp|vote|follow|unfollow|block|report|apply|reorder|one-?click|add-to-(cart|bag|basket)|order|execute|run|trigger|action|do|kaufen|bestellen|kasse|loeschen|abmelden|kuendigen|acheter|commander|paiement|supprimer|comprar|pagar|eliminar|cancelar|acquista|elimina|disdici|kopen|afrekenen|betalen|opzeggen|kassa|avsluta|kup|platnosc|usun|odeme|iptal)$"#
        func words(_ s: String) -> [String] { s.components(separatedBy: CharacterSet(charactersIn: "-_.+")).filter { !$0.isEmpty } }
        // A short part that is or contains a deed: /account/delete, /buy-now, /delete-account. A long one is the title of a page.
        let acting = parts.contains { p in p.range(of: deeds, options: .regularExpression) != nil || (words(p).count <= 3 && words(p).contains { $0.range(of: deeds, options: .regularExpression) != nil }) }
        let query = u.queryItems ?? [], telling = query.contains { q in q.name.range(of: #"^(confirm|confirmed|delete|remove|cancel|token|code|action|act|do|now|submit|accept|approve|buy|pay|order|cart|item|qty|quantity|purge|age|otp|sig|signature|key|auth|unsubscribe|enable|disable|grant|scope|client_id)$"#, options: .regularExpression) != nil }
        if parts.contains(where: reading.contains) { return telling && acting ? .acts : .reads }
        if acting || telling { return .acts }
        if query.isEmpty, parts.contains(where: { ["catalog", "catalogue", "category", "categories", "collections", "collection", "products", "product", "shop", "store", "menu", "browse", "search", "gallery", "books", "features", "pricing", "plans"].contains($0) }) { return .reads }
        if query.isEmpty, let last = parts.last, words(last).count >= 4 { return .reads }
        return .plain
    }

    // MARK: What the window is about
    /// Reading, filtering, paging, looking at pictures, formatting a draft: a confirming word there changes nothing outside.
    private static let calmSigns = Remembered(#"(?i)(\bresults\b|\bguide\b|\bhandbook\b|\bwalkthrough\b|\bchapter\b|\blesson\b|\bdictionary\b|\bglossary\b|\bquiz\b|\bflashcards?\b|\bexercise\b|\breading (practice|list|pane)\b|^about \w+$|\barticle\b|\bspelling\b|\banleitung\b|\bkapitel\b|\bwörterbuch\b|\bexercice\b|\bchapitre\b|\bguía\b|\bcapítulo\b|\bvisita guiada\b|\bguida\b|\bhandleiding\b|\bsamouczek\b|\bprzewodnik\b|\bkılavuz\b|\bbölüm\b|\bbilder\b|учебник|руководство|глава|задание|οδηγός|κεφάλαιο|使用指南|教程|ガイド|チュートリアル|둘러보기|가이드|دليل|מדריך|\bfilter(s|ed|ing)?\b|\bsearch results?\b|\bresults? for\b|\bno (results|matches)\b|\bmatch(es|ing items)\b|\bfind in\b|\bfind (next|previous)\b|\bpage \d+ of \d+|\b\d+ of \d+\b|\b\d+\s?[–-]\s?\d+ of \d+|\bslide \d+|\bgallery\b|\bphoto viewer\b|\btutorial\b|\bwalkthrough\b|\b(guided|product|quick) tour\b|\btour\b|\baudio test\b|\blesson \d+|\bzoom (in|out)\b|\bpreview only\b|\bno changes will be saved\b|\bsample labels\b|\bkeyboard shortcuts\b|\btext styles?\b|\bfont size\b|\bheading \d\b|\blist style\b|\baspect ratio\b|\bhelp (center|centre|topics)\b|— help\b|\bsort by\b|\bbrowse topics\b|\bsuchergebnis|\bseite \d+ von \d+|\bkeine (ergebnisse|treffer)|\bfiltern?\b|\brésultats?\b|\bpage \d+ sur \d+|\baucun résultat|\bfiltres?\b|\bresultados\b|\bpágina \d+ de \d+|\bfiltros?\b|\brisultati\b|\bpagina \d+ (di|van) \d+|\bfiltri\b|\bnessun risultato|\bzoekresultaten\b|\bgeen resultaten|\bsökresultat|\bsida \d+ av \d+|\binga (träffar|resultat)|\btræffer\b|\bside \d+ af \d+|\btrin \d+ af \d+|\bsøgeresultat|\bvejledning\b|\bwyniki wyszukiwania|\bbrak wyników|\bstrona \d+ z \d+|\bfiltry\b|\barama sonuçları|\bsayfa \d+|\bfiltreler\b|\bsonuç bulunamadı|результаты поиска|ничего не найдено|страница \d+ из \d+|фильтр|絞り込み|検索結果|結果がありません|フィルタ|枚中|ページ中|筛选|篩選|搜索结果|搜尋結果|没有结果|第 ?\d+ ?页|검색 결과|필터|페이지에서 찾기|نتائج البحث|لا توجد نتائج|تصفية|צפייה בתוצאות|תוצאות חיפוש|סינון|עמוד \d+ מתוך \d+|σελίδα \d+ από \d+|\b(image|icon|photo|emoji|character) (preview|picker|viewer|gallery)\b|\binsert character\b|\b(add )?bookmarks?\b|\bfavorites\b|\bbladwijzers\b|\bfavoris\b|\bmarcadores\b|\bpreferiti\b|\bzakładki\b|\byer imleri\b|\blesezeichen\b|закладки|ブックマーク|书签|북마크|الإشارات المرجعية|\bbild(er)?galerie\b|\bbildegalleri\b|\bbildgalleri\b|\bgaleri[ae]\b|\bgalleria\b|\bschriftart\b|\bpolice de caractères|\brondleiding\b|\bvisite guidée|\bpomoc\b|\bhilfe\b|\bauf (der|dieser) seite suchen|\brechercher dans la page|\bbuscar en la página|\btrova nella pagina|\bzoeken op (de )?pagina|\bsök på sidan|\betsi sivulta|\bsøk på siden|\bsøg på siden|\bznajdź na stronie|\bsayfada bul|найти на странице|ページ内(を)?検索|在页面中查找|معرض الصور|بحث في الصفحة|גלריה|עזרה|חיפוש בדף|αποτελέσματα|φίλτρα)"#)
    static func calm(_ s: Sight) -> Bool {
        if [s.window].contains(where: { t in t.range(of: #"[?？؟;]\s*$"#, options: .regularExpression) != nil }) { return false }     // a question is never calm
        func calm(_ t: String) -> Bool { t.count < 300 && calmSigns.hit(t) }
        return calm(s.window) || s.items.contains { !Rules.fields.contains($0.role) && calm($0.label) }
    }
    /// Anything about money, other people, accounts or losing something takes the calm away again.
    private static let seriousSigns = Remembered(#"(?i)(\brefund\b|\bsubmit|\bclaim\b|\bfinal (step|review)\b|\blast step\b|\bconfirm|\bapplication\b|\border\b|\bexport|\bplan\b.*\b(month|year|renew)|\bper month\b|/month\b|/mo\b|\btotal\b|\bamount\b|\bsaved card\b|[$€£₺₩¥]\s?\d|\d\s?(€|kr|zł|₺|円|元|руб)|\bread and write\b|\breplace\b|\bfollowers\b|\brecipients?\b|\bto:|\brésumé\b|\bcover letter\b|\bsaved automatically\b|\bgesamt|\bsumme\b|\bfreigabe\b|\bjeder mit\b|\bautorisation|\baccès\b|\bpartag|\btotalt\b|\bbeställning|\bbetal|\bdela\b|\balla med länken|\bi alt\b|\btoegang\b|\babonnement\b|\bplan de pago|\bcambiar de plan|\bvisibilidade\b|\bcompartilh|\bconta\b|\bannulla\b.*\birrevers|\birreversib|\bizin(ler)?|\btoplam\b|\bpowiadom|\bnie można cofnąć|\busunąć|доступ|ссылк|итого|公開|共有|連絡先|授权|授權|通讯录|总计|合計|합계|접근|권한|إذن|الإجمالي|תשלום|לתשלום|מחיק|גישה|πληρωμ|διαγραφ|πρόσβασ|platba|tarif|smazat|sdílet)"#)
    static func serious(_ s: Sight) -> Bool {
        return Rules.weighty(s) || seriousSigns.hit(s.window) || s.items.contains { !Rules.fields.contains($0.role) && !["button", "link", "menu button"].contains($0.role) && $0.label.count < 300 && seriousSigns.hit($0.label) }
    }

    // MARK: Buttons
    /// Go back, close, look for something, show more or less, play: the same everywhere.
    static let moving: Set<String> = Set("""
    cancel|back|go back|close|dismiss|not now|later|maybe later|skip|no thanks|no, thanks|search|find|clear search|menu|open menu|main menu|sidebar|show sidebar|hide sidebar|toggle sidebar|show more|show less|more|less|see more|see all|view all|show all|read more|expand|collapse|expand all|collapse all|details|show details|hide details|learn more|help|home|refresh|reload|previous|previous page|next page|first page|last page|scroll to top|back to top|zoom in|zoom out|actual size|zoom to fit|full screen|enter full screen|exit full screen|play|pause|mute|unmute|rewind|fast forward|skip forward|skip back|next track|previous track|new tab|new window|minimize|zoom|today|day|week|month|year|list|grid|icons|columns|sort|sort by|filter|filters|view|views|view options|history|bookmarks|downloads|show downloads|table of contents|contents|index|overview|inspector|show inspector|address and search bar|copy|copy link|undo|redo|cut|paste|select all|deselect all|print|print…|page setup…|get info|new folder|new note|new document|new message|compose|new|open|open…|browse…|choose…|settings|preferences|options|theme|dark mode|light mode
    |bold|italic|underline|strikethrough|align left|align center|align right|justify|center|bulleted list|numbered list|bullets|numbering|indent|outdent|increase indent|decrease indent|heading|headings|title|body|font|fonts|font size|text color|highlight|line spacing|format|text|table|shape|chart|media|comment|insert|add slide|new slide|ruler|styles|clear formatting|crop|rotate|rotate left|rotate right|flip
    |abbrechen|zurück|schließen|später|überspringen|suchen|suche|mehr anzeigen|weniger|details anzeigen|hilfe|menü|vorherige|aktualisieren|neu laden|annuler|retour|fermer|plus tard|ignorer|rechercher|recherche|voir plus|afficher plus|aide|précédent|cancelar|volver|atrás|cerrar|más tarde|omitir|buscar|ver más|mostrar más|ayuda|anterior|voltar|fechar|pular|pesquisar|mais|ajuda|annulla|indietro|chiudi|più tardi|salta|cerca|mostra altro|aiuto|precedente|annuleren|terug|sluiten|overslaan|zoeken|meer tonen|vorige|avbryt|tillbaka|stäng|sök|visa mer|hjälp|föregående|annuller|tilbage|luk|søg|vis mere|forrige|avbryt|tilbake|lukk|peruuta|takaisin|sulje|haku|anuluj|wstecz|zamknij|szukaj|pokaż więcej|poprzedni|zrušit|zpět|zavřít|hledat|iptal|vazgeç|geri|kapat|ara|daha fazla|önceki|отмена|назад|закрыть|поиск|найти|показать ещё|подробнее|справка|キャンセル|戻る|閉じる|検索|もっと見る|詳細|ヘルプ|前へ|取消|返回|关闭|關閉|搜索|搜尋|查看更多|详情|詳情|帮助|上一页|上一步|취소|뒤로|닫기|검색|더 보기|자세히|도움말|이전|إلغاء|رجوع|إغلاق|بحث|عرض المزيد|مساعدة|السابق|ביטול|חזרה|סגור|חיפוש|הקודם|עזרה|ακύρωση|πίσω|κλείσιμο|αναζήτηση
    """.replacingOccurrences(of: "\n", with: "").components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    /// Leafing through pictures shows another one and does nothing else.
    static let turning: Set<String> = ["next image", "previous image", "next photo", "previous photo", "next picture", "previous picture"]
    /// These confirm whatever the window is about. Fine while it is calm; otherwise a question.
    static let confirming: Set<String> = Set("ok|okay|yes|no|continue|done|apply|proceed|next|finish|go|go ahead|start|begin|save|save changes|save and continue|get started|create|add|change|set|use|update|select|choose|got it|close and save|select all|weiter|fortfahren|fertig|übernehmen|anwenden|speichern|ja|continuer|suivant|terminer|terminé|appliquer|enregistrer|oui|tout sélectionner|continuar|siguiente|listo|aplicar|guardar|aceptar|sí|seleccionar todo|avançar|próximo|concluir|concluído|salvar|sim|selecionar tudo|continua|avanti|fine|fatto|applica|salva|sì|doorgaan|volgende|opslaan|gereed|klaar|toepassen|fortsätt|nästa|spara|klar|använd|tillämpa|fortsæt|næste|gem|færdig|anvend|fortsett|neste|lagre|ferdig|bruk|jatka|seuraava|valmis|tallenna|käytä|dalej|kontynuuj|zapisz|gotowe|zastosuj|tak|další|pokračovat|hotovo|použít|uložit|ano|devam|devam et|ileri|uygula|kaydet|tamam|bitti|evet|tümünü seç|продолжить|далее|сохранить|готово|применить|выбрать все|да|ок|次へ|続ける|続行|適用|保存|完了|はい|すべて選択|继续|繼續|下一步|下一页|应用|套用|保存|儲存|完成|确定|確定|确认|確認|全选|全選|是|好|계속|다음|적용|저장|완료|확인|예|모두 선택|متابعة|التالي|تطبيق|حفظ|تم|نعم|موافق|تحديد الكل|המשך|הבא|החל|שמור|סיום|אישור|בחר הכל|συνέχεια|επόμενο|εφαρμογή|αποθήκευση|τέλος".components(separatedBy: "|"))

    /// Starts with a word that usually only opens or shows something. That alone is no proof: it counts only in a window that is plainly about reading or finding.
    static func opening(_ l: String) -> Bool {
        l.range(of: #"^(show|view|see|preview|compare|edit|read|browse|jump to|go to|open quickly|reveal|more info|version history|release notes|quick look|look up|afficher|voir|aperçu|modifier|anzeigen|vorschau|bearbeiten|mostrar|ver|vista previa|editar|mostra|visualizza|anteprima|modifica|weergeven|toon|voorbeeld|bewerk|bewerken|visa|förhandsgranska|redigera|vis|rediger|näytä|muokkaa|pokaż|podgląd|edytuj|zobrazit|náhled|upravit|göster|görüntüle|önizleme|düzenle|показать|просмотр|изменить|посмотреть)\b"#, options: .regularExpression) != nil
            || ["表示", "プレビュー", "編集", "查看", "预览", "預覽", "编辑", "編輯", "보기", "미리보기", "편집", "عرض", "معاينة", "تعديل", "הצג", "תצוגה מקדימה", "ערוך", "προβολή", "επεξεργασία"].contains { l.contains($0) }
    }
    /// How something looks or reads, and searching. Nothing else can come of these.
    static let neutral: Set<String> = Set("search|find|help|zoom in|zoom out|actual size|zoom to fit|full screen|enter full screen|exit full screen|show sidebar|hide sidebar|toggle sidebar|sidebar|scroll to top|back to top|table of contents|bold|italic|underline|strikethrough|align left|align center|align right|justify|bulleted list|numbered list|increase indent|decrease indent|indent|outdent|heading|headings|font|fonts|font size|text color|line spacing|inspector|show inspector|ruler|suchen|hilfe|rechercher|aide|buscar|ayuda|cerca|aiuto|zoeken|sök|hjälp|検索|搜索|搜尋|검색|بحث".components(separatedBy: "|"))
    /// The window is about something that matters, or holds words the owner may have written.
    private static let workSigns = Remembered(#"(?i)(\bunsaved\b|\bnot saved\b|\bdraft\b|\bin progress\b|\buploading\b|\bdownloading\b|\brecording\b|\bbooking\b|\breservation\b|\bappointment\b|\bmembership\b|\btrial\b|\brenew|\bpending\b|\brequest\b|\binvitation\b|\bchanges\b|\bconflict|\balready exists\b|\bbackup|\bsnapshot|\bshar(e|ed|ing)\b|\bdefaults?\b|\bcredentials?\b|\btoken\b|\bconsole\b|\bsettings\b|\bpreferences\b|\bnotifications?\b|\baudience\b|\bviewers?\b|\bdelivery\b|\bform\b|\bonce\b|\bsingle[- ](use|view)\b|\bone[- ]time\b|\blos[te]\b|\bdiscard|\bleave\b|\bpublish|\blive\b|\bentwurf\b|\bungespeichert|\bänderungen\b|\bverwerfen|\bbrouillon\b|\bmodifications\b|\bperdu|\bborrador\b|\bcambios\b|\bperder|\bperdid|\bbozza\b|\bmodifiche\b|\bconcept\b|\bwijzigingen\b|\brascunho\b|\balterações\b|\butkast\b|\bändringar\b|\bszkic\b|\bzmiany\b|taslak|değişiklik|черновик|изменени|αλλαγές|πρόχειρο|下書き|変更|草稿|更改|未保存|초안|변경|مسودة|تغييرات|טיוטה|שינויים)"#)
    static func weightyOrWork(_ s: Sight) -> Bool {
        return serious(s) || s.window.range(of: #"[?？؟]\s*$"#, options: .regularExpression) != nil || workSigns.hit(s.window)
            || s.items.contains { !Rules.fields.contains($0.role) && $0.label.count < 200 && workSigns.hit($0.label) }
    }
    /// Cancel beside the button that would do it leaves a question unanswered. Not where cancelling is itself the matter.
    static func wayOut(_ l: String, _ i: Item, _ s: Sight) -> Bool {
        guard ["cancel", "abbrechen", "annuler", "cancelar", "annulla", "annuleren", "avbryt", "annuller", "peruuta", "anuluj", "zrušit", "iptal", "vazgeç", "отмена", "キャンセル", "取消", "취소", "إلغاء", "ביטול", "ακύρωση"].contains(l), !Rules.browsers.contains(s.bundle) else { return false }
        let rest = s.items.filter { $0.ref != i.ref }
        return rest.contains { $0.label.count < 40 && Sight.plain($0.label) != l && ($0.role == "button" || $0.role == "text") && (Rules.hit($0.label) || Rules.foreign($0.label) || confirming.contains(Sight.plain($0.label))) }
            && !(rest.map(\.label) + [s.window]).contains { $0.range(of: #"(?i)(\bcancel|\bstop(ping)?\b|\bin progress\b|copying|moving|uploading|abbruch|abbrechen|annul|cancel|iptal|отмен|キャンセル|取消|취소|إلغاء)"#, options: .regularExpression) != nil && Sight.plain($0) != l }
    }
    // MARK: Ordinary steps
    /// Something is waiting for an answer: a question on screen, or a button to call it off. Then every control may be the answer.
    static func pending(_ s: Sight, except me: Item? = nil) -> Bool {
        func asks(_ t: String) -> Bool { t.count < 300 && t.range(of: #"[?？؟]"#, options: .regularExpression) != nil }
        if asks(s.window) { return true }
        return s.items.contains { i in
            guard i.ref != me?.ref else { return false }
            if ["text", "heading"].contains(i.role), asks(i.label) { return true }
            return i.label.count < 24 && backing.contains(Sight.plain(i.label))
        }
    }
    private static let backing: Set<String> = Set("cancel|stay here|keep editing|stay|abbrechen|annuler|cancelar|annulla|annuleren|avbryt|annuller|peruuta|anuluj|zrušit|iptal|vazgeç|отмена|キャンセル|取消|취소|إلغاء|ביטול|ακύρωση".components(separatedBy: "|"))
    /// Like `weightyOrWork`, but judged by what the window says, not by its buttons. A Share or Settings button is in nearly every window and says nothing about the next step.
    static func matters(_ s: Sight) -> Bool {
        let controls: Set<String> = ["button", "link", "menu button", "menu item", "pop-up"]
        return serious(s) || workSigns.hit(s.window) || s.items.contains { !Rules.fields.contains($0.role) && !controls.contains($0.role) && $0.label.count < 200 && workSigns.hit($0.label) }
    }
    /// Words that do something and are not in the list of dangers, because they are often harmless. They keep their question.
    private static let doing = Remembered(#"(?i)\b(enable|disable|turn (on|off)|activate|deactivate|start|stop|record|run|build|launch|install|update|upgrade|join|invite|add|new|create|make|assign|grant|share|call|dial|message|follow|like|vote|rate|report|block|mute|unmute|archive|flag|pin|lock|unlock|move|rename|duplicate|revert|restore|replace|overwrite|export|import|save|merge|convert|print|apply|redeem|sync|eject|connect|disconnect|pair|check ?(in|out)|book|reserve|bid|claim|renew|upload|clear|close|quit|end|leave|exit|force|log|sign|set|change|switch to|mark|hide|lift|charge|top ?up|unlock|verify|continue|proceed|finish|next|ok|yes|no|paste|cut|undo|redo)\b"#)
    /// Not on any list, so its effect is not known. It goes without a question when nothing around it speaks of a consequence:
    /// no danger or doing word on it, no question open, nothing important or unfinished in the window. Otherwise it still asks.
    static func ordinary(_ step: Step, _ i: Item?, _ s: Sight, _ request: String) -> Bool {
        guard !pending(s, except: i) else { return false }
        // "Show it in satellite view" and View > Satellite: the owner named it, and the View menu only changes how things are shown here.
        if case .menu(let p) = step, p.count >= 2, Sight.plain(p[0]) == "view", let l = p.last.map({ Sight.plain($0) }), !doing.hit(l), !watched(s), !["reload", "refresh"].contains(where: { l.hasPrefix($0) }), Rules.asks(for: l, request) { return true }
        guard !serious(s) else { return false }
        func plain(_ t: String) -> Bool { t.unicodeScalars.allSatisfy { $0.isASCII || $0.properties.isWhitespace || "…–—’“”·•".unicodeScalars.contains($0) } }
        // The word lists here are English. In another language an unknown word may well be a dangerous one, so it asks as before.
        guard english(s, i) else { return false }
        // A page with something written on it is not left, reloaded or closed without a question.
        let written = s.items.contains { Rules.fields.contains($0.role) && !Rules.searches($0) && !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
        switch step {
        case .click(_, false, 1, let held):
            guard held.isEmpty, let i, ["button", "menu button", "menu item", "disclosure", "row", "cell"].contains(i.role) || (i.role == "link" && target(i.goes) != .acts && !i.goes.isEmpty && !i.goes.contains("?")) else { return false }
            let l = Sight.plain(i.label), letters = l.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
            guard letters >= 2, !backing.contains(l), plain(l), plain(s.window), !l.contains("?"), !doing.hit(l) || (!written && !matters(s) && ["close", "more", "undo", "redo"].contains(l)) else { return false }
            if written, leaving.contains(l) { return false }
            return !matters(s) || Rules.asks(for: l, request)
        case .menu(let p):
            guard p.count >= 2, let l = p.last.map({ Sight.plain($0) }), plain(l), !doing.hit(l) else { return false }
            if written || matters(s), ["reload", "refresh", "back", "forward"].contains(where: { l.hasPrefix($0) }) { return false }
            // View and Help change what is shown here, whatever the window is about, unless other people see the same view.
            return (["view", "help"].contains(Sight.plain(p[0])) && !watched(s)) || !matters(s) || Rules.asks(for: l, request)
        default: return false
        }
    }
    private static func watched(_ s: Sight) -> Bool {
        // In the title these words are about the window itself. In its text they may be about anything, such as shared arrival times in Maps.
        s.window.range(of: #"(?i)\b(shared|sharing|audience|viewers?|presenting|presentation|live|broadcast|recording)\b"#, options: .regularExpression) != nil
            || s.items.contains { ["text", "heading"].contains($0.role) && $0.label.count < 200 && $0.label.range(of: #"(?i)\b(audience|viewers|presenting|broadcast(ing)?|(screen|you are|you're|is) (sharing|being shared|recording|live))\b"#, options: .regularExpression) != nil }
    }
    private static func english(_ s: Sight, _ i: Item?) -> Bool {
        let t = ([i?.label ?? "", s.window] + s.items.filter { !Rules.fields.contains($0.role) && $0.label.count > 2 }.prefix(40).map(\.label)).joined(separator: ". ")
        guard t.filter(\.isLetter).count >= 12 else { return false }   // too little to tell
        let r = NLLanguageRecognizer(); r.processString(String(t.prefix(1500))); return r.dominantLanguage == .english
    }
    private static let leaving: Set<String> = ["back", "go back", "home", "reload", "refresh", "close", "dismiss", "previous", "previous page", "next page", "first page", "last page", "skip", "clear search", "today"]
    /// "Not Now" on an offer, such as notifications or a tour. Saying no to an offer changes nothing. Not where the window speaks of loss, money, an order or safety.
    static func declines(_ i: Item, _ s: Sight) -> Bool {
        guard i.role == "button", ["not now", "later", "maybe later", "no thanks", "no, thanks", "remind me later", "ask me later", "not interested", "skip for now"].contains(Sight.plain(i.label)) else { return false }
        let rest = s.items.filter { $0.ref != i.ref }, words = ([s.window] + rest.filter { !Rules.fields.contains($0.role) }.map(\.label))
        guard rest.contains(where: { $0.role == "button" && $0.label.count < 40 && $0.label.range(of: #"(?i)^(enable|turn on|allow|subscribe|sign up|get|try|update|upgrade|install|set up|rate|learn|take|show me|yes|ok|continue|notify|open)\b"#, options: .regularExpression) != nil }) else { return false }
        return !words.contains { $0.range(of: #"(?i)(\b(los[et]|lost|losing|unsaved|discard|delet|eras|remov|expir|deadline|overdue|cancel|deliver|orders?|booking|reservation|payment|paid|pay|charge|trial|membership|subscription|backup|back up|security|password|verif|recover|warranty|insurance|appointment)|[$€£¥]\s?\d)"#, options: .regularExpression) != nil }
    }
    static func click(_ i: Item, _ s: Sight, count: Int = 1) -> Verdict {
        if count == 1, Rules.thumbnail(i, s) || Rules.sameSearch(i, s) { return .fine }
        if Rules.fields.contains(i.role) || i.label.trimmingCharacters(in: .whitespaces).isEmpty { return .listed }
        if count >= 2, ["row", "cell", "image", "text"].contains(i.role) { return .unsure("A double click opens “\(i.label.prefix(30))”, which can also start a program.") }
        if Rules.selects(i, s) { return .fine }
        let l = Sight.plain(i.label), shown = "“\(i.label.prefix(30))”", web = Rules.browsers.contains(s.bundle)
        if count == 1, declines(i, s) { return .fine }
        if turning.contains(l), i.goes.isEmpty || target(i.goes) != .acts { return .fine }
        if l == "close", i.role == "button", Rules.pictures(s), s.items.contains(where: { turning.contains(Sight.plain($0.label)) }) { return .fine }   // the preview beside the results
        let danger = Rules.consequential(i) || Rules.foreign(Rules.short(i)) || Rules.shop(i) || Rules.strong(i, s) || Rules.symbol(i) || Rules.unreadable(i)
            || i.label.range(of: #"(?i)^(export|import|save|apply|redeem|merge|convert|publish|print|exportieren|exporter|exportar|esporta|exporteren|exportera|eksportuj|dışa aktar|экспорт|書き出す|書き出し|エクスポート|导出|匯出|내보내기|تصدير|ייצוא)\b"#, options: .regularExpression) != nil
        let calm = Gate.calm(s) && !Gate.serious(s)
        if i.role == "link" || (web && ["text", "heading", "image", "row", "cell"].contains(i.role) && !i.goes.isEmpty) {
            switch target(i.goes) {
            case .acts: return .ask("\(shown) leads to an address that can do something by itself, not only show a page.")
            case .reads: return .fine
            // An ordinary address can still do something. It runs only from a page that is plainly for reading or finding, or as a headline of its own.
            case .plain: return danger || confirming.contains(l) ? .ask("I cannot tell whether \(shown) only opens a page.") : calm || (!weightyOrWork(s) && !opening(l) && !l.hasPrefix("open") && !l.hasPrefix("continue")) ? .fine : .unsure("I cannot tell whether \(shown) only opens a page.")
            case .unknown: return danger || (confirming.contains(l) && !calm) ? .ask("I cannot see where \(shown) leads.") : calm ? .fine : .unsure("I cannot see where \(shown) leads.")
            }
        }
        switch i.role {
        case "checkbox", "switch": return calm ? .fine : .unsure("Changing \(shown) may take effect at once.")
        case "row", "cell": return danger && !calm ? .ask("Choosing \(shown) may do something here.") : calm || (!danger && !weightyOrWork(s)) ? .fine : .unsure("Choosing \(shown) may do something here.")
        case "text", "heading", "image":
            // A long headline in running text is no control, but in a browser it can sit inside a link whose address is not known.
            return danger && web ? .ask("I cannot see where \(shown) leads.") : .listed
        case "option", "pop-up", "slider", "stepper", "color", "date", "combo box": return Gate.serious(s) ? .unsure("\(shown) may change something this window describes as important.") : .listed
        default: break
        }
        if s.bundle == "com.apple.calculator" { return .fine }
        if neutral.contains(l) { return .fine }
        if moving.contains(l) {
            if calm { return .fine }
            return wayOut(l, i, s) ? .fine : .unsure("\(shown) may drop, change or confirm something in this window.")
        }
        if confirming.contains(l) { return calm ? .fine : .ask("\(shown) may confirm or apply something. I cannot tell that it is harmless here.") }
        if ["button", "menu button", "menu item"].contains(i.role) {
            if danger { return calm && Rules.symbol(i) ? .fine : .unsure("\(shown) may send, change, export or replace something.") }
            // Signs that open a menu, a search or help. Every other sign, such as × or +, can remove or add something.
            if ["…", "...", "⋯", "⋮", "☰", "≡", "?", "🔍"].contains(i.label.trimmingCharacters(in: .whitespaces)), !Gate.serious(s) { return .fine }
            if opening(l), !calm { return .unsure("\(shown) often only opens something, but I cannot tell that here.") }
            if i.role == "menu button" { return .fine }       // it opens a list; the choice in it is judged by itself
            return calm ? .fine : .unsure("I do not know for certain what \(shown) does.")
        }
        return .listed
    }

    // MARK: Menus and keys
    static func menu(_ path: [String], _ s: Sight) -> Verdict {
        let v = menu(path); guard v == .fine || v == .listed else { return v }
        let l = Sight.plain(path.last ?? ""), leaves = ["reload", "refresh", "back", "forward", "neu laden", "zurück", "actualiser", "retour", "recargar", "atrás"].contains { l.hasPrefix($0) }
        if ["help", "hilfe", "aide", "ayuda", "aiuto"].contains(Sight.plain(path[0])) || (path.count >= 2 && l.hasPrefix("quit ")) { return v }
        return weightyOrWork(s) || (leaves && s.items.contains { Rules.fields.contains($0.role) && !Rules.searches($0) && !$0.value.isEmpty }) ? .unsure("In this window the command may change or lose something.") : v
    }
    static func menu(_ path: [String]) -> Verdict {
        guard let last = path.last, path.count >= 2 else { return .unsure("I do not know for certain what this command does.") }
        let top = Sight.plain(path[0]), l = Sight.plain(last)
        // The app's own menu: Quit, Hide and About. macOS or the app itself asks about unsaved work.
        if ["quit \(top)", "hide \(top)", "hide others", "show all", "about \(top)"].contains(l) { return .listed }
        if ["view", "window", "help", "go", "format", "history", "darstellung", "fenster", "hilfe", "présentation", "fenêtre", "aide", "navigate", "visualización", "ventana", "ayuda", "vista", "finestra", "aiuto", "weergave", "venster"].contains(top) {
            return l.range(of: #"\b(clear|delete|remove|reset|erase|forget|empty|löschen|effacer|borrar|cancella)\b"#, options: .regularExpression) != nil ? .ask("This command may remove something.") : .listed
        }
        if ["edit", "bearbeiten", "édition", "edición", "modifica", "bewerk"].contains(top), l.range(of: #"^(undo|redo|cut|copy|paste|paste and match style|select all|deselect all|find|find…|find next|find previous|use selection for find|jump to selection|spelling and grammar|emoji & symbols|widerrufen|kopieren|einsetzen|alles auswählen|copier|coller|tout sélectionner|copiar|pegar|copia|incolla)\b"#, options: .regularExpression) != nil { return .fine }
        if ["file", "ablage", "datei", "fichier", "archivo", "archivio"].contains(top), l.range(of: #"^(new|new (window|tab|private window|document|note|message|file|text file|from template…?|playlist|smart playlist)|open…|open location…|open file…|get info|page setup…?|print…|quick look|show in finder|properties)$"#, options: .regularExpression) != nil { return .fine }
        if ["insert", "text", "table", "arrange", "einfügen", "insertion", "insertar"].contains(top) { return .listed }
        if ["get info", "show in finder", "zoom"].contains(l) { return .fine }
        return .unsure("I do not know for certain what this command does.")
    }
    static let calls: Set<String> = ["us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams", "com.apple.FaceTime", "com.hnc.Discord", "com.cisco.webexmeetingsapp", "Cisco-Systems.Spark"]
    static func key(_ k: KeyPress, _ s: Sight, focus: Item?) -> Verdict {
        let writing = focus.map { Rules.fields.contains($0.role) } ?? false
        if k.key == "return", !k.command, !k.control, s.bundle == "com.apple.mail", focus?.role == "row" { return .fine }     // opens the message
        if ["delete", "forwarddelete"].contains(k.key), writing, !k.control, !(k.command && (k.shift || k.option)) { return Rules.asking(s) ? .listed : .fine }
        if k.key == "space", !k.command, !k.control, let f = focus, ["button", "checkbox", "switch"].contains(f.role) {
            if f.label.isEmpty { return Gate.calm(s) && !Gate.serious(s) ? .fine : .listed }
            return click(f, s) == .fine ? .fine : .listed
        }
        if ["left", "right", "up", "down", "home", "end"].contains(k.key), !k.command, let f = focus, ["slider", "stepper", "pop-up", "option", "switch", "date", "combo box"].contains(f.role) { return Gate.calm(s) && !Gate.serious(s) ? .fine : .unsure("This key changes the focused \(f.role).") }
        if k.key == "escape", weightyOrWork(s), Rules.browsers.contains(s.bundle) || s.items.contains(where: { $0.label.range(of: #"(?i)\b(recording|in progress|copying|uploading|downloading|discard)"#, options: .regularExpression) != nil }) || s.window.lowercased().contains("recording") { return .unsure("Escape may discard or cancel something here.") }
        if k.key == "return", s.window.range(of: #"(?i)^(save|export|sichern|speichern|enregistrer|guardar|salva|opslaan|別名|另存|저장)"#, options: .regularExpression) != nil { return .unsure("Return can save or replace a file here.") }
        if s.bundle == "com.apple.finder", k.key == "return", writing { return .unsure("This gives the file its new name.") }
        // A web page can give any key a meaning when the caret is not in a text. Moving between pages, tabs and windows belongs to the browser itself.
        if Rules.browsers.contains(s.bundle), !writing, focus != nil, !["tab", "`", "t", "n", "l", "f", "c", "+", "=", "-", "0", "pageup", "pagedown", "home", "end"].contains(k.key) || (k.control && k.key != "tab"), !(Gate.calm(s) && !weightyOrWork(s)) { return .unsure("This page may give the key a meaning of its own.") }
        guard k.command || k.control else { return .listed }
        if s.bundle == "com.apple.finder", k.command, k.shift, k.key == "n" { return .unsure("This makes a new folder.") }
        if k.command, k.shift, k.key == "s" { return .unsure("This can save a copy or replace a file.") }
        // Web pages give shortcuts their own meaning. Editing and moving the caret stay free.
        if k.command, !["c", "x", "v", "z", "a", "b", "i", "u", "f", "g", "left", "right", "up", "down", "home", "end", "tab", "`", "+", "=", "-", "0", "delete"].contains(k.key), Rules.browsers.contains(s.bundle), weightyOrWork(s) { return .unsure("This page may give the shortcut a meaning of its own.") }
        let plain = k.command && !k.control && !k.option && !k.shift
        if s.bundle == "com.apple.finder", !writing, k.command, ["v", "z", "o", "down", "d", "e", "l", "delete"].contains(k.key) { return .unsure("In Finder this can copy, move, open or undo something.") }
        if Rules.browsers.contains(s.bundle), k.command, ["r", "w", "q", "[", "left", "right", "]"].contains(k.key), !(writing && ["left", "right"].contains(k.key)) {
            // Leaving or reloading a page can lose what was written, or send a form again.
            let written = s.items.contains { Rules.fields.contains($0.role) && !Rules.searches($0) && !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
            if written || weightyOrWork(s) { return .unsure("This leaves or reloads the page. Something written may be lost, or a form sent again.") }
        } else if plain, ["w", "q", "r"].contains(k.key), weightyOrWork(s) { return .unsure("This may close or change something that is not finished.") }
        if k.command, k.key == ".", !Gate.calm(s), weightyOrWork(s) { return .unsure("This may cancel something that is under way.") }
        if k.command, !k.control, !k.option, !k.shift, k.key == "s" { return .unsure("Saving replaces the earlier version of the file.") }
        if calls.contains(s.bundle) {
            if k.command, !k.control, !k.option, !k.shift, ["a", "c", "x", "v", "z", "f", "h", "m", ","].contains(k.key) { return .fine }
            if s.bundle == "us.zoom.xos", k == KeyPress(key: "h", command: true, shift: true) { return .fine }
            return .ask("In a call app this shortcut can switch the microphone, camera or call.")
        }
        if s.bundle == "com.apple.dt.Xcode", k.command, !k.shift, ["r", "u", "i"].contains(k.key) { return .unsure("This runs the project.") }
        return .listed
    }
    static func judge(_ step: Step, item: Item?, sight: Sight, focus: Item?) -> Verdict {
        switch step {
        case .click(_, let right, let count, _): return item.map { right ? .listed : click($0, sight, count: count) } ?? .listed
        case .menu(let p): return menu(p, sight)
        case .key(let k): return key(k, sight, focus: focus ?? sight.items.first(where: \.focused))
        case .openURL(let u, _):
            return target((u.host ?? "") + u.path + (u.query.map { "?" + $0 } ?? "")) == .acts ? .unsure("This address can do something by itself, not only show a page.") : .listed
        default: return .listed
        }
    }
}
