"""Windows stand-in for the POSIX ``resource`` module (XDisplay AI offline package, native runtime).

app/agents/strict_local_text_geometry.py caps its OCR child's address space with ``setrlimit(RLIMIT_AS, ...)``;
Windows has no equivalent here, so the call is a no-op and the parent's RSS watchdog (which already tolerates a
missing /proc) is the only guard. prometheus_client probes ``getpagesize``. Remove once the backend has a Windows branch.
"""
RLIMIT_AS = 9
RLIMIT_DATA = 2
RLIMIT_NOFILE = 7
RLIM_INFINITY = -1
RUSAGE_SELF = 0
RUSAGE_CHILDREN = -1


class _Usage:
    ru_utime = 0.0
    ru_stime = 0.0
    ru_maxrss = 0


def getrlimit(resource):
    return (RLIM_INFINITY, RLIM_INFINITY)


def setrlimit(resource, limits):
    return None


def getpagesize():
    return 4096


def getrusage(who):
    return _Usage()
