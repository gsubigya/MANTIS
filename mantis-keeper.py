#!/usr/bin/env python3
"""mantis-keeper.py - one switch for the whole MANTIS stack.

Usage:
  python mantis-keeper.py start|stop|restart|status|logs|llm|run

Services are described by stack.json next to this script (or MANTIS_STACK_CONFIG):
  PostgreSQL, MongoDB, Redis, opencode serve, ScopeSentry, ScopeSentry scan node, MANTIS.

On Windows every child process is placed in a Job Object with
KILL_ON_JOB_CLOSE, so force-killing this supervisor takes the whole stack down.
A normal 'stop' shuts services down gracefully first (Postgres via pg_ctl,
Redis via redis-cli, the rest terminated).

'start' always re-applies the LLM kept in secrets/llm-config.json (or
secrets/subq-api-key.txt), creating/activating and validating the profile.
"""

import ctypes
import ctypes.wintypes as wt
import json
import os
import signal
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request

BASE = os.path.dirname(os.path.abspath(__file__))
IS_WIN = os.name == "nt"
EXE = ".exe" if IS_WIN else ""

# ---------------------------------------------------------------- config
def load_config():
    path = os.environ.get("MANTIS_STACK_CONFIG") or os.path.join(BASE, "stack.json")
    cfg = {}
    if os.path.exists(path):
        with open(path, encoding="utf-8") as fh:
            cfg = json.load(fh)
    return cfg

CFG = load_config()
PORTS = CFG.get("ports", {})
EXTRA_PATH = CFG.get("extra_path", [])
PATHS = CFG.get("paths", {})
ENABLE = CFG.get("enable", {})

def path_of(key, default):
    value = PATHS.get(key, default)
    return value if os.path.isabs(value) else os.path.abspath(os.path.join(BASE, value))

APP      = path_of("app", ".")
SERVICES = path_of("services", "services")
SECRETS  = path_of("secrets", "secrets")
LOGS     = path_of("logs", "logs")
TEMP_DIR = path_of("temp", "temp")

PIDFILE  = os.path.join(SERVICES, "mantis-keeper.pid")
STATEFILE = os.path.join(SERVICES, "mantis-keeper.state.json")
STOPFLAG = os.path.join(SERVICES, "mantis-keeper.stop")
LOGFILE  = os.path.join(LOGS, "mantis-keeper.log")

def read_secret(name, default=""):
    p = os.path.join(SECRETS, name)
    if not os.path.exists(p):
        return default
    with open(p, encoding="utf-8") as fh:
        return fh.read().strip()

def log(msg):
    line = "%s %s" % (time.strftime("%Y-%m-%d %H:%M:%S"), msg)
    print(line, flush=True)
    try:
        os.makedirs(LOGS, exist_ok=True)
        with open(LOGFILE, "a", encoding="utf-8") as fh:
            fh.write(line + "\n")
    except OSError:
        pass

# ---------------------------------------------------------------- process helpers
def port_open(port, host="127.0.0.1", timeout=0.4):
    if not port:
        return False
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
            sock.settimeout(timeout)
            return sock.connect_ex((host, int(port))) == 0
    except OSError:
        return False

def wait_port(port, seconds):
    deadline = time.time() + seconds
    while time.time() < deadline:
        if port_open(port):
            return True
        time.sleep(0.4)
    return False

def pid_alive(pid):
    if not pid or pid <= 0:
        return False
    if not IS_WIN:
        try:
            os.kill(pid, 0)
            return True
        except OSError:
            return False
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel32.OpenProcess.restype = wt.HANDLE
    kernel32.OpenProcess.argtypes = [wt.DWORD, wt.BOOL, wt.DWORD]
    kernel32.GetExitCodeProcess.argtypes = [wt.HANDLE, ctypes.POINTER(wt.DWORD)]
    kernel32.CloseHandle.argtypes = [wt.HANDLE]
    handle = kernel32.OpenProcess(0x1000, False, int(pid))
    if not handle:
        return False
    try:
        code = wt.DWORD()
        if kernel32.GetExitCodeProcess(handle, ctypes.byref(code)):
            return code.value == 259  # STILL_ACTIVE
        return False
    finally:
        kernel32.CloseHandle(handle)

