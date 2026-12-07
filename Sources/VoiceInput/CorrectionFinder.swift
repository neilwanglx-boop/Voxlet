import AppKit
import NaturalLanguage

/// Works out which edits to a pasted dictation were fixing recognition mistakes ("姑哥云" → "谷歌云",
/// "思维复" → "Swift") rather than changing what was said ("三点" → "四点", "他说" → "她说").
enum CorrectionFinder {
    struct Pair: Hashable, Codable {
        /// Empty when there is nothing safe to replace and the right spelling is just worth knowing as a term.
        var from: String
        var to: String

        var key: String { from + "→" + to }
        var display: String { from.isEmpty ? to : "\(from) → \(to)" }
    }

    struct Finding {
        var pairs: [Pair] = []
        /// Edits looked at and left alone, with why: "他说 → 她说：…".
        var skipped: [String] = []
        /// Set when the edit as a whole wasn't worth looking into.
        var summary: String?
    }

    static func find(original: String, corrected: String, translated: Bool) -> Finding {
        let a = tokens(original), b = tokens(corrected)
        guard a != b else { return Finding(summary: L("没有改动", "No changes")) }
        guard a.count <= 1500, b.count <= 1500 else { return Finding(summary: L("文字太长，没有比对", "Too long to compare")) }
        let all = hunks(a, b)
        let touched = all.reduce(0) { $0 + $1.o.count }
        if a.count >= 4, Double(touched) / Double(a.count) > 0.4 {
            return Finding(summary: L("改动太大，像是重写", "Mostly rewritten"))
        }
        let replacements = all.indices.filter { !all[$0].o.isEmpty && !all[$0].c.isEmpty }
        if replacements.isEmpty { return Finding(summary: L("只增删了内容或标点", "Only added or removed text")) }
        if replacements.count > 3 { return Finding(summary: L("改了 \(replacements.count) 处，像是改写", "\(replacements.count) edits, looks like a rewrite")) }

        var finding = Finding()
        for index in replacements {
            let leftRoom = all[index].o.lowerBound - (index > 0 ? all[index - 1].o.upperBound : 0)
            let rightRoom = (index + 1 < all.count ? all[index + 1].o.lowerBound : a.count) - all[index].o.upperBound
            switch judge(all[index], a, b, leftRoom: leftRoom, rightRoom: rightRoom, translated: translated) {
            case .pair(let pair): if !finding.pairs.contains(pair) { finding.pairs.append(pair) }
            case .skip(let note): finding.skipped.append(note)
            case .ignore: break
            }
        }
        if finding.pairs.isEmpty, finding.skipped.isEmpty { finding.summary = L("只改了标点", "Only punctuation changed") }
        return finding
    }

    // MARK: Judging one edit

    private enum Judgement {
        case pair(Pair), skip(String), ignore
    }

