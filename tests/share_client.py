"""Talks to a running Simple Home over the network, the way the Mac app does.

    python3 tests/share_client.py HOST SIZE_MB
"""

import hashlib
import json
import os
import socket
import sys
import time

host, megabytes = sys.argv[1], float(sys.argv[2])
STATE = "/tmp/share_client.json"


class Link:
    def __init__(self):
        self.sock = socket.create_connection((host, 8377), 10)
        self.file = self.sock.makefile("rb")
        self.greeting = json.loads(self.file.readline())

    def ask(self, **request):
        self.sock.sendall(json.dumps(request).encode() + b"\n")
        return json.loads(self.file.readline())

    def hello(self, me):
        proof = ""
        if me.get("key"):
            proof = hashlib.sha256((me["key"] + self.greeting["nonce"]).encode()).hexdigest()
        return self.ask(op="hello", id=me["id"], name="Test Mac", proof=proof)

    def put(self, name, body, md5=None):
        reply = self.ask(op="put", name=name, size=len(body),
                         md5=md5 or hashlib.md5(body).hexdigest())
        if not reply["ok"]:
            return reply
        self.sock.sendall(body)
        return json.loads(self.file.readline())


me = json.load(open(STATE)) if os.path.exists(STATE) else {"id": os.urandom(8).hex()}
link = Link()
assert link.greeting["device"] == "kindle-drop"
assert not link.ask(op="list")["ok"], "a stranger could list books"
assert not link.ask(op="put", name="x.pdf", size=3, md5="")["ok"]
reply = link.hello(me)
assert reply["ok"], reply
if reply.get("key"):
    me["key"] = reply["key"]
    json.dump(me, open(STATE, "w"))
    print("paired")
    # The new key has to be enough next time.
    link = Link()
    assert link.hello(me)["ok"]

body = os.urandom(int(megabytes * 1e6))
started = time.monotonic()
reply = link.put("Big file é.pdf", body)
assert reply["ok"], reply
print(f"sent {megabytes} MB at {megabytes / (time.monotonic() - started):.1f} MB/s as {reply['saved']}")
assert link.put("tiny.pdf", b"abc")["ok"]
assert not link.put("bad.pdf", b"abc", "0" * 32)["ok"]
assert not link.put("run.sh", b"abc")["ok"]
assert not link.put("empty.pdf", b"")["ok"]
assert link.put("../../up.epub", b"abc")["saved"].startswith("up")
assert not link.ask(op="get", name="../settings.reader.lua")["ok"]
assert not link.ask(op="nope")["ok"]
names = [b["name"] for b in link.ask(op="list")["books"]]
assert reply["saved"] in names, names

started = time.monotonic()
head = link.ask(op="get", name=reply["saved"])
got = link.file.read(head["size"])
assert got == body and hashlib.md5(got).hexdigest() == head["md5"]
print(f"fetched at {megabytes / (time.monotonic() - started):.1f} MB/s")

link.ask(op="put", name="half.pdf", size=1000, md5="x")
link.sock.sendall(b"half")
link.file.close()
link.sock.close()
time.sleep(1.5)
wrong = Link()
wrong.sock.sendall(b"x" * 9000)
assert wrong.file.read() == b"", "junk was not cut off"
print("ok")
