import datetime as dt
import json
import os
import tempfile
import time
import unittest
import unittest.mock

from helpers import assistant, write_jsonl
import agents


class TranscriptParsing(unittest.TestCase):
    def test_one_message_counted_once_with_its_final_usage(self):
        # Claude Code writes one line per content block with the same message id
        p = write_jsonl(os.path.join(agents.STATE, "t", "a.jsonl"), [
            assistant("m1", "claude-opus-5-5", "2026-10-21T10:00:00Z", input_tokens=10, output_tokens=1),
            assistant("m1", "claude-opus-5-5", "2026-10-21T10:00:01Z", input_tokens=10, output_tokens=50),
            assistant("m2", "claude-opus-5-5", "2026-10-21T10:05:00Z", output_tokens=5,
                      cache_creation_input_tokens=1000, cache_creation={"ephemeral_1h_input_tokens": 400}),
        ])
        scan = agents.scan_claude_file(p)
        totals = [sum(b[i] for b in scan["buckets"].values()) for i in range(6)]
        self.assertEqual(totals, [10, 55, 0, 600, 400, 2])   # input, output, read, write5m, write1h, messages
        self.assertEqual(scan["cwd"], "/tmp/proj")

    def test_synthetic_and_usage_less_lines_are_ignored(self):
        p = write_jsonl(os.path.join(agents.STATE, "t", "b.jsonl"), [
            {"type": "user", "message": {"role": "user", "content": "hola"}},
            assistant("x", "<synthetic>", "2026-10-21T10:00:00Z", output_tokens=99),
        ])
        self.assertEqual(agents.scan_claude_file(p)["buckets"], {})

    def test_codex_repeated_token_events_count_once(self):
        ev = {"type": "event_msg", "timestamp": "2026-10-21T10:00:00Z",
              "payload": {"type": "token_count", "info": {"total_token_usage": {"total_tokens": 100},
                                                          "last_token_usage": {"input_tokens": 80, "cached_input_tokens": 30, "output_tokens": 20}}}}
        p = write_jsonl(os.path.join(agents.STATE, "t", "c.jsonl"), [
            {"type": "session_meta", "payload": {"cwd": "/tmp/repo"}},
            {"type": "turn_context", "payload": {"model": "gpt-5.5"}},
            ev, ev,
        ])
        scan = agents.scan_codex_file(p)
        self.assertEqual(scan["cwd"], "/tmp/repo")
        (key, b), = scan["buckets"].items()
        self.assertTrue(key.endswith("|gpt-5.5"))
        self.assertEqual(b[:3] + [b[5]], [50, 20, 30, 1])


class Pricing(unittest.TestCase):
    def test_longest_prefix_and_dated_ids(self):
        self.assertAlmostEqual(agents.cost([1_000_000, 0, 0, 0, 0, 1], "claude-opus-5-5-20260101"), 4.0)
        self.assertAlmostEqual(agents.cost([0, 1_000_000, 0, 0, 0, 1], "claude-sonnet-5-5"), 10.0)

    def test_cache_prices(self):
        # Opus 5.5 cache read is listed at $0.20; 5m write = 1.25x input, 1h write = 2x input
        self.assertAlmostEqual(agents.cost([0, 0, 1_000_000, 1_000_000, 1_000_000, 1], "claude-opus-5-5"), 0.20 + 5.0 + 8.0)

    def test_unknown_model_costs_nothing(self):
        self.assertEqual(agents.cost([1_000_000, 1_000_000, 0, 0, 0, 1], "some-future-model"), 0.0)

    def test_current_models_have_their_own_price(self):
        for model, inp, out, read in (("claude-opus-5-6", 4, 20, 0.20), ("claude-sonnet-5-6", 2, 10, 0.10),
                                      ("claude-sonnet-5-5", 2, 10, 0.10), ("claude-fable-5-2", 8, 40, 0.20),
                                      ("claude-opus-5", 5, 25, 0.50), ("claude-opus-5-6[1m]", 4, 20, 0.20)):
            p = agents.price_for(model)
            self.assertEqual((p["input"], p["output"], round(p["cache_read"], 3), p["estimated"]), (inp, out, read, False), model)

    def test_a_newer_model_gets_its_family_price_marked_as_estimated(self):
        p = agents.price_for("claude-opus-9-1")
        self.assertTrue(p["estimated"])
        self.assertEqual(p["input"], agents.price_for("claude-opus-5-6")["input"])     # the newest Opus, not a prefix


    def test_fast_mode_and_long_prompts_have_their_own_price(self):
        mill = [1_000_000, 1_000_000, 1_000_000, 1_000_000, 1_000_000, 1]
        for model, usage, usd in (
                ("claude-opus-5-5", {"speed": "fast"}, 8 + 40 + 0.40 + 10 + 16),
                ("claude-opus-5-5", {"speed": "standard"}, 4 + 20 + 0.20 + 5 + 8),
                ("claude-haiku-5-5", {"input_tokens": 1, "cache_read_input_tokens": 100_000}, 0.5 + 2.5 + 0.05 + 0.625 + 1),
                ("claude-haiku-5-5", {"input_tokens": 100_000}, 0.1 + 0.5 + 0.01 + 0.125 + 0.2),
                ("claude-opus-5-6", {"input_tokens": 900_000}, 4 + 20 + 0.20 + 5 + 8)):
            self.assertAlmostEqual(agents.cost(mill, agents.price_key(model, usage)), usd, msg=model)
        self.assertTrue(agents.price_for("claude-sonnet-5-6#fast")["estimated"])       # no listed price


