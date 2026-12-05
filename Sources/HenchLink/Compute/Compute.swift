import Darwin
import Foundation
import HostEngine
import HostKit
import JavaScriptCore

/// Code Hench runs to work things out (sums, averages, trends, a budget): JavaScript, with helpers for numbers and
/// tables, in a copy of Hench that can do nothing but compute. `Hench compute` reads a job on standard input, locks
/// itself in macOS's pure-computation sandbox (no files, no network, no apps, no other processes), runs it in
/// JavaScriptCore and writes the outcome on standard output; Hench stops it after its time limit.
public enum Compute {
    /// What to run: the code, data it's given, and files Hench read for it (name → text).
    public struct Job: Codable, Sendable {
        public var code: String
        public var data: JSONValue?
        public var files: [String: String]

        public init(code: String, data: JSONValue? = nil, files: [String: String] = [:]) {
            self.code = code; self.data = data; self.files = files
        }
    }

    /// What it came to: the value it returned (as JSON), what it printed, or why it failed.
    public struct Outcome: Codable, Sendable, Equatable {
        public var result: JSONValue?
        public var printed: [String]
        public var error: String?
        /// The result was longer than Hench passes back, and was cut.
        public var cut: Bool

        public init(result: JSONValue? = nil, printed: [String] = [], error: String? = nil, cut: Bool = false) {
            self.result = result; self.printed = printed; self.error = error; self.cut = cut
        }
    }

    /// The most a result may be, as JSON text, and the most it may print.
    static let resultLimit = 20_000
    static let printLimit = 200
    static let lineLimit = 2_000

    /// Runs a job in this process. The child does it inside its sandbox; tests do it directly.
    public static func evaluate(_ job: Job) -> Outcome {
        let context = prepared()
        return evaluate(job, in: context)
    }

    /// A context with the helpers loaded, and everything they need already read (ICU's data for `Intl`), so that
    /// nothing has to be loaded once the sandbox is on.
    static func prepared() -> JSContext {
        let context = JSContext()!
        context.evaluateScript(prelude)
        context.evaluateScript("money(1.5); new Date(0).toLocaleDateString('en-US'); (1234.5).toLocaleString();")
        return context
    }

