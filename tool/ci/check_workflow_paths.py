"""Check local workflow references using the tracked checkout and SHA pins."""

import re
from pathlib import Path


def main():
    files = sorted(Path(".github/workflows").glob("*.y*ml"))
    files += sorted(Path(".github/actions").glob("**/action.y*ml"))
    missing = set()
    for file in files:
        source = file.read_text(encoding="utf-8")
        for action in re.findall(r"^\s*(?:- )?uses:\s+([^\s#]+)", source, re.M):
            if re.fullmatch(r"\./\.github/workflows/[\w.-]+\.ya?ml", action):
                if not Path(action).is_file():
                    missing.add(f"{file}: missing local workflow {action}")
            elif action.startswith("./"):
                if not any((Path(action) / name).is_file() for name in ("action.yml", "action.yaml")):
                    missing.add(f"{file}: missing local action {action}")
            elif not re.fullmatch(r"[\w./-]+@[0-9a-f]{40}", action):
                missing.add(f"{file}: unpinned external action {action}")
        paths = re.findall(r"(?<![\w/])(?:tool|test|backend|tools|integration_test|assets)"
                           r"[/\\][\w./\\-]+\.(?:dart|ps1|py|txt|sh|mjs|json)(?=[\s)\"']|$)", source)
        for path in paths:
            if not Path(path.replace("\\", "/")).is_file():
                missing.add(f"{file}: missing path {path}")
    if missing:
        print("\n".join(sorted(missing)))
    return bool(missing)


if __name__ == "__main__":
    raise SystemExit(main())