    private static func judge(_ hunk: Hunk, _ a: [Token], _ b: [Token], leftRoom: Int, rightRoom: Int, translated: Bool) -> Judgement {
        // Punctuation at either end is just punctuation; context can only come from untouched tokens next to the edit.
        var o = hunk.o, c = hunk.c
        var leftRoom = leftRoom, rightRoom = rightRoom
        while let first = o.first, a[first].kind == .mark { o = (first + 1)..<o.upperBound; leftRoom = 0 }
        while let first = c.first, b[first].kind == .mark { c = (first + 1)..<c.upperBound; leftRoom = 0 }
        while let last = o.last, a[last].kind == .mark { o = o.lowerBound..<last; rightRoom = 0 }
        while let last = c.last, b[last].kind == .mark { c = c.lowerBound..<last; rightRoom = 0 }
        guard !o.isEmpty, !c.isEmpty else { return .ignore }
        let source = Array(a[o]), target = Array(b[c])
        let sourceText = joined(source), targetText = joined(target)
        let shown = "\(sourceText) → \(targetText)"
        if source.contains(where: { $0.kind == .mark }) || target.contains(where: { $0.kind == .mark }) {
            return .skip(shown + L("：改动里夹着标点，看不出规律", ": mixed with punctuation"))
        }
        let sourceHan = source.allSatisfy { $0.kind == .han }, targetHan = target.allSatisfy { $0.kind == .han }
        let sourceWords = source.allSatisfy { $0.kind == .word }, targetWords = target.allSatisfy { $0.kind == .word }

        if sourceHan && targetHan {
            guard !translated else { return .skip(shown + L("：英文输出里改中文", ": Chinese edited in English output")) }
            return judgeChinese(o: o, c: c, a, b, leftRoom: leftRoom, rightRoom: rightRoom, shown: shown)
        }
        if sourceWords && targetWords {
            // English words inside Chinese are almost always names and terms; in English output they may be anything.
            let inChinese = !translated && a.contains { $0.kind == .han }
            return judgeLatin(sourceText, targetText, wordCounts: (source.count, target.count), translated: translated, inChinese: inChinese, shown: shown)
        }
        guard !translated else { return .skip(shown + L("：英文输出里的中英混改", ": mixed edit in English output")) }
        let compactTarget = targetText.replacingOccurrences(of: " ", with: "")
        if targetWords, Vocabulary.isCode(compactTarget) {
            // "PR一" → "PR1": knowing the code is enough, its spoken forms are matched automatically.
            return .pair(Pair(from: "", to: compactTarget))
        }
        if targetWords, target.count <= 3, isTermLike(targetText) {
            let han = source.filter { $0.kind == .han }.map(\.text).joined()
            guard source.count <= 8, han.count >= 2 || source.count >= 2 else { return .skip(shown + L("：原文太短，替换不安全", ": too short to replace safely")) }
            if han.contains(where: isNumeral) { return .skip(shown + L("：改的是数字", ": a number was changed")) }
            return .pair(Pair(from: sourceText, to: targetText))
        }
        if sourceWords && targetHan {
            return .skip(shown + L("：英文改成中文，像是换了说法", ": English swapped for Chinese, looks like rewording"))
        }
        return .skip(shown + L("：看不出是听错了", ": doesn't look like a mishearing"))
    }

    private static func judgeChinese(o: Range<Int>, c: Range<Int>, _ a: [Token], _ b: [Token], leftRoom: Int, rightRoom: Int, shown: String) -> Judgement {
        let from = a[o].map { Character($0.text) }, to = b[c].map { Character($0.text) }
        if from.count > 8 || to.count > 8 { return .skip(shown + L("：改动太长", ": too long")) }
        if (from + to).contains(where: isNumeral) { return .skip(shown + L("：改的是数字，像是改了内容", ": a number was changed")) }
        if from.count == to.count {
            let changed = zip(from, to).filter { $0 != $1 }
            if !changed.isEmpty, changed.allSatisfy({ sameGrammarGroup($0, $1) }) {
                return .skip(shown + L("：同音的语法字（的/得/地、他/她这类），不学", ": same-sounding grammar characters"))
            }
        }
        guard soundsAlike(from, to) else { return .skip(shown + L("：读音差得远，像是改了意思", ": sounds different, looks like a change of meaning")) }

        // A one-character fix ("姑" → "谷") becomes a rule only with the word around it ("姑哥云" → "谷歌云").
        let (left, right) = context(around: c, in: b, leftRoom: leftRoom, rightRoom: rightRoom)
        let fromText = a[(o.lowerBound - left)..<(o.upperBound + right)].map(\.text).joined()
        let toText = b[(c.lowerBound - left)..<(c.upperBound + right)].map(\.text).joined()
        guard fromText.count >= 2, toText.count >= 2 else { return .skip(shown + L("：只有一个字，替换不安全", ": a single character can't be replaced safely")) }
        guard fromText.count <= 8, toText.count <= 8 else { return .skip(shown + L("：改动太长", ": too long")) }
        return .pair(Pair(from: fromText, to: toText))
    }

