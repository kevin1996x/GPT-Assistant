#!/usr/bin/env python3
"""Exercise macOS installer entry point in an isolated HOME using fake OS tools.

No host app, Codex sessions, real launchd, or system permissions are touched.
Only native tool paths are substituted in the copied release script.
"""
import json
import os
import pathlib
import plistlib
import shutil
import subprocess
import tempfile
import unittest
import struct
import zlib

ROOT = pathlib.Path(__file__).resolve().parents[1]
LABEL = "local.remielle.usage"

SHIM = r'''#!/usr/bin/env python3
import json, os, pathlib, plistlib, shutil, sys
name=pathlib.Path(sys.argv[0]).name
args=sys.argv[1:]
root=pathlib.Path(os.environ["FIXTURE_STATE"])
statefile=root/"state.json"
try: state=json.loads(statefile.read_text())
except FileNotFoundError: state={"loaded":False,"running":False}
def write(): statefile.write_text(json.dumps(state))
def event(s):
    with (root/"events").open("a") as f: f.write(s+"\n")
def fail_once(op):
    flag=root/("fail-"+op)
    if flag.exists(): flag.unlink(); return True
    return False
if name=="plutil":
    try:
        op=args[0]; p=pathlib.Path(args[-1]); key=args[1] if len(args)>1 else ""
        if op=="-create": p.write_bytes(plistlib.dumps({})); sys.exit(0)
        d=plistlib.loads(p.read_bytes())
        if op=="-lint": sys.exit(0)
        if op=="-extract":
            value=d[key.split(".")[0]]
            for sub in key.split(".")[1:]: value=value[int(sub)] if isinstance(value,list) else value[sub]
            if isinstance(value,bool): print(str(value).lower())
            else: print(value)
        elif op=="-insert":
            kind,value=args[2:4]
            value=json.loads(value) if kind=="-json" else (value=="true" if kind=="-bool" else value)
            if "." in key:
                parent,index=key.split("."); d[parent].insert(int(index),value)
            else: d[key]=value
            p.write_bytes(plistlib.dumps(d))
        else: sys.exit(2)
    except (KeyError,IndexError,FileNotFoundError,ValueError,TypeError,plistlib.InvalidFileException): sys.exit(1)
elif name=="codesign":
    p=pathlib.Path(args[-1]); sys.exit(0 if (p/"valid-signature").is_file() else 1)
elif name=="ditto":
    src,dest=map(pathlib.Path,args); shutil.copytree(src,dest,dirs_exist_ok=True)
    if fail_once("staged-signature"): (dest/"valid-signature").unlink()
elif name=="launchctl":
    op=args[0]
    if op=="print":
        if not state.get("loaded"): sys.exit(1)
        print("path = "+state["path"]); print("program = "+state["program"]); print("state = "+("running" if state.get("running") else "not running"))
    elif op=="bootstrap":
        p=pathlib.Path(args[2]); event("bootstrap")
        if fail_once("bootstrap"): sys.exit(1)
        state.update(loaded=True,running=False,path=str(p),program=plistlib.loads(p.read_bytes())["ProgramArguments"][0]); write()
    elif op=="bootout":
        event("bootout")
        if fail_once("bootout"): sys.exit(1)
        state.update(loaded=False,running=False); write()
    elif op=="kickstart":
        event("kickstart")
        if fail_once("kickstart") or not state.get("loaded"): sys.exit(1)
        state["running"]=True; write()
    else: sys.exit(2)
elif name=="osascript": print(os.environ.get("FIXTURE_HOST","running"))
elif name=="defaults":
    try:
        p=pathlib.Path(os.environ["HOME"])/"Library/Preferences/local.remielle.usage.plist"
        print(plistlib.loads(p.read_bytes())[args[-1]])
    except (KeyError,FileNotFoundError): sys.exit(1)
elif name=="pgrep":
    processes=state.get("manual_processes",[])
    for proc in processes: print(proc["pid"])
    sys.exit(0 if state.get("running") or state.get("foreign_process") or processes else 1)
elif name=="ps":
    pid=int(args[args.index("-p")+1]); field=args[args.index("-o")+1].rstrip("=")
    proc=next((p for p in state.get("manual_processes",[]) if p["pid"]==pid),None)
    if proc is None: sys.exit(1)
    print(proc[field])
elif name=="kill":
    if args[0]!="-TERM": sys.exit(2)
    pid=int(args[1]); event("term:"+str(pid))
    state["manual_processes"]=[p for p in state.get("manual_processes",[]) if p["pid"]!=pid]; write()
elif name=="sleep": pass
else: sys.exit(2)
'''


