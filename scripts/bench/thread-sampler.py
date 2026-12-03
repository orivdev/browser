#!/usr/bin/env python3
"""Per-thread CPU time of one process over time, without task_for_pid.

Uses proc_pidinfo(PROC_PIDLISTTHREADS / PROC_PIDTHREADINFO), which works on the caller's own
processes with Developer Tools Access disabled. Prints one JSON line per interval:
{"t": seconds since start, "threads": {"<id> <name>": cpu_ms_in_interval, ...}} for threads that ran.

    thread-sampler.py --process Oriv-Bench --interval 5 --duration 1080 > threads.jsonl
"""
import argparse
import ctypes
import json
import subprocess
import sys
import time

libproc = ctypes.CDLL("/usr/lib/libproc.dylib")
PROC_PIDLISTTHREADS = 6
PROC_PIDTHREADINFO = 5


class ThreadInfo(ctypes.Structure):
    _fields_ = [("user_time", ctypes.c_uint64), ("system_time", ctypes.c_uint64),
                ("cpu_usage", ctypes.c_int32), ("policy", ctypes.c_int32), ("run_state", ctypes.c_int32),
                ("flags", ctypes.c_int32), ("sleep_time", ctypes.c_int32), ("curpri", ctypes.c_int32),
                ("priority", ctypes.c_int32), ("maxpriority", ctypes.c_int32), ("name", ctypes.c_char * 64)]


def threads(pid):
    buf = (ctypes.c_uint64 * 4096)()
    n = libproc.proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, buf, ctypes.sizeof(buf))
    out = {}
    for handle in buf[: max(n, 0) // 8]:
        info = ThreadInfo()
        if libproc.proc_pidinfo(pid, PROC_PIDTHREADINFO, ctypes.c_uint64(handle), ctypes.byref(info),
                                ctypes.sizeof(info)) == ctypes.sizeof(info):
            out[handle] = (info.name.decode(errors="replace"), info.user_time + info.system_time)
    return out


def find(process):
    r = subprocess.run(["pgrep", "-x", process], capture_output=True, text=True)
    pids = [int(p) for p in r.stdout.split()]
    return pids[0] if pids else None


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--process", required=True)
    ap.add_argument("--interval", type=float, default=5)
    ap.add_argument("--duration", type=float, default=1080)
    args = ap.parse_args()
    start = time.time()
    pid, prev = None, {}
    while time.time() - start < args.duration:
        if pid is None:
            pid = find(args.process)
            prev = threads(pid) if pid else {}
        else:
            now = threads(pid)
            if not now:
                pid = None
                continue
            row = {}
            for h, (name, ns) in now.items():
                d = ns - prev.get(h, (name, 0))[1] if h in prev else ns
                if d > 0:
                    row[f"{h & 0xffffff:x} {name or '-'}"] = round(d / 1e6, 2)
            print(json.dumps({"t": round(time.time() - start, 1), "pid": pid, "threads": row}), flush=True)
            prev = now
        time.sleep(args.interval)


if __name__ == "__main__":
    sys.exit(main())