    private static func judgeLatin(_ from: String, _ to: String, wordCounts: (Int, Int), translated: Bool, inChinese: Bool, shown: String) -> Judgement {
        guard wordCounts.0 <= 3, wordCounts.1 <= 3 else { return .skip(shown + L("：改动太长", ": too long")) }
        let fromLetters = letters(from), toLetters = letters(to)
        if Vocabulary.isCode(from.replacingOccurrences(of: " ", with: "")), Vocabulary.isCode(to.replacingOccurrences(of: " ", with: "")),
           fromLetters.filter(\.isLetter) == toLetters.filter(\.isLetter) {
            return .skip(shown + L("：改的是编号里的数字", ": a number in a code was changed"))
        }
        if fromLetters == toLetters {
            // Only capitals or spacing differ: "iphone" → "iPhone", "git hub" → "GitHub". A capital at the start
            // of an everyday word ("the" → "The") is just a sentence start.
            if from.lowercased() == to.lowercased() {
                let innerCapital = to.dropFirst().contains(where: \.isUppercase)
                guard to.contains(where: \.isUppercase), innerCapital || inChinese || !isDictionaryPhrase(to.lowercased()) else {
                    return .skip(shown + L("：只是改大小写", ": only capitalization changed"))
                }
                return .pair(Pair(from: "", to: to))
            }
            return .pair(Pair(from: translated ? "" : from, to: to))
        }
        let distance = levenshtein(Array(fromLetters), Array(toLetters))
        guard Double(distance) / Double(max(fromLetters.count, toLetters.count, 1)) <= 0.45 else {
            return .skip(shown + L("：拼写差得远，像是换了词", ": spelled very differently, looks like a different word"))
        }
        guard isTermLike(to) else { return .skip(shown + L("：改成的是普通单词，像是改用词", ": the new word is an everyday word")) }
        // Never turn a real word into something else everywhere; knowing the term is enough then.
        if translated || isDictionaryPhrase(from) { return .pair(Pair(from: "", to: to)) }
        return .pair(Pair(from: from, to: to))
    }

    /// How many untouched characters to take on each side: the whole word the fix sits in, and for a one-character
    /// fix at least one neighbour on each side.
    private static func context(around c: Range<Int>, in b: [Token], leftRoom: Int, rightRoom: Int) -> (Int, Int) {
        var start = c.lowerBound, end = c.upperBound
        while start > c.lowerBound - leftRoom, start > 0, b[start - 1].kind == .han { start -= 1 }
        while end < c.upperBound + rightRoom, end < b.count, b[end].kind == .han { end += 1 }
        let run = b[start..<end].map(\.text).joined()
        let changeStart = c.lowerBound - start, changeEnd = c.upperBound - start
        var wordStart = changeStart, wordEnd = changeEnd
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(.simplifiedChinese)
        tokenizer.string = run
        tokenizer.enumerateTokens(in: run.startIndex..<run.endIndex) { range, _ in
            let lower = run.distance(from: run.startIndex, to: range.lowerBound)
            let upper = run.distance(from: run.startIndex, to: range.upperBound)
            if lower < changeEnd, upper > changeStart {
                wordStart = min(wordStart, lower)
                wordEnd = max(wordEnd, upper)
            }
            return true
        }
        var left = changeStart - wordStart, right = wordEnd - changeEnd
        if changeEnd - changeStart + left + right < 3, changeEnd - changeStart == 1 {
            if left == 0, changeStart > 0 { left = 1 }
            if right == 0, changeEnd < run.count { right = 1 }
        }
        if changeEnd - changeStart + left + right > 8 { return (0, 0) }
        return (left, right)
    }

    // MARK: Sound

    /// Pinyin of each character without tones, e.g. "谷歌云" → ["gu", "ge", "yun"].
    static func syllables(_ characters: [Character]) -> [String] {
        characters.map { character in
            let text = NSMutableString(string: String(character))
            CFStringTransform(text, nil, kCFStringTransformMandarinLatin, false)
            CFStringTransform(text, nil, kCFStringTransformStripDiacritics, false)
            return (text as String).lowercased().trimmingCharacters(in: .whitespaces)
        }
    }

