#!/usr/bin/env bash
# Audio Clip Recorder helper, run by Service.qml.
#
#   record.sh record <max-seconds>   record the default microphone to a new WAV
#                                    file; prints its path, then records until
#                                    SIGINT/SIGTERM or the time limit
#   record.sh open-folder            open the clips folder in the file manager
#   record.sh folder                 print the clips folder
#   record.sh discard <path>         delete a clip this script created, only
#                                    if it holds no audio (64 bytes or less)
#
# Clips go to $OMARCHY_AUDIO_CLIP_DIR, or else "<XDG music dir>/Clips"
# (~/Music/Clips by default).
#
# Exit codes: 2 bad arguments, 3 pw-record missing, 4 clips folder unusable,
# 124 the time limit stopped the recording (the file is still complete).
set -euo pipefail
umask 077

exec python3 -I - "$@" <<'PY'
import ctypes
import datetime
import errno
import fcntl
import os
import re
import select
import shutil
import signal
import stat
import subprocess
import sys
import time
import unicodedata

os.umask(0o077)
signal.signal(signal.SIGCHLD, signal.SIG_DFL)
UID = os.getuid()
CLIP_NAME_RE = re.compile(r"^clip-\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}(?:-\d{1,3})?\.wav$")
XDG_LINE_RE = re.compile(r'^XDG_MUSIC_DIR="(\$HOME(?=/|"))?([^"$`\\]*)"$')


def _is_unsafe_char(ch):
    code = ord(ch)
    if code < 32 or code == 127 or (0x80 <= code <= 0x9F):
        return True
    return unicodedata.category(ch) == "Cf"


def term_safe(value):
    s = str(value)
    out = []
    for ch in s:
        if _is_unsafe_char(ch):
            out.append(f"\\x{ord(ch):02x}" if ord(ch) < 256 else f"\\u{ord(ch):04x}")
        else:
            out.append(ch)
    return "".join(out)


def die(msg, code):
    print(f"audio-clip: {term_safe(msg)}", file=sys.stderr)
    sys.exit(code)


def _trusted_ancestor(st):
    if not stat.S_ISDIR(st.st_mode):
        return False
    if st.st_uid == 0 and (st.st_mode & stat.S_ISVTX):
        return True
    return st.st_uid in (0, UID) and not (st.st_mode & 0o022)


def _trusted_final_dir(st):
    return (
        stat.S_ISDIR(st.st_mode)
        and st.st_uid == UID
        and not (st.st_mode & 0o022)
        and bool(st.st_mode & 0o200)
    )


def open_safe_dir(raw_path, create=False, require_final_owned=True, allow_missing=False):
    """Walk raw_path from '/' using O_DIRECTORY|O_NOFOLLOW dirfds, validating
    every ancestor before creating or opening children."""
    if not raw_path or not raw_path.startswith("/"):
        die("clips folder must be an absolute path", 4)
    if len(raw_path) > 3800 or any(_is_unsafe_char(c) for c in raw_path):
        die("unusable clips folder name", 4)
    stripped = raw_path.rstrip("/")
    if not stripped:
        die("unusable clips folder: /", 4)
    parts = [p for p in stripped.split("/") if p]
    if any(p in (".", "..") for p in parts):
        die(f"unusable clips folder: {raw_path}", 4)

    cur_fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    try:
        st = os.fstat(cur_fd)
        if not _trusted_ancestor(st):
            die("untrusted root directory", 4)
        for idx, part in enumerate(parts):
            is_last = idx == len(parts) - 1
            try:
                next_fd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=cur_fd)
            except FileNotFoundError:
                if not create:
                    if allow_missing:
                        return stripped, -1
                    die(f"unusable clips folder: {stripped}", 4)
                pst = os.fstat(cur_fd)
                if not _trusted_ancestor(pst):
                    die(f"unusable clips folder parent: {stripped}", 4)
                try:
                    os.mkdir(part, 0o700, dir_fd=cur_fd)
                except FileExistsError:
                    pass
                except OSError:
                    die("cannot create clips folder", 4)
                try:
                    next_fd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=cur_fd)
                except OSError:
                    die(f"unusable clips folder: {stripped}", 4)
            except OSError:
                die(f"unusable clips folder: {stripped}", 4)

            os.close(cur_fd)
            cur_fd = next_fd
            nst = os.fstat(cur_fd)
            if is_last and require_final_owned:
                if not _trusted_final_dir(nst):
                    if nst.st_mode & 0o022:
                        die(f"clips folder is writable by others: {stripped}", 4)
                    die(f"unusable clips folder: {stripped}", 4)
            else:
                if not _trusted_ancestor(nst):
                    die(f"clips folder ancestor is untrusted: {stripped}", 4)
        result_fd = cur_fd
        cur_fd = -1
        return "/" + "/".join(parts), result_fd
    finally:
        if cur_fd >= 0:
            os.close(cur_fd)


