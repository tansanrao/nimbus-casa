#!/usr/bin/env -S uv run --quiet --script
# /// script
# requires-python = ">=3.12"
# dependencies = ["websockets==15.0.1"]
# ///
"""VM media steps the TrueNAS provider has no resource for.

OpenTofu runs these from terraform_data provisioners:

  image  download a qcow2 image (Ubuntu's, checked against its SHA256SUMS, or
         a Talos Image Factory one) and upload it to HexOS's Install Media
         location
  disk   write that image onto a new VM's zvol (vm.device.convert)
  seed   build a NoCloud seed ISO from META_DATA, NETWORK_CONFIG and an
         optional USER_DATA, and upload it
  stop   stop a VM before OpenTofu deletes its devices

Reads TRUENAS_ENDPOINT (wss://host:port/api/current) and TRUENAS_API_KEY, the
same variables as the provider. The key needs full admin: filesystem.put
requires it.
"""

import argparse
import fcntl
import hashlib
import json
import os
import pathlib
import shutil
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.request
import uuid
from urllib.parse import urlsplit

from websockets.sync.client import connect

CACHE = pathlib.Path(__file__).resolve().parent.parent / ".cache"

# The NAS serves TrueNAS's self-signed certificate, as the provider's
# insecure = true assumes.
TLS = ssl.create_default_context()
TLS.check_hostname = False
TLS.verify_mode = ssl.CERT_NONE


def die(message):
    print(f"truenas-vm-media: {message}", file=sys.stderr)
    sys.exit(1)


def endpoint():
    url = os.environ.get("TRUENAS_ENDPOINT", "")
    if urlsplit(url).scheme != "wss":
        # TrueNAS revokes an API key that is sent over plain ws:// or http://.
        die("set TRUENAS_ENDPOINT to the wss:// API address, such as wss://10.10.40.10:444/api/current")
    return url


def api_key():
    key = os.environ.get("TRUENAS_API_KEY")
    if not key:
        die("set TRUENAS_API_KEY")
    return key


class Api:
    def __init__(self):
        self.ws = connect(endpoint(), ssl=TLS, max_size=None, open_timeout=15)
        if self.call("auth.login_with_api_key", api_key()) is not True:
            die("TrueNAS rejected the API key")

    def wait(self, job_id):
        """Wait for a job to end and return it."""
        while True:
            job = self.call("core.get_jobs", [["id", "=", job_id]])[0]
            if job["state"] == "SUCCESS":
                return job
            if job["state"] in ("FAILED", "ABORTED"):
                die(f"job {job_id} ({job['method']}) {job['state'].lower()}: {job.get('error')}")
            time.sleep(2)

    def call(self, method, *params):
        """Call a method. A job method returns its job ID; see wait."""
        call_id = str(uuid.uuid4())
        self.ws.send(json.dumps({"jsonrpc": "2.0", "id": call_id, "method": method, "params": list(params)}))
        while True:
            message = json.loads(self.ws.recv())
            if message.get("id") != call_id:
                continue
            if "error" in message:
                error = message["error"]
                detail = (error.get("data") or {}).get("reason") or error.get("message")
                die(f"{method} failed: {detail}")
            return message["result"]


def upload(api, local, dest):
    """Write a local file to dest on the NAS with filesystem.put."""
    data = json.dumps({"method": "filesystem.put", "params": [dest, {"mode": 0o644}]})
    base = "https://" + urlsplit(endpoint()).netloc
    # The key goes through curl's stdin, not its command line.
    config = f'header = "Authorization: Bearer {api_key()}"\n'
    result = subprocess.run(
        ["curl", "--silent", "--show-error", "--fail-with-body", "--insecure", "--config", "-",
         "--form", f"data={data}", "--form", f"file=@{local}", f"{base}/_upload"],
        input=config, capture_output=True, text=True,
    )
    if result.returncode != 0:
        die(f"uploading {local} failed: {result.stderr.strip()} {result.stdout.strip()}")
    api.wait(json.loads(result.stdout)["job_id"])
    size = api.call("filesystem.stat", dest)["size"]
    if size != os.path.getsize(local):
        die(f"{dest} is {size} bytes after upload, expected {os.path.getsize(local)}")
    print(f"uploaded {local} to {dest}")


def fetch(url, local):
    # Image Factory answers urllib's default User-Agent with 403.
    request = urllib.request.Request(url, headers={"User-Agent": "nimbus-casa-truenas-vm-media"})
    with urllib.request.urlopen(request, timeout=60) as response, open(local, "wb") as out:
        shutil.copyfileobj(response, out, 1 << 20)