    /// Folds the sounds speech recognition mixes up: zh/z, ch/c, sh/s, n/l, and -ng/-n.
    private static func fuzzy(_ syllable: String) -> String {
        var s = syllable
        for (long, short) in [("zh", "z"), ("ch", "c"), ("sh", "s")] where s.hasPrefix(long) {
            s = short + s.dropFirst(2)
        }
        if s.hasPrefix("n"), !s.hasPrefix("ng") { s = "l" + s.dropFirst() }
        if s.hasSuffix("ng") { s.removeLast() }
        return s
    }

    private static func similar(_ x: String, _ y: String) -> Bool {
        let a = fuzzy(x), b = fuzzy(y)
        return a == b || levenshtein(Array(a), Array(b)) <= 1
    }

    /// Whether two runs of characters could be the same speech heard differently.
    static func soundsAlike(_ from: [Character], _ to: [Character]) -> Bool {
        let x = syllables(from), y = syllables(to)
        if x.count == y.count {
            let changed = zip(from, to).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
            guard !changed.isEmpty else { return true }
            let alike = changed.filter { similar(x[$0], y[$0]) }.count
            return Double(alike) / Double(changed.count) >= 2.0 / 3.0
        }
        guard abs(x.count - y.count) <= 1 else { return false }
        return levenshtein(x.map(fuzzy), y.map(fuzzy)) <= 1
    }

    /// How close a stretch of the last dictation sounds or looks to `target` (0…1), for the one-key fix.
    static func resemblance(_ candidate: String, _ target: String) -> Double {
        let candidateHan = candidate.allSatisfy(isHan), targetHan = target.allSatisfy(isHan)
        if candidateHan, targetHan {
            let x = syllables(Array(candidate)).map(fuzzy), y = syllables(Array(target)).map(fuzzy)
            return 1 - Double(levenshtein(x, y)) / Double(max(x.count, y.count, 1))
        }
        let x = candidateHan ? Array(syllables(Array(candidate)).joined()) : Array(letters(candidate))
        let y = targetHan ? Array(syllables(Array(target)).joined()) : Array(letters(target))
        return 1 - Double(levenshtein(x, y)) / Double(max(x.count, y.count, 1))
    }

    // MARK: Words

    /// A name, product or code rather than an everyday word: has a capital or digit, or isn't in the dictionary.
    static func isTermLike(_ text: String) -> Bool {
        text.contains(where: { $0.isUppercase || $0.isNumber }) || !isDictionaryPhrase(text)
    }

    /// Every word is a correctly spelled English word.
    static func isDictionaryPhrase(_ text: String) -> Bool {
        let words = text.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return false }
        let checker = NSSpellChecker.shared
        return words.allSatisfy { word in
            checker.checkSpelling(of: word, startingAt: 0, language: "en", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        }
    }

    private static let numerals = Set("零〇一二三四五六七八九十百千万亿两幺壹贰叁肆伍陆柒捌玖拾0123456789")

    static func isNumeral(_ character: Character) -> Bool {
        numerals.contains(character)
    }

    /// Characters that sound alike and are swapped for grammar, not because the recognizer misheard a word.
    private static let grammarGroups: [Set<Character>] = [
        Set("的得地"), Set("他她它祂"), Set("在再"), Set("做作"), Set("那哪"), Set("象像"), Set("已以"),
        Set("吗嘛"), Set("呀啊"), Set("和合"), Set("须需"), Set("即既"), Set("帐账"), Set("分份"), Set("你妳"),
    ]

    private static func sameGrammarGroup(_ x: Character, _ y: Character) -> Bool {
        grammarGroups.contains { $0.contains(x) && $0.contains(y) }
    }

