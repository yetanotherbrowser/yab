#!/usr/bin/env python3
"""Check that Settings > Live Folders settles after opening a populated list.

    python3 evals/live-folders-idle/check.py --bin "build/yab Dev.app/Contents/MacOS/yab"
"""
import argparse
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import sys
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import yab_socket


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bin", required=True)
    args = parser.parse_args()
    world = "lf-" + uuid.uuid4().hex[:12]
    support = yab_socket.support(world)
    support.mkdir(parents=True)
    domain = "dev.serafim.fast.test." + world
    sock = yab_socket.socket_path(world)
    bench = yab_socket.bencher(sock, timeout=8)
    process = None
    try:
        for key in ("bench", "welcomed"):
            subprocess.run(["defaults", "write", domain, key, "-bool", "true"], check=True)
        process = subprocess.Popen([args.bin], env=dict(os.environ, YAB_PROBE=world, YAB_HISTORY="own"))
        if not yab_socket.wait_for(lambda: sock.exists() or process.poll() is not None, 30) or not sock.exists():
            raise SystemExit("Test browser did not start")
        # A local stand-in with no server. No account or installed profile required.
        folder = bench("live", action="make", source="github.pulls", host="http://127.0.0.1:9")
        if not folder.get("enabled") or not folder.get("catalog"):
            raise SystemExit("Could not create the test folder")
        bench("ui", settings=True, page="general")
        opened = bench("scroll", go="liveFolders", timed=True)
        if opened.get("page") != "liveFolders":
            raise SystemExit(f"Could not open Live Folders: {opened}")
        # The timed navigation includes the first 1.2 seconds. Measure only
        # the idle page, allowing a transient redraw in one of the samples.
        samples = [bench("settingspace", seconds=1)["cpu_ms"] for _ in range(3)]
        print(f"Live Folders idle main-thread CPU (ms per second): {samples}")
        if statistics.median(samples) > 500:
            raise SystemExit("Live Folders kept the main thread busy while idle")
    finally:
        if process is not None and process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
        subprocess.run(["defaults", "delete", domain], check=False)
        shutil.rmtree(support)


if __name__ == "__main__":
    main()