def image(args):
    CACHE.mkdir(exist_ok=True)
    name = args.url.rsplit("/", 1)[1]
    if args.no_checksums:
        # Image Factory builds images on request and publishes no checksums;
        # the URL names the schematic and version.
        expected = None
        local = CACHE / f"{hashlib.sha256(args.url.encode()).hexdigest()[:16]}-{name}"
    else:
        sums = urllib.request.urlopen(args.url.rsplit("/", 1)[0] + "/SHA256SUMS", timeout=60).read().decode()
        expected = next((line.split()[0] for line in sums.splitlines() if line.split()[-1].lstrip("*") == name), None)
        if not expected:
            die(f"SHA256SUMS has no entry for {name}")
        local = CACHE / f"{expected[:16]}-{name}"

    if not local.exists():
        print(f"downloading {args.url}")
        fetch(args.url, local.with_suffix(".part"))
        local.with_suffix(".part").rename(local)
    if expected:
        digest = hashlib.sha256()
        with open(local, "rb") as f:
            for block in iter(lambda: f.read(1 << 20), b""):
                digest.update(block)
        if digest.hexdigest() != expected:
            local.unlink()
            die(f"{name} does not match SHA256SUMS; deleted the download")

    if not args.dest.endswith(".qcow2"):
        # vm.device.convert picks the direction from the file extension.
        die("--dest must end in .qcow2")
    upload(Api(), local, args.dest)


def disk(args):
    api = Api()
    # zvol device nodes replace spaces with +, as in HexOS's dataset names.
    device = "/dev/zvol/" + args.zvol.replace(" ", "+")
    # convert overwrites the whole zvol. Only ever write a disk no VM uses and
    # that holds no data. OpenTofu detaches a disk before it replaces the
    # image, so the attachment check alone would let a replace overwrite a
    # stopped VM's disk.
    for dev in api.call("vm.device.query", [["attributes.dtype", "=", "DISK"]]):
        if dev["attributes"].get("path") == device:
            die(f"{device} is attached to VM {dev['vm']}; refusing to overwrite it")
    zvols = api.call("pool.dataset.query", [["id", "=", args.zvol]], {"extra": {"properties": ["referenced"]}})
    if not zvols:
        die(f"zvol {args.zvol} does not exist")
    referenced = zvols[0]["referenced"]["parsed"]
    if referenced > 64 * 2**20 and not args.force:
        die(f"{args.zvol} already holds {referenced // 2**20} MiB; pass --force to overwrite it")

    # TrueNAS queues at most one other conversion and hands later callers the
    # queued job, even one for another zvol, so convert one zvol at a time and
    # check that the job is ours.
    CACHE.mkdir(exist_ok=True)
    with open(CACHE / "convert.lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        print(f"writing {args.image} to {device}")
        job = api.wait(api.call("vm.device.convert", {"source": args.image, "destination": device}))
    if job["arguments"][0]["destination"] != device:
        die(f"TrueNAS ran job {job['id']} for {job['arguments'][0]['destination']} instead of {device}")
    print(f"wrote {device}")


def seed(args):
    with tempfile.TemporaryDirectory() as tmp:
        root = pathlib.Path(tmp, "cidata")
        root.mkdir()
        for name, var in [("user-data", "USER_DATA"), ("meta-data", "META_DATA"), ("network-config", "NETWORK_CONFIG")]:
            content = os.environ.get(var)
            if content is None:
                # Talos treats user-data as its machine config. Without it,
                # the node waits in maintenance mode for talosctl.
                if var == "USER_DATA":
                    continue
                die(f"set {var}")
            (root / name).write_text(content)
        iso = pathlib.Path(tmp, "seed.iso")
        if not shutil.which("xorriso"):
            die("install xorriso to build seed ISOs (brew install xorriso)")
        subprocess.run(
            ["xorriso", "-as", "mkisofs", "-quiet", "-output", iso, "-volid", "cidata", "-joliet", "-rock", root],
            check=True,
        )
        upload(Api(), iso, args.dest)


def stop(args):
    # TrueNAS refuses to delete a running VM's devices, and the provider's
    # power resource does not stop the VM when it is destroyed.
    api = Api()
    if not api.call("vm.query", [["id", "=", args.vm]]):
        return
    if api.call("vm.status", args.vm)["state"] != "STOPPED":
        print(f"stopping VM {args.vm}")
        api.wait(api.call("vm.stop", args.vm, {"force_after_timeout": True}))
    if api.call("vm.status", args.vm)["state"] != "STOPPED":
        die(f"VM {args.vm} did not stop")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(required=True)

    p = commands.add_parser("image")
    p.add_argument("--url", required=True)
    p.add_argument("--dest", required=True, help="path on the NAS, ending in .qcow2")
    p.add_argument("--no-checksums", action="store_true", help="skip the SHA256SUMS check, for Image Factory")
    p.set_defaults(run=image)

    p = commands.add_parser("disk")
    p.add_argument("--image", required=True, help="image path on the NAS")
    p.add_argument("--zvol", required=True, help="zvol name, such as SSDs/vmdisks/connector0-disk0")
    p.add_argument("--force", action="store_true", help="overwrite a zvol that already holds data")
    p.set_defaults(run=disk)

    p = commands.add_parser("seed")
    p.add_argument("--dest", required=True, help="path on the NAS for the ISO")
    p.set_defaults(run=seed)

    p = commands.add_parser("stop")
    p.add_argument("--vm", required=True, type=int, help="TrueNAS VM ID")
    p.set_defaults(run=stop)

    args = parser.parse_args()
    args.run(args)


if __name__ == "__main__":
    main()
