"""Link the shared Magpie profile without taking ownership of local files."""

import sys
from pathlib import Path


def install(home: Path, profile: Path):
    def link(source, target):
        target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        try:
            target.symlink_to(source)
        except FileExistsError:
            if not target.is_symlink() or target.readlink() != source:
                print(f"Keeping existing {target}", file=sys.stderr)

    link(profile / "instructions.md", home / ".codex/AGENTS.md")
    link(profile / "instructions.md", home / ".claude/CLAUDE.md")
    for root in (".agents/skills", ".claude/skills"):
        for skill in (profile / "skills").iterdir():
            if (skill / "SKILL.md").is_file():
                link(skill, home / root / skill.name)


if __name__ == "__main__":
    install(Path.home(), Path("/etc/t3-agent"))
