#!/usr/bin/env python3
import hashlib
import importlib.util
import json
import plistlib
import stat
import struct
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]

def load(name,path):
    spec=importlib.util.spec_from_file_location(name,path)
    module=importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

class ManifestTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(prefix="gpt-manifest-tests-")
        self.addCleanup(self.temp.cleanup)
        self.root=Path(self.temp.name)
        self.tool=load("manifest_tool",ROOT/"scripts/create-update-manifest.py")

    @staticmethod
    def pe(version=(1,3,0),machine=0x8664):
        b=bytearray(1024)
        b[:2]=b"MZ";struct.pack_into("<I",b,60,128)
        b[128:132]=b"PE\0\0";struct.pack_into("<HH",b,132,machine,1)
        struct.pack_into("<HH",b,148,240,0x22)
        struct.pack_into("<H",b,152,0x20b)
        struct.pack_into("<I",b,152+108,16)
        struct.pack_into("<II",b,152+128,0x1000,512)
        struct.pack_into("<IIII",b,392+8,512,0x1000,512,512)
        for off,key,target in [(0,16,0x80000018),(24,1,0x80000030),(48,1033,72)]:
            struct.pack_into("<HHII",b,512+off+12,0,1,key,target)
        struct.pack_into("<IIII",b,512+72,0x1060,92,0,0)
        start=512+96
        struct.pack_into("<HHH",b,start,92,52,0)
        key="VS_VERSION_INFO\0".encode("utf-16-le")
        b[start+6:start+6+len(key)]=key
        major,minor,patch=version
        ms=(major<<16)|minor;ls=patch<<16
        struct.pack_into("<6I",b,start+40,0xfeef04bd,0x10000,ms,ls,ms,ls)
        return b

    def windows(self,extra=None,exe=None):
        dest=self.root/"GPT-Assistant-1.3.0-win-x64.zip"
        with zipfile.ZipFile(dest,"w") as f:
            f.writestr("GptAssistant.Windows.exe",self.pe() if exe is None else exe)
            if extra is not None:f.writestr(*extra)
        return dest

    frameworks=("Microsoft.NETCore.App","Microsoft.WindowsDesktop.App")
    bundled=("coreclr.dll","hostfxr.dll","hostpolicy.dll","System.Private.CoreLib.dll",
             "PresentationFramework.dll","WindowsBase.dll")

    def options(self,lite):
        return {"tfm":"net10.0","frameworks" if lite else "includedFrameworks":[
            {"name":name,"version":"10.0.0" if lite else "10.0.16"} for name in self.frameworks]}

    def package(self,lite,*,config=None,exe=None,extra=None,missing=None):
        suffix="win-x64-lite" if lite else "win-x64"
        path=self.root/f"GPT-Assistant-1.5.0-{suffix}.zip"
        if config is None:config=self.options(lite)
        if isinstance(config,dict):config=json.dumps({"runtimeOptions":config})
        files={"GptAssistant.Windows.exe":self.pe((1,5,0)) if exe is None else exe,
               "GptAssistant.Windows.runtimeconfig.json":config,
               "GptAssistant.Windows.dll":b"app","GptAssistant.Core.dll":b"core",
               "GptAssistant.Windows.deps.json":b"{}","payload.txt":b"CRC fixture"}
        if not lite:files.update(dict.fromkeys(self.bundled,b"dll"))
        if missing:del files[missing]
        with zipfile.ZipFile(path,"w") as archive:
            for name,data in files.items():archive.writestr(name,data)
            if extra:archive.writestr(*extra)
        return path

    def test_dual_release_keeps_legacy_assets(self):
        full,lite=self.package(False),self.package(True)
        original=self.tool.create("1.5.0",35,[full])
        self.assertNotIn("liteAsset",original)
        result=self.tool.create("1.5.0",35,[lite,full])
        self.assertEqual(result.pop("liteAsset"),{"platform":"win-x64-lite","version":"1.5.0",
            "filename":lite.name,"bytes":lite.stat().st_size,"sha256":hashlib.sha256(lite.read_bytes()).hexdigest()})
        self.assertEqual(result,original)
        self.assertEqual([a["platform"] for a in result["assets"]],["win-x64"])
        for paths in ([lite],[full,lite,lite],[full,self.root/"GPT-Assistant-1.5.0-win-lite.zip"]):
            with self.assertRaises(ValueError):self.tool.create("1.5.0",35,paths)

    def test_cli_mac_and_windows_preserve_canonical_manifest(self):
        mac=self.mac(version="1.5.0",build=35)
        full,lite=self.package(False),self.package(True)
        output=self.root/"update-manifest.json"
        cmd=[sys.executable,"-B",self.tool.__file__,"--version","1.5.0","--build","35","--output",output]
        self.assertNotEqual(subprocess.run(cmd+[mac,lite],capture_output=True).returncode,0)
        self.assertFalse(output.exists())
        subprocess.run(cmd+[lite,mac,full],check=True,capture_output=True)
        raw=output.read_bytes()
        doc=self.tool.validate_manifest(raw)
        self.assertEqual(doc.pop("liteAsset")["filename"],lite.name)
        self.assertEqual(doc,self.tool.create("1.5.0",35,[mac,full]))
        self.assertEqual([a["platform"] for a in doc["assets"]],["macos-arm64","win-x64"])
        self.assertNotEqual(subprocess.run(cmd+[mac,full],capture_output=True).returncode,0)
        self.assertEqual(output.read_bytes(),raw)

    def test_wrong_edition_or_runtime_rejected(self):
        for lite in (True,False):
            other=self.package(not lite)
            def reject(**changes):
                with self.subTest(lite=lite,changes=changes),self.assertRaises(ValueError):
                    self.tool.create("1.5.0",35,[other,self.package(lite,**changes)])
            key="frameworks" if lite else "includedFrameworks"
            frameworks=self.options(lite)[key]
            for bad in (b"{",b"[]",b'{"runtimeOptions":null}',b"\xff",b" "*65537,
                        b'{"runtimeOptions":{},'+json.dumps({"runtimeOptions":self.options(lite)}).encode()[1:],
                        self.options(not lite),{**self.options(True),**self.options(False)},
                        {**self.options(lite),"framework":None},{**self.options(lite),"tfm":"net9.0"}):
                reject(config=bad)
            for invalid in (None,frameworks[:1],frameworks[:1]*2,frameworks+[{}],[None,{}],
                            *[[frameworks[0],dict(frameworks[1],version=v)] for v in ("9.0.1","10.1.0","10.0","10.0.1-rc",10)]):
                reject(config={"tfm":"net10.0",key:invalid})
            for file in ("GptAssistant.Windows.runtimeconfig.json","GptAssistant.Core.dll","GptAssistant.Windows.dll","GptAssistant.Windows.deps.json"):
                reject(missing=file)
            for file in self.bundled:
                if lite:reject(extra=(file.upper(),b"dll"))
                else:reject(missing=file)
            if lite:reject(extra=("sub/HostPolicy.dll",b""))
            else:reject(missing="coreclr.dll",extra=("coreclr.dll",b""))
            reject(exe=self.pe((1,5,0),0xaa64))
            reject(exe=self.pe((1,4,0)))
            for offset in (12,20):  # file and product version low words
                exe=self.pe((1,5,0))
                exe[512+96+40+offset]=1
                reject(exe=exe)
            for name in ("../escape","GptAssistant.Windows.EXE","payload.txt/child","assets/aux.txt","coreclr.dll."):
                reject(extra=(name,b"text"))
            damaged=self.package(lite)
            damaged.write_bytes(damaged.read_bytes().replace(b"CRC fixture",b"CRC corrupt"))
            with self.assertRaises(ValueError):self.tool.create("1.5.0",35,[damaged,other])

    def test_keyless_manifest_validation(self):
        doc=self.tool.create("1.5.0",35,[self.package(False),self.package(True)])
        def validate(value):return self.tool.validate_manifest(json.dumps(value).encode())
        self.assertEqual(validate(doc),doc)
        old=self.tool.create("1.3.0",29,[self.mac(),self.windows()])
        self.assertEqual(validate(old),old)
        lite=doc["liteAsset"]
        for changes in ({"platform":"win-x64"},{"filename":"../"+lite["filename"]},{"version":"1.5.1"},
                        {"sha256":"A"*64},{"sha256":"0"*63},{"sha256":"g"*64},{"bytes":True},{"bytes":1.0},
                        {"bytes":0},{"bytes":500*1024*1024+1},{"url":"other"}):
            with self.subTest(changes=changes),self.assertRaises(ValueError):
                validate(dict(doc,liteAsset={**lite,**changes}))
        for changes in ({"schema":True},{"build":False},{"version":"1.5.0-beta"},{"repository":"elsewhere"}):
            with self.assertRaises(ValueError):validate({**doc,**changes})
        for bad in (None,[],{},dict(lite,version=None)):
            with self.assertRaises(ValueError):validate(dict(doc,liteAsset=bad))
        for assets in ([],doc["assets"]*2,doc["assets"]+[lite],[dict(doc["assets"][0],platform="unknown")],
                       [dict(doc["assets"][0],platform="win-arm64",filename="GPT-Assistant-1.5.0-win-arm64.zip")]):
            with self.assertRaises(ValueError):validate(dict(doc,assets=assets))
        raw=json.dumps(doc).encode()
        for bad in (b'{"liteAsset":null,'+raw[1:],raw.replace(b'"bytes":',b'"bytes":1,"bytes":'),raw[:-1]):
            with self.assertRaises(ValueError):self.tool.validate_manifest(bad)

    def mac(self,private=False,override=False,private_app=False,hidden_app=False,version="1.3.0",build=29):
        fixture=load("demo_art",ROOT/"scripts/make-demo-assets.py")
        icon=self.root/"public.png"
        rects=[]
        for y in range(8,56):
            half=max(2,24-abs(y-32))
            rects.append((32-half,y,32+half+1,y+1,(213,108,170,255)))
        fixture.png(icon,64,64,rects)
        dest=self.root/f"GPT-Assistant-{version}-macOS-arm64.zip"
        base=f"GPT-Assistant-{version}/RemielleUsage.app/Contents/"
        with zipfile.ZipFile(dest,"w") as f:
            f.writestr(base+"Info.plist",plistlib.dumps({"CFBundleIdentifier":"local.remielle.usage","CFBundleShortVersionString":version,"CFBundleVersion":str(build),"GPTAssistantDemo":False,"GPTAssistantPrivateLumen":private,"GPTAssistantPrivateAppIcon":private_app}))
            f.writestr(base+"Resources/lumen.png",b"changed" if override else icon.read_bytes())
            if hidden_app:f.writestr(base+"Resources/Remielle-AppIcon.icns",b"private")
            f.writestr(base+"MacOS/RemielleUsage",b"synthetic-binary")
            f.writestr(base+"Helpers/GPTAssistantUpdateWorker",b"synthetic-worker")
            f.writestr(f"GPT-Assistant-{version}/scripts/install.sh",b"test script")
        return dest

    def test_manifest_hashes_and_exact_names(self):
        win=self.windows();mac=self.mac()
        manifest=self.tool.create("1.3.0",29,[win,mac])
        self.assertEqual(manifest["repository"],"kevin1996x/GPT-Assistant")
        self.assertEqual(manifest["schema"],1)
        self.assertEqual({a["platform"] for a in manifest["assets"]},{"win-x64","macos-arm64"})
        for asset in manifest["assets"]:
            file=self.root/asset["filename"]
            self.assertEqual(asset["bytes"],file.stat().st_size)
            self.assertEqual(asset["sha256"],hashlib.sha256(file.read_bytes()).hexdigest())

    def test_mac_rejects_file_used_as_directory(self):
        base="GPT-Assistant-1.3.0/RemielleUsage.app/Contents/Resources/"
        for entries in ([("extra",b"file"),("extra/child",b"collision")],
                        [("lumen.png/child",b"collision")],
                        [("extra/child",b"collision"),("extra",b"file")]):
            path=self.mac()
            with zipfile.ZipFile(path,"a") as f:
                for name,data in entries:f.writestr(base+name,data)
            with self.subTest(entries=entries),self.assertRaises(ValueError):
                self.tool.create("1.3.0",29,[path])
        self.assertEqual(self.tool.create("1.3.0",29,[self.mac()])["version"],"1.3.0")

    def test_private_artwork_and_traversal_refused(self):
        for factory in [lambda:self.mac(private=True),lambda:self.mac(override=True),lambda:self.mac(private_app=True),lambda:self.mac(hidden_app=True),lambda:self.windows(("../escape","bad"))]:
            with self.assertRaises(ValueError):self.tool.create("1.3.0",29,[factory()])

    def test_windows_manual_package_pe_and_resource_version(self):
        for bad in (b"MZ-test",self.pe(machine=0xaa64),self.pe(version=(1,2,0))):
            with self.assertRaises(ValueError):self.tool.create("1.3.0",29,[self.windows(exe=bad)])
        malformed=self.pe();malformed[512+16:512+20]=b"\0"*4
        with self.assertRaises(ValueError):self.tool.create("1.3.0",29,[self.windows(exe=malformed)])
        with self.assertRaises(ValueError):self.tool.create("1.3.0",29,[self.windows(("Updater/GptAssistant.UpdateWorker.exe",self.pe()))])
        self.assertEqual(self.tool.create("1.3.0",29,[self.windows()])["assets"][0]["platform"],"win-x64")

    def test_link_duplicate_and_invalid_version_refused(self):
        win=self.windows()
        with self.assertRaises(ValueError):self.tool.create("1.3.0",29,[win,win])
        with self.assertRaises(ValueError):self.tool.create("1.3.0-beta",29,[win])
        renamed=self.root/"real.zip";win.rename(renamed);win.symlink_to(renamed)
        with self.assertRaises(ValueError):self.tool.create("1.3.0",29,[win])
        win.unlink()
        link=zipfile.ZipInfo("evil")
        link.create_system=3
        link.external_attr=(stat.S_IFLNK|0o777)<<16
        with self.assertRaises(ValueError):self.tool.create("1.3.0",29,[self.windows((link,"/tmp"))])

if __name__=="__main__":unittest.main()