# ---------------------------------------------------------------- job object
class IO_COUNTERS(ctypes.Structure):
    _fields_ = [("ReadOperationCount", ctypes.c_ulonglong), ("WriteOperationCount", ctypes.c_ulonglong),
                ("OtherOperationCount", ctypes.c_ulonglong), ("ReadTransferCount", ctypes.c_ulonglong),
                ("WriteTransferCount", ctypes.c_ulonglong), ("OtherTransferCount", ctypes.c_ulonglong)]

class JOBOBJECT_BASIC_LIMIT_INFORMATION(ctypes.Structure):
    _fields_ = [("PerProcessUserTimeLimit", ctypes.c_int64), ("PerJobUserTimeLimit", ctypes.c_int64),
                ("LimitFlags", ctypes.c_uint32), ("MinimumWorkingSetSize", ctypes.c_size_t),
                ("MaximumWorkingSetSize", ctypes.c_size_t), ("ActiveProcessLimit", ctypes.c_uint32),
                ("Affinity", ctypes.c_size_t), ("PriorityClass", ctypes.c_uint32),
                ("SchedulingClass", ctypes.c_uint32)]

class JOBOBJECT_EXTENDED_LIMIT_INFORMATION(ctypes.Structure):
    _fields_ = [("BasicLimitInformation", JOBOBJECT_BASIC_LIMIT_INFORMATION), ("IoInfo", IO_COUNTERS),
                ("ProcessMemoryLimit", ctypes.c_size_t), ("JobMemoryLimit", ctypes.c_size_t),
                ("PeakProcessMemoryUsed", ctypes.c_size_t), ("PeakJobMemoryUsed", ctypes.c_size_t)]

def create_job():
    if not IS_WIN:
        return None
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel32.CreateJobObjectW.restype = wt.HANDLE
    kernel32.CreateJobObjectW.argtypes = [wt.LPVOID, wt.LPCWSTR]
    kernel32.SetInformationJobObject.argtypes = [wt.HANDLE, ctypes.c_int, wt.LPVOID, wt.DWORD]
    job = kernel32.CreateJobObjectW(None, None)
    if not job:
        return None
    info = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
    info.BasicLimitInformation.LimitFlags = 0x2000  # KILL_ON_JOB_CLOSE
    if not kernel32.SetInformationJobObject(job, 9, ctypes.byref(info), ctypes.sizeof(info)):
        kernel32.CloseHandle(job)
        return None
    return job

def _pdeathsig():
    """Linux: kill the child when the supervisor dies (job-object equivalent)."""
    try:
        import ctypes
        libc = ctypes.CDLL("libc.so.6", use_errno=True)
        libc.prctl(1, signal.SIGKILL)  # PR_SET_PDEATHSIG
    except Exception:  # noqa: BLE001
        pass


def assign_job(job, proc):
    if not job or not IS_WIN:
        return
    try:
        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.AssignProcessToJobObject.argtypes = [wt.HANDLE, wt.HANDLE]
        kernel32.AssignProcessToJobObject(job, wt.HANDLE(int(proc._handle)))
    except Exception as exc:  # noqa: BLE001
        log("  [job] could not assign pid %s: %s" % (proc.pid, exc))

# ---------------------------------------------------------------- services
def find_opencode_cli():
    configured = CFG.get("opencode_cli")
    if configured and os.path.exists(configured):
        return configured
    local = os.environ.get("LOCALAPPDATA", "")
    candidates = [
        os.path.join(local, "Programs", "ai.opencode.desktop", "opencode-cli.exe"),
        os.path.join(local, "Programs", "opencode", "opencode.exe"),
        os.path.expanduser("~/.opencode/bin/opencode"),
        "/usr/local/bin/opencode",
    ]
    for c in candidates:
        if os.path.exists(c):
            return c
    from shutil import which
    return which("opencode")

