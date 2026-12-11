#!/usr/bin/env python3
"""Check that a VM, or a .pocketvm file, contains nothing identifying this Mac or its owner.

Usage: privacy-scan-disk.py <vm-folder | file.pocketvm> [more...]

  vm-folder      scans the raw disk and small files, and the VM's name
  file.pocketvm  scans the readable part of the package (header, name, small files);
                 its disk is compressed, so scan the VM folder it was exported from as well

Exit code 1 if anything is found, 2 if the scan could not be done properly.
Matches are reported by label (e.g. "username"), never printed in full.
Limit: text inside compressed or encrypted data on the disk cannot be seen by any scan like this.
"""
import errno, json, os, struct, subprocess, sys, uuid

def sh(*cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=20).stdout.strip()
    except Exception:
        return ""

def ioreg(key):
    for line in sh("ioreg", "-rd1", "-c", "IOPlatformExpertDevice").splitlines():
        if f'"{key}"' in line:
            return line.split("=", 1)[1].strip().strip('"')
    return ""

def fail(message, code=2):
    print(message)
    sys.exit(code)

user = os.environ.get("USER") or sh("id", "-un")
found = {
    "username": user,
    "home folder": os.path.expanduser("~" + user),
    "full name": sh("id", "-F"),
    "computer name": sh("scutil", "--get", "ComputerName"),
    "local host name": sh("scutil", "--get", "LocalHostName"),
    "Mac serial number": ioreg("IOPlatformSerialNumber"),
    "Mac hardware UUID": ioreg("IOPlatformUUID"),
    "git email": sh("git", "config", "--global", "--includes", "user.email"),
    "Wi-Fi MAC address": sh("sh", "-c", "ifconfig en0 | awk '/ether/{print $2}'"),
}
REQUIRED = ["username", "home folder", "full name", "computer name", "local host name",
            "Mac serial number", "Mac hardware UUID"]
# macOS hands out placeholder hardware addresses to some processes; searching for one would only
# find look-alike test data, so those are skipped (and said so).
PLACEHOLDERS = {"02:00:00:00:00:00", "00:00:00:00:00:00", "ff:ff:ff:ff:ff:ff"}

needles = {}   # label -> list of byte patterns, all lower-cased
for label, value in found.items():
    if value.lower() in PLACEHOLDERS:
        print(f"not checked: {label} (macOS hides the real one from this process)")
    elif len(value) < 5:
        print(f"not checked: {label} ({'not set on this Mac' if not value else 'too short to search for'})")
    else:
        text = value.lower()
        needles[label] = [text.encode(), text.encode("utf-16-le")]
missing = [label for label in REQUIRED if label not in needles]
if missing:
    fail("SCAN ERROR: could not read " + ", ".join(missing) + "; refusing to pass without them")
try:  # the hardware UUID also in its 16-byte binary form
    needles["Mac hardware UUID"].append(uuid.UUID(found["Mac hardware UUID"]).bytes.lower())
except ValueError:
    pass
overlap = max(len(p) for patterns in needles.values() for p in patterns)

BLOCK = 64 * 1024 * 1024
hits = {}

def check(data, where):
    low = data.lower()
    for label, patterns in needles.items():
        if any(p in low for p in patterns):
            hits.setdefault(where, set()).add(label)

def scan_file(path, where, limit=None):
    """Scans the data-bearing parts of a (possibly sparse) file. Returns bytes scanned."""
    fd = os.open(path, os.O_RDONLY)
    size = os.fstat(fd).st_size if limit is None else limit
    offset, scanned = 0, 0
    while offset < size:
        try:
            start = os.lseek(fd, offset, os.SEEK_DATA)
            try:
                end = min(os.lseek(fd, start, os.SEEK_HOLE), size)
            except OSError:
                end = size
        except OSError as e:
            if e.errno == errno.ENXIO:
                break                      # only holes remain
            start, end = offset, size      # filesystem can't report holes: read everything
        if start >= size:
            break
        position, carry = start, b""
        while position < end:
            block = os.pread(fd, min(BLOCK, end - position), position)
            if not block:
                break
            check(carry + block, where)
            carry = block[-overlap:]
            position += len(block)
            scanned += len(block)
        offset = max(end, offset + 1)
    os.close(fd)
    return scanned

def scan_folder(folder):
    if not os.path.isfile(os.path.join(folder, "disk.img")):
        fail(f"SCAN ERROR: {folder} is not a VM folder (no disk.img)")
    total = 0
    for name in sorted(os.listdir(folder)):
        path = os.path.join(folder, name)
        if not os.path.isfile(path) or name == "MachineIdentifier":
            continue
        if name == "config.json":
            # Only the name travels in an exported package; the id, MAC and ISO path stay behind.
            try:
                check(str(json.load(open(path)).get("name", "")).encode(), "the VM's name")
            except Exception:
                fail(f"SCAN ERROR: could not read {path}")
            continue
        n = scan_file(path, name)
        total += n
        print(f"scanned {name}: {n / 1e9:.2f} GB of data")
    if total == 0:
        fail(f"SCAN ERROR: nothing was scanned in {folder}")
    return total

def scan_package(path):
    with open(path, "rb") as f:
        head = f.read(12)
        if len(head) < 12 or not head.startswith(b"PVMPKG"):
            fail(f"SCAN ERROR: {path} is not a .pocketvm file")
        (length,) = struct.unpack("<I", head[8:12])
        try:
            header = json.loads(f.read(length))
        except Exception:
            fail(f"SCAN ERROR: could not read the header of {path}")
    readable = 12 + length + 4 + sum(int(entry["size"]) for entry in header.get("files", []))
    check(str(header.get("name", "")).encode(), "the VM's name")
    n = scan_file(path, os.path.basename(path) + " (header and small files)", limit=readable)
    print(f"scanned {os.path.basename(path)}: {n / 1e6:.1f} MB readable part (its disk is compressed; scan the VM folder too)")
    return n

if len(sys.argv) < 2:
    fail(__doc__.strip())
total = 0
for target in sys.argv[1:]:
    total += scan_folder(target) if os.path.isdir(target) else scan_package(target)
print(f"{len(needles)} kinds of identifier searched for, {total / 1e9:.2f} GB scanned")
if hits:
    for where, labels in hits.items():
        print(f"LEAK in {where}: {', '.join(sorted(labels))}")
    print("DISK PRIVACY SCAN FAILED")
    sys.exit(1)
print("DISK PRIVACY SCAN PASSED")
