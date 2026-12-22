#!/usr/bin/env python3
"""AIC8800 cfg80211 key API preflight, using OpenWrt-prepared source trees."""

import argparse
import operator
import re
import subprocess
import sys
import tempfile
from pathlib import Path


PATCH = Path(__file__).with_name("9999-local-cfg80211-cip.patch")
DRIVERS = {
    "USB": "src/USB/driver_fw/drivers/aic8800/aic8800_fdrv",
    "SDIO": "src/SDIO/driver_fw/driver/aic8800/aic8800_fdrv",
    "PCIe": "src/PCIE/driver_fw/driver/aic8800/aic8800_fdrv",
}
OPS = ("add_key", "get_key", "del_key")
KEY_TYPES = {"legacy": "bool", "CIP": "enum nl80211_key_type"}


class CompatibilityError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise CompatibilityError(message)


def read_c(path):
    # Remove comments while retaining newlines and string/character literals.
    return re.sub(
        r'("(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\')|/\*.*?\*/|//[^\n]*',
        lambda match: match[1] or " " + "\n" * match[0].count("\n"),
        path.read_text(encoding="utf-8", errors="surrogateescape"),
        flags=re.S,
    )


def tokens(source):
    return re.findall(
        r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|[A-Za-z_]\w*|0[xX][0-9a-fA-F]+|\d+|==|!=|->|[^\s]',
        source,
    )