def build_services():
    os.makedirs(TEMP_DIR, exist_ok=True)
    base_env = dict(os.environ)
    base_env["TMP"] = base_env["TEMP"] = TEMP_DIR
    svcs = []

    def add(svc):
        if os.path.exists(svc["exe"]):
            svcs.append(svc)
        else:
            log("[%s] not installed (%s) - skipped" % (svc["name"], svc["exe"]))

    add(dict(name="postgres", port=PORTS.get("postgres", 5433), timeout=40,
             exe=os.path.join(SERVICES, "pgsql", "bin", "postgres" + EXE),
             args=["-D", os.path.join(SERVICES, "pgsql-data")],
             cwd=os.path.join(SERVICES, "pgsql", "bin"), env=base_env,
             log=os.path.join(LOGS, "postgres.log"), stop="pg"))

    if ENABLE.get("scopesentry", True):
        env_ss = dict(base_env, **{
            "MONGODB_IP": "127.0.0.1", "MONGODB_PORT": str(PORTS.get("mongodb", 27017)),
            "MONGODB_DATABASE": "ScopeSentry", "REDIS_IP": "127.0.0.1",
            "REDIS_PORT": str(PORTS.get("redis", 6379)),
            "REDIS_PASSWORD": read_secret("redis-password.txt"), "TIMEZONE": "UTC",
        })
        add(dict(name="mongodb", port=PORTS.get("mongodb", 27017), timeout=600,
                 exe=os.path.join(SERVICES, "mongodb", "bin", "mongod" + EXE),
                 args=["--dbpath", os.path.join(SERVICES, "mongodb-data"),
                       "--port", str(PORTS.get("mongodb", 27017)), "--bind_ip", "127.0.0.1",
                       "--logpath", os.path.join(LOGS, "mongod.log"), "--logappend"],
                 cwd=os.path.join(SERVICES, "mongodb"), env=base_env,
                 log=os.path.join(LOGS, "mongodb.out.log"), stop="term"))
        add(dict(name="redis", port=PORTS.get("redis", 6379), timeout=30,
                 exe=os.path.join(SERVICES, "redis", "redis-server" + EXE),
                 args=["--port", str(PORTS.get("redis", 6379)), "--bind", "127.0.0.1",
                       "--requirepass", read_secret("redis-password.txt"),
                       "--dir", os.path.join(SERVICES, "redis-data")],
                 cwd=os.path.join(SERVICES, "redis"), env=base_env,
                 log=os.path.join(LOGS, "redis.log"), stop="redis"))
        add(dict(name="scopesentry", port=PORTS.get("scopesentry", 8082), timeout=60, depends=["mongodb", "redis"],
                 exe=os.path.join(SERVICES, "scopesentry", "ScopeSentry" + EXE), args=[],
                 cwd=os.path.join(SERVICES, "scopesentry"), env=env_ss,
                 log=os.path.join(LOGS, "scopesentry.log"), stop="term"))
        if ENABLE.get("scopesentry_scan", True):
            add(dict(name="scopesentry-scan", port=None, timeout=15, depends=["mongodb", "redis", "scopesentry"],
                     exe=os.path.join(SERVICES, "scopesentry-scan", "ScopeSentryScan" + EXE), args=[],
                     cwd=os.path.join(SERVICES, "scopesentry-scan"),
                     env=dict(env_ss, NodeName=CFG.get("node_name", "node-1")),
                     log=os.path.join(LOGS, "scopesentry-scan.log"), stop="term"))

    oc_cli = find_opencode_cli()
    if ENABLE.get("opencode", True) and oc_cli:
        add(dict(name="opencode", port=PORTS.get("opencode", 4096), timeout=40,
                 exe=oc_cli, args=["serve", "--hostname", "127.0.0.1", "--port", str(PORTS.get("opencode", 4096))],
                 cwd=APP, env=dict(base_env, OPENCODE_SERVER_PASSWORD=read_secret("opencode-server-password.txt")),
                 log=os.path.join(LOGS, "opencode.log"), stop="term"))

    env_app = dict(base_env)
    env_app["PATH"] = os.pathsep.join([os.path.join(BASE, "bin")] + EXTRA_PATH + [env_app.get("PATH", "")])
    add(dict(name="mantis", port=PORTS.get("mantis", 8787), timeout=90,
             exe=os.path.join(APP, "mantis" + EXE), args=[], cwd=APP, env=env_app,
             log=os.path.join(LOGS, "mantis.log"), stop="term"))
    return svcs

