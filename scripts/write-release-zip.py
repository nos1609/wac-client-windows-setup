"""Write the same Windows distribution from a Linux or Windows staging directory."""

import sys
from pathlib import Path
from zipfile import ZIP_STORED, ZipFile, ZipInfo


def write_archive(staging, archive):
    manifest = Path(__file__).with_name("package-files.txt").read_text(encoding="ascii").splitlines()
    files = sorted(path.relative_to(staging).as_posix() for path in staging.rglob("*") if path.is_file())
    if files != sorted(manifest):
        raise ValueError("Staged files differ from package-files.txt")

    with ZipFile(archive, "w", compression=ZIP_STORED) as output:
        for name in files:
            path = staging / name
            if path.is_symlink():
                raise ValueError(f"Unexpected symlink in the distribution: {name}")
            data = path.read_bytes()
            is_text = path.suffix.lower() in {".cmd", ".md", ".ps1"} or name in {"LICENSE", "VERSION"}
            if is_text and b"\0" not in data[:8000]:
                windows = data.replace(b"\r\n", b"\n").replace(b"\n", b"\r\n")
                if windows != data:
                    path.write_bytes(windows)
                data = windows

            # DOS archive bit and a fixed ZIP timestamp on every platform.
            entry = ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
            entry.create_system = 0
            entry.external_attr = 0x20
            output.writestr(entry, data, compress_type=ZIP_STORED)


if __name__ == "__main__":
    write_archive(Path(sys.argv[1]), Path(sys.argv[2]))
