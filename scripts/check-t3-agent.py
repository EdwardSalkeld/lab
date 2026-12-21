"""Check T3 profile installation without touching the running account."""

from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory

host = Path(__file__).resolve().parents[1] / "nixos/hosts/magpie"
install = run_path(str(host / "install-agent.py"))["install"]
profile = host / "agent"

with TemporaryDirectory() as tmp:
    home = Path(tmp)
    install(home, profile)
    install(home, profile)
    for path in [".codex/AGENTS.md", ".claude/CLAUDE.md"]:
        assert (home / path).samefile(profile / "instructions.md")
    for root in [".agents/skills", ".claude/skills"]:
        for name in ["lab-deploy", "personal-pr", "router-dns"]:
            assert (home / root / name / "SKILL.md").samefile(
                profile / "skills" / name / "SKILL.md"
            )

with TemporaryDirectory() as tmp:
    home = Path(tmp)
    for path in [
        ".codex/AGENTS.md",
        ".codex/auth.json",
        ".claude/skills/lab-deploy/SKILL.md",
    ]:
        target = home / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text("local")
    (home / ".claude/CLAUDE.md").symlink_to("absent")
    install(home, profile)
    assert (home / ".codex/AGENTS.md").read_text() == "local"
    assert (home / ".codex/auth.json").read_text() == "local"
    assert (home / ".claude/skills/lab-deploy/SKILL.md").read_text() == "local"
    assert (home / ".claude/CLAUDE.md").readlink() == Path("absent")
    assert (home / ".agents/skills/router-dns/SKILL.md").is_file()