    static func evaluate(_ job: Job, in context: JSContext) -> Outcome {
        let box = PrintBox()
        let printer: @convention(block) (String) -> Void = { line in box.add(line) }
        context.setObject(printer, forKeyedSubscript: "__print" as NSString)
        var failure: String?
        // The code starts on line 2 of what runs: line numbers are told as theirs.
        context.exceptionHandler = { _, exception in
            guard let exception else { return }
            let line = exception.objectForKeyedSubscript("line")?.toInt32() ?? 0
            failure = (exception.toString() ?? "Error") + (line > 1 ? " (line \(line - 1))" : "")
        }
        context.setObject(Self.json(job.data ?? .null), forKeyedSubscript: "__data" as NSString)
        context.setObject(Self.json(.object(job.files.mapValues { .string($0) })), forKeyedSubscript: "__files" as NSString)
        context.evaluateScript(inputs)
        // With a `return`, the code is a function's body; without one, its last expression is the answer.
        let run = job.code.range(of: #"\breturn\b"#, options: .regularExpression) != nil
            ? "__answer((function(){\n\(job.code)\n})())"
            : "__answer((0, eval)(\(Self.json(.string("\n" + job.code)))))"
        let answer = context.evaluateScript(run)
        if let failure { return Outcome(printed: box.lines, error: failure) }
        let text = answer?.isString == true ? answer!.toString()! : "null"
        let cut = text.count > resultLimit
        let result: JSONValue
        if cut {
            result = .string(String(text.prefix(resultLimit)) + "…")
        } else {
            result = (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) ?? .string(text)
        }
        return Outcome(result: result, printed: box.lines, cut: cut)
    }

    final class PrintBox: @unchecked Sendable {
        private(set) var lines: [String] = []
        func add(_ line: String) {
            guard lines.count < Compute.printLimit else { return }
            lines.append(line.count > Compute.lineLimit ? String(line.prefix(Compute.lineLimit)) + "…" : line)
            if lines.count == Compute.printLimit { lines.append("(more was printed, and left out)") }
        }
    }

    static func json(_ value: JSONValue) -> String {
        (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }

    // MARK: The child

    /// `Hench compute`: reads the job, locks itself down, runs it, writes the outcome, and exits. Never returns.
    public static func runChild() -> Never {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        func finish(_ outcome: Outcome) -> Never {
            FileHandle.standardOutput.write((try? JSONEncoder().encode(outcome)) ?? Data("{}".utf8))
            exit(0)
        }
        guard let job = try? JSONDecoder().decode(Job.self, from: input) else { finish(Outcome(error: "Hench couldn't read the code to run.")) }
        let context = prepared()
        guard lockDown() else { finish(Outcome(error: "Hench couldn't lock the code away, so it didn't run it.")) }
        finish(evaluate(job, in: context))
    }

    /// macOS's pure-computation sandbox for this process, for good: no files, network, apps or other processes.
    static func lockDown() -> Bool {
        typealias SandboxInit = @convention(c) (UnsafePointer<CChar>, UInt64, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32
        guard let handle = dlopen(nil, RTLD_NOW), let function = dlsym(handle, "sandbox_init"),
              let name = dlsym(handle, "kSBXProfilePureComputation") else { return false }
        // `extern const char kSBXProfilePureComputation[]`: the symbol is the name itself.
        let profile = UnsafePointer(name.assumingMemoryBound(to: CChar.self))
        var error: UnsafeMutablePointer<CChar>?
        // SANDBOX_NAMED: the profile is one of the system's own, by name.
        return unsafeBitCast(function, to: SandboxInit.self)(profile, 1, &error) == 0
    }

    // MARK: JavaScript

    /// The job's data and files, as the code sees them: `data`, `files` (name → text), `tables` (a CSV or TSV file's
    /// rows) and `json` (a JSON file, parsed).
    static let inputs = """
    var data = JSON.parse(__data);
    var files = JSON.parse(__files);
    var tables = {}, json = {};
    for (const name of Object.keys(files)) {
      const lower = name.toLowerCase();
      if (lower.endsWith('.csv') || lower.endsWith('.tsv')) tables[name] = parseCSV(files[name]);
      if (lower.endsWith('.json')) { try { json[name] = JSON.parse(files[name]); } catch (e) {} }
    }
    """

    /// Helpers for numbers, lists and tables, and print() and console.log().
    static let prelude = #"""
    function __replacer(key, value) {
      if (typeof value === 'number' && !isFinite(value)) return String(value);
      if (typeof value === 'bigint') return value.toString();
      if (value instanceof Map) return Object.fromEntries(value);
      if (value instanceof Set) return Array.from(value);
      return value;
    }
    function __show(value) {
      if (typeof value === 'string') return value;
      if (value === undefined) return 'undefined';
      try { return JSON.stringify(value, __replacer); } catch (e) { return String(value); }
    }
    function __answer(value) {
      if (value === undefined) return 'null';
      try { return JSON.stringify(value, __replacer) ?? 'null'; } catch (e) { return JSON.stringify(String(value)); }
    }
    var console = {
      log: (...parts) => __print(parts.map(__show).join(' ')),
      info: (...parts) => __print(parts.map(__show).join(' ')),
      warn: (...parts) => __print(parts.map(__show).join(' ')),
      error: (...parts) => __print(parts.map(__show).join(' ')),
      table: (rows, columns) => __print(table(rows, columns)),
    };
    var print = console.log;

    function pick(by) { return by === undefined ? (x => x) : typeof by === 'function' ? by : (x => x == null ? undefined : x[by]); }
    function toNumber(x) {
      if (typeof x === 'number') return x;
      if (typeof x !== 'string') return NaN;
      const t = x.trim().replace(/^[^\d\-+.(]+/, '').replace(/,/g, '').replace(/%$/, '');
      if (/^\(\d*\.?\d+\)$/.test(t)) return -Number(t.slice(1, -1));
      return t === '' ? NaN : Number(t);
    }
    function numbers(list, by) { return list.map(pick(by)).map(toNumber).filter(x => !isNaN(x)); }
    function sum(list, by) { return numbers(list, by).reduce((a, b) => a + b, 0); }
    function mean(list, by) { const v = numbers(list, by); return v.length ? sum(v) / v.length : NaN; }
    var average = mean;
    function min(list, by) { return numbers(list, by).reduce((a, b) => b < a ? b : a, Infinity); }
    function max(list, by) { return numbers(list, by).reduce((a, b) => b > a ? b : a, -Infinity); }
    function percentile(list, p, by) {
      const v = numbers(list, by).sort((a, b) => a - b);
      if (!v.length) return NaN;
      const at = (Math.min(Math.max(p, 0), 100) / 100) * (v.length - 1), low = Math.floor(at), high = Math.ceil(at);
      return v[low] + (v[high] - v[low]) * (at - low);
    }
    function median(list, by) { return percentile(list, 50, by); }
    function variance(list, by) {
      const v = numbers(list, by);
      if (v.length < 2) return 0;
      const m = sum(v) / v.length;
      return v.reduce((a, x) => a + (x - m) ** 2, 0) / (v.length - 1);
    }
    function stdev(list, by) { return Math.sqrt(variance(list, by)); }
    function round(x, places = 2) { const k = 10 ** places; return Math.round(x * k) / k; }
    function range(start, end, step = 1) {
      if (end === undefined) { end = start; start = 0; }
      const out = [];
      for (let x = start; step > 0 ? x < end : x > end; x += step) out.push(x);
      return out;
    }
    function groupBy(list, by) {
      const key = pick(by), groups = {};
      for (const x of list) { const k = key(x); (groups[k] = groups[k] || []).push(x); }
      return groups;
    }
    function countBy(list, by) {
      const key = pick(by), counts = {};
      for (const x of list) { const k = key(x); counts[k] = (counts[k] || 0) + 1; }
      return counts;
    }
    function sumBy(list, groupKey, valueKey) {
      const out = {};
      for (const [k, rows] of Object.entries(groupBy(list, groupKey))) out[k] = sum(rows, valueKey);
      return out;
    }
    function sortBy(list, by, descending = false) {
      const key = pick(by);
      // Amounts compare as numbers ("$40.50" after 12), the rest as text.
      return [...list].sort((a, b) => {
        let x = key(a), y = key(b);
        const m = toNumber(x), n = toNumber(y);
        if (!isNaN(m) && !isNaN(n)) { x = m; y = n; }
        else if (typeof x !== typeof y) { x = String(x); y = String(y); }
        return (x < y ? -1 : x > y ? 1 : 0) * (descending ? -1 : 1);
      });
    }
    function unique(list, by) {
      const key = pick(by), seen = new Set(), out = [];
      for (const x of list) { const k = key(x); if (!seen.has(k)) { seen.add(k); out.push(x); } }
      return out;
    }
    function money(x, currency = 'USD', locale = 'en-US') {
      return new Intl.NumberFormat(locale, { style: 'currency', currency }).format(x);
    }
    function days(from, to) { return Math.round((new Date(to) - new Date(from)) / 86400000); }

    // Rows of a CSV or TSV: objects by the header's names (or arrays, with header: false); cells that are numbers
    // ("1,200", "$45.50", "12%", "(30)") become numbers.
    function parseCSV(text, options = {}) {
      text = String(text).replace(/^﻿/, '');
      const firstLine = text.split(/\r?\n/, 1)[0] || '';
      const delimiter = options.delimiter || ((firstLine.match(/\t/g) || []).length > (firstLine.match(/,/g) || []).length ? '\t'
        : (firstLine.match(/;/g) || []).length > (firstLine.match(/,/g) || []).length ? ';' : ',');
      const rows = [];
      let row = [], cell = '', quoted = false;
      for (let i = 0; i < text.length; i++) {
        const c = text[i];
        if (quoted) {
          if (c === '"') { if (text[i + 1] === '"') { cell += '"'; i++; } else quoted = false; }
          else cell += c;
        } else if (c === '"' && cell === '') quoted = true;
        else if (c === delimiter) { row.push(cell); cell = ''; }
        else if (c === '\n' || c === '\r') {
          if (c === '\r' && text[i + 1] === '\n') i++;
          row.push(cell); cell = '';
          if (row.length > 1 || row[0] !== '') rows.push(row);
          row = [];
        } else cell += c;
      }
      if (cell !== '' || row.length) { row.push(cell); rows.push(row); }
      const convert = options.numbers === false ? (x => x) : (x => {
        const t = x.trim();
        if (t === '') return null;
        const n = toNumber(t);
        return !isNaN(n) && /\d/.test(t) && /^[^A-Za-z]*$/.test(t.replace(/^[A-Z]{3}\s?/, '')) ? n : t;
      });
      if (options.header === false) return rows.map(r => r.map(convert));
      const names = (rows.shift() || []).map((n, i) => n.trim() || ('column' + (i + 1)));
      return rows.map(r => Object.fromEntries(names.map((n, i) => [n, convert(r[i] ?? '')])));
    }

    // Rows as a text table, columns lined up.
    function table(rows, columns) {
      if (!Array.isArray(rows) || !rows.length) return '(no rows)';
      const objects = typeof rows[0] === 'object' && !Array.isArray(rows[0]);
      const names = columns || (objects ? Object.keys(rows[0]) : rows[0].map((_, i) => String(i)));
      const cells = rows.map(r => names.map((n, i) => {
        const v = objects ? r[n] : r[i];
        return typeof v === 'number' ? (Number.isInteger(v) ? String(v) : String(round(v, 2))) : v == null ? '' : String(v);
      }));
      const widths = names.map((n, i) => Math.min(40, Math.max(String(n).length, ...cells.map(c => c[i].length))));
      const line = cs => cs.map((c, i) => String(c).slice(0, 40).padEnd(widths[i])).join('  ').trimEnd();
      return [line(names), line(widths.map(w => '-'.repeat(w))), ...cells.map(line)].join('\n');
    }
    """#
}

/// Where code runs: in a locked-down copy of Hench (`process`), or here (tests).
public struct ComputeRunner: Sendable {
    public let run: @Sendable (Compute.Job, TimeInterval) async throws -> Compute.Outcome

    public init(run: @escaping @Sendable (Compute.Job, TimeInterval) async throws -> Compute.Outcome) {
        self.run = run
    }

    /// In this process, with no time limit: for tests.
    public static let here = ComputeRunner { job, _ in Compute.evaluate(job) }

    /// `executable compute`, stopped after the time limit.
    public static func process(_ executable: URL) -> ComputeRunner {
        ComputeRunner { job, limit in
            let input = try JSONEncoder().encode(job)
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    process.executableURL = executable
                    process.arguments = ["compute"]
                    let stdin = Pipe(), stdout = Pipe()
                    process.standardInput = stdin
                    process.standardOutput = stdout
                    process.standardError = FileHandle.nullDevice
                    do { try process.run() } catch {
                        return continuation.resume(throwing: HostError(.internalError, "Hench couldn't start the code: \(error.localizedDescription)"))
                    }
                    let pid = process.processIdentifier
                    let timedOut = TimeoutFlag()
                    let stop = DispatchWorkItem { timedOut.set(); kill(pid, SIGKILL) }
                    DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: stop)
                    // The child reads all of its input before it writes anything.
                    let writer = DispatchQueue(label: "hench.compute.input")
                    writer.async {
                        try? stdin.fileHandleForWriting.write(contentsOf: input)
                        try? stdin.fileHandleForWriting.close()
                    }
                    let output = stdout.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    stop.cancel()
                    if timedOut.value {
                        return continuation.resume(throwing: HostError(.timeout, "The code ran longer than \(Int(limit)) s, so Hench stopped it. Make it do less, or work on less data at once."))
                    }
                    guard let outcome = try? JSONDecoder().decode(Compute.Outcome.self, from: output) else {
                        return continuation.resume(throwing: HostError(.internalError, "The code stopped without an answer (it may have used too much memory)."))
                    }
                    continuation.resume(returning: outcome)
                }
            }
        }
    }

    final class TimeoutFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        func set() { lock.withLock { fired = true } }
        var value: Bool { lock.withLock { fired } }
    }
}

/// The `run_code` operation: JavaScript to work something out, run by `ComputeRunner`, given data and files Hench
/// reads for it (read-only, through policy, as `file_read` does).
public enum CodeOperation {
    public static let name = "run_code"
    /// How long code may run, and the most a file may be.
    static let timeLimit: TimeInterval = 20
    static let fileLimit = 10_000_000
    static let mostFiles = 5
    /// Spreadsheets whose files aren't text: they need exporting first.
    static let binarySheets = ["xlsx", "xls", "numbers", "ods"]

    public static func register(_ registry: OperationRegistry, runner: ComputeRunner) {
        registry.register(OperationSpec(
            name: name, title: "Run code",
            description: """
            Run JavaScript to work something out: sums, averages, totals by category, trends, comparing options, a \
            budget, dates. It runs locked away, for at most 20 seconds: no web, no apps, and no files but those in \
            `files`, which it gets read-only as text (`files["budget.csv"]`) and, for CSV and TSV, as rows with \
            numbers already numbers (`tables["budget.csv"]`); a JSON file is also parsed (`json["x.json"]`). Other \
            input goes in `data`. End with `return` and the answer (any JSON), or let the last expression be it; \
            print() shows working. Helpers: sum(list, key), mean, median, percentile(list, p, key), min, max, \
            stdev, round(x, places), range, groupBy(list, key), countBy, sumBy(list, groupKey, valueKey), \
            sortBy(list, key, descending), unique, parseCSV(text), table(rows) (a text table), money(x, currency), \
            days(from, to). A key is a field name or a function.
            """,
            inputSchema: Schema.object([
                "code": Schema.string("JavaScript"),
                "data": ["description": "Any JSON the code gets as `data`"],
                "files": Schema.array(Schema.string(), description: "Paths of text files to read for it: CSV, TSV, JSON, text"),
            ], required: ["code"]),
            opClass: .data, group: .data, readOnly: true
        )) { args, context in
            let code = try args.string("code")
            guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw HostError(.invalidArguments, "There's no code to run.") }
            let paths = try args.strings("files").map { ($0 as NSString).expandingTildeInPath }
            guard paths.count <= mostFiles else { throw HostError(.invalidArguments, "At most \(mostFiles) files at once.") }
            if paths.isEmpty {
                try await context.authorize(PolicyRequest(op: name, opClass: .data, args: args.values))
            } else {
                try await context.authorize(PolicyRequest(op: name, opClass: .fileRead, args: args.values, paths: paths))
            }
            let files = try read(paths)
            let outcome = try await runner.run(Compute.Job(code: code, data: args.values["data"], files: files), timeLimit)
            var result: [String: JSONValue] = ["result": outcome.result ?? .null]
            if !outcome.printed.isEmpty { result["printed"] = .string(outcome.printed.joined(separator: "\n")) }
            if let error = outcome.error { result["error"] = .string(error) }
            if outcome.cut { result["cut"] = "The result was longer than 20,000 characters and was cut: return less (a summary, the top rows)." }
            return OperationResult(.object(result), channel: ChannelUse(.data, "compute"))
        }
    }

    /// Each file's text, by name (with its folder when two share a name).
    static func read(_ paths: [String]) throws -> [String: String] {
        var files: [String: String] = [:]
        for path in paths {
            let url = URL(fileURLWithPath: path)
            let kind = url.pathExtension.lowercased()
            if binarySheets.contains(kind) {
                throw HostError(.invalidArguments, "\(url.lastPathComponent) isn't text. Export it as CSV first (in Numbers or Excel: File › Export To › CSV), then run the code on that.")
            }
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            guard attributes != nil else { throw HostError(.notFound, "There's no file at \(path).") }
            if let size = attributes?[.size] as? Int, size > fileLimit {
                throw HostError(.invalidArguments, "\(url.lastPathComponent) is over 10 MB: too much to work on at once.")
            }
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1), !data.contains(0) else {
                throw HostError(.invalidArguments, "\(url.lastPathComponent) isn't a text file.")
            }
            var name = url.lastPathComponent
            if files[name] != nil { name = url.deletingLastPathComponent().lastPathComponent + "/" + name }
            files[name] = text
        }
        return files
    }
}
