"""Integration tests with real HTTP, WebSockets and isolated ephemeral identities."""
import asyncio
import base64
import hashlib
import hmac
import json
import os
import socket
import subprocess
import sys
import tempfile
import unittest
import uuid

import httpx
import websockets
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey


async def event(ws, name):
    async with asyncio.timeout(5):
        while True:
            msg = json.loads(await ws.recv())
            if msg["event"] == name:
                return msg


async def login(url, uid, key):
    ws = await websockets.connect(url, proxy=None)
    await ws.send(json.dumps(dict(id=uid)))
    challenge = base64.b64decode((await event(ws, "challenge"))["challenge"])
    secret = key.exchange(X25519PublicKey.from_public_bytes(challenge))
    proof = hmac.digest(secret, b"clipboard-login-v1:" + uid.encode() + challenge, hashlib.sha256)
    await ws.send(json.dumps(dict(proof=base64.b64encode(proof).decode())))
    return ws, {"Authorization": "Bearer " + (await event(ws, "ready"))["token"]}


async def register(http):
    key = X25519PrivateKey.generate()
    encoded = base64.b64encode(key.public_key().public_bytes_raw()).decode()
    response = await http.post("/users", json=dict(publicKeyBase64=encoded))
    return response.json()["id"], key


async def subscribe(ws, target, friends):
    await ws.send(json.dumps(dict(event="subscribe", target=target, friends=friends)))
    return (await event(ws, "presence"))["status"]


class DeliveryTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
            proc = subprocess.Popen([sys.executable, "-m", "uvicorn", "app.main:app", "--fd", str(sock.fileno()),
                                     "--log-level", "warning"], pass_fds=(sock.fileno(),),
                                    env=dict(os.environ, DATA_DIR=tmp.name, PRIVATE_DIR=tmp.name + "/keys"))
        self.addCleanup(proc.wait)
        self.addCleanup(proc.terminate)
        self.url = f"ws://127.0.0.1:{port}/ws"
        self.http = httpx.AsyncClient(base_url=f"http://127.0.0.1:{port}", timeout=7, trust_env=False)
        self.addAsyncCleanup(self.http.aclose)
        for _ in range(100):
            try:
                await self.http.get("/")
                break
            except httpx.ConnectError:
                await asyncio.sleep(.05)
        self.a, self.ka = await register(self.http)
        self.b, self.kb = await register(self.http)
        self.sender, self.sa = await login(self.url, self.a, self.ka)
        self.receiver, self.rb = await login(self.url, self.b, self.kb)
        self.addAsyncCleanup(self.sender.close)
        self.addAsyncCleanup(self.receiver.close)

    async def pair(self):
        self.assertEqual(await subscribe(self.sender, self.b, [self.b]), "unavailable")
        await self.sender.send('{"event":"invite"}')
        self.assertEqual((await event(self.receiver, "invite"))["senderId"], self.a)
        self.assertEqual(await subscribe(self.receiver, self.a, [self.a]), "online")
        self.assertEqual((await event(self.sender, "presence"))["status"], "online")

    def send(self, tid):
        return asyncio.create_task(self.http.post("/send/" + self.b, headers=self.sa,
            data=dict(meta=tid, transferId=tid, timeout="3"), files={"file": ("content", tid.encode())}))

    async def test_access(self):
        with self.assertRaises(websockets.ConnectionClosed):
            await login(self.url, self.a, self.kb)
        self.assertEqual((await self.send(str(uuid.uuid4()))).status_code, 403)
        await self.pair()
        await self.receiver.close()
        self.assertEqual((await event(self.sender, "presence"))["status"], "offline")
        self.assertEqual((await self.send(str(uuid.uuid4()))).status_code, 409)

    async def test_parallel(self):
        await self.pair()
        tasks = {tid: self.send(tid) for tid in [str(uuid.uuid4()) for _ in range(3)]}
        messages = [await event(self.receiver, "new") for _ in tasks]
        for msg in reversed(messages):
            tid = msg["transferId"]
            self.assertEqual(msg["meta"]["encryptedContentMetadataBase64"], tid)
            url = "/transfers/" + tid
            self.assertEqual((await self.http.get(url, headers=self.sa)).status_code, 404)
            self.assertEqual((await self.http.get(url, headers=self.rb)).text, tid)
            await self.sender.send(json.dumps(dict(event="receipt", transferId=tid, receipt="forged")))
            await self.receiver.send(json.dumps(dict(event="receipt", transferId=tid, receipt=tid)))
            self.assertEqual((await tasks[tid]).json()["receipt"], tid)
            self.assertEqual((await self.http.get(url, headers=self.rb)).status_code, 404)

    async def test_timeout_and_disconnect(self):
        await self.pair()
        self.assertEqual((await self.send(str(uuid.uuid4()))).status_code, 504)
        await event(self.receiver, "new")
        task = self.send(str(uuid.uuid4()))
        await event(self.receiver, "new")
        await self.receiver.close()
        self.assertEqual((await task).status_code, 410)

    async def test_stale_peer_expires(self):
        await self.pair()
        for _ in range(3):
            await asyncio.sleep(3)
            await self.sender.send('{"event":"heartbeat"}')
            await event(self.sender, "alive")
        self.assertEqual((await event(self.sender, "presence"))["status"], "offline")
        self.assertEqual((await self.send(str(uuid.uuid4()))).status_code, 409)