# ---------------------------------------------------------------- supervisor
class Supervisor:
    def __init__(self):
        self.job = create_job()
        self.procs = {}
        self.services = []
        self.stopping = False

    def start_all(self):
        os.makedirs(LOGS, exist_ok=True)
        os.makedirs(SERVICES, exist_ok=True)
        self.services = build_services()
        for svc in self.services:
            if svc["port"] is not None and port_open(svc["port"]):
                log("[%s] port %s already in use - leaving it to its current owner" % (svc["name"], svc["port"]))
                continue
            missing = False
            for dep in svc.get("depends", []):
                dep_svc = next((x for x in self.services if x["name"] == dep), None)
                if dep_svc and dep_svc["port"] and not wait_port(dep_svc["port"], 600):
                    log("[%s] dependency %s not ready - skipping" % (svc["name"], dep))
                    missing = True
                    break
            if missing:
                continue
            os.makedirs(os.path.dirname(svc["log"]) or ".", exist_ok=True)
            out = open(svc["log"], "ab")
            flags = 0x08000000 | 0x00000200 if IS_WIN else 0  # CREATE_NO_WINDOW | NEW_PROCESS_GROUP
            try:
                extra = {"creationflags": flags} if IS_WIN else {"preexec_fn": _pdeathsig}
                proc = subprocess.Popen([svc["exe"]] + svc["args"], cwd=svc["cwd"], env=svc["env"],
                                        stdout=out, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                        close_fds=True, **extra)
            except OSError as exc:
                log("[%s] failed to start: %s" % (svc["name"], exc))
                out.close()
                continue
            self.procs[svc["name"]] = proc
            assign_job(self.job, proc)
            log("[%s] started pid %s" % (svc["name"], proc.pid))
            if svc["port"] is None:
                time.sleep(3)
                log("[%s] running (no port)" % svc["name"])
            elif not wait_port(svc["port"], svc["timeout"]):
                log("[%s] WARNING: port %s not ready after %ss" % (svc["name"], svc["port"], svc["timeout"]))
            else:
                log("[%s] ready on %s" % (svc["name"], svc["port"]))
        self.write_state()

    def write_state(self):
        state = {"supervisor": os.getpid(), "started": time.time(), "services": {}}
        for svc in self.services:
            proc = self.procs.get(svc["name"])
            state["services"][svc["name"]] = {"port": svc["port"], "pid": proc.pid if proc else None}
        with open(STATEFILE, "w", encoding="utf-8") as fh:
            json.dump(state, fh, indent=2)

    def terminate(self, proc, name):
        if proc.poll() is not None:
            return
        proc.terminate()
        try:
            proc.wait(8)
        except subprocess.TimeoutExpired:
            proc.kill()
            try:
                proc.wait(5)
            except subprocess.TimeoutExpired:
                pass

    def stop_all(self):
        log("stopping stack ...")
        for svc in reversed(self.services):
            name = svc["name"]
            proc = self.procs.get(name)
            if proc is None:
                continue
            if svc["stop"] == "pg" and proc.poll() is None:
                try:
                    subprocess.run([os.path.join(SERVICES, "pgsql", "bin", "pg_ctl" + EXE), "-D",
                                    os.path.join(SERVICES, "pgsql-data"), "stop", "-m", "fast", "-w"],
                                   timeout=60, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    log("[postgres] stopped gracefully")
                    continue
                except Exception:  # noqa: BLE001
                    pass
            elif svc["stop"] == "redis" and proc.poll() is None:
                try:
                    subprocess.run([os.path.join(SERVICES, "redis", "redis-cli" + EXE), "-h", "127.0.0.1",
                                    "-p", str(PORTS.get("redis", 6379)), "shutdown", "nosave"],
                                   timeout=15, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                   env=dict(os.environ, REDISCLI_AUTH=read_secret("redis-password.txt")))
                    log("[redis] stopped gracefully")
                    continue
                except Exception:  # noqa: BLE001
                    pass
            self.terminate(proc, name)
            log("[%s] stopped" % name)
        if self.job and IS_WIN:
            try:
                ctypes.WinDLL("kernel32").CloseHandle(wt.HANDLE(self.job))
            except Exception:  # noqa: BLE001
                pass
            self.job = None

    # ------------------------------------------------------------ LLM auto-config
    def _http(self, method, url, body=None, token=None):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(url, data=data, method=method)
        if token:
            req.add_header("Authorization", "Bearer " + token)
        if data is not None:
            req.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(req, timeout=90) as resp:
                raw = resp.read().decode("utf-8", "replace")
                return json.loads(raw) if raw.strip() else {}
        except urllib.error.HTTPError as exc:
            return {"_status": exc.code, "_body": exc.read().decode("utf-8", "replace")}
        except Exception as exc:  # noqa: BLE001
            return {"_status": 0, "_body": str(exc)}

    def configure_llm(self):
        """Keep the API link+key in a file on disk and the AI just works."""
        key_file = os.path.join(SECRETS, "subq-api-key.txt")
        cfg_file = os.path.join(SECRETS, "llm-config.json")
        try:
            if os.path.exists(cfg_file):
                cfg = json.load(open(cfg_file, encoding="utf-8"))
            elif os.path.exists(key_file):
                cfg = {
                    "name": "SubQ Savant 1.4 Free",
                    "base_url": "https://opencode.ai/inference/openai/v1",
                    "model": "subq-savant-1.4-free",
                    "session_header_key": "x-opencode-session",
                    "api_key": open(key_file, encoding="utf-8").read().strip(),
                }
            else:
                log("[llm] no API key kept in secrets - engine stays idle")
                return False
        except (OSError, ValueError) as exc:
            log("[llm] cannot read llm config: %s" % exc)
            return False
        api_key = (cfg.get("api_key") or "").strip()
        if not api_key:
            log("[llm] API key is empty - engine stays idle")
            return False
        base = CFG.get("mantis_url") or "http://127.0.0.1:%s" % PORTS.get("mantis", 8787)
        token = read_secret("mantis-token.txt")
        if not token:
            pw = read_secret("mantis-admin-password.txt")
            login = self._http("POST", base + "/api/auth/login", {"username": "MANTIS", "password": pw})
            token = login.get("token") or ""
        payload = {
            "name": cfg.get("name") or "Primary LLM",
            "format": "openai",
            "base_url": cfg.get("base_url") or "https://opencode.ai/inference/openai/v1",
            "model": cfg.get("model") or "subq-savant-1.4-free",
            "api_key": api_key, "streaming": True, "priority": 100,
            "context_window_k": int(cfg.get("context_window_k") or 200),
        }
        if cfg.get("session_header_key"):
            payload["session_header_key"] = cfg["session_header_key"]
        profiles = self._http("GET", base + "/api/llm/profiles", token=token)
        for p in profiles.get("profiles", []) if isinstance(profiles, dict) else []:
            if p.get("name") == payload["name"]:
                payload["id"] = int(p.get("id"))
                break
        saved = self._http("POST", base + "/api/llm/profiles", payload, token)
        pid = saved.get("id") if isinstance(saved, dict) else None
        if not pid:
            log("[llm] could not save profile: %s" % saved)
            return False
        self._http("POST", base + "/api/llm/profiles/active", {"id": pid}, token)
        test = self._http("POST", base + "/api/llm/test", {
            "provider": "openai", "model": payload["model"], "base_url": payload["base_url"],
            "api_key": api_key, "session_header_key": payload.get("session_header_key", ""),
        }, token)
        if isinstance(test, dict) and test.get("ok"):
            log("[llm] configured + validated: %s (%sms)" % (payload["model"], test.get("latency_ms")))
            return True
        log("[llm] configured but validation failed: %s" % test)
        return False

    def run(self):
        os.makedirs(SERVICES, exist_ok=True)
        with open(PIDFILE, "w", encoding="utf-8") as fh:
            fh.write(str(os.getpid()))
        if os.path.exists(STOPFLAG):
            os.remove(STOPFLAG)

        def on_signal(signum, _frame):
            log("signal %s received - stopping" % signum)
            self.stopping = True

        for sig in (signal.SIGINT, signal.SIGTERM):
            try:
                signal.signal(sig, on_signal)
            except (ValueError, OSError):
                pass
        try:
            self.start_all()
            self.configure_llm()
            log("supervisor running (pid %s). Use 'stop' to shut everything down." % os.getpid())
            while not self.stopping:
                if os.path.exists(STOPFLAG):
                    log("stop flag detected")
                    break
                for name, proc in list(self.procs.items()):
                    if proc.poll() is not None:
                        log("[%s] exited with code %s" % (name, proc.returncode))
                        del self.procs[name]
                time.sleep(1.5)
        finally:
            self.stop_all()
            for p in (PIDFILE, STATEFILE):
                try:
                    os.remove(p)
                except OSError:
                    pass
            log("supervisor stopped")

# ---------------------------------------------------------------- commands
def cmd_start():
    if os.path.exists(PIDFILE):
        try:
            pid = int(open(PIDFILE, encoding="utf-8").read().strip())
        except (OSError, ValueError):
            pid = 0
        if pid_alive(pid):
            print("already running (supervisor pid %s)" % pid)
            return 0
    if os.path.exists(STOPFLAG):
        os.remove(STOPFLAG)
    launch_time = time.time()
    flags = 0x00000008 | 0x00000200 | 0x08000000 if IS_WIN else 0
    detach = {"creationflags": flags} if IS_WIN else {"start_new_session": True}
    subprocess.Popen([sys.executable, os.path.abspath(__file__), "run"],
                     close_fds=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL, **detach)
    deadline = time.time() + 240
    while time.time() < deadline:
        if os.path.exists(STATEFILE) and os.path.getmtime(STATEFILE) >= launch_time:
            break
        time.sleep(1)
    cmd_status()
    return 0

def cmd_stop():
    if not os.path.exists(PIDFILE):
        print("nothing to stop (no supervisor pid file)")
        return 0
    try:
        pid = int(open(PIDFILE, encoding="utf-8").read().strip())
    except (OSError, ValueError):
        print("bad pid file")
        return 1
    if not pid_alive(pid):
        print("supervisor not running (stale pid file)")
        for p in (PIDFILE, STATEFILE):
            try:
                os.remove(p)
            except OSError:
                pass
        return 0
    open(STOPFLAG, "w").close()
    print("stop requested, waiting for the stack to shut down ...")
    deadline = time.time() + 120
    while time.time() < deadline and pid_alive(pid):
        time.sleep(1)
    if pid_alive(pid):
        print("supervisor did not stop in time, terminating it (job object kills the stack)")
        if IS_WIN:
            subprocess.run(["taskkill", "/PID", str(pid), "/T", "/F"], capture_output=True)
        else:
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
    try:
        os.remove(STOPFLAG)
    except OSError:
        pass
    print("stopped")
    return 0

def cmd_status():
    if os.path.exists(STATEFILE):
        state = json.load(open(STATEFILE, encoding="utf-8"))
        sup = state.get("supervisor")
        print("supervisor: pid %s (%s)" % (sup, "running" if pid_alive(sup) else "not running"))
        for name, info in state.get("services", {}).items():
            port = info.get("port")
            if port is None:
                print("  %-16s %-9s pid %s" % (name, "worker", info.get("pid")))
            else:
                print("  %-16s port %-5s %-9s pid %s" % (name, port,
                      "LISTENING" if port_open(port) else "closed", info.get("pid")))
    else:
        print("supervisor: not running")
    print("MANTIS UI: %s" % (CFG.get("mantis_url") or "http://127.0.0.1:%s" % PORTS.get("mantis", 8787)))
    return 0

def cmd_logs():
    if not os.path.exists(LOGFILE):
        print("no log yet at %s" % LOGFILE)
        return 0
    with open(LOGFILE, encoding="utf-8", errors="replace") as fh:
        print("".join(fh.readlines()[-60:]), end="")
    return 0

def main():
    action = sys.argv[1] if len(sys.argv) > 1 else "start"
    if action == "start":
        return cmd_start()
    if action == "stop":
        return cmd_stop()
    if action == "restart":
        cmd_stop()
        return cmd_start()
    if action == "status":
        return cmd_status()
    if action == "logs":
        return cmd_logs()
    if action == "llm":
        return 0 if Supervisor().configure_llm() else 2
    if action == "run":
        Supervisor().run()
        return 0
    print(__doc__)
    return 2

if __name__ == "__main__":
    sys.exit(main())
