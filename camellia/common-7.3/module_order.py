#!/usr/bin/env python3
"""Validate the Camellia ramdisk module load order before packaging."""
import argparse
from pathlib import Path


def normalize(name):
    return name.removesuffix(".ko").replace("-", "_")


def validate_load_order(load_text, dependency_text, softdep_text=""):
    order = [line.strip() for line in load_text.splitlines()
             if line.strip() and not line.lstrip().startswith("#")]
    if not order or len(order) != len(set(order)):
        raise ValueError("modules.load is empty or contains duplicate entries")
    if any(Path(name).name != name or not name.endswith(".ko") for name in order):
        raise ValueError("expected flat .ko names in modules.load")

    dependencies = {}
    for line in dependency_text.splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        name, separator, required = line.partition(":")
        name = name.strip()
        if not separator or name in dependencies:
            raise ValueError(f"invalid or duplicate modules.dep entry {name}")
        dependencies[name] = required.split()
    if set(order) != set(dependencies):
        raise ValueError("modules.load and modules.dep list different module sets")

    positions = {name: index for index, name in enumerate(order)}
    by_name = {normalize(name): name for name in order}
    if len(by_name) != len(order):
        raise ValueError("ambiguous normalized module names")

    def require_before(provider, consumer):
        if consumer not in positions:
            raise ValueError(f"missing module {consumer}")
        if provider not in positions:
            raise ValueError(f"missing provider {provider} required by {consumer}")
        if positions[provider] >= positions[consumer]:
            raise ValueError(f"{provider} must load before {consumer}")

    # These platform devices are discovered through OF, so depmod cannot infer
    # their probe ordering from imported symbols. Keep the test09 boot order.
    if "clkbuf.ko" in positions:
        require_before("mtk-pmic-wrap.ko", "mt6397.ko")
        require_before("mt6397.ko", "clkbuf.ko")

    if "mtk-vow.ko" in positions:
        require_before("scp.ko", "mtk-vow.ko")

    for consumer, required in dependencies.items():
        for provider in required:
            require_before(provider, consumer)

    for line in softdep_text.splitlines():
        words = line.split()
        if not words or words[0] != "softdep":
            continue
        if len(words) < 3:
            raise ValueError("malformed modules.softdep entry")
        owner = by_name.get(normalize(words[1]))
        if owner is None:
            continue
        mode = None
        for word in words[2:]:
            if word in ("pre:", "post:"):
                mode = word
                continue
            if mode is None:
                raise ValueError("missing pre/post marker in modules.softdep")
            other = by_name.get(normalize(word))
            if other is None:
                continue
            if mode == "pre:":
                require_before(other, owner)
            else:
                require_before(owner, other)
    return order


def validate_stage(stage):
    stage = Path(stage)
    dependency_text = (stage / "modules.dep").read_text()
    softdep_text = (stage / "modules.softdep").read_text()
    order = validate_load_order((stage / "modules.load").read_text(),
                                dependency_text, softdep_text)
    if set(order) != {path.name for path in stage.glob("*.ko")}:
        raise ValueError("modules.load differs from the staged .ko files")
    recovery_load = stage / "modules.load.recovery"
    if recovery_load.is_file():
        validate_load_order(recovery_load.read_text(), dependency_text, softdep_text)
    return order


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", type=Path)
    arguments = parser.parse_args()
    try:
        modules = validate_stage(arguments.stage)
    except (OSError, ValueError) as error:
        parser.exit(1, f"Invalid Camellia module load order: {error}\n")
    print(f"Verified load order for {len(modules)} Camellia modules")