def balanced(source, start, opening="(", closing=")"):
    """Return the text inside a C delimiter pair and the end offset."""
    require(start < len(source) and source[start] == opening, f"expected {opening}")
    depth = 0
    for match in re.finditer(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|[(){}]', source[start:]):
        if match[0] == opening:
            depth += 1
        elif match[0] == closing:
            depth -= 1
            if depth == 0:
                return source[start + 1:start + match.start()], start + match.end()
    raise CompatibilityError(f"unclosed {opening}")


def arguments(source):
    result = [[]]
    depth = 0
    for token in tokens(source):
        if token in ("(", "[", "{"):
            depth += 1
        elif token in (")", "]", "}"):
            depth -= 1
        if token == "," and depth == 0:
            result.append([])
        else:
            result[-1].append(token)
    require(depth == 0 and all(result), "malformed argument list")
    return result


def depth_at(source, offset):
    """Track surrounding preprocessor conditionals, including inactive branches."""
    depth = 0
    for match in re.finditer(r"^\s*#\s*(if|ifdef|ifndef|endif)\b", source[:offset], re.M):
        depth += -1 if match[1] == "endif" else 1
    return depth


def version_tuple(value):
    match = re.fullmatch(r"(\d+)\.(\d+)(?:\.(\d+))?(?:-rc\d+)?", value)
    require(match, f"unsupported kernel version {value!r}")
    major, minor, patch = (int(part or 0) for part in match.groups())
    # Linux KERNEL_VERSION saturates the sublevel at 255.
    return major, minor, min(patch, 255)


def active_fragment(source, kernel, thresholds):
    """Resolve the reviewed OpenWrt/version guards in key declarations and calls.

    Unknown guards must be reviewed; guessing a feature macro could make an
    inactive upstream fix appear to be enabled.
    """
    comparisons = {">=": operator.ge, ">": operator.gt, "<=": operator.le,
                   "<": operator.lt, "==": operator.eq, "!=": operator.ne}

    def condition(expression):
        expression = expression.strip()
        if expression.startswith("("):
            _, end = balanced(expression, 0)
            if end == len(expression):
                return condition(expression[1:-1])
        # The existing driver uses these predicates; no unknown macros are assumed.
        for op, combine in (("||", any), ("&&", all)):
            parts = expression.split(op)
            if len(parts) > 1:
                return combine([condition(part) for part in parts])
        if expression.startswith("!"):
            return not condition(expression[1:])
        if re.fullmatch(r"defined\s*\(\s*BUILD_OPENWRT\s*\)|BUILD_OPENWRT", expression):
            return True
        if expression in ("0", "1"):
            return expression == "1"
        match = re.fullmatch(
            r"LINUX_VERSION_CODE\s*(>=|<=|==|!=|>|<)\s*"
            r"(HIGH_KERNEL_VERSION\d*|KERNEL_VERSION\s*\(\s*\d+\s*,\s*\d+\s*,\s*\d+\s*\))",
            expression,
        )
        require(match, f"unknown preprocessor condition: {expression}")
        versions = thresholds.get(match[2], set())
        if match[2].startswith("KERNEL_VERSION"):
            versions = {version_tuple(".".join(re.findall(r"\d+", match[2])))}
        outcomes = {comparisons[match[1]](kernel, version) for version in versions}
        require(len(outcomes) == 1, f"ambiguous or undefined version guard: {expression}")
        return outcomes.pop()

    output = []
    stack = []
    for line in source.splitlines():
        directive = re.match(r"^\s*#\s*(\w+)\s*(.*?)\s*$", line)
        if not directive:
            if all(stack):
                output.append(line)
            continue
        name, expression = directive.groups()
        if name in ("if", "ifdef", "ifndef"):
            if name != "if":
                require(expression == "BUILD_OPENWRT", f"unknown guard: {line.strip()}")
                expression = ("!" if name == "ifndef" else "") + "BUILD_OPENWRT"
            stack.append(condition(expression))
        elif name == "else":
            require(stack, f"unexpected {line.strip()}")
            stack[-1] = not stack[-1]
        elif name == "endif":
            require(stack, f"unexpected {line.strip()}")
            stack.pop()
        else:
            raise CompatibilityError(f"unreviewed directive: {line.strip()}")
    require(not stack, "unclosed preprocessor conditional")
    return "\n".join(output)


def parameter_name(parameter, c_type):
    expected = tokens(c_type)
    if parameter == expected:
        return ""
    if parameter[:-1] == expected and re.fullmatch(r"[A-Za-z_]\w*", parameter[-1]):
        return parameter[-1]
    return None


def signature(source, op):
    """Check the complete C function type, including link_id and get_key's callback."""
    params = arguments(source)
    prefix = ["struct wiphy *", "struct wireless_dev *", "int", "u8"]
    suffix = {"add_key": ["const u8 *", "struct key_params *"],
              "get_key": ["const u8 *", "void *"], "del_key": ["const u8 *"]}[op]
    if op == "get_key":
        callback = params.pop()
        match = re.fullmatch(r"void \( \* (?:\w+ )?\) \( (.*) \)", " ".join(callback))
        require(match, "unknown get_key callback type")
        cb_params = arguments(match[1])
        require(len(cb_params) == 2 and all(
            parameter_name(param, expected) is not None
            for param, expected in zip(cb_params, ["void *", "struct key_params *"])
        ), "unknown get_key callback parameters")
    for kind, key_type in KEY_TYPES.items():
        expected = prefix + [key_type] + suffix
        if len(params) == len(expected):
            names = [parameter_name(param, c_type) for param, c_type in zip(params, expected)]
            if None not in names:
                return kind, names[4]
    raise CompatibilityError(f"{op}: unknown signature ({source.strip()})")


def find_one(pattern, source, description):
    matches = list(re.finditer(pattern, source, re.M))
    require(len(matches) == 1, f"{description}: expected one occurrence, found {len(matches)}")
    return matches[0]


def header_api(backports):
    require(not (backports / "backport-include/net/cfg80211.h").exists(),
            "new cfg80211 backport wrapper; review the effective header")
    source = read_c(backports / "include/net/cfg80211.h")
    struct = find_one(r"\bstruct\s+cfg80211_ops\s*\{", source, "cfg80211_ops")
    depth = depth_at(source, struct.start())
    require(depth == 0 or (depth == 1 and re.search(
        r"^\s*#\s*ifndef\s+__NET_CFG80211_H\b", source[:struct.start()], re.M
    )), "conditional cfg80211_ops definition")
    body, _ = balanced(source, struct.end() - 1, "{", "}")
    kinds = []
    for op in OPS:
        member = find_one(r"\bint\s*\(\s*\*\s*" + op + r"\s*\)\s*\(", body, op)
        require(depth_at(body, member.start()) == 0, f"cfg80211_ops.{op}: conditional declaration")
        parameters, end = balanced(body, member.end() - 1)
        require(body[end:].lstrip().startswith(";"), f"cfg80211_ops.{op}: unexpected declaration")
        kinds.append(signature(parameters, op)[0])
    require(len(set(kinds)) == 1, f"mixed cfg80211 API: {dict(zip(OPS, kinds))}")
    if kinds[0] == "CIP":
        uapi = read_c(backports / "include/uapi/linux/nl80211.h")
        enum = find_one(r"\benum\s+nl80211_key_type\s*\{", uapi, "nl80211_key_type")
        members, _ = balanced(uapi, enum.end() - 1, "{", "}")
        require(not re.search(r"^\s*#", members, re.M), "conditional nl80211 key enum")
        names = {part[0] for part in arguments(members.rstrip().rstrip(","))}
        require({"NL80211_KEYTYPE_GROUP", "NL80211_KEYTYPE_PAIRWISE"} <= names,
                "nl80211 key enum has changed")
    return kinds[0]


def check_firmware_key_api(directory):
    """The reviewed pairwise conversion targets this boolean firmware interface."""
    expected = ["struct rwnx_hw *", "u8", "u8", "bool", "u8 *", "u8",
                "u8", "u8", "struct mm_key_add_cfm *"]
    for extension in ("h", "c"):
        source = read_c(directory / f"rwnx_msg_tx.{extension}")
        function = find_one(r"\bint\s+rwnx_send_key_add\s*\(", source, "rwnx_send_key_add")
        params, end = balanced(source, function.end() - 1)
        params = arguments(params)
        require(len(params) == len(expected), "firmware key-add signature changed")
        names = [parameter_name(param, c_type) for param, c_type in zip(params, expected)]
        require(None not in names, "firmware key-add signature changed")
        if extension == "h":
            require(source[end:].lstrip().startswith(";"), "unexpected firmware key-add declaration")
            continue
        require(depth_at(source, function.start()) == 0 and names[3],
                "unexpected firmware key-add definition")
        brace = end + len(source[end:]) - len(source[end:].lstrip())
        body, _ = balanced(source, brace, "{", "}")
        assignment = find_one(r"\b\w+\s*->\s*pairwise\s*=\s*" + names[3] + r"\s*;",
                              body, "firmware pairwise assignment")
        require(depth_at(body, assignment.start()) == 0, "conditional firmware pairwise assignment")


def driver_api(directory, kernel, expected_api):
    check_firmware_key_api(directory)
    source = read_c(directory / "rwnx_main.c")
    ops = find_one(r"\bstruct\s+cfg80211_ops\s+\w+\s*=\s*\{", source, "driver cfg80211_ops")
    require(depth_at(source, ops.start()) == 0, "conditional cfg80211_ops table")
    table, _ = balanced(source, ops.end() - 1, "{", "}")
    source_tokens = tokens(source)
    thresholds = {}
    for path in (directory / "rwnx_main.c", directory / "rwnx_defs.h", directory / "rwnx_compat.h"):
        if path.is_file():
            for name, major, minor, patch in re.findall(
                r"^\s*#\s*define\s+(HIGH_KERNEL_VERSION\d*)\s+KERNEL_VERSION\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)",
                read_c(path), re.M,
            ):
                thresholds.setdefault(name, set()).add(version_tuple(f"{major}.{minor}.{patch}"))

    kinds = []
    for op in OPS:
        name = "rwnx_cfg80211_" + op
        function = find_one(r"\bstatic\s+int\s+" + name + r"\s*\(", source, name)
        require(depth_at(source, function.start()) == 0, f"{name}: conditional definition")
        parameters, end = balanced(source, function.end() - 1)
        kind, key = signature(active_fragment(parameters, kernel, thresholds), op)
        if expected_api == "CIP" and kind == "legacy":
            require(not re.search(r"\benum\s+nl80211_key_type\s+\w+", parameters),
                    f"{name}: enum adaptation exists in an inactive branch")
        require(key, f"{name}: missing key parameter name")
        kinds.append(kind)
        brace = end + len(source[end:]) - len(source[end:].lstrip())
        body, _ = balanced(source, brace, "{", "}")
        body = active_fragment(body, kernel, thresholds)
        body_tokens = tokens(body)

        registration = find_one(r"\." + op + r"\s*=", table, op + " registration")
        require(depth_at(table, registration.start()) == 0, f"{op}: conditional registration")
        require(re.match(r"\s*" + name + r"\s*,", table[registration.end():]),
                f"{op}: unexpected callback registration")
        require(source_tokens.count(name) == (3 if op == "add_key" else 2),
                f"{name}: new, missing or indirect reference")

        if op != "add_key":
            require(key not in body_tokens, f"{name}: key parameter now used; review its semantics")
            continue
        firmware = find_one(r"\brwnx_send_key_add\s*\(", body, "firmware key-add call")
        params, _ = balanced(body, firmware.end() - 1)
        firmware_args = arguments(params)
        require(len(firmware_args) == 9, "firmware key-add argument count changed")
        pairwise_arg = firmware_args[3]
        if kind == "legacy":
            require(pairwise_arg == [key] and body_tokens.count(key) == 1,
                    "legacy pairwise handling changed")
        else:
            comparison = [key, "==", "NL80211_KEYTYPE_PAIRWISE"]
            reverse = list(reversed(comparison))
            comparisons = (comparison, reverse, ["("] + comparison + [")"], ["("] + reverse + [")"])
            if pairwise_arg not in comparisons:
                require(len(pairwise_arg) == 1, "firmware pairwise argument is not a boolean comparison")
                variable = pairwise_arg[0]
                # Require an unconditional local initializer and no subsequent reassignment.
                initializers = [["bool", variable, "="] + expr + [";"]
                                for expr in comparisons]
                firmware_index = body_tokens.index("rwnx_send_key_add")
                matches = [index for index in range(firmware_index) for initializer in initializers
                           if body_tokens[index:index + len(initializer)] == initializer]
                require(len(matches) == 1 and body_tokens[:matches[0]].count("{")
                        == body_tokens[:matches[0]].count("}") and body_tokens.count(variable) == 2,
                        "missing or changed pairwise conversion in add_key")
            require(body_tokens.count(key) == 1, "unexpected use of enum key type in add_key")

        # The only direct add_key caller installs a WEP group key during connect.
        calls = list(re.finditer(r"\b" + name + r"\s*\(", source))
        require(len(calls) == 2, "add_key direct call sites changed")
        call = next(match for match in calls if match.end() != function.end())
        connect = find_one(r"\bstatic\s+int\s+rwnx_cfg80211_connect\s*\(", source, "connect")
        _, connect_end = balanced(source, connect.end() - 1)
        connect_brace = connect_end + len(source[connect_end:]) - len(source[connect_end:].lstrip())
        _, connect_end = balanced(source, connect_brace, "{", "}")
        require(connect.start() < call.start() < connect_end, "add_key call moved outside connect")
        require(depth_at(source, call.start()) == 0, "conditional direct add_key call")
        params, _ = balanced(source, call.end() - 1)
        active = active_fragment(params, kernel, thresholds)
        group = "false" if kind == "legacy" else "NL80211_KEYTYPE_GROUP"
        expected = f"wiphy, &rwnx_vif->wdev, 0, sme->key_idx, {group}, NULL, &key_params"
        require(arguments(active) == arguments(expected),
                f"direct add_key call must install a group key using {group}: {active.strip()}")
    require(len(set(kinds)) == 1, f"partial callback adaptation: {dict(zip(OPS, kinds))}")
    return kinds[0]


def classify(backports, driver, kernel):
    api = header_api(backports)
    print(f"AIC8800: mac80211 cfg80211_ops API = {api}", flush=True)
    states = {}
    for bus, directory in DRIVERS.items():
        try:
            states[bus] = driver_api(driver / directory, kernel, api)
        except CompatibilityError as error:
            raise CompatibilityError(f"{bus}: {error}") from error
        print(f"AIC8800: {bus} callbacks, registration and key call sites = {states[bus]}", flush=True)
    require(len(set(states.values())) == 1, f"partial upstream fix across buses: {states}")
    state = next(iter(states.values()))
    if api == state:
        return "upstream-fixed" if api == "CIP" else "compatible"
    require(api == "CIP" and state == "legacy", f"incompatible API: mac80211={api}, driver={state}")
    return "needs-patch"


def check_package_layout(package):
    """Verify the reviewed source paths and mac80211 header selection are still built."""
    makefile = (package / "Makefile").read_text()
    compile_block = find_one(r"^define Build/Compile\s*\n([\s\S]*?)^endef\s*$",
                             makefile, "AIC8800 Build/Compile")[1]
    for bus, directory in DRIVERS.items():
        block = find_one(
            r"^ifneq\s*\(\$\(CONFIG_PACKAGE_kmod-aic8800-" + bus.lower()
            + r"\),\)\s*\n([\s\S]*?)^endif\s*$", compile_block, f"{bus} compile block"
        )[1]
        module_dir = directory if bus == "PCIe" else str(Path(directory).parent.as_posix())
        require(re.findall(r'\bM="([^"]+)"', block) == [f"$(PKG_BUILD_DIR)/{module_dir}"]
                and 'NOSTDINC_FLAGS="$(NOSTDINC_FLAGS)"' in block,
                f"{bus}: package module path or compiler flags changed")
    flags = re.sub(r"\\\n", " ", makefile)
    flags = find_one(r"^NOSTDINC_FLAGS\s*:?=\s*([^\n]+)", flags, "AIC8800 include flags")[1].split()
    require({"-DBUILD_OPENWRT", "-I$(STAGING_DIR)/usr/include/mac80211",
             "-I$(STAGING_DIR)/usr/include/mac80211-backport"} <= set(flags),
            "AIC8800 no longer uses the reviewed mac80211 header/include configuration")


def package_variable(openwrt, package, variable):
    return subprocess.check_output(
        ["make", "-s", "--no-print-directory", "-C", str(openwrt / "package/kernel" / package),
         f"TOPDIR={openwrt}", f"val.{variable}"], text=True,
    ).strip()


def prepare(openwrt, package, parent):
    # OpenWrt's tar unpacker extracts the archive's original top-level directory.
    # Retain the real PKG_BUILD_DIR basename while isolating the entire preflight.
    build_name = Path(package_variable(openwrt, package, "PKG_BUILD_DIR")).name
    require(build_name and build_name not in (".", ".."), f"{package}: invalid PKG_BUILD_DIR")
    parent.mkdir()
    destination = parent / build_name
    # Use the package's own unpack/Build/Patch hooks and current download hash.
    subprocess.run(["make", "-C", str(openwrt), f"package/kernel/{package}/prepare",
                    f"PKG_BUILD_DIR={destination}", "NO_DEPS=1", "V=s"], check=True)
    require(destination.is_dir(), f"{package}/prepare did not produce {destination}")
    return destination


def run(openwrt):
    config = (openwrt / ".config").read_text()
    selected = set(re.findall(r"^CONFIG_PACKAGE_(kmod-aic8800(?:-[\w-]+)?)=[ym]$", config, re.M))
    wifi = selected - {"kmod-aic8800-btusb"}
    if not wifi:
        return "not-selected"
    require(wifi <= {"kmod-aic8800-usb", "kmod-aic8800-sdio", "kmod-aic8800-pcie"},
            f"unknown selected AIC8800 Wi-Fi package(s): {sorted(wifi)}")
    package = openwrt / "package/kernel/aic8800"
    check_package_layout(package)
    patch_dir = package / "patches"
    staged = patch_dir / PATCH.name
    series = patch_dir / "series"
    # A repeat preflight must inspect official sources again.
    if staged.exists():
        tracked = subprocess.check_output(
            ["git", "-C", str(openwrt), "ls-files", "--", staged.relative_to(openwrt).as_posix()],
            text=True,
        ).strip()
        if not tracked:
            require(staged.read_bytes() == PATCH.read_bytes(), f"patch name collision: {staged}")
            staged.unlink()
            if series.is_file():
                series.write_bytes(b"".join(line for line in series.read_bytes().splitlines(keepends=True)
                                            if line.strip() != PATCH.name.encode()))

    version = package_variable(openwrt, "aic8800", "LINUX_VERSION")
    kernel = version_tuple(version)
    print(f"AIC8800: checking current package sources (kernel {version})", flush=True)
    with tempfile.TemporaryDirectory(prefix="aic8800-precheck-") as temporary:
        root = Path(temporary)
        backports = prepare(openwrt, "mac80211", root / "backports")
        driver = prepare(openwrt, "aic8800", root / "aic8800")
        result = classify(backports, driver, kernel)
        if result != "needs-patch":
            return result
        require(not staged.exists(), f"official patch name collision: {staged}")
        if not series.is_file() or not series.stat().st_size:
            require(not any(path.name > PATCH.name and path.is_file() for path in patch_dir.glob("*")),
                    "upstream patch ordering changed; local patch must run after official patches")
        print(f"AIC8800: legacy callbacks with CIP API; checking {PATCH.name}", flush=True)
        try:
            subprocess.run(["patch", "--dry-run", "--force", "--fuzz=0", "-p1", "-i", str(PATCH)],
                           cwd=driver, check=True)
        except subprocess.CalledProcessError as error:
            raise CompatibilityError("local CIP patch conflicts with the officially prepared driver") from error
        old_series = series.read_bytes() if series.is_file() else None
        patch_dir.mkdir(exist_ok=True)
        try:
            staged.write_bytes(PATCH.read_bytes())
            if old_series:
                series.write_bytes(old_series.rstrip(b"\n") + b"\n" + PATCH.name.encode() + b"\n")
            # Re-run the official prepare in a fresh directory, including the staged patch.
            patched = prepare(openwrt, "aic8800", root / "patched")
            require(classify(backports, patched, kernel) == "upstream-fixed",
                    "local patch did not fully adapt the prepared drivers")
        except BaseException:
            staged.unlink(missing_ok=True)
            if old_series is not None:
                series.write_bytes(old_series)
            raise
    return "patched"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("openwrt", type=Path)
    args = parser.parse_args()
    try:
        result = run(args.openwrt.resolve())
    except (CompatibilityError, OSError, subprocess.CalledProcessError) as error:
        print(f"AIC8800: FAILED — {error}", file=sys.stderr)
        return 1
    messages = {
        "not-selected": "SKIPPED (no AIC8800 Wi-Fi driver selected)",
        "upstream-fixed": "SKIPPED (upstream CIP adaptation verified for USB/SDIO/PCIe)",
        "compatible": "SKIPPED (legacy API and driver are compatible)",
        "patched": f"APPLIED and verified {PATCH.name}",
    }
    print(f"AIC8800: {messages[result]}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
