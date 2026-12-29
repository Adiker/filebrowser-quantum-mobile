"""Check the Android backup opt-out in source and, optionally, a built APK."""

import os
from pathlib import Path
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
from zipfile import ZipFile

MAIN = Path(__file__).resolve().parents[1] / "android/app/src/main"
ANDROID = "{http://schemas.android.com/apk/res/android}"
RULES = "res/xml/data_extraction_rules.xml"
DOMAINS = {
    "root", "file", "database", "sharedpref", "external",
    "device_root", "device_file", "device_database", "device_sharedpref",
}


def check_manifest(manifest, reference):
    app = manifest.find("application")
    if app is None or app.get(ANDROID + "allowBackup") != "false":
        raise SystemExit("Expected explicit android:allowBackup=false")
    if app.get(ANDROID + "dataExtractionRules") != reference:
        raise SystemExit("Manifest must reference @xml/data_extraction_rules")


def check_rules(root):
    sections = sorted(child.tag for child in root)
    if root.tag != "data-extraction-rules" or sections != ["cloud-backup", "device-transfer"]:
        raise SystemExit("Expected one cloud-backup and one device-transfer section")
    for section in root:
        missing = DOMAINS.copy()
        for rule in section:
            domain = rule.get("domain")
            if (
                rule.tag != "exclude"
                or domain not in missing
                or len(rule)
                or rule.attrib != {"domain": domain, "path": "."}
            ):
                xml = ET.tostring(rule, encoding="unicode").strip()
                raise SystemExit(f"{section.tag}: unexpected or duplicate rule {xml}")
            missing.remove(domain)
        if missing:
            raise SystemExit(f"{section.tag}: missing exclusions for {sorted(missing)}")


def packaged_policy(resources):
    # Release builds shorten paths (e.g. res/4j.xml). Follow the unique
    # unqualified file in the resource table, including in debug builds.
    entries = re.findall(
        r"^ +resource (0x[0-9a-f]+) xml/data_extraction_rules[ \t]*\n"
        r"((?: +\([^\n]*\n?)+)",
        resources,
        re.MULTILINE,
    )
    if len(entries) != 1:
        raise SystemExit("Expected one xml/data_extraction_rules resource")
    resource_id, values = entries[0]
    match = re.fullmatch(r"\(\) \(file\) (res/\S+\.xml) type=XML", values.strip())
    if not match:
        raise SystemExit("Expected a single unqualified backup policy file")
    return "@ref/" + resource_id, match.group(1)


def check_apk(apk):
    sdk = Path(os.environ["ANDROID_HOME"])
    analyzer = sdk / "cmdline-tools/latest/bin/apkanalyzer"
    aapt = max(
        sdk.glob("build-tools/*/aapt2"),
        key=lambda p: tuple(map(int, re.findall(r"\d+", p.parent.name))),
    )

    def read_xml(*args):
        return ET.fromstring(subprocess.check_output([analyzer, *args, apk]))

    manifest = read_xml("manifest", "print")
    if manifest.get("package") != "com.adiker.filebrowser_quantum_mobile":
        raise SystemExit("Unexpected application ID")

    # apkanalyzer prints compiled XML references as @ref/0x..., so match
    # the actual resource ID instead of accepting an arbitrary XML reference.
    resources = subprocess.check_output([aapt, "dump", "resources", apk], text=True)
    reference, filename = packaged_policy(resources)
    check_manifest(manifest, reference)
    with ZipFile(apk) as archive:
        if archive.namelist().count(filename) != 1:
            raise SystemExit(f"Missing or duplicate backup policy file: {filename}")
    check_rules(read_xml("resources", "xml", "--file", filename))


if __name__ == "__main__":
    check_manifest(ET.parse(MAIN / "AndroidManifest.xml").getroot(), "@xml/data_extraction_rules")
    check_rules(ET.parse(MAIN / RULES).getroot())
    print("Source backup policy OK")
    if len(sys.argv) > 1:
        check_apk(sys.argv[1])
        print("APK backup policy OK")
