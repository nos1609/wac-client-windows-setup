"""Compare two independently downloaded builds before recording a release digest."""

import argparse
import hashlib
from pathlib import Path


def checked_digest(directory):
    archive = directory / "wac-client-windows-setup.zip"
    digest = hashlib.sha256(archive.read_bytes()).hexdigest().upper()
    checksum = archive.with_suffix(".zip.sha256")
    if checksum.read_bytes() != f"{digest}  {archive.name}\r\n".encode("ascii"):
        raise ValueError(f"Incorrect checksum file: {checksum}")
    return digest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("first", type=Path)
    parser.add_argument("second", type=Path)
    parser.add_argument("--record", action="store_true", help="Update the reviewed release digest")
    args = parser.parse_args()
    if args.first.samefile(args.second):
        parser.error("Use a separate directory for each build")
    digest = checked_digest(args.first)
    if checked_digest(args.second) != digest:
        parser.error("The release ZIPs have different SHA-256 digests")
    reference = Path(__file__).with_name("release-package.sha256")
    if args.record:
        reference.write_bytes((digest + "\n").encode("ascii"))
    elif reference.read_text(encoding="ascii").strip().upper() != digest:
        parser.error("The matching builds differ from the recorded release digest")
    print(digest)


if __name__ == "__main__":
    main()
