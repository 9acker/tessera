"""The other side of scripts/call-media-test: Element Call in headless Chromium.

Makes a fresh encrypted room (alice invites bob, bob joins), logs bob into the
local Element Call with a fake camera and microphone, joins the room's call and
watches what arrives from the others until `<out>/stop` appears. Then judges
the audio that came in (from Tessera): it must have decoded, i.e. not been
mostly concealment (what WebRTC plays when frames can't be decrypted).

Files in <out>: room (the room ID, once made), joined (once in the call),
peer.json (the latest stats), screenshots.
"""

import asyncio
import json
import os
import sys
import time
import urllib.request
from pathlib import Path

from playwright.async_api import async_playwright

HS = "http://localhost:18008"
EC = "http://localhost:18090"
SERVER = "localhost:18448"

# Keeps every RTCPeerConnection, to read its stats.
HOOK = """
(() => {
  const Orig = window.RTCPeerConnection;
  window.__pcs = [];
  function Hooked(...args) { const pc = new Orig(...args); window.__pcs.push(pc); return pc; }
  Hooked.prototype = Orig.prototype;
  Object.setPrototypeOf(Hooked, Orig);
  window.RTCPeerConnection = Hooked;
})();
"""

STATS = """
async () => {
  const out = [];
  for (const pc of window.__pcs) {
    if (pc.connectionState === 'closed') continue;
    const report = await pc.getStats();
    report.forEach(s => {
      if (s.type === 'inbound-rtp') out.push({
        kind: s.kind, packets: s.packetsReceived || 0,
        frames: s.framesDecoded || 0,
        samples: s.totalSamplesReceived || 0, concealed: s.concealedSamples || 0,
        energy: s.totalAudioEnergy || 0,
      });
    });
  }
  return out;
}
"""


def api(method, path, token=None, body=None):
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(HS + path, method=method, data=json.dumps(body or {}).encode(), headers=headers)
    with urllib.request.urlopen(req) as r:
        return json.load(r)


def login(user):
    return api("POST", "/_matrix/client/v3/login", body={
        "type": "m.login.password", "identifier": {"type": "m.id.user", "user": user}, "password": "tessera",
    })["access_token"]


def make_room():
    alice, bob = login("alice"), login("bob")
    room = api("POST", "/_matrix/client/v3/createRoom", alice, {
        "preset": "private_chat", "name": "Media test", "invite": [f"@bob:{SERVER}"],
        # Members may join calls (as Element and Tessera make groups).
        "power_level_content_override": {"events": {"org.matrix.msc3401.call.member": 0}},
        "initial_state": [{"type": "m.room.encryption", "state_key": "",
                           "content": {"algorithm": "m.megolm.v1.aes-sha2"}}],
    })["room_id"]
    api("POST", f"/_matrix/client/v3/join/{room}", bob)
    for token in (alice, bob):  # these helper devices aren't needed any more
        api("POST", "/_matrix/client/v3/logout", token)
    return room


async def main(out: Path, timeout: int):
    out.mkdir(parents=True, exist_ok=True)
    for f in ("room", "joined", "stop", "peer.json"):
        (out / f).unlink(missing_ok=True)
    room = make_room()
    print(f"peer: room {room}", flush=True)

    async with async_playwright() as p:
        browser = await p.chromium.launch(args=[
            "--use-fake-device-for-media-stream", "--use-fake-ui-for-media-stream",
            "--autoplay-policy=no-user-gesture-required",
            # A fake screen for screen sharing, picked without asking.
            "--auto-select-desktop-capture-source=Entire screen",
        ])
        ctx = await browser.new_context(permissions=["camera", "microphone"], locale="en-US",
                                        viewport={"width": 1100, "height": 800})
        await ctx.add_init_script(HOOK)
        page = await ctx.new_page()
        page.on("console", lambda m: print("peer console:", m.text[:300], flush=True)
                if m.type == "error" and "Failed to load resource" not in m.text else None)

        await page.goto(f"{EC}/login")
        await page.get_by_test_id("login_username").fill("bob")
        await page.get_by_test_id("login_password").fill("tessera")
        await page.get_by_test_id("login_login").click()
        await page.wait_for_url(lambda u: "/login" not in u, timeout=30_000)
        await page.goto(f"{EC}/room/#/?roomId={room}")
        await page.get_by_test_id("lobby_joinCall").click(timeout=60_000)
        await page.get_by_test_id("incall_leave").wait_for(timeout=30_000)
        await page.wait_for_timeout(2000)
        if os.environ.get("PEER_SHARE_SCREEN") == "1":
            await page.get_by_test_id("incall_screenshare").click()
            await page.wait_for_timeout(2000)
            print("peer: sharing the screen", flush=True)
        await page.screenshot(path=str(out / "peer-joined.png"))
        (out / "room").write_text(room)
        (out / "joined").write_text("")
        print("peer: in the call", flush=True)

        best = {}
        shot = False
        deadline = time.time() + timeout
        while not (out / "stop").exists() and time.time() < deadline:
            stats = await page.evaluate(STATS)
            (out / "peer.json").write_text(json.dumps(stats))
            audio = [s for s in stats if s["kind"] == "audio"]
            if audio:
                a = max(audio, key=lambda s: s["samples"])
                if a["samples"] >= best.get("samples", 0):
                    best = a
            if not shot and any(s["kind"] == "audio" and s["samples"] > 48_000 * 3 for s in stats):
                await page.screenshot(path=str(out / "peer-with-tessera.png"))
                shot = True
            await asyncio.sleep(1)
        await page.screenshot(path=str(out / "peer-end.png"))
        await browser.close()

    print(f"peer: audio from Tessera: {best}", flush=True)
    samples, concealed = best.get("samples", 0), best.get("concealed", 0)
    if samples < 48_000 * 3:
        print("peer: FAIL: less than 3 s of audio from Tessera arrived", flush=True)
        return 1
    if concealed > samples / 2:
        print("peer: FAIL: Tessera's audio didn't decode (mostly concealment)", flush=True)
        return 1
    print(f"peer: OK: Tessera's audio decoded ({100 * (1 - concealed / samples):.0f} % real samples)", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(asyncio.run(main(Path(sys.argv[1]), int(sys.argv[2]) if len(sys.argv) > 2 else 300)))
