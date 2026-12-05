import Foundation
import HostKit

/// The AppleScript Hench sends Mail, and how its answers read. Every value a caller gives goes in as a literal
/// (`AppleScriptLiteral`), so no text can change what a script does, and is set in a variable before the script
/// talks to Mail: a literal can hold `character id 10`, which inside `tell` Mail would read as one of Mail's own
/// characters.
///
/// Speed: searches filter in Mail with one `whose` clause per mailbox (the received date first, so the costly body
/// test only runs on recent messages), look at no more than `cap` matches per mailbox, and fetch details only for the
/// messages returned. Messages are addressed by mailbox and Message-ID header, which stay the same while the message
/// stays where it is.
enum MailScripts {
    /// Errors the scripts raise themselves (AppleScript error numbers).
    enum Failure: Int {
        case noAccounts = 6000
        case messageGone = 6001
        case notSent = 6002
    }

    static let tell = "tell application id \"com.apple.mail\""
    /// The inboxes' unread count: Mail keeps it, so it answers at once.
    static let unreadCount = """
    on run
    	\(tell)
    		return unread count of inbox
    	end tell
    end run
    """

    static let requireAccounts = "if (count of accounts) is 0 then error \"Mail has no accounts\" number \(Failure.noAccounts.rawValue)"

    /// The caller's values, each in a variable set at the start of the run handler.
    struct Values {
        private(set) var lines: [String] = []

        /// The variable holding `text`.
        mutating func add(_ text: String) -> String {
            let name = "v\(lines.count + 1)"
            lines.append("set \(name) to \(AppleScriptLiteral.string(text))")
            return name
        }

        var prelude: String { lines.joined(separator: "\n\t") }
    }

    static func account(_ key: MailAccountKey, _ values: inout Values) -> String {
        switch key {
        case .id(let id): return "account id \(values.add(id))"
        case .name(let name): return "account \(values.add(name))"
        }
    }

    /// `mailbox v2 of mailbox v1 of account id v3` for ["[Gmail]", "All Mail"]: the mailbox as Mail named it.
    static func mailbox(_ box: MailboxRef, _ values: inout Values) -> String {
        let names = box.path.map { values.add($0) }
        return (names.reversed().map { "mailbox \($0)" } + [account(box.account, &values)]).joined(separator: " of ")
    }

    /// The message in its mailbox as `m`, or error 6001 when it is no longer there.
    static func find(_ id: MailMessageID, _ values: inout Values) -> String {
        let box = mailbox(id.mailbox, &values)
        let messageID = values.add(id.messageID)
        return """
        set hits to (messages of \(box) whose message id is \(messageID))
        		if (count of hits) is 0 then error "No such message" number \(Failure.messageGone.rawValue)
        		set m to item 1 of hits
        """
    }

    // MARK: Accounts

    /// Each account: its reference, name, addresses, whether it is on, the full name it sends as, and its mailboxes
    /// (and theirs, one level down) as references.
    static let accounts = """
    on run
    	\(tell)
    		set out to {}
    		set accountList to every account
    		repeat with a in accountList
    			set acct to contents of a
    			set boxes to every mailbox of acct
    			set kids to {}
    			repeat with mb in boxes
    				try
    					set kids to kids & (every mailbox of (contents of mb))
    				end try
    			end repeat
    			set accountAddresses to {}
    			try
    				set accountAddresses to email addresses of acct
    			end try
    			set accountFullName to missing value
    			try
    				set accountFullName to full name of acct
    			end try
    			set accountEnabled to true
    			try
    				set accountEnabled to enabled of acct
    			end try
    			set end of out to {acct, name of acct, accountAddresses, accountEnabled, accountFullName, boxes, kids}
    		end repeat
    		return out
    	end tell
    end run
    """

    // MARK: Search