    private static func letters(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    static func levenshtein<T: Equatable>(_ x: [T], _ y: [T]) -> Int {
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var previous = Array(0...y.count)
        for i in 1...x.count {
            var current = [i] + Array(repeating: 0, count: y.count)
            for j in 1...y.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[y.count]
    }

    // MARK: Tokens and diff

    struct Token: Equatable {
        enum Kind { case han, word, mark }
        let text: String
        let kind: Kind
    }

    static func isHan(_ character: Character) -> Bool {
        character.unicodeScalars.first?.properties.isIdeographic == true
    }

    /// Each Chinese character on its own, Latin words and numbers whole, punctuation one by one; spaces dropped.
    static func tokens(_ text: String) -> [Token] {
        var result: [Token] = []
        var word = ""
        func flush() {
            var trailing: [Character] = []
            while let last = word.last, last == "'" || last == "-" { trailing.insert(word.removeLast(), at: 0) }
            if !word.isEmpty { result.append(Token(text: word, kind: .word)) }
            result += trailing.map { Token(text: String($0), kind: .mark) }
            word = ""
        }
        for character in text {
            if character.isWhitespace {
                flush()
            } else if isHan(character) {
                flush()
                result.append(Token(text: String(character), kind: .han))
            } else if character.isLetter || character.isNumber || ((character == "'" || character == "-") && !word.isEmpty) {
                word.append(character)
            } else {
                flush()
                result.append(Token(text: String(character), kind: .mark))
            }
        }
        flush()
        return result
    }

    /// Chinese runs together, Latin words with spaces between them.
    static func joined(_ tokens: [Token]) -> String {
        var text = ""
        for (index, token) in tokens.enumerated() {
            if index > 0, token.kind == .word, tokens[index - 1].kind == .word { text += " " }
            text += token.text
        }
        return text
    }

    struct Hunk {
        var o: Range<Int>
        var c: Range<Int>
    }

    /// The changed stretches between two token lists (longest common subsequence).
    static func hunks(_ a: [Token], _ b: [Token]) -> [Hunk] {
        let n = a.count, m = b.count
        var lcs = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                lcs[i][j] = a[i] == b[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        var result: [Hunk] = []
        var open: Hunk?
        var i = 0, j = 0
        while i < n || j < m {
            if i < n, j < m, a[i] == b[j] {
                if let hunk = open { result.append(hunk); open = nil }
                i += 1; j += 1
                continue
            }
            if open == nil { open = Hunk(o: i..<i, c: j..<j) }
            if j < m, i == n || lcs[i][j + 1] >= lcs[i + 1][j] {
                j += 1
                open!.c = open!.c.lowerBound..<j
            } else {
                i += 1
                open!.o = open!.o.lowerBound..<i
            }
        }
        if let hunk = open { result.append(hunk) }
        return result
    }

    /// The stretch of `text` that `target` most likely replaced, for the one-key fix: a few characters or words that
    /// sound or look like it. Nil when nothing is close enough.
    static func replacedPart(of text: String, by target: String) -> String? {
        let all = tokens(text)
        let targetTokens = tokens(target)
        let targetHan = targetTokens.allSatisfy { $0.kind == .han }
        var best: (text: String, score: Double)?
        for start in all.indices {
            for length in 1...8 where start + length <= all.count {
                let window = Array(all[start..<(start + length)])
                guard !window.contains(where: { $0.kind == .mark }) else { break }
                let candidate = joined(window)
                let candidateHan = window.allSatisfy { $0.kind == .han }
                if candidateHan, targetHan, abs(candidate.count - target.count) > 1 { continue }
                if !candidateHan, window.filter({ $0.kind == .word }).count > 3 { continue }
                let score = resemblance(candidate, target)
                if score > (best?.score ?? 0) { best = (candidate, score) }
            }
        }
        guard let best, best.text != target else { return nil }
        let crossScript = best.text.allSatisfy(isHan) != targetHan
        return best.score >= (crossScript ? 0.4 : 0.6) ? best.text : nil
    }
}
