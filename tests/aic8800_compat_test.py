import importlib.util
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.dont_write_bytecode = True
PROJECT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "aic8800_compat", PROJECT / "patches/common/aic8800/check-compat.py"
)
checker = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(checker)

COMMON_ARGS = "struct wiphy *wiphy, struct wireless_dev *wdev, int link_id, u8 key_index"
SUFFIXES = {
    "add_key": ", struct key_params *params",
    "get_key": ", void *cookie, void (*callback)(void *cookie, struct key_params *)",
    "del_key": "",
}


class Aic8800CompatibilityTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.backports = self.root / "backports"
        self.driver = self.root / "driver"
        self.kernel = (6, 18, 67)

    def header(self, api):
        key = "bool pairwise" if api == "legacy" else "enum nl80211_key_type type"
        declarations = "\n".join(
            f"int (*{op})({COMMON_ARGS}, {key}, const u8 *mac_addr{suffix});"
            for op, suffix in SUFFIXES.items()
        )
        path = self.backports / "include/net/cfg80211.h"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("#ifndef __NET_CFG80211_H\n#define __NET_CFG80211_H\n"
                        f"struct cfg80211_ops {{\n{declarations}\n}};\n#endif\n")
        path = self.backports / "include/uapi/linux/nl80211.h"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("enum nl80211_key_type { NL80211_KEYTYPE_GROUP, "
                        "NL80211_KEYTYPE_PAIRWISE, NL80211_KEYTYPE_CIGTK };\n")

    def drivers(self, api, buses=None):
        key = "bool pairwise" if api == "legacy" else "enum nl80211_key_type key_type"
        group = "false" if api == "legacy" else "NL80211_KEYTYPE_GROUP"
        prefix = """struct wiphy *wiphy,
#ifdef BUILD_OPENWRT
struct wireless_dev *wdev,
#else
struct net_device *netdev,
#endif
#if LINUX_VERSION_CODE >= HIGH_KERNEL_VERSION2
int link_id,
#endif
u8 key_index"""
        for bus in buses or checker.DRIVERS:
            directory = self.driver / checker.DRIVERS[bus]
            directory.mkdir(parents=True, exist_ok=True)
            (directory / "rwnx_defs.h").write_text(
                "#define HIGH_KERNEL_VERSION2 KERNEL_VERSION(6, 1, 0)\n"
            )
            firmware = ("int rwnx_send_key_add(struct rwnx_hw *hw, u8 vif, u8 sta, bool pairwise, "
                        "u8 *key, u8 len, u8 index, u8 cipher, struct mm_key_add_cfm *cfm)")
            (directory / "rwnx_msg_tx.h").write_text(firmware + ";\n")
            (directory / "rwnx_msg_tx.c").write_text(
                firmware + "\n{\nkey_add_req->pairwise = pairwise;\n}\n"
            )
            functions = []
            for op, suffix in SUFFIXES.items():
                body = "return 0;"
                if op == "add_key":
                    if api == "CIP":
                        body = "bool pairwise = key_type == NL80211_KEYTYPE_PAIRWISE;\n" + body
                    body = body.replace("return 0;", "return rwnx_send_key_add(a, b, c, pairwise, d, e, f, g, h);")
                functions.append(
                    f"static int rwnx_cfg80211_{op}({prefix}, {key}, const u8 *mac_addr{suffix})\n"
                    f"{{\n{body}\n}}\n"
                )
            table = "\n".join(f".{op} = rwnx_cfg80211_{op}," for op in SUFFIXES)
            functions.append(f"""static int rwnx_cfg80211_connect(void)
{{
    rwnx_cfg80211_add_key(wiphy, &rwnx_vif->wdev, 0, sme->key_idx, {group}, NULL, &key_params);
}}
static struct cfg80211_ops rwnx_cfg80211_ops = {{
{table}
}};
""")
            (directory / "rwnx_main.c").write_text("\n".join(functions))

    def classify(self):
        return checker.classify(self.backports, self.driver, self.kernel)

    def change(self, bus, old, new, count=-1):
        path = self.driver / checker.DRIVERS[bus] / "rwnx_main.c"
        source = path.read_text()
        self.assertIn(old, source)
        path.write_text(source.replace(old, new, count))

    def test_old_api_is_compatible(self):
        self.header("legacy")
        self.drivers("legacy")
        self.assertEqual(self.classify(), "compatible")

    def test_current_cip_api_requires_patch(self):
        self.header("CIP")
        self.drivers("legacy")
        self.assertEqual(self.classify(), "needs-patch")

    def test_complete_upstream_fix(self):
        self.header("CIP")
        self.drivers("CIP")
        self.assertEqual(self.classify(), "upstream-fixed")

    def test_mixed_bus_fix_fails(self):
        self.header("CIP")
        self.drivers("legacy")
        self.drivers("CIP", ["USB"])
        with self.assertRaisesRegex(checker.CompatibilityError, "partial upstream fix"):
            self.classify()

    def test_partial_callback_fix_fails(self):
        self.header("CIP")
        self.drivers("CIP")
        self.change("SDIO", "enum nl80211_key_type key_type", "bool pairwise", 1)
        with self.assertRaisesRegex(checker.CompatibilityError, "SDIO"):
            self.classify()

    def test_missing_group_conversion_fails(self):
        self.header("CIP")
        self.drivers("CIP")
        self.change("PCIe", "sme->key_idx, NL80211_KEYTYPE_GROUP", "sme->key_idx, false")
        with self.assertRaisesRegex(checker.CompatibilityError, "group key"):
            self.classify()

    def test_implicit_enum_to_bool_fails(self):
        self.header("CIP")
        self.drivers("CIP")
        self.change("USB", "bool pairwise = key_type == NL80211_KEYTYPE_PAIRWISE;",
                    "bool pairwise = key_type;")
        with self.assertRaisesRegex(checker.CompatibilityError, "pairwise conversion"):
            self.classify()

    def test_unknown_callback_signature_fails(self):
        self.header("CIP")
        self.drivers("CIP")
        path = self.backports / "include/net/cfg80211.h"
        path.write_text(path.read_text().replace("int link_id", "unsigned int link_id", 1))
        with self.assertRaisesRegex(checker.CompatibilityError, "unknown signature"):
            self.classify()

    def test_unknown_firmware_key_parameter_fails(self):
        self.header("CIP")
        self.drivers("CIP")
        path = self.driver / checker.DRIVERS["SDIO"] / "rwnx_msg_tx.h"
        path.write_text(path.read_text().replace("bool pairwise", "enum nl80211_key_type type"))
        with self.assertRaisesRegex(checker.CompatibilityError, "firmware key-add signature changed"):
            self.classify()

    def test_unknown_guard_fails(self):
        self.header("CIP")
        self.drivers("CIP")
        self.change("USB", "#ifdef BUILD_OPENWRT", "#ifdef UNKNOWN_FEATURE", 1)
        with self.assertRaisesRegex(checker.CompatibilityError, "unknown guard"):
            self.classify()

    def test_inactive_conversion_fails(self):
        self.header("CIP")
        self.drivers("CIP")
        self.change("USB", "bool pairwise = key_type == NL80211_KEYTYPE_PAIRWISE;",
                    "#if 0\nbool pairwise = key_type == NL80211_KEYTYPE_PAIRWISE;\n#endif")
        with self.assertRaisesRegex(checker.CompatibilityError, "pairwise conversion"):
            self.classify()

    def test_direct_comparison_is_compatible(self):
        self.header("CIP")
        self.drivers("CIP")
        self.change("USB", "bool pairwise = key_type == NL80211_KEYTYPE_PAIRWISE;\n", "")
        self.change("USB", "c, pairwise, d", "c, key_type == NL80211_KEYTYPE_PAIRWISE, d")
        self.assertEqual(self.classify(), "upstream-fixed")

    def test_inactive_version_gated_fix_requires_review(self):
        self.header("CIP")
        self.drivers("legacy")
        self.change("USB", "bool pairwise,",
                    "\n#if LINUX_VERSION_CODE >= KERNEL_VERSION(7, 4, 0)\n"
                    "enum nl80211_key_type key_type,\n#else\nbool pairwise,\n#endif\n", 1)
        with self.assertRaisesRegex(checker.CompatibilityError, "inactive branch"):
            self.classify()

    def test_legacy_api_with_dual_signature(self):
        self.header("legacy")
        self.drivers("legacy")
        for bus in checker.DRIVERS:
            self.change(bus, "bool pairwise,",
                        "\n#if LINUX_VERSION_CODE >= KERNEL_VERSION(7, 4, 0)\n"
                        "enum nl80211_key_type key_type,\n#else\nbool pairwise,\n#endif\n")
        self.assertEqual(self.classify(), "compatible")

    def test_openwrt_specific_dual_api_fix(self):
        self.header("CIP")
        self.drivers("CIP")
        for bus in checker.DRIVERS:
            self.change(bus, "enum nl80211_key_type key_type,",
                        "\n#if (LINUX_VERSION_CODE >= KERNEL_VERSION(7, 4, 0)) || defined(BUILD_OPENWRT)\n"
                        "enum nl80211_key_type key_type,\n#else\nbool pairwise,\n#endif\n")
            self.change(bus, "bool pairwise = key_type == NL80211_KEYTYPE_PAIRWISE;",
                        "#ifdef BUILD_OPENWRT\nbool pairwise = key_type == NL80211_KEYTYPE_PAIRWISE;\n#endif")
        self.assertEqual(self.classify(), "upstream-fixed")

    def test_driver_not_selected(self):
        (self.root / ".config").write_text("CONFIG_PACKAGE_kmod-aic8800-btusb=y\n")
        self.assertEqual(checker.run(self.root), "not-selected")

    def test_prepare_preserves_archive_directory_name(self):
        destination = self.root / "prepared"
        with patch.object(checker, "package_variable", return_value="/build_dir/backports-7.2"), \
                patch.object(checker.subprocess, "run") as make:
            make.side_effect = lambda *args, **kwargs: (destination / "backports-7.2").mkdir()
            self.assertEqual(checker.prepare(self.root, "mac80211", destination),
                             destination / "backports-7.2")
            self.assertIn(f"PKG_BUILD_DIR={destination / 'backports-7.2'}", make.call_args.args[0])

    def test_patch_conflict_stops_before_staging(self):
        (self.root / ".config").write_text("CONFIG_PACKAGE_kmod-aic8800-usb=y\n")
        directory = self.root / "package/kernel/aic8800/patches"
        directory.mkdir(parents=True)
        with patch.object(checker, "check_package_layout"), \
                patch.object(checker, "package_variable", return_value="6.18.67"), \
                patch.object(checker, "prepare", return_value=self.root), \
                patch.object(checker, "classify", return_value="needs-patch"), \
                patch.object(checker.subprocess, "run", side_effect=subprocess.CalledProcessError(1, "patch")):
            with self.assertRaisesRegex(checker.CompatibilityError, "patch conflicts"):
                checker.run(self.root)
        self.assertFalse((directory / checker.PATCH.name).exists())

    def test_compatible_upstream_skips_staging(self):
        (self.root / ".config").write_text("CONFIG_PACKAGE_kmod-aic8800-usb=y\n")
        directory = self.root / "package/kernel/aic8800/patches"
        directory.mkdir(parents=True)
        with patch.object(checker, "check_package_layout"), \
                patch.object(checker, "package_variable", return_value="6.18.67"), \
                patch.object(checker, "prepare", return_value=self.root), \
                patch.object(checker, "classify", return_value="upstream-fixed"), \
                patch.object(checker.subprocess, "run") as patch_command:
            self.assertEqual(checker.run(self.root), "upstream-fixed")
            patch_command.assert_not_called()
        self.assertFalse((directory / checker.PATCH.name).exists())

    def test_success_stages_patch_after_official_series(self):
        (self.root / ".config").write_text("CONFIG_PACKAGE_kmod-aic8800-usb=y\n")
        directory = self.root / "package/kernel/aic8800/patches"
        directory.mkdir(parents=True)
        series = directory / "series"
        series.write_bytes(b"020-upstream.patch\n")
        with patch.object(checker, "check_package_layout"), \
                patch.object(checker, "package_variable", return_value="6.18.67"), \
                patch.object(checker, "prepare", return_value=self.root) as prepare, \
                patch.object(checker, "classify", side_effect=["needs-patch", "upstream-fixed"]), \
                patch.object(checker.subprocess, "run") as patch_command:
            self.assertEqual(checker.run(self.root), "patched")
            self.assertEqual(prepare.call_count, 3)
            self.assertIn("--fuzz=0", patch_command.call_args.args[0])
        self.assertEqual((directory / checker.PATCH.name).read_bytes(), checker.PATCH.read_bytes())
        self.assertEqual(series.read_bytes(), b"020-upstream.patch\n" + checker.PATCH.name.encode() + b"\n")

    def test_failed_post_patch_check_rolls_back(self):
        (self.root / ".config").write_text("CONFIG_PACKAGE_kmod-aic8800-sdio=m\n")
        directory = self.root / "package/kernel/aic8800/patches"
        directory.mkdir(parents=True)
        series = directory / "series"
        series.write_bytes(b"020-upstream.patch\n")
        with patch.object(checker, "check_package_layout"), \
                patch.object(checker, "package_variable", return_value="6.18.67"), \
                patch.object(checker, "prepare", return_value=self.root), \
                patch.object(checker, "classify", side_effect=["needs-patch", "needs-patch"]), \
                patch.object(checker.subprocess, "run"):
            with self.assertRaisesRegex(checker.CompatibilityError, "did not fully adapt"):
                checker.run(self.root)
        self.assertFalse((directory / checker.PATCH.name).exists())
        self.assertEqual(series.read_bytes(), b"020-upstream.patch\n")


if __name__ == "__main__":
    unittest.main()