def music_dir():
    home = os.environ.get("HOME", "")
    xdg_cfg = os.environ.get("XDG_CONFIG_HOME") or (os.path.join(home, ".config") if home else "")
    if xdg_cfg and xdg_cfg.startswith("/"):
        pfd = -1
        ffd = -1
        try:
            _, pfd = open_safe_dir(xdg_cfg, create=False, require_final_owned=False)
            ffd = os.open("user-dirs.dirs", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=pfd)
            st = os.fstat(ffd)
            if stat.S_ISREG(st.st_mode) and st.st_size <= 65536:
                os.set_blocking(ffd, True)
                chunks = []
                total = 0
                while total < 65537:
                    chunk = os.read(ffd, 65537 - total)
                    if not chunk:
                        break
                    chunks.append(chunk)
                    total += len(chunk)
                if total <= 65536:
                    text = b"".join(chunks).decode("utf-8", errors="replace")
                    for line in text.splitlines():
                        m = XDG_LINE_RE.match(line)
                        if m:
                            val = (home + m.group(2)) if m.group(1) else m.group(2)
                            if val.startswith("/") and val not in (home, home + "/"):
                                return val
                            break
        except (OSError, SystemExit):
            pass
        finally:
            if ffd >= 0:
                os.close(ffd)
            if pfd >= 0:
                os.close(pfd)
    return os.path.join(home, "Music")


def clips_dir_path():
    override = os.environ.get("OMARCHY_AUDIO_CLIP_DIR")
    if override is not None and override != "":
        return override
    return os.path.join(music_dir(), "Clips")


def state_dir_path():
    override = os.environ.get("OMARCHY_AUDIO_CLIP_STATE_DIR")
    if override is not None and override != "":
        return override
    xdg = os.environ.get("XDG_STATE_HOME", "")
    if xdg.startswith("/"):
        return os.path.join(xdg, "omarchy-audio-clip")
    home = os.environ.get("HOME", "")
    if not home or not home.startswith("/"):
        die("HOME is not set", 4)
    return os.path.join(home, ".local", "state", "omarchy-audio-clip")