    /// Matches received from `cutoffSeconds` ago, at most `cap` per mailbox; when more than the limit match, the
    /// newest are chosen by date received. Answers {summaries, more}.
    static func search(_ search: MailSearch, cutoffSeconds: Int, cap: Int) -> String {
        var values = Values()
        var tests = ["date received ≥ cutoff"]
        if search.unreadOnly { tests.append("read status is false") }
        if let query = search.query?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty {
            let text = values.add(query)
            tests.append("(sender contains \(text) or subject contains \(text) or content contains \(text))")
        }
        let test = tests.joined(separator: " and ")
        let boxes = search.mailboxes.isEmpty ? ["inbox"] : search.mailboxes.map { mailbox($0, &values) }
        let gather = boxes.map { box in
            """
            		set hits to (messages of \(box) whose \(test))
            		if (count of hits) > \(cap) then
            			set hits to items 1 thru \(cap) of hits
            			set more to true
            		end if
            		set found to found & hits
            """
        }.joined(separator: "\n")
        let limit = max(1, search.limit)
        return """
        on run
        	\(values.prelude)
        	set cutoff to (current date) - \(max(0, cutoffSeconds))
        	\(tell)
        		\(requireAccounts)
        		set found to {}
        		set more to false
        \(gather)
        		set chosen to found
        		set total to count of found
        		if total > \(limit) then
        			set more to true
        			set stamps to {}
        			repeat with m in found
        				set end of stamps to date received of (contents of m)
        			end repeat
        			set chosen to {}
        			repeat \(limit) times
        				set best to 0
        				repeat with i from 1 to total
        					set stamp to item i of stamps
        					if stamp is not missing value then
        						if best is 0 then
        							set best to i
        						else if stamp > (item best of stamps) then
        							set best to i
        						end if
        					end if
        				end repeat
        				if best is 0 then exit repeat
        				set end of chosen to item best of found
        				set item best of stamps to missing value
        			end repeat
        		end if
        		set out to {}
        		repeat with m in chosen
        			set end of out to my summary(contents of m, \(max(0, search.snippetLength)))
        		end repeat
        		return {out, more}
        	end tell
        end run

        \(summaryHandler)
        """
    }

    /// {mailbox reference, account name, mailbox name, Message-ID, date received, sender, to addresses, subject,
    /// read status, start of the body}.
    static let summaryHandler = """
    on summary(m, previewLength)
    	set preview to ""
    	\(tell)
    		set box to mailbox of m
    		set accountName to missing value
    		set boxName to missing value
    		try
    			set boxName to name of box
    			set accountName to name of account of box
    		end try
    		set toAddresses to {}
    		try
    			set toAddresses to address of every to recipient of m
    		end try
    		if previewLength > 0 then
    			try
    				set preview to content of m
    			end try
    		end if
    		set fields to {box, accountName, boxName, message id of m, date received of m, sender of m, toAddresses, subject of m, read status of m}
    	end tell
    	if preview is missing value then set preview to ""
    	if (length of preview) > previewLength then set preview to text 1 thru previewLength of preview
    	return fields & {preview}
    end summary
    """

    // MARK: One message

    /// {account name, sender, to names, to addresses, cc names, cc addresses, reply-to, subject, date received,
    /// read status, body, attachment names, types and sizes}.
    static func read(_ id: MailMessageID, body: Bool) -> String {
        var values = Values()
        let find = find(id, &values)
        return """
        on run
        	\(values.prelude)
        	\(tell)
        		\(find)
        		set toNames to {}
        		set toAddresses to {}
        		try
        			set toNames to name of every to recipient of m
        			set toAddresses to address of every to recipient of m
        		end try
        		set ccNames to {}
        		set ccAddresses to {}
        		try
        			set ccNames to name of every cc recipient of m
        			set ccAddresses to address of every cc recipient of m
        		end try
        		set replyAddress to missing value
        		try
        			set replyAddress to reply to of m
        		end try
        		set attachmentNames to {}
        		set attachmentTypes to {}
        		set attachmentSizes to {}
        		try
        			set attachmentNames to name of every mail attachment of m
        			set attachmentTypes to MIME type of every mail attachment of m
        			set attachmentSizes to file size of every mail attachment of m
        		end try
        		set accountName to missing value
        		try
        			set accountName to name of account of mailbox of m
        		end try
        		set bodyText to ""
        		\(body ? "try\n\t\t\tset bodyText to content of m\n\t\tend try" : "")
        		return {accountName, sender of m, toNames, toAddresses, ccNames, ccAddresses, replyAddress, subject of m, date received of m, read status of m, bodyText, attachmentNames, attachmentTypes, attachmentSizes}
        	end tell
        end run
        """
    }

