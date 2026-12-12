"""One Uvicorn worker owns the active sockets and in-flight uploads."""
import asyncio
import base64
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import secrets
from uuid import UUID

from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from fastapi import FastAPI, File, Form, Header, HTTPException, UploadFile, WebSocket
from fastapi.responses import PlainTextResponse, StreamingResponse
from pydantic import BaseModel, Field
from starlette.websockets import WebSocketDisconnect

app = FastAPI()
data = Path(os.getenv("DATA_DIR", "data"))
# Outside Caddy's static file root. Only authenticated users update their own grants.
private = Path(os.getenv("PRIVATE_DIR", "private"))
private.mkdir(exist_ok=True)
HEARTBEAT_TIMEOUT = 12


def valid(uid):
    return isinstance(uid, str) and re.fullmatch("[0-9]{8}", uid) is not None


def key_for(uid):
    if not valid(uid):
        raise ValueError("Invalid user")
    return (data / f"{uid}.publickey").read_text().strip()


def public_key(encoded):
    key = X25519PublicKey.from_public_bytes(base64.b64decode(encoded, validate=True))
    # Reject low order points.
    X25519PrivateKey.generate().exchange(key)
    return key


@app.get("/")
async def root():
    return {"message": "clipboardportal"}


class Registration(BaseModel):
    publicKeyBase64: str = Field(max_length=44)


@app.post("/users")
async def register(user: Registration):
    try:
        public_key(user.publicKeyBase64)
    except ValueError:
        raise HTTPException(422, "Invalid public key")
    while True:
        uid = f"{secrets.randbelow(100000000):08}"
        try:
            with (data / f"{uid}.publickey").open("x") as f:
                f.write(user.publicKeyBase64)
            break
        except FileExistsError:
            continue
    (data / f"{uid}.meta").touch()
    return {"id": uid}


@app.get("/{uid}.publickey", response_class=PlainTextResponse)
async def lookup(uid: str):
    try:
        return key_for(uid)
    except (ValueError, FileNotFoundError):
        raise HTTPException(404)


class Session:
    def __init__(self, uid, ws):
        self.uid, self.ws = uid, ws
        self.token = secrets.token_urlsafe(32)
        self.target = None
        self.last_presence = None
        self.lock = asyncio.Lock()

    async def send(self, event, **fields):
        async with self.lock:
            await asyncio.wait_for(self.ws.send_json(dict(event=event, **fields)), 3)


sessions: dict[str, Session] = {}
tokens: dict[str, Session] = {}


def authenticated(authorization):
    session = tokens.get(authorization)
    if not session:
        raise HTTPException(401)
    return session


def allows(owner, viewer):
    path = private / owner
    return path.exists() and viewer in json.loads(path.read_text())


def mutual(a, b):
    return allows(a, b) and allows(b, a)


async def presence(s):
    target = s.target
    if target:
        status = ("online" if target in sessions else "offline") if mutual(s.uid, target) else "unavailable"
        if s.last_presence != (target, status):
            s.last_presence = (target, status)
            await s.send("presence", target=target, status=status)


async def refresh(uid):
    watchers = [s for s in sessions.values() if s.target == uid or s.uid == uid]
    await asyncio.gather(*(presence(s) for s in watchers), return_exceptions=True)


class Transfer:
    def __init__(self, sender, receiver, file):
        self.sender, self.receiver, self.file = sender, receiver, file
        self.result = asyncio.get_running_loop().create_future()
        self.started = False


pending: dict[str, Transfer] = {}


def unregister(s):
    tokens.pop("Bearer " + s.token, None)
    if sessions.get(s.uid) is s:
        del sessions[s.uid]
    for transfer in pending.values():
        if s in (transfer.sender, transfer.receiver) and not transfer.result.done():
            transfer.result.set_result(None)


async def read(ws):
    message = await asyncio.wait_for(ws.receive_json(), HEARTBEAT_TIMEOUT)
    if not isinstance(message, dict):
        raise ValueError()
    return message


