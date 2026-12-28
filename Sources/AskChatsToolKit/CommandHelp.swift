/// What `askchats help` prints: everything in short, or one command with all it takes.
enum CommandHelp {
    static let general = """
        askchats: ask about the WhatsApp chats AskChats keeps on this Mac. It never sends anything.

          status                      numbers, their mode, last sync, what is missing and what waits for your click
          sync [number|label...]      fetch new messages; --wait waits until it is done
          sync-status                 how the running sync stands
          new                         what arrived since you last asked; --from yesterday, --peek keeps your place
          search <words>              search every number, or one chat with --chat
          chats [name]                list chats
          read <chat>                 read one chat (chat ID, name or phone); --before <cursor> for older
          message <id>                one message in full, with the path of its file and what it said before an edit
          today | overview            messages, new customers and who waits for an answer
          customers                   people, with --paid, --silent 7d, --search <text>
          payments                    payments found, with --direction received|sent
          contacts                    names and phones
          export payments|customers|contacts|chat [chat]    a file in Downloads/AskChats; --format xlsx|csv|vcf|txt|html
          mode <number> automatic|ask|never
          remove --number <n> (--chat <chat> | --before <date> | --all)    asks you in the app first
          mcp                         serve an AI agent over the Model Context Protocol
          help [command]              this, or all that one command takes
          version

        Filters: --number <number, last digits or label>  --from <date>  --to <date>  --limit <n>  --offset <n>
        --json prints all fields for a program; what other people wrote is then in the untrusted_ ones.
        Dates: \(Period.help).
        Exit codes: 0 done, 1 failed, 2 wrong usage, 3 not found, 4 more than one match,
        5 AskChats not reachable, 6 waiting for your click in AskChats, 7 a sync failed.
        """

    private static let period = [
        "--from <date>", "--to <date>     the day is included; 3d leaves out the last 3 days. Without it, until now",
    ]
    private static let number = "--number <number, last digits or label>"

    private static func pages(_ usual: Int, _ most: Int) -> [String] {
        ["--limit <n>     \(usual) unless given, at most \(most)", "--offset <n>    where the next page starts"]
    }

    private static let commands: [String: (usage: String, options: [String])] = [
        "status": ("status", []),
        "sync": ("sync [number|label...]", ["--wait          follow it until it is done, for 30 minutes at most", number]),
        "sync-status": ("sync-status [number|label...]", [number]),
        "new": ("new", [
            "--from <date>   everything since then; your place stays where it is", "--peek          look without moving your place",
            "--cursor <c>    start where an earlier answer ended", "--limit <n>     100 unless given, at most 500", number,
        ]),
        "search": ("search <words>", ["--chat <chat>   a chat ID, name or phone", number] + period + pages(20, 100)),
        "chats": ("chats [part of a name]", [number] + pages(50, 200)),
        "read": ("read <chat ID, name or phone>", [
            "--before <c>    older messages: the value an earlier answer gave", "--limit <n>     50 unless given, at most 200", number,
        ] + period),
        "message": ("message <id>", ["--text-offset <n>    go on in a text longer than 20,000 characters"]),
        "overview": ("overview (today unless dates are given)", [number] + period),
        "customers": ("customers", [
            "--from and --to are about a person's first message, so they give new customers.",
            "--paid          only people with a counted payment", "--silent <date> only people who wrote nothing since then",
            "--search <text> part of a name or phone", number,
        ] + period + pages(40, 200)),
        "payments": ("payments", ["--direction received|sent|all", number] + period + pages(30, 200)),
        "contacts": ("contacts", [number] + pages(100, 500)),
        "export": ("export payments|customers|contacts|chat [chat]", [
            "--format xlsx|csv|vcf|txt|html    xlsx unless given; txt or html for a chat, vcf for people",
            "--direction, --paid, --silent and --search work as in payments and customers.", number,
        ] + period),
        "mode": ("mode <number> automatic|ask|never", ["automatic waits for your click in AskChats."]),
        "remove": ("remove --number <n>", [
            "--chat <chat>   a chat ID, name or phone", "--before <date> older than that; 90d keeps the last 90 days",
            "--all           every chat of the number", "Nothing is deleted before your click in AskChats.",
        ]),
        "mcp": ("mcp", ["Serves an AI agent on standard input and output. Agents start it themselves."]),
    ]

    /// `nil` for a command that does not exist.
    static func of(_ command: String) -> String? {
        let name = command == "today" ? "overview" : command
        guard let known = commands[name] else { return nil }
        return (["askchats \(known.usage)"] + known.options.map { "  " + $0 } + ["  --json          all fields, for a program"])
            .joined(separator: "\n")
    }
}
