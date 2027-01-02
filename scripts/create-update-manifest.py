#!/usr/bin/env python3
"""Generate *unsigned* release metadata from verified public zip packages.

Never reads a signing key or the user's installed app. Final signing happens
with the maintainer's separately protected key, only after package review.
"""
import argparse
import hashlib
import json
import os
import plistlib
import re
import stat
import struct
import unicodedata
import zipfile
import zlib
from pathlib import Path

REPOSITORY="kevin1996x/GPT-Assistant"
VERSION=re.compile(r"(?:0|[1-9][0-9]{0,5})\.(?:0|[1-9][0-9]{0,5})\.(?:0|[1-9][0-9]{0,5})\Z")
MAX_ARCHIVE=500*1024*1024
MAX_EXPANDED=2*1024*1024*1024

def public_lumen(raw):
    """Validate exact original generated pixels and disallow hidden chunks.

    Compare decompressed pixels rather than zlib's encoded bytes, which can
    change across official CI hosts. No unrelated/private image is accepted.
    """
    if len(raw)>1024*1024 or raw[:8]!=b"\x89PNG\r\n\x1a\n":return False
    offset=8;chunks=[]
    try:
        while offset<len(raw):
            if offset+12>len(raw):return False
            length=struct.unpack_from(">I",raw,offset)[0]
            end=offset+12+length
            if end>len(raw):return False
            kind=raw[offset+4:offset+8];data=raw[offset+8:end-4]
            if zlib.crc32(kind+data)!=struct.unpack_from(">I",raw,end-4)[0]:return False
            chunks.append((kind,data));offset=end
        if [k for k,_ in chunks]!=[b"IHDR",b"IDAT",b"IEND"]:return False
        if chunks[0][1]!=struct.pack(">IIBBBBB",64,64,8,6,0,0,0) or chunks[2][1]:return False
        pixels=[]
        for y in range(64):
            row=bytearray(64*4)
            if 8<=y<56:
                half=max(2,24-abs(y-32))
                fill=bytes((213,108,170,255))*(2*half+1)
                row[(32-half)*4:(32+half+1)*4]=fill
            pixels.append(b"\0"+row)
        expected=b"".join(pixels)
        decompress=zlib.decompressobj()
        actual=decompress.decompress(chunks[1][1],len(expected)+1)
        return actual==expected and decompress.eof and not decompress.unused_data and not decompress.unconsumed_tail
    except (ValueError,struct.error,zlib.error):return False