    // MARK: Writing

    /// Sends the message, or saves it to Drafts (hidden: no window opens).
    static func finish(_ name: String, send: Bool) -> String {
        send ? "if not (send \(name)) then error \"Mail did not send the message\" number \(Failure.notSent.rawValue)"
            : "save \(name)\n\t\tclose \(name) saving yes"
    }

    static func compose(_ mail: OutgoingMail, send: Bool) -> String {
        var values = Values()
        let subject = values.add(mail.subject), body = values.add(mail.body)
        var lines = ["set m to make new outgoing message with properties {subject:\(subject), content:\(body), visible:false}"]
        if let sender = mail.sender { lines.append("set sender of m to \(values.add(sender))") }
        for (kind, addresses) in [("to", mail.to), ("cc", mail.cc), ("bcc", mail.bcc)] {
            for address in addresses {
                var properties = "address:\(values.add(address.address))"
                if let name = address.name, !name.isEmpty { properties += ", name:\(values.add(name))" }
                lines.append("make new \(kind) recipient at end of \(kind) recipients of m with properties {\(properties)}")
            }
        }
        lines.append(finish("m", send: send))
        return """
        on run
        	\(values.prelude)
        	\(tell)
        		\(requireAccounts)
        		\(lines.joined(separator: "\n\t\t"))
        		return true
        	end tell
        end run
        """
    }

    /// A reply from the account the message came to. Its body is only `body`: the original is not quoted.
    static func reply(to id: MailMessageID, body: String, replyAll: Bool, send: Bool) -> String {
        var values = Values()
        let find = find(id, &values)
        let text = values.add(body)
        return """
        on run
        	\(values.prelude)
        	\(tell)
        		\(find)
        		set r to reply m opening window false reply to all \(replyAll)
        		set content of r to \(text)
        		\(finish("r", send: send))
        		return true
        	end tell
        end run
        """
    }

    // MARK: Reading answers

    /// A mailbox from a reference Mail returned (as `DescriptorConverter` writes it: {"specifier", "path"}), or nil
    /// when it isn't one. The path's first step is the account; the steps after it, up to a message, the mailbox.
    static func mailbox(from value: JSONValue?) -> MailboxRef? {
        guard let steps = value?["path"]?.arrayValue, steps.count >= 2, let key = accountKey(steps[0]) else { return nil }
        var path: [String] = []
        for step in steps.dropFirst() {
            if label(step).contains("message") || label(step).contains("mssg") { break }
            guard let name = step["name"]?.stringValue else { return nil }
            path.append(name)
        }
        return path.isEmpty ? nil : MailboxRef(account: key, path: path)
    }

    static func accountKey(from value: JSONValue?) -> MailAccountKey? {
        guard let steps = value?["path"]?.arrayValue, let first = steps.first else { return nil }
        return accountKey(first)
    }

    static func accountKey(_ step: JSONValue) -> MailAccountKey? {
        let label = label(step)
        guard !label.contains("mailbox"), !label.contains("mbx") else { return nil }
        if let id = step["id"]?.stringValue { return .id(id) }
        if let name = step["name"]?.stringValue { return .name(name) }
        return nil
    }

    static func label(_ step: JSONValue) -> String { step["class"]?.stringValue?.lowercased() ?? "" }

