"""Windows stand-in for the POSIX ``fcntl`` module (XDisplay AI offline package, native runtime).

The backend's draft archive (app/store/draft_archive_v8.py) takes an exclusive, non-blocking ``flock`` on a lock
file. On Windows that becomes a real byte-range lock on byte 0 through ``msvcrt.locking``; a held lock raises
``OSError(EACCES)``, which the caller already treats as "busy, retry". Remove this shim once the backend carries its
own Windows branch.
"""
import errno
import msvcrt
import os

LOCK_SH = 1
LOCK_EX = 2
LOCK_NB = 4
LOCK_UN = 8


def flock(fd, operation):
    fd = fd if isinstance(fd, int) else fd.fileno()
    position = os.lseek(fd, 0, os.SEEK_CUR)
    os.lseek(fd, 0, os.SEEK_SET)
    try:
        if operation & LOCK_UN:
            msvcrt.locking(fd, msvcrt.LK_UNLCK, 1)
            return None
        mode = msvcrt.LK_NBLCK if operation & LOCK_NB else msvcrt.LK_LOCK
        try:
            msvcrt.locking(fd, mode, 1)
        except OSError as exc:
            raise OSError(errno.EACCES, "flock: already locked") from exc
        return None
    finally:
        os.lseek(fd, position, os.SEEK_SET)


def fcntl(fd, cmd, arg=0):
    return 0


def ioctl(fd, request, arg=0, mutate_flag=True):
    raise OSError(errno.ENOTTY, "ioctl is not available on Windows")