def open_recorder_lock(create):
    sdir = state_dir_path()
    _, sfd = open_safe_dir(sdir, create=create, allow_missing=not create)
    if sfd < 0:
        return -1
    lfd = -1
    try:
        flags = (os.O_RDWR | os.O_CREAT) if create else os.O_RDONLY
        try:
            lfd = os.open("recorder.lock", flags | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, 0o600, dir_fd=sfd)
        except FileNotFoundError:
            if not create:
                return -1
            raise
        st = os.fstat(lfd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != UID:
            die("recorder.lock is not a regular file owned by you", 4)
        if create and (st.st_mode & 0o777) != 0o600:
            os.fchmod(lfd, 0o600)
        # Keep lock_fd off fd 3 so cmd_record's dup2(clip_fd, 3) for /dev/fd/3
        # never clobbers the supervisor lock descriptor.
        if lfd == 3:
            new_lfd = fcntl.fcntl(lfd, fcntl.F_DUPFD_CLOEXEC, 4)
            os.close(lfd)
            lfd = new_lfd
        out = lfd
        lfd = -1
        return out
    finally:
        if lfd >= 0:
            os.close(lfd)
        os.close(sfd)


def cmd_probe():
    signal.alarm(5)
    lfd = open_recorder_lock(create=False)
    if lfd < 0:
        signal.alarm(0)
        print("idle")
        return
    try:
        try:
            fcntl.flock(lfd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as exc:
            if exc.errno in (errno.EAGAIN, errno.EWOULDBLOCK):
                try:
                    raw = os.read(lfd, 32).decode("ascii", errors="replace").strip()
                except OSError:
                    raw = ""
                ts = raw if re.fullmatch(r"\d{1,15}", raw) else "0"
                signal.alarm(0)
                print(f"active {ts}")
                return
            die("could not probe recorder lock", 4)
        try:
            fcntl.flock(lfd, fcntl.LOCK_UN)
        except OSError:
            pass
        signal.alarm(0)
        print("idle")
    finally:
        os.close(lfd)


def cmd_folder():
    signal.alarm(15)
    path, fd = open_safe_dir(clips_dir_path(), create=True)
    os.close(fd)
    signal.alarm(0)
    print(path)


def cmd_open_folder():
    signal.alarm(5)
    path, fd = open_safe_dir(clips_dir_path(), create=True)
    os.close(fd)
    gio = shutil.which("gio")
    if gio:
        cmd = [gio, "open", path]
    else:
        xdg = shutil.which("xdg-open")
        if not xdg:
            signal.alarm(0)
            die("xdg-open not found", 1)
        cmd = [xdg, path]
    # Run in the caller's process group (supervised by timeout -k 1 5) so an
    # abrupt unload or deadline always kills a stalled opener instead of
    # abandoning it.
    proc = subprocess.Popen(
        cmd,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        close_fds=True,
    )
    try:
        proc.wait(timeout=4)
    except subprocess.TimeoutExpired:
        try:
            proc.kill()
        except OSError:
            pass
        try:
            proc.wait(timeout=1)
        except subprocess.TimeoutExpired:
            pass
        signal.alarm(0)
        die(f"{os.path.basename(cmd[0])} timed out", 1)
    signal.alarm(0)
    if proc.returncode != 0:
        die(f"{os.path.basename(cmd[0])} failed ({proc.returncode})", 1)


def cmd_discard(target_path):
    signal.alarm(15)
    if not target_path or "/" not in target_path:
        die(f"not a clip: {target_path}", 2)
    dir_path, dir_fd = open_safe_dir(clips_dir_path(), create=False)
    ffd = -1
    try:
        name = target_path.rsplit("/", 1)[-1]
        if target_path != f"{dir_path}/{name}" or not CLIP_NAME_RE.match(name):
            die(f"not a clip: {target_path}", 2)
        try:
            ffd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=dir_fd)
        except OSError:
            die(f"not a clip file: {target_path}", 2)
        fst = os.fstat(ffd)
        if not stat.S_ISREG(fst.st_mode) or fst.st_uid != UID:
            die(f"not a clip file: {target_path}", 2)
        try:
            fcntl.flock(ffd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            die(f"clip is still in use, kept: {target_path}", 2)
        fst = os.fstat(ffd)
        if fst.st_size > 64:
            die(f"clip has audio, kept: {target_path}", 2)
        lst = os.lstat(name, dir_fd=dir_fd)
        if (lst.st_dev, lst.st_ino) != (fst.st_dev, fst.st_ino):
            die(f"not a clip file: {target_path}", 2)
        os.unlink(name, dir_fd=dir_fd)
    finally:
        if ffd >= 0:
            os.close(ffd)
        os.close(dir_fd)
        signal.alarm(0)


def cmd_record(max_arg):
    signal.alarm(15)
    # Block SIGINT/SIGTERM during setup so an early double-press or shell stop
    # cannot kill setup after creating the clip file without handing off.
    signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGINT, signal.SIGTERM})
    if not re.fullmatch(r"[0-9]{1,5}", max_arg or ""):
        die("invalid time limit", 2)
    max_sec = int(max_arg, 10)
    if max_sec < 1 or max_sec > 86400:
        die("invalid time limit", 2)
    if not shutil.which("pw-record"):
        die("pw-record not found", 3)

    # Acquire the single-instance cross-reload recorder lock BEFORE creating
    # any clip or starting pw-record. The detached supervisor holds this lock
    # until pw-record has completely exited, so an abrupt shell reload can
    # never report idle or start a second capture while shutdown is in progress.
    lock_fd = open_recorder_lock(create=True)
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError as exc:
        os.close(lock_fd)
        if exc.errno in (errno.EAGAIN, errno.EWOULDBLOCK):
            die("a previous recording is still shutting down", 5)
        die("could not lock recorder state", 4)
    try:
        os.lseek(lock_fd, 0, os.SEEK_SET)
        os.ftruncate(lock_fd, 0)
        os.write(lock_fd, f"{int(time.time() * 1000)}\n".encode("ascii"))
    except OSError:
        pass

    dir_path, dir_fd = open_safe_dir(clips_dir_path(), create=True)
    clip_fd = -1
    name = ""
    try:
        stamp = datetime.datetime.now().strftime("%Y-%m-%d_%H-%M-%S")
        for n in range(1, 101):
            candidate = f"clip-{stamp}.wav" if n == 1 else f"clip-{stamp}-{n}.wav"
            try:
                clip_fd = os.open(
                    candidate,
                    os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC,
                    0o600,
                    dir_fd=dir_fd,
                )
                name = candidate
                break
            except FileExistsError:
                continue
            except OSError as exc:
                if exc.errno in (errno.EEXIST, errno.ELOOP):
                    continue
                die(f"could not create a clip file in {dir_path}", 4)
        if clip_fd < 0:
            die(f"no free file name in {dir_path}", 4)

        fst = os.fstat(clip_fd)
        if not stat.S_ISREG(fst.st_mode) or fst.st_uid != UID or fst.st_size != 0:
            die(f"could not create a clip file in {dir_path}", 4)
        if (fst.st_mode & 0o777) != 0o600:
            os.fchmod(clip_fd, 0o600)
        fcntl.flock(clip_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    finally:
        if dir_fd >= 0:
            os.close(dir_fd)

    # Keep the exclusively created descriptor open at fd 3 so pw-record
    # writes straight to this pinned inode without reopening any pathname.
    if clip_fd != 3:
        os.dup2(clip_fd, 3)
        os.close(clip_fd)
        clip_fd = 3
    os.set_inheritable(3, True)

    clip_path = f"{dir_path}/{name}"
    sys.stdout.write(clip_path + "\n")
    sys.stdout.flush()

    devnull = os.open(os.devnull, os.O_WRONLY | os.O_CLOEXEC)
    os.dup2(devnull, 1)
    os.close(devnull)
    signal.alarm(0)

    ctrl_r, ctrl_w = os.pipe2(os.O_CLOEXEC)
    status_r, status_w = os.pipe2(os.O_CLOEXEC)

    pid = os.fork()
    if pid == 0:
        # Detached-session supervisor: survives abrupt SIGKILL of the parent
        # (e.g. Quickshell component unload), detects parent death instantly
        # via EOF on ctrl_r, enforces max_sec, forwards SIGINT for clean WAV
        # finalization, and guarantees SIGKILL of pw-record's process group
        # after a 5-second grace period even if pw-record ignores SIGINT/SIGTERM.
        exit_code = 1
        rec_proc = None
        try:
            os.close(ctrl_w)
            os.close(status_r)
            os.setsid()
            # Detach stderr from Quickshell's pipe so an abrupt unload cannot
            # SIGPIPE pw-record while it finalizes the WAV header.
            devnull_err = os.open(os.devnull, os.O_WRONLY | os.O_CLOEXEC)
            os.dup2(devnull_err, 2)
            os.close(devnull_err)
            signal.signal(signal.SIGINT, signal.SIG_IGN)
            signal.signal(signal.SIGTERM, signal.SIG_IGN)

            # If the parent already exited or signaled stop before spawn, abort
            # without starting pw-record.
            if select.select([ctrl_r], [], [], 0)[0]:
                exit_code = 130
                os._exit(exit_code)

            sup_pid = os.getpid()

            def _rec_setup():
                os.setsid()
                signal.signal(signal.SIGINT, signal.SIG_DFL)
                signal.signal(signal.SIGTERM, signal.SIG_DFL)
                signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGINT, signal.SIGTERM})
                # Ask the kernel for SIGINT if the supervisor itself dies unexpectedly.
                try:
                    ctypes.CDLL("libc.so.6").prctl(1, int(signal.SIGINT), 0, 0, 0)
                except OSError:
                    pass
                if os.getppid() != sup_pid:
                    os.kill(os.getpid(), signal.SIGINT)

            cmd = [
                "pw-record", "--container", "wav",
                "--media-category", "Capture", "--media-role", "Communication",
                "-P", '{ node.name = "audio-clip-recorder" node.description = "Audio Clip Recorder" }',
                "--", "/dev/fd/3",
            ]
            # Inherit lock_fd into pw-record too so recorder.lock remains held
            # for the entire lifetime of pw-record even if the supervisor dies.
            os.set_inheritable(lock_fd, True)
            rec_proc = subprocess.Popen(
                cmd,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                pass_fds=(3, lock_fd),
                close_fds=True,
                preexec_fn=_rec_setup,
            )

            deadline = time.monotonic() + max_sec
            kill_deadline = None
            reason = None  # "limit" | "stop"
            forced = False

            while True:
                rc = rec_proc.poll()
                if rc is not None:
                    if forced:
                        exit_code = 137
                    elif reason == "limit":
                        exit_code = 124
                    elif rc < 0:
                        exit_code = 128 + abs(rc)
                    else:
                        exit_code = rc
                    break

                now = time.monotonic()
                if kill_deadline is None:
                    rlist, _, _ = select.select([ctrl_r], [], [], min(0.05, max(0.0, deadline - now)))
                    if rlist:
                        try:
                            os.read(ctrl_r, 64)
                        except OSError:
                            pass
                        reason = "stop"
                        kill_deadline = time.monotonic() + 5.0
                        try:
                            os.killpg(rec_proc.pid, signal.SIGINT)
                        except ProcessLookupError:
                            pass
                    elif time.monotonic() >= deadline:
                        reason = "limit"
                        kill_deadline = time.monotonic() + 5.0
                        try:
                            os.killpg(rec_proc.pid, signal.SIGINT)
                        except ProcessLookupError:
                            pass
                else:
                    if now >= kill_deadline:
                        forced = True
                        try:
                            os.killpg(rec_proc.pid, signal.SIGKILL)
                        except ProcessLookupError:
                            pass
                        try:
                            rec_proc.wait(timeout=2)
                        except subprocess.TimeoutExpired:
                            pass
                        exit_code = 137
                        break
                    time.sleep(min(0.05, max(0.005, kill_deadline - now)))
        except BaseException:
            if rec_proc is not None and rec_proc.poll() is None:
                try:
                    os.killpg(rec_proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                try:
                    rec_proc.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    pass
            exit_code = 1
        finally:
            # Always terminate any surviving descendants in the recorder's
            # process group even if the leader already exited.
            if rec_proc is not None:
                try:
                    os.killpg(rec_proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                if rec_proc.poll() is None:
                    try:
                        rec_proc.wait(timeout=2)
                    except subprocess.TimeoutExpired:
                        pass
            try:
                os.write(status_w, f"{exit_code}\n".encode("ascii"))
            except OSError:
                pass
            for fd in (3, lock_fd, ctrl_r, status_w):
                try:
                    os.close(fd)
                except OSError:
                    pass
            os._exit(exit_code)

    # Parent: holds ctrl_w open until stopped (or until SIGKILLed by Quickshell).
    # Close lock_fd in the parent so only the detached supervisor owns the lock.
    os.close(3)
    os.close(lock_fd)
    os.close(ctrl_r)
    os.close(status_w)

    def _on_stop(_signum, _frame):
        try:
            os.write(ctrl_w, b"s")
        except OSError:
            pass

    signal.signal(signal.SIGINT, _on_stop)
    signal.signal(signal.SIGTERM, _on_stop)
    signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGINT, signal.SIGTERM})

    raw_status = b""
    try:
        while True:
            try:
                chunk = os.read(status_r, 32)
            except InterruptedError:
                continue
            if not chunk:
                break
            raw_status += chunk
            if len(raw_status) >= 32:
                break
    finally:
        for fd in (ctrl_w, status_r):
            try:
                os.close(fd)
            except OSError:
                pass
        try:
            _, wstatus = os.waitpid(pid, 0)
        except ChildProcessError:
            wstatus = 0

    text = raw_status.decode("ascii", errors="replace").strip()
    if text.isdigit():
        sys.exit(int(text))
    if os.WIFEXITED(wstatus):
        sys.exit(os.WEXITSTATUS(wstatus))
    if os.WIFSIGNALED(wstatus):
        sys.exit(128 + os.WTERMSIG(wstatus))
    sys.exit(1)


args = sys.argv[1:]
cmd = args[0] if args else ""
if cmd == "record":
    cmd_record(args[1] if len(args) > 1 else "")
elif cmd == "discard":
    cmd_discard(args[1] if len(args) > 1 else "")
elif cmd == "folder":
    cmd_folder()
elif cmd == "open-folder":
    cmd_open_folder()
elif cmd == "probe":
    cmd_probe()
else:
    die("usage: record.sh record <max-seconds> | discard <path> | folder | open-folder | probe", 2)
PY