def validate_windows_exe(archive, platform, version):
    # Bounded PE/COFF parser. Locate version metadata through the actual
    # resource tree; do not accept a magic byte sequence in unrelated data.
    entry=archive.getinfo("GptAssistant.Windows.exe")
    if entry.is_dir() or entry.file_size<512:raise ValueError("Invalid Windows app executable")
    with archive.open(entry) as f:
        def read(off,n):
            if off<0 or n<0 or off+n>entry.file_size:raise ValueError("Invalid PE bounds")
            f.seek(off); data=f.read(n)
            if len(data)!=n:raise ValueError("Truncated PE")
            return data
        def u16(b,i):return struct.unpack_from("<H",b,i)[0]
        def u32(b,i):return struct.unpack_from("<I",b,i)[0]
        dos=read(0,64); pe=u32(dos,60)
        if dos[:2]!=b"MZ" or not 64<=pe<=1024*1024:raise ValueError("Invalid Windows DOS header")
        coff=read(pe,24); machine=u16(coff,4); count=u16(coff,6); optlen=u16(coff,20); flags=u16(coff,22)
        expected=0x8664 if platform=="win-x64" else 0xaa64
        if coff[:4]!=b"PE\0\0" or machine!=expected or not flags&2 or flags&0x2000 or not 1<=count<=96 or not 136<=optlen<=4096:raise ValueError("Wrong Windows executable architecture/type")
        opt=read(pe+24,optlen)
        if u16(opt,0)!=0x20b or u32(opt,108)<3:raise ValueError("Invalid PE32+ optional header")
        resource_rva,resource_size=struct.unpack_from("<II",opt,128)
        if not resource_rva or not 16<=resource_size<=16*1024*1024:raise ValueError("Missing Windows version resource")
        table=read(pe+24+optlen,40*count)
        sections=[struct.unpack_from("<IIII",table,i*40+8) for i in range(count)]
        def rva_read(address,n):
            matches=[raw_address+address-va for _,va,raw_size,raw_address in sections if address>=va and address-va+n<=raw_size]
            if len(matches)!=1:raise ValueError("Invalid resource RVA")
            return read(matches[0],n)
        def rr(off,n):
            if off<0 or n<0 or off+n>resource_size:raise ValueError("Resource directory bounds")
            return rva_read(resource_rva+off,n)
        def directory(off):
            h=rr(off,16); count=u16(h,12)+u16(h,14)
            if not 1<=count<=256:raise ValueError("Invalid resource entry count")
            return list(struct.iter_unpack("<II",rr(off+16,count*8)))
        def sub(offset):
            if not offset&0x80000000:raise ValueError("Expected resource subdirectory")
            return directory(offset&0x7fffffff)
        kinds=[offs for key,offs in directory(0) if key==16]
        if len(kinds)!=1:raise ValueError("Missing or ambiguous version resource")
        expected_version=tuple(map(int,version.split(".")))
        for _,names in sub(kinds[0]):
            for _,data in sub(names):
                if data&0x80000000:raise ValueError("Unexpected version resource nesting")
                data_rva,size,_,_=struct.unpack("<IIII",rr(data,16))
                if not 92<=size<=65536:raise ValueError("Invalid version resource size")
                value=rva_read(data_rva,size)
                length,value_len,kind=struct.unpack_from("<HHH",value)
                key="VS_VERSION_INFO\0".encode("utf-16-le")
                start=(6+len(key)+3)&~3
                if not start+52<=length<=size or value_len!=52 or kind!=0 or value[6:6+len(key)]!=key:raise ValueError("Invalid VS_VERSION_INFO")
                magic,structure,file_ms,file_ls,prod_ms,prod_ls=struct.unpack_from("<6I",value,start)
                def semantic(ms,ls):return (ms>>16,ms&0xffff,ls>>16)
                if magic!=0xfeef04bd or structure!=0x10000 or semantic(file_ms,file_ls)!=expected_version or semantic(prod_ms,prod_ls)!=expected_version:raise ValueError("Windows executable version mismatch")

def inspect_zip(path,platform,version,build):
    try:
        with zipfile.ZipFile(path) as archive:
            entries=archive.infolist()
            if not 1<=len(entries)<=10000:raise ValueError("Unexpected ZIP entry count")
            names=set();expanded=0
            for entry in entries:
                name=entry.filename.rstrip("/")
                components=name.split("/")
                # No traversal, absolute path, drive/ADS, control, redirected
                # filesystem object, ambiguous duplicate or encrypted entry.
                if not name or any(c in ("",".","..") for c in components) or "\\" in name or ":" in name or any(ord(c)<32 or ord(c)==127 for c in name):
                    raise ValueError("Unsafe ZIP name")
                key=unicodedata.normalize("NFC",name).casefold()
                if key in names:raise ValueError("Ambiguous ZIP name")
                names.add(key)
                mode=(entry.external_attr>>16)&0xffff
                if stat.S_IFMT(mode) not in (0,stat.S_IFREG,stat.S_IFDIR) or entry.flag_bits&1:
                    raise ValueError("Unsupported ZIP entry type")
                if entry.compress_type not in (zipfile.ZIP_STORED,zipfile.ZIP_DEFLATED):
                    raise ValueError("Unsupported ZIP compression")
                expanded+=entry.file_size
                if expanded>MAX_EXPANDED:raise ValueError("ZIP expansion limit")
            if platform=="macos-arm64":
                base=f"GPT-Assistant-{version}/RemielleUsage.app/Contents/"
                info=archive.getinfo(base+"Info.plist")
                icon=archive.getinfo(base+"Resources/lumen.png")
                if info.file_size>65536 or icon.file_size>1024*1024:raise ValueError("Oversized app metadata")
                fields=plistlib.loads(archive.read(info))
                if fields.get("CFBundleIdentifier")!="local.remielle.usage" or fields.get("CFBundleShortVersionString")!=version or fields.get("CFBundleVersion")!=str(build) or fields.get("GPTAssistantDemo") is not False or fields.get("GPTAssistantPrivateLumen") is not False or fields.get("GPTAssistantPrivateAppIcon") is not False or "CFBundleIconFile" in fields or "CFBundleIconName" in fields or (base+"Resources/Remielle-AppIcon.icns").lower() in names:
                    raise ValueError("Public non-demo app version/identity/private-artwork marker mismatch")
                if not public_lumen(archive.read(icon)):raise ValueError("Private or unsupported artwork; public signing refused")
                archive.getinfo(base+"MacOS/RemielleUsage")
                archive.getinfo(base+"Helpers/GPTAssistantUpdateWorker")
                archive.getinfo(f"GPT-Assistant-{version}/scripts/install.sh")
            else:
                if version=="1.3.0" and any(n=="updater" or n.startswith("updater/") for n in names):
                    raise ValueError("Windows 1.3 manual package must not contain an update worker")
                validate_windows_exe(archive,platform,version)
            if archive.testzip() is not None:raise ValueError("ZIP CRC failure")
    except (KeyError,zipfile.BadZipFile,plistlib.InvalidFileException,RuntimeError) as error:
        raise ValueError("Invalid release archive") from error

