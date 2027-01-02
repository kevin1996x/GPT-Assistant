#!/usr/bin/env python3
import hashlib
import importlib.util
import io
import json
import plistlib
import stat
import struct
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

    def mac(self,private=False,override=False,private_app=False,hidden_app=False):
        fixture=load("demo_art",ROOT/"scripts/make-demo-assets.py")
        icon=self.root/"public.png"
        rects=[]
        for y in range(8,56):
            half=max(2,24-abs(y-32))
            rects.append((32-half,y,32+half+1,y+1,(213,108,170,255)))
        fixture.png(icon,64,64,rects)
        dest=self.root/"GPT-Assistant-1.3.0-macOS-arm64.zip"
        base="GPT-Assistant-1.3.0/RemielleUsage.app/Contents/"
        with zipfile.ZipFile(dest,"w") as f:
            f.writestr(base+"Info.plist",plistlib.dumps({"CFBundleIdentifier":"local.remielle.usage","CFBundleShortVersionString":"1.3.0","CFBundleVersion":"29","GPTAssistantDemo":False,"GPTAssistantPrivateLumen":private,"GPTAssistantPrivateAppIcon":private_app}))
            f.writestr(base+"Resources/lumen.png",b"changed" if override else icon.read_bytes())
            if hidden_app:f.writestr(base+"Resources/Remielle-AppIcon.icns",b"private")
            f.writestr(base+"MacOS/RemielleUsage",b"synthetic-binary")
            f.writestr(base+"Helpers/GPTAssistantUpdateWorker",b"synthetic-worker")
            f.writestr("GPT-Assistant-1.3.0/scripts/install.sh",b"test script")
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
