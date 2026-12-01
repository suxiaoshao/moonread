"""Verify the repository paths linked from the architecture document."""

from pathlib import Path
import re
from urllib.parse import unquote, urlsplit


def main() -> int:
    root = Path(__file__).resolve().parents[2]
    document = root / "docs/dev/engineering/architecture.md"
    links = re.compile(r"\]\((?:<([^>]+)>|([^\s)]+))")
    missing = False
    for line_number, line in enumerate(document.read_text(encoding="utf-8").splitlines(), start=1):
        for match in links.finditer(line):
            target = urlsplit(match[1] or match[2])
            if target.scheme or target.netloc or not target.path:
                continue
            path = (document.parent / unquote(target.path)).resolve()
            if not path.is_relative_to(root) or not path.exists():
                print(f"{document.relative_to(root)}:{line_number}: invalid repository path: {target.path}")
                missing = True
    return int(missing)


if __name__ == "__main__":
    raise SystemExit(main())
