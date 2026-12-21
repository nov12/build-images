#!/usr/bin/env python3
"""检查各镜像 Compose 示例中的公共配置段保持一致。

示例需要能单独复制使用，所以公共段落直接写在每个文件里；这里防止改了一个漏了其他。
dev-go 的 home 路径不同，比较前把用户目录统一替换为 /home/node。
tool-manager 和 dev-ssh 直接挂载共享工具目录，不使用公共安装和更新配置段，只要求代理段一致。
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
SECTIONS = {
    "common environment": ("# Update interval in seconds", '# NO_PROXY: "${NO_PROXY:-localhost,127.0.0.1,::1}"'),
    "proxy": ("# Outbound proxy (optional)", '# NO_PROXY: "${NO_PROXY:-localhost,127.0.0.1,::1}"'),
    "shared mounts": ("# Shared CLI/tool mounts across containers.", "# - /srv/shared/uvenvs:"),
}
SHARED_TOOL_SAMPLES = {"tool-manager/compose.sample.yml", "dev-ssh/compose.sample.yml"}
EXEMPT = {"common environment": SHARED_TOOL_SAMPLES, "shared mounts": SHARED_TOOL_SAMPLES}


def section(text: str, start: str, end: str) -> str | None:
    lines = text.splitlines()
    begin = next((i for i, line in enumerate(lines) if line.strip().startswith(start)), None)
    if begin is None:
        return None
    for i in range(begin, len(lines)):
        if lines[i].strip().startswith(end):
            return "\n".join(line.strip() for line in lines[begin : i + 1])
    return None


def main() -> int:
    samples = sorted(ROOT.glob("*/compose*.sample.yml"))
    failed = False
    for name, (start, end) in SECTIONS.items():
        seen: dict[str, list[str]] = {}
        for path in samples:
            if str(path.relative_to(ROOT)) in EXEMPT.get(name, ()):
                continue
            text = re.sub(r"/home/\$\{USER_NAME:-[^}]+\}", "/home/node", path.read_text())
            block = section(text, start, end)
            if block is None:
                print(f"{path.relative_to(ROOT)}: missing {name} section", file=sys.stderr)
                failed = True
                continue
            seen.setdefault(block, []).append(str(path.relative_to(ROOT)))
        if len(seen) > 1:
            failed = True
            print(f"{name} differs between samples:", file=sys.stderr)
            for block, paths in seen.items():
                print(f"  variant used by {', '.join(paths)}:", file=sys.stderr)
                print("    " + block.replace("\n", "\n    "), file=sys.stderr)
    if not failed:
        print(f"{len(samples)} Compose samples share identical common sections")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
