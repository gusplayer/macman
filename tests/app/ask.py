"""Drives one `claude` session in a pseudo-terminal for tests/app/ask.sh."""
import fcntl
import json
import os
import pty
import re
import select
import signal
import struct
import subprocess
import sys
import termios
import time

WORK, OUT, CLAUDE, PROJECT = sys.argv[1:5]
PERMISSIONS = sys.argv[5:] == ["permissions"]          # else, questions
TOOL = "Bash" if PERMISSIONS else "AskUserQuestion"
HOOK = os.path.join(OUT, "macman-answer")
SETTINGS = os.path.join(WORK, "settings.json")
with open(SETTINGS, "w") as f:
    json.dump({"skipDangerousModePermissionPrompt": True, "hooks": {"PermissionRequest": [
        {"matcher": TOOL, "hooks": [{"type": "command", "command": HOOK, "args": [], "timeout": 300}]}]}}, f)

server = subprocess.Popen([os.path.join(WORK, "tests"), "--ask", OUT], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
os.set_blocking(server.stdout.fileno(), False)
# a clean environment: nothing of the session that may be running this
env = {k: os.environ[k] for k in ("HOME", "USER", "LOGNAME", "CLAUDE_CONFIG_DIR") if k in os.environ}
env.update(PATH=os.path.dirname(CLAUDE) + ":/opt/homebrew/bin:/usr/bin:/bin", TERM="xterm-256color", LANG="en_US.UTF-8")
pid, tty = pty.fork()
if pid == 0:
    os.chdir(PROJECT)
    os.execve(CLAUDE, ["claude", "--model", "haiku", "--permission-mode", "default" if PERMISSIONS else "bypassPermissions", "--setting-sources", "project", "--strict-mcp-config",
                       "--tools", TOOL, "--settings", SETTINGS], env)
fcntl.ioctl(tty, termios.TIOCSWINSZ, struct.pack("HHHH", 50, 140, 0, 0))

raw, said, start, failed = "", "", time.time(), []


def pump(seconds=0.2):
    global raw, said
    if select.select([tty], [], [], seconds)[0]:
        try:
            raw += os.read(tty, 65536).decode("utf-8", "replace")
        except OSError:
            pass
    new = server.stdout.read() or b""
    if new:
        said += new.decode()
        print("".join("  [%5.1f] %s\n" % (time.time() - start, l) for l in new.decode().splitlines()), end="")


def screen(since=0):
    """What was drawn, without spaces: words are placed by moving the cursor."""
    t = re.sub(r"\x1b(\[[0-9;?<>=]*[A-Za-z]|\][^\x07\x1b]*(\x07|\x1b\\)|[()][A-Z0-9]|[=>78])", "", raw[since:])
    return re.sub(r"[ \t\r]", "", t)


def until(test, seconds, what):
    end = time.time() + seconds
    while time.time() < end:
        pump()
        if test():
            return True
    failed.append(what)
    print("✗ " + what)
    return False


def helpers():
    return subprocess.run(["/usr/bin/pgrep", "-f", HOOK], capture_output=True, text=True).stdout.split()


def ask(text):
    mark = len(raw)
    os.write(tty, text.encode())
    time.sleep(0.6)
    os.write(tty, b"\r")
    return mark


def check(ok, what):
    print(("✓ " if ok else "✗ ") + what)
    if not ok:
        failed.append(what)


def permissions():
    """Allowed from the island, denied from the island, and allowed in the terminal. Each makes an empty file."""
    made = [os.path.join(WORK, "made-%d" % n) for n in (1, 2, 3)]

    def run(n):
        ask("Run exactly this command with the Bash tool, once, and nothing else: touch %s" % made[n - 1])
        until(lambda: "item %d" % n in said, 60, "permission %d reaches the island" % n)
        check(not os.path.exists(made[n - 1]), "nothing ran before the answer")

    def settle(seconds):
        end = time.time() + seconds
        while time.time() < end:
            pump()

    run(1)
    check("item 1 questions=0 multi=[] block=nil" in said, "it can be allowed: the command is read whole")
    until(lambda: "over 1" in said, 15, "allowed from the island")
    until(lambda: os.path.exists(made[0]), 15, "and Claude runs it")
    until(lambda: "applied 1" in said, 8, "its session is seen to go on, so the card may say it is done")
    settle(6)
    run(2)
    until(lambda: "over 2" in said, 15, "denied from the island")
    settle(8)
    check(not os.path.exists(made[1]), "and Claude does not run it")
    run(3)          # to allow once is not to allow always
    settle(2)
    check("over 3" not in said and not os.path.exists(made[2]), "it asks again: once was only once")
    os.write(tty, b"\r")
    until(lambda: "over 3" in said, 10, "allowed in the terminal: the card goes")
    until(lambda: os.path.exists(made[2]), 15, "and the terminal's answer counts")
    check(not helpers(), "the helper ended")


try:
    until(lambda: "ready" in said, 15, "the server starts")
    # to trust a folder is the user's decision, and it stays in their settings: never answered from here
    until(lambda: "trustthisfolder" in screen().lower() or "bypass" in screen().lower() or "❯" in screen(), 30, "claude starts")
    if "trustthisfolder" in screen().lower():
        failed.append("trust")
        sys.exit("Claude Code does not trust %s yet: open `claude` there once and decide, or give a folder it already trusts." % PROJECT)
    end = time.time() + 4
    while time.time() < end:
        pump()

    if PERMISSIONS:
        permissions()
        sys.exit(1 if failed else 0)

    mark = ask("Call AskUserQuestion once with two questions. 1: question 'Which drink?', header 'Drink', single select, options Tea and Coffee. "
               "2: question 'Which extras?', header 'Extras', multiSelect true, options Milk, Sugar and Lemon. Then reply with one line: GOT followed by the answers, in capitals.")
    until(lambda: "item 1" in said, 60, "the question reaches the island")
    check("item 1 questions=2 multi=[false, true] block=nil" in said, "read whole")
    until(lambda: "Whichdrink?" in screen(mark), 5, "and the terminal shows it too")
    until(lambda: "over 1" in said, 15, "answered from the island")
    until(lambda: "applied 1" in said, 6, "its session is seen to go on, so the card may say it is done")
    until(lambda: re.search(r"GOT[^\n]*COFFEE[^\n]*MILK[^\n]*LEMON", screen(mark)), 40, "Claude reads the answers of the island")
    check(not helpers(), "the helper ended")

    mark = ask("Call AskUserQuestion once with one question 'Which color?', header 'Color', options Red and Blue. Then reply GOT and the answer in capitals.")
    until(lambda: "item 2" in said, 60, "a second question")
    end = time.time() + 2
    while time.time() < end:
        pump()
    os.write(tty, b"\r")
    until(lambda: "over 2" in said, 10, "answered in the terminal: the card goes")
    until(lambda: re.search(r"GOT[^\n]*RED", screen(mark)), 40, "and the terminal's answer counts")
    check(not helpers(), "the helper ended")

    ask("Call AskUserQuestion once with one question 'Which size?', header 'Size', options Small and Big.")
    until(lambda: "item 3" in said, 60, "a third question")
    end = time.time() + 2
    while time.time() < end:
        pump()
    os.write(tty, b"\x1b")
    until(lambda: "over 3" in said, 10, "Esc in the terminal: the card goes")

    ask("Again: call AskUserQuestion once with one question 'Which size?', header 'Size', options Small and Big.")
    until(lambda: "item 4" in said, 60, "a fourth question")
    os.kill(pid, signal.SIGKILL)
    until(lambda: "over 4" in said, 10, "the session dies: the card goes")
    time.sleep(0.5)
    check(not helpers(), "and so does the helper")
finally:
    for p in (pid, server.pid):
        try:
            os.kill(p, signal.SIGKILL)
        except OSError:
            pass
    with open(os.path.join(WORK, "screen.txt"), "w") as f:
        f.write(screen())
    print("claude hook, %s: " % ("permissions" if PERMISSIONS else "questions") + ("OK" if not failed else "%d problems" % len(failed)))
sys.exit(1 if failed else 0)