    static func accounts(from value: JSONValue) -> [MailAccount] {
        (value.arrayValue ?? []).compactMap { item in
            guard let fields = item.arrayValue, fields.count >= 7, let name = fields[1].stringValue else { return nil }
            let key = accountKey(from: fields[0]) ?? .name(name)
            var seen = Set<String>()
            let boxes = ((fields[5].arrayValue ?? []) + (fields[6].arrayValue ?? [])).compactMap { mailbox(from: $0) }
                .filter { seen.insert($0.name.lowercased()).inserted }
            return MailAccount(key: key, name: name, addresses: strings(fields[2]), fullName: fields[4].stringValue,
                               enabled: fields[3].boolValue ?? true, mailboxes: boxes)
        }
    }

    static func envelope(from value: JSONValue, snippetLength: Int) -> MailEnvelope? {
        guard let fields = value.arrayValue, fields.count >= 10, let messageID = fields[3].stringValue else { return nil }
        let accountName = fields[1].stringValue ?? ""
        guard let box = mailbox(from: fields[0]) ?? fields[2].stringValue.map({ MailboxRef(account: .name(accountName), path: [$0]) }) else { return nil }
        return MailEnvelope(id: MailMessageID(mailbox: box, messageID: messageID), account: accountName, from: fields[5].stringValue ?? "",
                            to: strings(fields[6]), subject: fields[7].stringValue ?? "", date: date(fields[4]),
                            unread: !(fields[8].boolValue ?? true), snippet: snippet(fields[9].stringValue ?? "", snippetLength))
    }

    static func message(from value: JSONValue, id: MailMessageID, bodyLimit: Int) -> MailMessage? {
        guard let fields = value.arrayValue, fields.count >= 14 else { return nil }
        let body = plain(fields[10].stringValue ?? "")
        let cut = bodyLimit > 0 && body.count > bodyLimit
        let names = fields[11].arrayValue ?? [], types = fields[12].arrayValue ?? [], sizes = fields[13].arrayValue ?? []
        let attachments = names.indices.compactMap { index -> MailAttachment? in
            guard let name = names[index].stringValue else { return nil }
            return MailAttachment(name: name, type: types.indices.contains(index) ? types[index].stringValue : nil,
                                  size: sizes.indices.contains(index) ? sizes[index].intValue : nil)
        }
        return MailMessage(id: id, account: fields[0].stringValue ?? "", from: fields[1].stringValue ?? "",
                           to: people(fields[2], fields[3]), cc: people(fields[4], fields[5]), replyTo: fields[6].stringValue,
                           subject: fields[7].stringValue ?? "", date: date(fields[8]), unread: !(fields[9].boolValue ?? true),
                           body: bodyLimit > 0 ? (cut ? String(body.prefix(bodyLimit)) : body) : "", bodyLength: cut ? body.count : nil,
                           attachments: attachments)
    }

    /// "Sam Lee <sam@example.com>" from parallel name and address lists.
    static func people(_ names: JSONValue, _ addresses: JSONValue) -> [String] {
        let names = names.arrayValue ?? []
        return (addresses.arrayValue ?? []).enumerated().compactMap { index, value in
            guard let address = value.stringValue else { return nil }
            let name = names.indices.contains(index) ? names[index].stringValue ?? "" : ""
            return name.isEmpty || name == address ? address : "\(name) <\(address)>"
        }
    }

    static func strings(_ value: JSONValue) -> [String] {
        value.arrayValue?.compactMap(\.stringValue) ?? value.stringValue.map { [$0] } ?? []
    }

    static func date(_ value: JSONValue) -> Date? {
        value.stringValue.flatMap { ISO8601DateFormatter().date(from: $0) }
    }

    /// Mail's text with its line endings made plain.
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// The start of a body on one line.
    static func snippet(_ text: String, _ limit: Int) -> String {
        let line = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return line.count > limit ? String(line.prefix(limit)) : line
    }
}
