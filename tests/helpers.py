import json
import os
import pwd
import sys

# Several tests write and delete the files where Macman keeps its data: never in the real ones.
if os.path.realpath(os.path.expanduser("~")) == os.path.realpath(pwd.getpwuid(os.getuid()).pw_dir):
    sys.exit("These tests need an empty HOME. Run them with tests/run.sh")

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "bin"))


def write_jsonl(path, rows):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        for r in rows:
            f.write(json.dumps(r) + "\n")
    return path


def assistant(msg_id, model, ts, **usage):
    u = {"input_tokens": 0, "output_tokens": 0, "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0}
    u.update(usage)
    return {"type": "assistant", "timestamp": ts, "cwd": "/tmp/proj",
            "message": {"id": msg_id, "model": model, "usage": u}}