class Fixture:
    def __init__(self, path):
        self.base = pathlib.Path(path)
        self.home = self.base / "home"
        self.pkg = self.base / "release"
        self.tools = self.base / "tools"
        self.state = self.base / "state"
        for p in (self.home, self.pkg / "scripts", self.tools, self.state):
            p.mkdir(parents=True, exist_ok=True)
        self.dest = self.home / "Applications/RemielleUsage.app"
        self.plist = self.home / f"Library/LaunchAgents/{LABEL}.plist"
        self.disabled = self.plist.with_suffix(".plist.disabled")
        self.prefs = self.home / f"Library/Preferences/{LABEL}.plist"
        self.prefs.parent.mkdir(parents=True)
        self.prefs.write_bytes(plistlib.dumps({"privacy.mouse.v1": True, "custom": "preserve"}))
        self.pref_bytes = self.prefs.read_bytes()
        self.pet = self.home / ".codex/pets/existing/pet.json"
        self.pet.parent.mkdir(parents=True)
        self.pet.write_text("unrelated-pet")
        self.app = self.pkg / "RemielleUsage.app"
        self.make_app(self.app, "25", "1.1.0")
        for native in ("plutil", "codesign", "ditto", "launchctl", "osascript", "pgrep", "sleep", "defaults", "ps", "kill"):
            shim = self.tools / native
            shim.write_text(SHIM)
            shim.chmod(0o755)
        self.initial_state = {"running": False, "loaded": False}
        self.set_state(self.initial_state)
        for name in ("install.sh", "show-card.command", "resume.command"):
            source = (ROOT / "scripts" / name).read_text()
            for native in ("plutil", "codesign", "ditto", "launchctl", "osascript", "pgrep", "sleep", "defaults", "ps", "kill"):
                for prefix in ("/usr/bin/", "/bin/"):
                    source = source.replace(prefix + native, str(self.tools / native))
            self.pkg.joinpath("scripts", name).write_text(source)
        # Test the same physical double-click wrapper as a release package.
        wrapper = ROOT / "install.command"
        source = wrapper.read_text() if wrapper.exists() else '#!/bin/bash\ncd "$(dirname "$0")"\nexec /bin/bash scripts/install.sh "$@"\n'
        self.pkg.joinpath("install.command").write_text(source)
        self.env = dict(os.environ, HOME=str(self.home), FIXTURE_STATE=str(self.state), FIXTURE_HOST="running")

    def make_app(self, app, build, version, *, demo=False, identifier=LABEL):
        contents = app / "Contents"
        contents.joinpath("MacOS").mkdir(parents=True, exist_ok=True)
        contents.joinpath("Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": identifier, "CFBundleExecutable": "RemielleUsage",
            "CFBundleVersion": build, "CFBundleShortVersionString": version,
            "GPTAssistantDemo": demo,
        }))
        exe = contents / "MacOS/RemielleUsage"
        exe.write_text('#!/bin/bash\n[[ "${1-}" == "--show-card" ]] || exit 9\nprintf "show-card\\n" >> "$FIXTURE_STATE/events"\n')
        exe.chmod(0o755)
        (app / "valid-signature").touch()

    def make_old(self, *, disabled=False, loaded=True, running=True, build="24"):
        self.make_app(self.dest, build, "1.0.0")
        self.plist.parent.mkdir(parents=True, exist_ok=True)
        rule = self.disabled if disabled else self.plist
        rule.write_bytes(plistlib.dumps({"Label": LABEL, "ProgramArguments": [str(self.dest / "Contents/MacOS/RemielleUsage")], "RunAtLoad": False}))
        self.old_plist_bytes = rule.read_bytes()
        self.set_state({"loaded": loaded and not disabled, "running": running and not disabled, "path": str(rule), "program": str(self.dest / "Contents/MacOS/RemielleUsage")})

    def set_state(self, state):
        self.state.joinpath("state.json").write_text(json.dumps(state))

    def get_state(self):
        return json.loads(self.state.joinpath("state.json").read_text())

    def events(self):
        p = self.state / "events"
        return p.read_text().splitlines() if p.exists() else []

    def run(self, *, host="running", fail=None, args=()):
        if fail: self.state.joinpath("fail-" + fail).touch()
        return subprocess.run(["/bin/bash", str(self.pkg / "install.command"), *args], env=dict(self.env, FIXTURE_HOST=host), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30)

    def show_card(self, *, host="running"):
        return subprocess.run(["/bin/bash", str(self.pkg / "scripts/show-card.command")], env=dict(self.env, FIXTURE_HOST=host), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30)

    def build(self, app=None):
        return plistlib.loads((app or self.dest).joinpath("Contents/Info.plist").read_bytes())["CFBundleVersion"]

    def backups(self):
        return list((self.home / "Library/Application Support/GPT Assistant/Backups").glob("*/RemielleUsage.app.backup"))


class InstallerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="gpt-install-test-")
        self.addCleanup(self.tmp.cleanup)
        self.f = Fixture(self.tmp.name)

    def assert_preserved(self):
        self.assertEqual(self.f.prefs.read_bytes(), self.f.pref_bytes)
        self.assertEqual(self.f.pet.read_text(), "unrelated-pet")

    def assert_success(self, result):
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_upgrade_stops_exact_installed_manual_duplicate(self):
        self.f.make_old()
        state=self.f.get_state(); state["manual_processes"]=[{"pid":12345,"comm":str(self.f.dest/"Contents/MacOS/RemielleUsage"),"uid":os.getuid(),"lstart":"Sat Jan  2 12:00:00 2027"}]
        self.f.set_state(state)
        self.assert_success(self.f.run())
        self.assertEqual(self.f.events(),["bootout","term:12345","bootstrap","kickstart","show-card"])
        self.assertEqual(self.f.build(),"25")
        self.assert_preserved()

    def test_upgrade_never_stops_foreign_same_name(self):
        self.f.make_old()
        state=self.f.get_state(); state["manual_processes"]=[{"pid":12345,"comm":"/foreign/RemielleUsage","uid":os.getuid(),"lstart":"Sat Jan  2 12:00:00 2027"}]
        self.f.set_state(state)
        result=self.f.run()
        self.assertNotEqual(result.returncode,0,result.stdout)
        self.assertIn("Helper is still running",result.stdout)
        self.assertFalse(any(e.startswith("term:") for e in self.f.events()))
        self.assertEqual(self.f.build(),"24")
        self.assert_preserved()

    def test_one_click_first_install_running_host_opens_card(self):
        self.assert_success(self.f.run())
        self.assertEqual(self.f.build(), "25")
        self.assertTrue(self.f.get_state()["running"])
        self.assertEqual(self.f.events(), ["bootstrap", "kickstart", "show-card"])
        self.assert_preserved()

    def test_closed_host_installs_without_start_or_card(self):
        self.assert_success(self.f.run(host="closed"))
        self.assertEqual(self.f.build(), "25")
        self.assertTrue(self.f.get_state()["loaded"])
        self.assertFalse(self.f.get_state()["running"])
        self.assertEqual(self.f.events(), ["bootstrap"])
        self.assert_preserved()

    def test_archived_dev_bundle_can_install_to_original_path(self):
        archived=self.f.pkg/"build/private/RemielleUsage.app.backup"
        archived.parent.mkdir(parents=True)
        self.f.app.rename(archived)
        self.assert_success(self.f.run())
        self.assertEqual(self.f.build(),"25")
        self.assertTrue(archived.is_dir())
        self.assertFalse((self.f.home/"Applications/RemiMate.app").exists())
        self.assert_preserved()

    def test_independent_mode_starts_without_host_and_shows_card(self):
        prefs=plistlib.loads(self.f.prefs.read_bytes());prefs["runMode.v1"]="independent"
        self.f.prefs.write_bytes(plistlib.dumps(prefs));self.f.pref_bytes=self.f.prefs.read_bytes()
        self.assert_success(self.f.run(host="closed"))
        self.assertEqual(self.f.events(),["bootstrap","kickstart","show-card"])
        self.assert_success(self.f.show_card(host="closed"))
        self.assertTrue(self.f.get_state()["running"])
        self.assert_preserved()

    def test_independent_mode_upgrade_preserves_pause(self):
        self.f.make_old(disabled=True)
        prefs=plistlib.loads(self.f.prefs.read_bytes());prefs["runMode.v1"]="independent"
        self.f.prefs.write_bytes(plistlib.dumps(prefs));self.f.pref_bytes=self.f.prefs.read_bytes()
        self.assert_success(self.f.run(host="closed"))
        self.assertTrue(self.f.disabled.exists())
        self.assertEqual(self.f.events(),[])
        self.assert_preserved()

    def test_one_click_upgrade_keeps_original_backup_and_settings(self):
        self.f.make_old()
        self.assert_success(self.f.run())
        self.assertEqual(self.f.build(), "25")
        self.assertEqual(len(self.f.backups()), 1)
        self.assertEqual(self.f.build(self.f.backups()[0]), "24")
        self.assertEqual(self.f.plist.read_bytes(), self.f.old_plist_bytes)
        self.assertTrue(self.f.get_state()["running"])
        self.assertEqual(self.f.events(), ["bootout", "bootstrap", "kickstart", "show-card"])
        self.assert_preserved()

    @staticmethod
    def write_lumen(app, shade):
        dest = app / "Contents/Resources/lumen.png"
        dest.parent.mkdir(parents=True, exist_ok=True)
        def chunk(kind, data):
            return struct.pack(">I",len(data))+kind+data+struct.pack(">I",zlib.crc32(kind+data))
        payload = b"\x89PNG\r\n\x1a\n"+chunk(b"IHDR",struct.pack(">IIBBBBB",1,1,8,6,0,0,0))
        payload += chunk(b"IDAT",zlib.compress(bytes([0,shade,0,0,255])))+chunk(b"IEND",b"")
        dest.write_bytes(payload)
        return payload

    def configure_legacy_lumen(self, old_shade=30, new_shade=60):
        self.f.make_old(build="27")
        self.f.make_app(self.f.dest,"27","1.2.0")
        self.f.make_app(self.f.app,"28","1.3.0")
        old = self.write_lumen(self.f.dest,old_shade)
        new = self.write_lumen(self.f.app,new_shade)
        local = self.f.home / "Library/Application Support/GPT Assistant/Local Artwork/lumen.png"
        return old,new,local

    def test_legacy_private_lumen_migrates_without_mutating_new_bundle(self):
        old,new,local = self.configure_legacy_lumen()
        self.assert_success(self.f.run())
        self.assertEqual(local.read_bytes(),old)
        self.assertEqual(local.stat().st_mode & 0o777,0o600)
        self.assertEqual((self.f.dest/"Contents/Resources/lumen.png").read_bytes(),new)
        self.assert_preserved()
        self.assertEqual(self.f.build(),"28")

    def test_matching_public_lumen_does_not_create_private_override(self):
        _,_,local = self.configure_legacy_lumen(old_shade=30,new_shade=30)
        self.assert_success(self.f.run())
        self.assertFalse(local.exists())
        self.assert_preserved()

    def test_local_artwork_directory_symlink_refused_before_stopping(self):
        old,new,local = self.configure_legacy_lumen()
        other = self.f.home/"unrelated"
        other.mkdir()
        local.parent.parent.mkdir(parents=True)
        local.parent.symlink_to(other,target_is_directory=True)
        result=self.f.run()
        self.assertNotEqual(result.returncode,0,result.stdout)
        self.assertEqual(self.f.build(),"27")
        self.assertEqual(self.f.events(),[])
        self.assertEqual(list(other.iterdir()),[])
        self.assert_preserved()

    def test_brand_upgrade_preserves_install_path_launch_rule_and_preferences(self):
        self.f.make_old(build="27")
        self.f.make_app(self.f.dest,"27","1.2.0")
        self.f.make_app(self.f.app,"28","1.3.0")
        info=self.f.app/"Contents/Info.plist";fields=plistlib.loads(info.read_bytes())
        fields.update(CFBundleName="RemielleUsage",CFBundleDisplayName="RemielleUsage",CFBundleDevelopmentRegion="en")
        info.write_bytes(plistlib.dumps(fields))
        localization=self.f.app/"Contents/Resources/en.lproj/InfoPlist.strings"
        localization.parent.mkdir(parents=True)
        localization.write_text('"CFBundleDisplayName" = "RemiMate";\n"CFBundleName" = "RemiMate";\n')
        self.assert_success(self.f.run())
        self.assertEqual(self.f.build(),"28")
        self.assertTrue(self.f.dest.exists())
        self.assertFalse((self.f.home/"Applications/RemiMate.app").exists())
        self.assertEqual((self.f.dest/"Contents/Resources/en.lproj/InfoPlist.strings").read_text(),localization.read_text())
        self.assertEqual(self.f.plist.read_bytes(),self.f.old_plist_bytes)
        self.assert_preserved()

    def test_backup_is_private_non_application_bundle(self):
        self.f.make_old()
        self.assert_success(self.f.run())
        self.assertFalse((self.f.home/"Applications/GPT Assistant Backups").exists())
        self.assertEqual(len(self.f.backups()),1)
        self.assertEqual(self.f.backups()[0].suffix,".backup")
        self.assertEqual(self.f.backups()[0].parent.parent.stat().st_mode&0o777,0o700)

    def test_backup_symlink_refused_before_stopping(self):
        self.f.make_old()
        parent=self.f.home/"Library/Application Support/GPT Assistant"
        parent.mkdir(parents=True)
        redirected=self.f.home/"unrelated";redirected.mkdir()
        (parent/"Backups").symlink_to(redirected,target_is_directory=True)
        result=self.f.run()
        self.assertNotEqual(result.returncode,0,result.stdout)
        self.assertEqual(self.f.events(),[])
        self.assertEqual(self.f.build(),"24")
        self.assertEqual(list(redirected.iterdir()),[])

    def test_private_app_icon_migrates_without_mutating_public_bundle(self):
        self.f.make_old()
        info=self.f.dest/"Contents/Info.plist"
        fields=plistlib.loads(info.read_bytes())
        fields.update(GPTAssistantPrivateAppIcon=True,CFBundleIconFile="Remielle-AppIcon.icns")
        info.write_bytes(plistlib.dumps(fields))
        icon=self.f.dest/"Contents/Resources/Remielle-AppIcon.icns"
        icon.parent.mkdir(parents=True)
        payload=b"icns"+struct.pack(">I",16)+b"icp4"+struct.pack(">I",8)
        icon.write_bytes(payload)
        self.assert_success(self.f.run())
        local=self.f.home/"Library/Application Support/GPT Assistant/Local Artwork/Remielle-AppIcon.icns"
        self.assertEqual(local.read_bytes(),payload)
        self.assertEqual(local.stat().st_mode&0o777,0o600)
        self.assertFalse((self.f.dest/"Contents/Resources/Remielle-AppIcon.icns").exists())
        self.assertEqual((self.f.backups()[0]/"Contents/Resources/Remielle-AppIcon.icns").read_bytes(),payload)
        self.assert_preserved()

    def test_paused_upgrade_keeps_paused(self):
        self.f.make_old(disabled=True)
        self.assert_success(self.f.run())
        self.assertEqual(self.f.build(), "25")
        self.assertTrue(self.f.disabled.exists())
        self.assertFalse(self.f.plist.exists())
        self.assertEqual(self.f.events(), [])
        self.assert_preserved()

    def test_automatic_update_expected_version_guard(self):
        self.assertEqual(self.f.run().returncode, 0)
        self.f.make_app(self.f.app, "29", "1.3.1")
        mismatch = self.f.run(args=("--update-from", "1.3.0", "28"))
        self.assertNotEqual(mismatch.returncode, 0)
        self.assertIn("Installed version changed", mismatch.stdout)
        exact = self.f.run(args=("--update-from", "1.1.0", "25"))
        self.assertEqual(exact.returncode, 0, exact.stdout)

    def test_refuses_downgrade(self):
        self.f.make_old(build="26")
        result = self.f.run()
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.f.build(), "26")
        self.assertEqual(self.f.events(), [])
        self.assert_preserved()

    def test_first_install_bootstrap_failure_rolls_back(self):
        result = self.f.run(fail="bootstrap")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertFalse(self.f.dest.exists())
        self.assertFalse(self.f.plist.exists())
        self.assertFalse(self.f.get_state()["loaded"])
        self.assert_preserved()

    def test_upgrade_bootstrap_failure_restores_original(self):
        self.f.make_old()
        result = self.f.run(fail="bootstrap")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.f.build(), "24")
        self.assertEqual(self.f.plist.read_bytes(), self.f.old_plist_bytes)
        self.assertTrue(self.f.get_state()["running"])
        self.assert_preserved()

    def test_upgrade_kickstart_failure_restores_original(self):
        self.f.make_old()
        result = self.f.run(fail="kickstart")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.f.build(), "24")
        self.assertTrue(self.f.get_state()["running"])
        self.assert_preserved()

    def test_staged_signature_failure_does_not_stop_old_helper(self):
        self.f.make_old()
        result = self.f.run(fail="staged-signature")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.f.build(), "24")
        self.assertEqual(self.f.events(), [])
        self.assert_preserved()

    def test_foreign_plist_never_stopped_or_overwritten(self):
        self.f.make_old()
        self.f.plist.write_bytes(plistlib.dumps({"Label": LABEL, "ProgramArguments": ["/unrelated"]}))
        before = self.f.plist.read_bytes()
        result = self.f.run()
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.f.plist.read_bytes(), before)
        self.assertEqual(self.f.events(), [])
        self.assertEqual(self.f.build(), "24")
        self.assert_preserved()

    def test_unknown_host_does_not_start_helper(self):
        self.assert_success(self.f.run(host="unexpected"))
        self.assertEqual(self.f.events(), ["bootstrap"])
        self.assert_preserved()

    def test_foreign_running_job_is_never_stopped(self):
        self.f.make_old()
        state = self.f.get_state()
        state["path"] = "/unrelated/service.plist"
        self.f.set_state(state)
        result = self.f.run()
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.f.events(), [])
        self.assertEqual(self.f.build(), "24")
        self.assert_preserved()

    def test_symbolic_link_installation_is_not_replaced(self):
        unrelated = self.f.home / "unrelated.app"
        unrelated.mkdir()
        self.f.dest.parent.mkdir()
        self.f.dest.symlink_to(unrelated)
        result = self.f.run()
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertTrue(self.f.dest.is_symlink())
        self.assertEqual(self.f.events(), [])
        self.assert_preserved()

    def test_show_card_supports_future_build_without_reinstall(self):
        self.f.make_app(self.f.app, "26", "1.2.0")
        self.assert_success(self.f.run(host="closed"))
        self.assert_success(self.f.show_card())
        self.assertEqual(self.f.events(), ["bootstrap", "kickstart", "show-card"])
        self.assert_preserved()

    def test_show_card_refuses_to_start_without_host(self):
        self.assert_success(self.f.run(host="closed"))
        result = self.f.show_card(host="closed")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.f.events(), ["bootstrap"])
        self.assert_preserved()

    def test_bad_candidate_bundle_identity_stops_before_install(self):
        self.f.make_app(self.f.app, "25", "1.1.0", identifier="unrelated.app")
        result = self.f.run()
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertFalse(self.f.dest.exists())
        self.assertEqual(self.f.events(), [])
        self.assert_preserved()


if __name__ == "__main__":
    unittest.main()
