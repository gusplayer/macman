import Foundation

// Orders in English (VoiceEnglish.swift) and the language of the texts (L10n.swift).

func englishTests() {
    func s(_ id: String, _ project: String, _ title: String? = nil) -> LiveSession {
        var x = LiveSession(pid: 1, sessionId: id, cwd: "/x/" + project, status: "idle", waitingFor: nil, statusUpdatedAt: nil, entrypoint: nil); x.name = title; return x
    }
    let open = [s("a", "netadmin"), s("b", "orders-backend"), s("c", "mac-care"), s("d", "dovely")]
    let code = ["/x/netadmin", "/x/panel-ventas2", "/x/app", "/x/acme-product-bot"].map { CodeProject(path: $0) }
    let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 15, minute: 10))!
    let orders: [(String, VoiceOrder)] = [
        ("Turn on meeting mode.", .profile(.meeting)), ("Hey Macman, switch to the battery profile, please", .profile(.battery)), ("coding mode", .profile(.coding)), ("Go back to normal mode", .profile(.normal)),
        ("Exit meeting mode", .profile(.normal)), ("I'm in a meeting", .profile(.meeting)), ("The meeting is over", .profile(.normal)), ("Set low power mode", .profile(.battery)),
        ("Keep the Mac awake for one hour", .awake(3600)), ("Keep my Mac awake for two and a half hours", .awake(9000)), ("keep it awake for half an hour", .awake(1800)), ("Keep the Mac awake", .awake(3600)),
        ("Don't let the computer sleep for 45 minutes", .awake(2700)), ("Don't let the screen turn off", .awake(3600)), ("Stay awake until I tell you", .awake(nil)), ("Keep it awake all night", .awake(nil)),
        ("Stop the Mac from sleeping for three hours", .awake(10800)), ("Keep the Mac awake for an hour and a half", .awake(5400)), ("Keep the Mac awake for thirty-five minutes", .awake(2100)),
        ("Keep the Mac awake for 1.5 hours", .awake(5400)), ("Keep the Mac awake for a hundred and twenty minutes", .awake(7200)), ("Keep the Mac awake for a couple of hours", .awake(7200)),
        ("Keep the Mac awake for three quarters of an hour", .awake(2700)), ("Keep the Mac awake for 1 hour 30 minutes", .awake(5400)), ("Keep the Mac awake for one hour and fifteen minutes", .awake(4500)),
        ("Keep the Mac awake for a few hours", .awakeHowLong), ("Keep the Mac awake until tomorrow", .awakeHowLong), ("Keep the Mac awake until netadmin finishes", .awakeHowLong),
        // it is 15:10
        ("Keep the Mac awake until five", .awake(6600)), ("Keep the Mac awake until 5:30", .awake(8400)), ("Keep the Mac awake until half past five", .awake(8400)), ("Keep the Mac awake until a quarter to six", .awake(9300)),
        ("Keep the Mac awake until 3 p.m.", .awake(85800)), ("Keep the Mac awake until eight in the morning", .awake(60600)), ("Don't let it sleep until midnight", .awake(31800)), ("Keep the Mac awake until nine twenty-five pm", .awake(22500)),
        ("It can sleep now", .awakeOff), ("Stop keeping the Mac awake", .awakeOff), ("Let the Mac sleep", .awakeOff), ("You don't need to keep it awake", .awakeOff),
        ("Take me to netadmin", .session("a")), ("Take me to net admin.", .session("a")), ("Go to the orders backend session", .session("b")), ("open mac care", .session("c")), ("Take me to yet admin", .session("a")),
        ("Dovely", .session("d")), ("Take me to the session that's waiting for me", .waitingSession),
        ("Open the ports", .ports), ("Show me the memory", .page(.memory)), ("Open settings", .section(.settings)), ("show the sessions", .page(.sessions)),
        ("Scan my Mac", .scan), ("Run a scan", .scan), ("Do a full scan of the computer", .scan), ("Check my Mac", .scan), ("What should I improve on my Mac?", .scan), ("Review the pull request", .ask), ("Check why it is slow", .ask),
        ("Free up space", .clean), ("Clean the disk", .clean), ("Delete the cache", .clean), ("Free up memory", .page(.memory)), ("Close the sleeping sessions", .closeIdle),
        ("Shut down the Mac", .power(.shutDown)), ("Turn off the computer", .power(.shutDown)), ("Restart the Mac now", .power(.restart)), ("Put the Mac to sleep", .power(.sleep)),
        ("Close Slack", .quit("Slack")), ("Quit the Google Chrome app", .quit("Google Chrome")), ("Close Brave", .quit("Brave Browser")), ("Close the netadmin session", .closeSession("a")),
        ("How much memory is left?", .status(.memory)), ("How much free disk space do I have", .status(.disk)), ("How is the Mac doing?", .status(.all)), ("How's the battery?", .status(.battery)),
        ("How many Claude sessions are open?", .status(.sessions)), ("How many Codex sessions do I have?", .ask),
        ("What can you do?", .help), ("Cancel", .nothing), ("Never mind", .nothing), ("", .nothing), ("Please", .nothing), ("Yes", .yes), ("Do it", .yes), ("No", .nothing), ("Undo that", .undo), ("Thank you", .nothing),
        // questions, and things that only sound like an order
        ("Why is my Mac slow?", .ask), ("Why doesn't the Mac turn off?", .ask), ("How much memory does Docker use?", .ask), ("What happens if I shut down the Mac?", .ask), ("Turn off the server on port 3000", .ask),
        ("Turn off the music", .ask), ("Restart Docker", .ask), ("Delete the netadmin project", .ask), ("Close everything", .ask), ("Close it", .ask), ("Turn off dark mode", .ask), ("Don't shut down the Mac", .ask),
        ("Put the battery on the left", .ask), ("Don't turn off the server", .ask), ("When netadmin finishes shut down the Mac", .ask), ("Clean the dovely project", .ask), ("Take me to a project that does not exist", .ask),
    ]
    for (said, want) in orders {
        let got = VoiceOrder.parse(said, sessions: open, apps: ["Macman", "Slack", "Google Chrome", "Warp", "Brave Browser"], language: "en", now: now)
        check(got == want, "«\(said)» → \(got), no \(want)")
    }
    let tasks: [(String, VoiceOrder?)] = [
        ("Tell Dovely to run the tests.", .tell(["d"], "Run the tests.")), ("Hey Macman, tell the dovely session not to touch the “Back” button.", .tell(["d"], "Not to touch the “Back” button.")),
        ("Ask yet admin to review the latest errors", .tell(["a"], "Review the latest errors")), ("tell the project mac care to go on", .tell(["c"], "Go on")), ("Tell orders backend: push the changes", .tell(["b"], "Push the changes")),
        ("Ask dovely what is missing", .tell(["d"], "What is missing")), ("Tell it to use the new branch", .tell([], "Use the new branch")), ("Tell Claude to commit", .tell([], "Commit")),
        ("Tell dovely that the build is broken", .tell(["d"], "The build is broken")), ("Tell panel ventas 2 to update the dependencies", .start("/x/panel-ventas2", "Update the dependencies")), ("Tell dovely /clear", .tell(["d"], "Clear")),
        ("Tell John to call me", .noSuchPlace("john")), ("Open Claude in netadmin and review yesterday's errors", .start("/x/netadmin", "Review yesterday's errors")), ("Start a new session in the app", .start("/x/app", "")),
        ("Open a Claude session in acme product bot to review the README", .start("/x/acme-product-bot", "Review the README")), ("New session in dovely, fix the login", .start("/x/dovely", "Fix the login")),
        ("Open a new session", .start(nil, "")), ("Open Claude in the ghost project", .noSuchPlace("ghost project")), ("Open Claude and fix the login", .start(nil, "Fix the login")),
        ("Open the dovely session", nil), ("Open Claude", nil), ("Tell the Mac to stay awake", nil), ("Ask Claude why it is slow", nil), ("Send an email to John", nil), ("Tell me how much memory is left", nil),
        ("Ask why the Mac is slow", nil), ("Take me to dovely", nil), ("Tell dovely", nil), ("Open the ports", nil)]
    for (said, want) in tasks {
        let got = SpokenTask.english(said, sessions: open, projects: code)
        check(got == want, "«\(said)» → \(String(describing: got)), no \(String(describing: want))")
    }

    // the language: the first of the user's list that Macman speaks; English for everybody else
    check(L10n.match(["es-MX", "en-US"]) == "es" && L10n.match(["en-GB", "es"]) == "en" && L10n.match(["fr-FR", "es-ES"]) == "es" && L10n.match(["ja", "de"]) == "en" && L10n.match([]) == "en" && L10n.match(["est"]) == "en", "el idioma")
    check(L("Hace \(3) días de \("x%@y")") == "Hace 3 días de x%@y", "sin traducción, el texto del código")
    check(L10n.fill("%2$@ of %1$@", ["a", "b"]) == "b of a" && L10n.fill("%@: %@ 100%", ["a", "%@"]) == "a: %@ 100%" && L10n.fill("%.1f of %.0f", []) == "%.1f of %.0f", "los datos dentro del texto")
}