async def handle(s, msg):
    event = msg.get("event")
    if event == "heartbeat":
        await s.send("alive")
    elif event == "subscribe":
        friends = msg.get("friends")
        if not isinstance(friends, list) or not all(map(valid, friends)):
            raise ValueError()
        target = msg.get("target")
        s.target = target if valid(target) else None
        s.last_presence = None
        path = private / s.uid
        contents = json.dumps(sorted(set(friends)))
        if not path.exists() or path.read_text() != contents:
            temp = path.with_suffix(".tmp")
            temp.write_text(contents)
            temp.replace(path)
            await refresh(s.uid)
        else:
            await presence(s)
    elif event == "invite":
        target = sessions.get(s.target)
        if target and allows(s.uid, target.uid) and not allows(target.uid, s.uid):
            await target.send("invite", senderId=s.uid)
    elif event == "decline":
        sender = sessions.get(msg.get("senderId"))
        if sender and sender.target == s.uid and allows(sender.uid, s.uid):
            await sender.send("declined", target=s.uid)
    elif event == "receipt":
        transfer = pending.get(msg.get("transferId"))
        receipt = msg.get("receipt")
        if (transfer and transfer.receiver is s and not transfer.result.done()
                and isinstance(receipt, str) and 0 < len(receipt) <= 1024):
            transfer.result.set_result(receipt)
    else:
        raise ValueError()


@app.websocket("/ws")
async def websocket(ws: WebSocket):
    await ws.accept()
    s = None
    try:
        uid = (await read(ws)).get("id")
        key = public_key(key_for(uid))
        ephemeral = X25519PrivateKey.generate()
        challenge = ephemeral.public_key().public_bytes_raw()
        await ws.send_json(dict(event="challenge", challenge=base64.b64encode(challenge).decode()))
        proof = (await read(ws)).get("proof")
        expected = hmac.digest(ephemeral.exchange(key), b"clipboard-login-v1:" + uid.encode() + challenge, hashlib.sha256)
        if not isinstance(proof, str) or not hmac.compare_digest(base64.b64decode(proof, validate=True), expected):
            raise ValueError()
        old = sessions.get(uid)
        if old:
            unregister(old)
        s = Session(uid, ws)
        sessions[uid] = s
        tokens["Bearer " + s.token] = s
        await s.send("ready", token=s.token)
        if old:
            await old.ws.close(code=4001)
        await refresh(uid)
        while sessions.get(uid) is s:
            msg = await read(ws)
            if sessions.get(uid) is s:
                await handle(s, msg)
    except (WebSocketDisconnect, TimeoutError, OSError, ValueError, TypeError, KeyError):
        pass
    finally:
        if s:
            unregister(s)
            await refresh(s.uid)
        try:
            await ws.close(code=1008)
        except (RuntimeError, OSError, WebSocketDisconnect):
            pass


@app.post("/send/{receiver_id}")
async def send(receiver_id: str, transferId: UUID = Form(), timeout: int = Form(30, ge=3, le=120), meta: str = Form(max_length=1048576),
               file: UploadFile = File(), authorization: str = Header()):
    sender = authenticated(authorization)
    if not valid(receiver_id) or not mutual(sender.uid, receiver_id):
        raise HTTPException(403)
    receiver = sessions.get(receiver_id)
    if not receiver:
        raise HTTPException(409)
    tid = str(transferId)
    if tid in pending:
        raise HTTPException(409)
    # FastAPI owns this spooled temporary file until the request finishes.
    transfer = pending[tid] = Transfer(sender, receiver, file)
    try:
        await receiver.send("new", transferId=tid, meta=dict(senderId=sender.uid, encryptedContentMetadataBase64=meta))
        receipt = await asyncio.wait_for(transfer.result, timeout)
        if not receipt:
            raise HTTPException(410)
        (data / f"{receiver_id}.meta").touch()
        return {"receipt": receipt}
    except (TimeoutError, WebSocketDisconnect, OSError, RuntimeError):
        raise HTTPException(504)
    finally:
        pending.pop(tid, None)


@app.get("/transfers/{tid}")
async def download(tid: str, authorization: str = Header()):
    receiver = authenticated(authorization)
    transfer = pending.get(tid)
    if not transfer or receiver is not transfer.receiver or transfer.started:
        raise HTTPException(404)
    transfer.started = True

    async def chunks():
        while pending.get(tid) is transfer:
            chunk = await transfer.file.read(256 * 1024)
            if not chunk:
                break
            yield chunk

    return StreamingResponse(chunks(), media_type="application/octet-stream")