class Index(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        saved = (agents.CONFIG_DIRS, agents.CODEX_DIR, agents.CACHE_FILE)
        self.addCleanup(lambda: (setattr(agents, "CONFIG_DIRS", saved[0]), setattr(agents, "CODEX_DIR", saved[1]),
                                 setattr(agents, "CACHE_FILE", saved[2])))
        self.cfg = os.path.join(self.tmp.name, ".claude")
        agents.CONFIG_DIRS, agents.CODEX_DIR = [self.cfg], os.path.join(self.tmp.name, "codex")
        agents.CACHE_FILE = os.path.join(self.tmp.name, "cache.json")

    def test_workflow_subagents_count_for_their_session(self):
        ts = "2026-12-28T10:00:00Z"
        base = os.path.join(self.cfg, "projects", "p", "SID")
        write_jsonl(base + ".jsonl", [assistant("a", "claude-opus-5-6", ts, output_tokens=1)])
        write_jsonl(base + "/subagents/agent-1.jsonl", [assistant("b", "claude-opus-5-6", ts, output_tokens=2)])
        write_jsonl(base + "/subagents/workflows/wf_1/agent-2.jsonl", [assistant("c", "claude-opus-5-6", ts, output_tokens=4)])
        write_jsonl(base + "/subagents/workflows/wf_1/journal.jsonl", [assistant("d", "claude-opus-5-6", ts, output_tokens=8)])
        index = agents.load_index()
        self.assertEqual({e["session"] for e in index.values()}, {"SID"})
        self.assertEqual(agents.session_usage(index, "SID")["tokens"], 7)

    def test_messages_copied_by_a_resumed_session_are_paid_once(self):
        ts, folder = "2026-12-28T10:00:00Z", os.path.join(self.cfg, "projects", "p")
        msg = lambda i, n: assistant(i, "claude-opus-5-6", ts, output_tokens=n)
        first = write_jsonl(os.path.join(folder, "OLD.jsonl"), [msg("a", 1), msg("b", 2)])
        time.sleep(0.02)        # the older one keeps them, whatever its name
        write_jsonl(os.path.join(folder, "NEW.jsonl"), [msg("a", 1), msg("b", 2), msg("c", 4)])
        tokens = lambda: {s: agents.session_usage(agents.load_index(), s)["tokens"] for s in ("OLD", "NEW")}
        self.assertEqual(tokens(), {"OLD": 3, "NEW": 4})
        self.assertEqual(tokens(), {"OLD": 3, "NEW": 4})        # from the cache too
        os.remove(first)
        self.assertEqual(tokens(), {"OLD": 0, "NEW": 7})        # nobody else has them now

    def test_fast_messages_stay_under_their_model(self):
        p = os.path.join(self.cfg, "projects", "p", "S.jsonl")
        ts = dt.datetime.now(dt.timezone.utc).isoformat()
        write_jsonl(p, [assistant("a", "claude-opus-5-5", ts, output_tokens=1_000_000, speed="fast"),
                        assistant("b", "claude-opus-5-5", ts, output_tokens=1_000_000)])
        data = agents.usage_data(1, agents.load_index())
        self.assertEqual({m: round(r["usd"], 2) for m, r in data["by_model"].items()}, {"claude-opus-5-5": 60.0})
        self.assertEqual(agents.session_usage(agents.load_index(), "S")["model"], "claude-opus-5-5")

    def test_cache_is_written_only_when_something_changed(self):
        p = write_jsonl(os.path.join(self.cfg, "projects", "p", "S.jsonl"), [assistant("a", "claude-opus-5-6", "2026-12-28T10:00:00Z", output_tokens=1)])
        agents.load_index()
        os.utime(agents.CACHE_FILE, (1, 1))
        agents.load_index()
        self.assertEqual(os.path.getmtime(agents.CACHE_FILE), 1)
        os.remove(p)
        self.assertEqual(agents.load_index(), {})
        self.assertNotEqual(os.path.getmtime(agents.CACHE_FILE), 1)

    def entry(self, when, tokens=1000):
        return {"x": {"tool": "claude", "account": "a", "cwd": "/tmp/p", "session": "s", "last_ts": when,
                      "buckets": {"%d|claude-opus-5-6" % (when // 3600): [tokens, 0, 0, 0, 0, 1]}}}

    def test_days_are_whole_and_empty_ones_are_there(self):
        today = dt.date.today()
        first = dt.datetime.combine(today - dt.timedelta(days=6), dt.time()).timestamp()
        data = agents.usage_data(7, self.entry(first))
        self.assertEqual(list(data["by_day"]), [str(today - dt.timedelta(days=n)) for n in range(6, -1, -1)])
        self.assertEqual([d["tokens"] for d in data["by_day"].values()], [1000, 0, 0, 0, 0, 0, 0])
        self.assertEqual(sum(d["tokens"] for d in agents.usage_data(7, self.entry(first - 3600))["by_day"].values()), 0)

    def test_first_hour_of_a_window_counts_in_proportion(self):
        now = 1_000_000 * 3600 + 900          # a quarter past: 3/4 of the first hour is inside
        saved, agents.time.time = agents.time.time, lambda: now
        try:
            self.assertEqual(agents.window(self.entry(now - 5 * 3600), 5)["tokens"], 750)
        finally:
            agents.time.time = saved


class SessionState(unittest.TestCase):
    def reg(self, **kw):
        return agents.registry_state(dict({"status": "idle", "startedAt": 1000_000, "statusUpdatedAt": 2000_000}, **kw), 1000)

    def test_what_claude_code_says_wins_over_the_guess(self):
        waiting = self.reg(status="waiting", waitingFor="input needed")
        self.assertEqual(waiting["for"], "input needed")
        self.assertEqual(agents.session_status(waiting, 9 * 3600, 0, False), ("esperando", True))
        self.assertEqual(agents.session_status(self.reg(status="busy"), 9 * 3600, 0, False), ("trabajando", False))
        self.assertEqual(agents.session_status(self.reg(), 10, 50, False), ("esperando", False))
        self.assertTrue(agents.session_status(self.reg(), 4 * 3600, 0, False)[0].startswith("inactiva"))
        self.assertEqual(agents.session_status(waiting, 0, 0, True), ("en pausa", False))

    def test_remote_control_is_not_an_idle_session(self):
        self.assertTrue(agents.is_remote_control("claude remote-control --permission-mode bypassPermissions"))
        for a in ("claude", "claude --resume x", "claude fix remote-control", "claude -p remote-control"):
            self.assertFalse(agents.is_remote_control(a), a)
        now = time.time()
        procs = {1: {"name": "zsh", "ppid": 0, "session": None, "path": "zsh"},
                 2: {"name": "claude", "ppid": 1, "cpu": 0, "stopped": False, "mem": 1, "remote": True, "session": None, "path": "claude", "start": ""}}
        live = [{"pid": 2, "sessionId": "s", "aliases": {"s"}, "account": "personal", "startedAt": now - 90000, "cwd": "/x/web"}]
        with unittest.mock.patch.object(agents, "live_sessions", return_value=live):
            s = agents.live_data(procs, {})["sessions"][0]
        self.assertEqual((s["status"], s["kind"], s["needs_input"]), ("control remoto", "remote-control", False))

    def test_unknown_or_foreign_state_falls_back_to_the_guess(self):
        for s in ({"status": "dreaming"}, {"startedAt": 999_000_000}, {"startedAt": None}):     # new word, reused pid, no date
            self.assertIsNone(self.reg(**s))
        self.assertEqual(agents.session_status(None, 10, 0, False), ("trabajando", False))
        self.assertEqual(agents.session_status(None, 100, 0, False), ("esperando", False))


class Limits(unittest.TestCase):
    def setUp(self):
        os.makedirs(agents.STATE, exist_ok=True)
        if os.path.exists(agents.LIMITS_HISTORY):
            os.remove(agents.LIMITS_HISTORY)

    def test_window_already_reset_shows_zero(self):
        data = {"accounts": {"a": {"windows": {"five_hour": {"used_pct": 80, "resets_at": time.time() - 60}}}}}
        w = agents.annotate_limits(data)["accounts"]["a"]["windows"]["five_hour"]
        self.assertEqual(w["used_pct"], 0)
        self.assertTrue(w["reset"])

    def test_forecast_from_pace(self):
        now = time.time()
        resets = now + 4 * 3600
        with open(agents.LIMITS_HISTORY, "w") as h:
            for ts, pct in ((now - 7200, 40), (now - 3600, 50), (now, 60)):   # +10 %/h
                h.write(json.dumps({"ts": ts, "acct": "a", "win": "five_hour", "pct": pct, "resets": resets}) + "\n")
        data = {"accounts": {"a": {"windows": {"five_hour": {"used_pct": 60, "resets_at": resets}}}}}
        w = agents.annotate_limits(data)["accounts"]["a"]["windows"]["five_hour"]
        self.assertAlmostEqual(w["pace"], 10.0, delta=0.2)
        self.assertIsNone(w["eta"])            # 40 % left at 10 %/h = 4 h → not before the reset
        data["accounts"]["a"]["windows"]["five_hour"]["used_pct"] = 80
        w = agents.annotate_limits(data)["accounts"]["a"]["windows"]["five_hour"]
        self.assertAlmostEqual(w["eta"], now + 2 * 3600, delta=120)

    def readings(self, points, win="five_hour", resets_in=2 * 3600, acct="personal", now=None):
        """Writes the readings [(minutes ago, %)] and returns the accounts as the watchman would have them."""
        now = now or time.time()
        with open(agents.LIMITS_HISTORY, "a") as h:
            for ago, pct in points:
                h.write(json.dumps({"ts": now - ago * 60, "acct": acct, "win": win, "pct": pct, "resets": now + resets_in}) + "\n")
        return {"accounts": {acct: {"provider": "claude", "loggedIn": True, "email": acct + "@x", "orgName": "o", "status": "allowed",
                                    "windows": {win: {"used_pct": points[-1][1], "resets_at": now + resets_in}}}}}

    def test_the_pace_is_the_recent_one(self):
        window = lambda data, win="five_hour": agents.annotate_limits(data)["accounts"]["personal"]["windows"][win]
        # two quiet hours and then a burst: it runs out in an hour, not in five
        w = window(self.readings([(150, 0), (120, 0), (90, 0), (60, 0), (30, 25), (0, 50)]))
        self.assertAlmostEqual(w["pace"], 50, delta=0.5)
        self.assertAlmostEqual(w["eta"], time.time() + 3600, delta=60)
        # the first reading of a window already has a pace: it began with nothing used
        self.setUp()
        self.assertAlmostEqual(window(self.readings([(0, 30)], resets_in=4.5 * 3600))["pace"], 60, delta=1)
        self.setUp()
        self.assertIsNone(window(self.readings([(0, 9)], resets_in=4.8 * 3600))["pace"])       # 12 minutes say nothing
        self.setUp()
        self.assertIsNone(window(self.readings([(150, 10), (120, 40)]))["eta"])                # nobody has looked for two hours

    def test_the_weekly_pace_counts_the_nights(self):
        window = lambda data: agents.annotate_limits(data)["accounts"]["personal"]["windows"]["seven_day"]
        days = 86400
        # three busy hours: at 4 % an hour it would be gone tomorrow, but a whole day is 12 %
        w = window(self.readings([(24 * 60, 48), (180, 48), (0, 60)], "seven_day", 3 * days))
        self.assertAlmostEqual(w["pace"], 0.5, delta=0.1)
        self.assertIsNone(w["eta"])
        self.setUp()
        # the Mac was off yesterday: the average since the week began, four days ago
        self.assertAlmostEqual(window(self.readings([(180, 48), (0, 60)], "seven_day", 3 * days))["pace"], 60 / 96, delta=0.1)
        self.setUp()
        self.assertIsNone(window(self.readings([(180, 2), (0, 14)], "seven_day", 6.5 * days))["pace"])  # it began this morning
        self.setUp()
        self.assertIsNotNone(window(self.readings([(24 * 60, 40), (0, 70)], "seven_day", 3 * days))["eta"])

    def test_told_before_it_runs_out(self):
        def rows(points, soon=60, warn=90, others=None, **k):
            self.setUp()
            data = self.readings(points, **k)
            data["accounts"].update(others or {})
            return agents.limit_alerts(agents.annotate_limits(data), warn, soon)
        burst = [(60, 32), (30, 52), (0, 72)]                                        # 40 %/h: 42 minutes left
        (key, kind, title, text), = rows(burst)
        self.assertEqual(kind, "limit-personal-five_hour")
        self.assertRegex(title, r"^Cuenta personal: se agota ~.*\d\d:\d\d$")
        self.assertLessEqual(len(title), 40)                                          # one line of the island
        self.assertTrue(text.startswith("Cuenta personal: 72% del límite de 5 horas. Se reinicia "), text)
        self.assertEqual(rows(burst, soon=0), [])                                     # switched off
        self.assertEqual(rows(burst, resets_in=45 * 60), [])                          # it starts over almost at the same time
        self.assertEqual(rows([(60, 52), (30, 62), (0, 72)], resets_in=4 * 3600), []) # 84 minutes left: not yet
        self.assertEqual(rows([(20, 0), (0, 35)], resets_in=4.6 * 3600), [])          # a burst when it begins
        # the same window at 90 % is not told again, and at 100 % it is
        now = time.time()
        same = lambda pct: rows([(60, pct - 40), (0, pct)], now=now)[0]
        self.assertEqual(same(72)[0], same(93)[0])
        self.assertNotEqual(same(72)[0], same(100)[0])
        self.assertEqual(same(100)[2], "Cuenta personal: llegó al límite de 5 horas")
        # where to go on: the account with most room, of the same tool and signed in
        other = lambda pct, **k: dict({"provider": "claude", "loggedIn": True, "email": "%d@x" % pct, "status": "allowed",
                                       "windows": {"five_hour": {"used_pct": pct}, "seven_day": {"used_pct": 9}}}, **k)
        text = rows(burst, others={"work": other(30), "home": other(20), "out": other(1, loggedIn=False), "codex": other(0, provider="codex")})[0][3]
        self.assertTrue(text.startswith("La cuenta home tiene margen (20%). Cuenta personal: 72% del límite de 5 horas. Se reinicia "), text)
        self.assertTrue(rows(burst, others={"work": other(80)})[0][3].endswith("Usa otra cuenta o deja las tareas pesadas para después."))
        # the week, a day before
        self.assertEqual(len(rows([(24 * 60, 50), (0, 80)], win="seven_day", resets_in=3 * 86400)), 1)
        self.assertEqual(rows([(24 * 60, 50), (0, 65)], win="seven_day", resets_in=6 * 86400), [])

    def test_only_the_account_about_to_run_out_is_read_sooner(self):
        now = time.time()
        hurried = lambda points, **k: (self.setUp(), agents.hurried(agents.annotate_limits(self.readings(points, **k)), now))[1]
        self.assertEqual(hurried([(60, 10), (30, 30), (0, 50)]), ["personal"])        # 75 minutes left
        self.assertEqual(hurried([(60, 68), (0, 74)]), ["personal"])
        self.assertEqual(hurried([(60, 74), (0, 74)]), [])                            # nobody is using it
        self.assertEqual(hurried([(60, 5), (0, 15)], resets_in=3 * 3600), [])
        self.assertEqual(hurried([(60, 90), (0, 100)]), [])                           # it is told already
        self.setUp()
        busy, calm = ".claude-busy", ".claude-calm"
        asked, saved = [], (agents.CONFIG_DIRS, agents.CODEX_HOMES, agents.claude_bin, agents.account_info, agents.probe_limits)
        with tempfile.TemporaryDirectory() as d:
            dirs = [os.path.join(d, n) for n in (busy, calm)]
            for c in dirs:
                os.makedirs(os.path.join(c, "projects", "p"))
                write_jsonl(os.path.join(c, "projects", "p", "s.jsonl"), [])          # both in use right now
            agents.CONFIG_DIRS, agents.CODEX_HOMES, agents.claude_bin = dirs, [], lambda: "claude"
            agents.account_info = lambda c, b: {"loggedIn": True, "email": c}
            use = {dirs[0]: 0.6, dirs[1]: 0.1}
            agents.probe_limits = lambda c, b: asked.append(c) or {"status": "allowed", "unifiedWindows": {"five_hour": {"utilization": use[c], "resetsAt": now + 3.5 * 3600}}}
            def age(seconds):
                with open(agents.LIMITS_FILE) as f:
                    data = json.load(f)
                for a in data["accounts"].values():
                    a["at"] -= seconds
                agents.save_json(agents.LIMITS_FILE, data)
            try:
                if os.path.exists(agents.LIMITS_FILE):
                    os.remove(agents.LIMITS_FILE)
                agents.limits_data(refresh=True, only_used=True)
                self.assertEqual(sorted(asked), sorted(dirs))
                with open(agents.LIMITS_HURRY) as f:
                    self.assertEqual(f.read(), agents.account_of(dirs[0]))
                del asked[:]; age(600)
                agents.limits_data(refresh=True, only_used=True)
                self.assertEqual(asked, [dirs[0]])
                del asked[:]; age(1800); use[dirs[0]] = 1.0
                agents.limits_data(refresh=True, only_used=True)
                self.assertEqual(sorted(asked), sorted(dirs))
                self.assertFalse(os.path.exists(agents.LIMITS_HURRY))
            finally:
                agents.CONFIG_DIRS, agents.CODEX_HOMES, agents.claude_bin, agents.account_info, agents.probe_limits = saved
                for f in (agents.LIMITS_FILE, agents.LIMITS_HURRY):
                    if os.path.exists(f):
                        os.remove(f)

    def test_one_alert_per_window_and_level(self):
        win = lambda pct: {"five_hour": {"used_pct": pct, "resets_at": time.time() + 3600}}
        acct = lambda pct, mail="a@x": {"provider": "claude", "loggedIn": True, "email": mail, "orgName": "o", "windows": win(pct)}
        keys = lambda accounts: [r[0] for r in agents.limit_alerts(agents.annotate_limits({"accounts": accounts}), 90)]
        self.assertEqual(keys({"personal": acct(89)}), [])
        at90, at95, at100 = (keys({"personal": acct(p)}) for p in (90, 95, 100))
        self.assertEqual(at90, at95)
        self.assertNotEqual(at90, at100)
        # the same login in two folders is one alert that names both
        rows = agents.limit_alerts(agents.annotate_limits({"accounts": {"work": acct(95), "personal": acct(95), "other": acct(95, "b@x")}}), 90)
        self.assertEqual([r[2] for r in rows], ["Cuenta other: 95% del límite de 5 horas", "Cuentas personal y work: 95% del límite de 5 horas"])

    def test_an_unused_account_is_not_asked_again(self):
        now = time.time()
        with tempfile.TemporaryDirectory() as d:
            used, quiet = (os.path.join(d, n) for n in (".claude-used", ".claude-quiet"))
            for c, age in ((used, 60), (quiet, 7200)):
                os.makedirs(os.path.join(c, "projects", "p"))
                t = os.path.join(c, "projects", "p", "s.jsonl")
                open(t, "w").close()
                os.utime(t, (now - age, now - age))
            old = lambda at, **k: dict({"loggedIn": True, "status": "allowed", "at": at, "windows": {"five_hour": {"used_pct": 7, "resets_at": now + 60}}}, **k)
            self.assertFalse(agents.still_true(used, old(now - 1800)))
            self.assertTrue(agents.still_true(quiet, old(now - 1800)))
            self.assertFalse(agents.still_true(quiet, old(now - agents.UNUSED_MAX_AGE - 1)))     # used from elsewhere, maybe
            for bad in (None, {}, old(now - 1800, status="error"), old(now - 1800, loggedIn=False), old(now + 600)):
                self.assertFalse(agents.still_true(quiet, bad))

            asked = []
            saved = (agents.CONFIG_DIRS, agents.CODEX_HOMES, agents.claude_bin, agents.account_info, agents.probe_limits)
            agents.CONFIG_DIRS, agents.CODEX_HOMES, agents.claude_bin = [used, quiet], [], lambda: "claude"
            agents.account_info = lambda c, b: {"loggedIn": True}
            agents.probe_limits = lambda c, b: asked.append(c) or {"status": "allowed", "unifiedWindows": {"five_hour": {"utilization": 0.5, "resetsAt": now + 60}}}
            try:
                for a in (agents.account_of(used), agents.account_of(quiet)):
                    self.assertNotIn(a, ("personal",))
                agents.save_json(agents.LIMITS_FILE, {"checked": now - 1800, "accounts": {agents.account_of(c): old(now - 1800) for c in (used, quiet)}})
                got = agents.limits_data(refresh=True, only_used=True)["accounts"]
                self.assertEqual(asked, [used])
                self.assertEqual([got[agents.account_of(c)]["windows"]["five_hour"]["used_pct"] for c in (used, quiet)], [50, 7])
                with open(agents.LIMITS_HISTORY) as h:
                    self.assertEqual([json.loads(l)["acct"] for l in h], [agents.account_of(used)])      # nothing new was read of the other
                asked.clear()
                agents.limits_data(refresh=True)              # the user's own "Actualizar" asks everybody
                self.assertEqual(sorted(asked), sorted([used, quiet]))
            finally:
                agents.CONFIG_DIRS, agents.CODEX_HOMES, agents.claude_bin, agents.account_info, agents.probe_limits = saved
                os.remove(agents.LIMITS_FILE)

    def test_history_is_read_from_its_end(self):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "h")
            with open(p, "w") as f:
                f.writelines("line %d\n" % n for n in range(1000))
            lines = agents.tail_lines(p, 100)
        self.assertEqual(lines[-1], "line 999")
        self.assertTrue(all(l.startswith("line ") for l in lines) and len(lines) < 12)


class Helpers(unittest.TestCase):
    def test_account_names(self):
        self.assertEqual(agents.account_of(os.path.expanduser("~/.claude")), "personal")
        self.assertEqual(agents.account_of(os.path.expanduser("~/.claude-work")), "work")

    def test_etime(self):
        self.assertEqual(agents.etime_secs("05:07"), 307)
        self.assertEqual(agents.etime_secs("1-02:03:04"), 93784)

    def test_process_labels(self):
        self.assertEqual(agents.process_label("node", "node /x/node_modules/next/dist/bin/next dev"), "node · next dev")
        self.assertEqual(agents.process_label("postgres", "postgres -D /data"), "postgres")

    def test_names_of_processes_that_write_a_title(self):
        for comm, name in [("puma 7.2.3 (tcp://0.0.0.0:3020) [api]", "puma 7.2.3"), ("npm exec @playwright/mcp@latest", "npm exec"),
                           ("claude bg-spare", "claude bg-spare"), ("claude", "claude"), ("/Users/x/.local/bin/claude", "claude"),
                           ("/Applications/My App.app/Contents/MacOS/My App", "My App"), ("./bin/tool", "tool")]:
            self.assertEqual(agents.comm_name(comm), name)


if __name__ == "__main__":
    unittest.main()
