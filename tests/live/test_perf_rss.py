#!/usr/bin/env python3
"""Performance and memory (RSS) regression test: verifies idle RSS stays
bounded, a 500-nick netsplit/netjoin burst (1500 raw IRC events) completes
without stalling the event loop, and post-burst RSS growth stays bounded.
Usage: test_perf_rss.py <build dir> [<source dir>]"""
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import harness  # noqa: E402

WAIT = 20
NICKS = 500


def rss_mb(pid):
    """Resident set size of pid in MiB (Linux /proc, FreeBSD ps)."""
    status = Path(f"/proc/{pid}/status")
    if status.exists():
        for line in status.read_text(errors="replace").splitlines():
            if line.startswith("VmRSS:"):
                kb = int(line.split()[1])
                return kb / 1024.0
    r = subprocess.run(["ps", "-o", "rss=", "-p", str(pid)],
                       capture_output=True, text=True, check=True)
    return int(r.stdout.strip()) / 1024.0


def is_asan_process(pid, binary):
    """Detect whether the running erssi binary is built with AddressSanitizer."""
    maps = Path(f"/proc/{pid}/maps")
    if maps.exists():
        if "libasan" in maps.read_text(errors="replace"):
            return True
    try:
        r = subprocess.run(["nm", "-D", str(binary)],
                           capture_output=True, text=True, timeout=5)
        if "__asan_init" in r.stdout:
            return True
    except Exception:
        pass
    return "ASAN_OPTIONS" in os.environ and "detect_leaks" in os.environ.get("ASAN_OPTIONS", "")


def main():
    build = Path(sys.argv[1]).resolve()
    work = Path(tempfile.mkdtemp(prefix="live-perf-rss."))
    st = {}

    def t_install():
        st["inst"] = harness.install(build, work)

    def t_start():
        st["ircd"] = harness.Ircd(work)
        port = st["ircd"].start()
        st["bob"] = harness.Client(port, "bob")
        st["bob"].__enter__()
        st["bob"].send("JOIN #test")
        st["bob"].expect("JOIN")

        st["alice"] = harness.Erssi(st["inst"], work, "alice", harness.config(port, "alice"))
        st["alice"].start()
        assert st["alice"].wait_file(st["alice"].all_log(), "has joined #test", WAIT), \
            "alice never joined #test"
        st["asan"] = is_asan_process(st["alice"].proc.pid, st["inst"].erssi)

    def t_idle_rss():
        alice = st["alice"]
        base = rss_mb(alice.proc.pid)
        st["base_rss"] = base
        limit = 350.0 if st["asan"] else 80.0
        print(f"# idle RSS: {base:.1f} MiB (limit {limit:.0f} MiB, asan={st['asan']})")
        assert base < limit, f"idle RSS too high: {base:.1f} MiB >= {limit:.0f} MiB"

    def t_netsplit_burst():
        alice = st["alice"]
        bob = st["bob"]
        t0 = time.monotonic()

        # Populate 500 nicks into #test
        for i in range(NICKS):
            bob.send(f"TESTRAW alice ::u{i:03d}!u@10.0.0.1 JOIN #test")
        # Netsplit: all 500 quit with split reason
        for i in range(NICKS):
            bob.send(f"TESTRAW alice ::u{i:03d}!u@10.0.0.1 QUIT :*.net *.split")
        # Netjoin: all 500 rejoin
        for i in range(NICKS):
            bob.send(f"TESTRAW alice ::u{i:03d}!u@10.0.0.1 JOIN #test")
        # Sentinel to confirm the entire burst has been processed and rendered
        bob.send("PRIVMSG #test :PERF_BURST_COMPLETE")

        assert alice.wait_file(alice.all_log(), "PERF_BURST_COMPLETE", 30), \
            "erssi did not finish processing 500-nick netsplit/netjoin burst"
        elapsed = time.monotonic() - t0
        limit = 20.0 if st["asan"] else 10.0
        print(f"# 500-nick split+rejoin (1500 events): {elapsed:.2f}s (limit {limit:.0f}s)")
        assert elapsed < limit, f"netsplit burst too slow: {elapsed:.2f}s >= {limit:.0f}s"

    def t_post_burst_rss():
        alice = st["alice"]
        after = rss_mb(alice.proc.pid)
        delta = after - st["base_rss"]
        limit = 120.0 if st["asan"] else 40.0
        print(f"# post-burst RSS: {after:.1f} MiB (delta {delta:+.1f} MiB, limit +{limit:.0f} MiB)")
        assert delta < limit, f"post-burst RSS growth too high: +{delta:.1f} MiB >= +{limit:.0f} MiB"

    def t_sanitizers():
        alice = st["alice"]
        alice.quit()
        assert alice.sanitizer_reports() == [], alice.sanitizer_reports()

    try:
        harness.main([t_install, t_start, t_idle_rss, t_netsplit_burst,
                      t_post_burst_rss, t_sanitizers])
    finally:
        if "bob" in st:
            st["bob"].__exit__(None, None, None)
        if "alice" in st:
            st["alice"].kill()
        if "ircd" in st:
            st["ircd"].stop()
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()