def create(version,build,paths):
    if not VERSION.fullmatch(version) or not 1<=build<=999999999 or not 1<=len(paths)<=3:
        raise ValueError("Stable version, positive build and 1–3 packages required")
    expected={f"GPT-Assistant-{version}-macOS-arm64.zip":"macos-arm64",
              f"GPT-Assistant-{version}-win-x64.zip":"win-x64",
              f"GPT-Assistant-{version}-win-arm64.zip":"win-arm64"}
    assets=[];seen=set()
    for path in map(Path,paths):
        platform=expected.get(path.name)
        if platform is None or platform in seen:
            raise ValueError("Unexpected or duplicate archive")
        seen.add(platform)
        digest=hashlib.sha256()
        # One no-follow descriptor for inspection and hashing: never hash a
        # different pathname after approving the ZIP. Refuse a changed inode.
        def fingerprint(info):
            return (info.st_dev,info.st_ino,info.st_size,info.st_mtime_ns,info.st_ctime_ns)
        try:
            fd=os.open(path,os.O_RDONLY|getattr(os,"O_NOFOLLOW",0))
            with os.fdopen(fd,"rb") as f:
                before=os.fstat(f.fileno())
                size=before.st_size
                if path.is_symlink() or not stat.S_ISREG(before.st_mode) or not 1<=size<=MAX_ARCHIVE:
                    raise ValueError("Unexpected package type or size")
                inspect_zip(f,platform,version,build)
                f.seek(0)
                for chunk in iter(lambda:f.read(1024*1024),b""):digest.update(chunk)
                if f.tell()!=size or fingerprint(before)!=fingerprint(os.fstat(f.fileno())) or fingerprint(before)!=fingerprint(path.lstat()):
                    raise ValueError("Package changed during inspection")
        except OSError as error:raise ValueError("Cannot safely read release archive") from error
        assets.append({"platform":platform,"filename":path.name,"bytes":size,"sha256":digest.hexdigest()})
    return {"schema":1,"repository":REPOSITORY,"version":version,"build":build,"assets":sorted(assets,key=lambda a:a["platform"])}

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version",required=True);parser.add_argument("--build",type=int,required=True)
    parser.add_argument("--output",type=Path,required=True)
    parser.add_argument("packages",type=Path,nargs="+")
    args=parser.parse_args()
    try:
        value=create(args.version,args.build,args.packages)
        with args.output.open("xb") as out:
            out.write((json.dumps(value,sort_keys=True,separators=(",",":"))+"\n").encode("utf-8"))
        print("Generated UNSIGNED update manifest:",args.output)
    except (ValueError,OSError) as error:parser.error(str(error))
if __name__=="__main__":main()
