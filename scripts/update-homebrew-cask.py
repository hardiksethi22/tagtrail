#!/usr/bin/env python3
"""Update version and sha256 fields in Casks/tagtrail.rb (stdlib-only)."""

from __future__ import annotations

import argparse
import hashlib
import re
import sys
import tempfile
from pathlib import Path

SHA256_RE = re.compile(r"^[0-9a-fA-F]{64}$")
VERSION_RE = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.-]+)?$")
VERSION_LINE_RE = re.compile(r'^(\s*version\s+)"[^"]*"(\s*)$', re.MULTILINE)
SHA256_LINE_RE = re.compile(
    r'^(\s*sha256\s+)(?::no_check|"[0-9a-fA-F]{64}")(\s*)$',
    re.MULTILINE,
)

DEFAULT_CASK_PATH = Path(__file__).resolve().parent.parent / "Casks" / "tagtrail.rb"


def normalize_version(raw: str) -> str:
    value = raw.strip()
    if value.startswith("v") and len(value) > 1 and value[1].isdigit():
        value = value[1:]
    if not VERSION_RE.fullmatch(value):
        raise ValueError(f"Invalid version string: {raw!r}")
    return value


def validate_sha256(raw: str) -> str:
    value = raw.strip().lower()
    if not SHA256_RE.fullmatch(value):
        raise ValueError(
            f"SHA-256 must be exactly 64 hexadecimal characters (got {len(value)})."
        )
    return value


def compute_file_sha256(path: Path) -> str:
    if not path.is_file():
        raise FileNotFoundError(f"Archive file not found: {path}")
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while chunk := handle.read(1024 * 1024):
            digest.update(chunk)
    return digest.hexdigest()


def render_updated_cask(content: str, version: str, sha256_hex: str) -> str:
    normalized_version = normalize_version(version)
    normalized_sha = validate_sha256(sha256_hex)

    updated, version_count = VERSION_LINE_RE.subn(
        lambda m: f'{m.group(1)}"{normalized_version}"{m.group(2)}',
        content,
    )
    if version_count != 1:
        raise ValueError(f"Expected exactly 1 version line in cask, found {version_count}.")

    updated, sha_count = SHA256_LINE_RE.subn(
        lambda m: f'{m.group(1)}"{normalized_sha}"{m.group(2)}',
        updated,
    )
    if sha_count != 1:
        raise ValueError(f"Expected exactly 1 sha256 line in cask, found {sha_count}.")

    return updated


def update_cask_file(
    cask_path: Path,
    version: str,
    sha256_hex: str,
    output_path: Path | None = None,
) -> Path:
    original = cask_path.read_text(encoding="utf-8")
    updated = render_updated_cask(original, version, sha256_hex)
    destination = output_path or cask_path
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_text(updated, encoding="utf-8")
    return destination


def run_self_test() -> None:
    sample = (
        'cask "tagtrail" do\n'
        '  version "0.3.0"\n'
        "  # placeholder comment\n"
        "  sha256 :no_check\n"
        "\n"
        '  url "https://github.com/hardiksethi22/tagtrail/releases/download/v#{version}/TagTrail-#{version}-macos-arm64.zip"\n'
        "end\n"
    )
    hex_a = "A" * 64
    updated_a = render_updated_cask(sample, "v0.3.1", hex_a)
    assert '  version "0.3.1"\n' in updated_a
    assert f'  sha256 "{"a" * 64}"\n' in updated_a
    assert "  # placeholder comment\n" in updated_a
    assert "v#{version}/TagTrail-#{version}-macos-arm64.zip" in updated_a

    # Idempotent when run again with existing lowercase hex sha256.
    assert render_updated_cask(updated_a, "0.3.1", "a" * 64) == updated_a

    # Real zip file hashing + update via temp files.
    with tempfile.TemporaryDirectory() as tmpdir:
        tmp = Path(tmpdir)
        zip_path = tmp / "TagTrail-0.4.0-macos-arm64.zip"
        payload = b"synthetic-zip-payload-for-self-test"
        zip_path.write_bytes(payload)
        expected = hashlib.sha256(payload).hexdigest()

        cask_path = tmp / "tagtrail.rb"
        cask_path.write_text(updated_a, encoding="utf-8")
        update_cask_file(cask_path, "0.4.0", compute_file_sha256(zip_path))
        result = cask_path.read_text(encoding="utf-8")
        assert '  version "0.4.0"\n' in result
        assert f'  sha256 "{expected}"\n' in result

        # Also verify the real repository cask matches the expected structure if present.
        if DEFAULT_CASK_PATH.is_file():
            repo_cask = DEFAULT_CASK_PATH.read_text(encoding="utf-8")
            repo_updated = render_updated_cask(repo_cask, "0.4.0", expected)
            assert '  version "0.4.0"\n' in repo_updated
            assert f'  sha256 "{expected}"\n' in repo_updated

    # Invalid inputs must raise ValueError.
    for bad_sha in ["", "abc123", "z" * 64, "a" * 63, "a" * 65]:
        try:
            render_updated_cask(sample, "0.3.0", bad_sha)
        except ValueError:
            pass
        else:
            raise AssertionError(f"Expected ValueError for bad sha256 {bad_sha!r}")

    for bad_ver in ["", "0.3", '0.3.0"\nputs "x', "0.3.0 beta"]:
        try:
            render_updated_cask(sample, bad_ver, "0" * 64)
        except ValueError:
            pass
        else:
            raise AssertionError(f"Expected ValueError for bad version {bad_ver!r}")

    print("update-homebrew-cask.py self-test passed.")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Update version and sha256 fields in a Homebrew Cask file."
    )
    parser.add_argument(
        "--cask",
        type=Path,
        default=DEFAULT_CASK_PATH,
        help="Path to the cask file (default: Casks/tagtrail.rb).",
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=None,
        help="Optional output path (defaults to updating --cask in place).",
    )
    parser.add_argument(
        "--version",
        dest="version",
        default=None,
        help="Release version (e.g. 0.3.0 or v0.3.0).",
    )
    digest_group = parser.add_mutually_exclusive_group()
    digest_group.add_argument(
        "--zip",
        dest="zip_path",
        type=Path,
        default=None,
        help="Path to the macOS .zip archive whose SHA-256 will be computed.",
    )
    digest_group.add_argument(
        "--sha256",
        dest="sha256",
        default=None,
        help="Explicit 64-character hexadecimal SHA-256 digest.",
    )
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="Run built-in unit tests and exit.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    if args.self_test:
        run_self_test()
        return 0

    if not args.version:
        parser.error("--version is required unless --self-test is passed.")
    if args.zip_path is None and args.sha256 is None:
        parser.error("Provide either --zip or --sha256.")

    sha_hex = (
        compute_file_sha256(args.zip_path)
        if args.zip_path is not None
        else validate_sha256(args.sha256)
    )
    destination = update_cask_file(
        args.cask,
        args.version,
        sha_hex,
        output_path=args.output,
    )
    print(f"Updated {destination} -> version={normalize_version(args.version)} sha256={sha_hex}")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"error: {exc}", file=sys.stderr)
        raise SystemExit(1)
