import Foundation
import CryptoKit
@main struct Tests {
 static func main() async throws {
  func check(_ ok:Bool,_ text:String){if !ok{fatalError(text)}}
  let old=ReleaseVersion("1.3.0")!, fresh=ReleaseVersion("1.4.0")!
  check(old < fresh && ReleaseVersion("1.10.0")! > fresh,"numeric version order")
  for invalid in ["v1.4.0","1.4","1.4.0-beta","01.4.0","1.4.0.1","-1.4.0","9999999999.1.0"] {check(ReleaseVersion(invalid)==nil,"strict version: "+invalid)}
  func release(_ tag:String,_ draft:Bool=false,_ prerelease:Bool=false)->Data {
   Data("{\"tag_name\":\"\(tag)\",\"draft\":\(draft),\"prerelease\":\(prerelease)}".utf8)
  }
  check(UpdateRelease.latest(release("v1.4.0"),after:old)==fresh,"new stable release")
  for data in [release("v1.3.0"),release("v1.2.9"),release("v1.4.0",true),release("v1.4.0",false,true),release("v1.4.0-beta"),Data(repeating:0,count:100000)] {
   check(UpdateRelease.latest(data,after:old)==nil,"invalid/nonnew release")
  }
  let payload=Data("test update package".utf8), hash=SHA256.hash(data:payload).map{String(format:"%02x",$0)}.joined()
  let manifest=Data("""
  {"schema":1,"repository":"kevin1996x/GPT-Assistant","version":"1.4.0","build":29,"assets":[{"platform":"macos-arm64","filename":"GPT-Assistant-1.4.0-macOS-arm64.zip","bytes":\(payload.count),"sha256":"\(hash)"}]}
  """.utf8)
  let approved=UpdateManifest.pinnedKey
  check(approved.count==65 && approved.first==4 && (try? P256.Signing.PublicKey(x963Representation:approved)) != nil,"valid production public point")
  let prefix:[UInt8]=[0x30,0x59,0x30,0x13,0x06,0x07,0x2a,0x86,0x48,0xce,0x3d,0x02,0x01,0x06,0x08,0x2a,0x86,0x48,0xce,0x3d,0x03,0x01,0x07,0x03,0x42,0x00]
  let fingerprint=SHA256.hash(data:Data(prefix)+approved).map{String(format:"%02x",$0)}.joined()
  check(fingerprint=="8788fe98dc4a709c91bc705a6895cd3ffc1aee6f0a266e4fdd46dc40b77dd1c5","owner-approved public SPKI fingerprint")
  func hex(_ value:String)->Data {
   let chars=Array(value); return Data(stride(from:0,to:chars.count,by:2).map{UInt8(String(chars[$0...$0+1]),radix:16)!})
  }
  let proof=hex("52656d694d617465207369676e617475726520766572696669636174696f6e2066697874757265206f6e6c793b206e6f7420612072656c65617365206d616e69666573742e0a")
  let proofDER=hex("304402201614b89ddb4e7c41200616821f34030f623ff55ec9c2b5bc00caf2c4ae7d9a92022037b06a9deaa5201cc9ea0bf0e3fc79be10074348fb128efb61d5b211f497806c")
  let production=try P256.Signing.PublicKey(x963Representation:approved)
  let proofSignature=try P256.Signing.ECDSASignature(derRepresentation:proofDER)
  check(production.isValidSignature(proofSignature,for:proof),"production public-key interoperability")
  check(!production.isValidSignature(proofSignature,for:proof+Data([0])),"production proof tamper rejected")
  check(UpdateManifest.verify(proof,signature:proofDER,key:approved,release:fresh,current:old,currentBuild:28,platform:.mac)==nil,"synthetic proof is not a release manifest")
  let key=P256.Signing.PrivateKey()
  let sig=try key.signature(for:manifest).derRepresentation
  let result=UpdateManifest.verify(manifest,signature:sig,key:key.publicKey.x963Representation,release:fresh,current:old,currentBuild:28,platform:.mac)
  check(result != nil,"valid manifest")
  check(result!.matches(payload),"valid payload")
  check(!result!.matches(Data("changed data".utf8)),"payload mismatch")
  let fm=FileManager.default
  let root=fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("gpt-update-tests-"+UUID().uuidString)
  try fm.createDirectory(at:root,withIntermediateDirectories:false);defer{try? fm.removeItem(at:root)}
  let input=root.appendingPathComponent("input.zip"),stage=root.appendingPathComponent("stage")
  try payload.write(to:input);try fm.createDirectory(at:stage,withIntermediateDirectories:false)
  let verified=try result!.verifiedCopy(from:input,into:stage)
  check((try Data(contentsOf:verified))==payload,"verified stage")
  try fm.removeItem(at:verified)
  try Data(payload.map{$0^1}).write(to:input)
  do{_ = try result!.verifiedCopy(from:input,into:stage);fatalError("tampered input was staged")}catch{}
  check((try fm.contentsOfDirectory(atPath:stage.path)).isEmpty,"tampered stage cleaned")
  check(result!.url.absoluteString=="https://github.com/kevin1996x/GPT-Assistant/releases/download/v1.4.0/GPT-Assistant-1.4.0-macOS-arm64.zip","fixed official URL")
  let official=result!.url
  let storage=URL(string:"https://release-assets.githubusercontent.com/github-production-release-asset/123/file?token=synthetic")!
  check(UpdateAssetURL.allowed(official),"approved exact release asset")
  check(UpdateAssetURL.redirect(from:official,to:storage),"approved GitHub asset storage")
  for bad in ["http://github.com/kevin1996x/GPT-Assistant/releases/download/v1.4.0/update-manifest.json","https://github.com/another/repo/releases/download/v1.4.0/update-manifest.json","https://github.com/kevin1996x/GPT-Assistant/releases/download/v1.4.0/evil.exe","https://release-assets.githubusercontent.com.evil.test/github-production-release-asset/123/file","https://user@example.com/path"] {
   let url=URL(string:bad)!
   check(!UpdateAssetURL.allowed(url) && !UpdateAssetURL.redirect(from:official,to:url),"reject arbitrary URL/redirect")
  }
  check(UpdateManifest.verify(manifest,signature:sig,key:Data(),release:fresh,current:old,currentBuild:28,platform:.mac)==nil,"no pinned trust")
  check(UpdateManifest.verify(manifest,signature:sig,key:P256.Signing.PrivateKey().publicKey.x963Representation,release:fresh,current:old,currentBuild:28,platform:.mac)==nil,"wrong key")
  check(UpdateManifest.verify(manifest+Data([32]),signature:sig,key:key.publicKey.x963Representation,release:fresh,current:old,currentBuild:28,platform:.mac)==nil,"modified manifest")
  check(UpdateManifest.verify(manifest,signature:sig,key:key.publicKey.x963Representation,release:fresh,current:fresh,currentBuild:28,platform:.mac)==nil,"equal version")
  check(UpdateManifest.verify(manifest,signature:sig,key:key.publicKey.x963Representation,release:fresh,current:old,currentBuild:29,platform:.mac)==nil,"equal build")
  check(UpdateManifest.verify(manifest,signature:sig,key:key.publicKey.x963Representation,release:fresh,current:old,currentBuild:28,platform:.windowsX64)==nil,"foreign platform")
  let bad=Data(String(decoding:manifest,as:UTF8.self).replacingOccurrences(of:"GPT-Assistant-1.4.0-macOS-arm64.zip",with:"../evil.zip").utf8)
  check(UpdateManifest.verify(bad,signature:try key.signature(for:bad).derRepresentation,key:key.publicKey.x963Representation,release:fresh,current:old,currentBuild:28,platform:.mac)==nil,"even signed wrong name rejected")
  check(!UpdateCheckPolicy.shouldCheck(enabled:false,last:0,now:100000),"opt-out")
  check(!UpdateCheckPolicy.shouldCheck(enabled:true,last:90000,now:100000),"daily throttle")
  check(UpdateCheckPolicy.shouldCheck(enabled:true,last:0,now:100000),"first opted-in check")
  let pipeline=root.appendingPathComponent("pipeline")
  try fm.createDirectory(at:pipeline,withIntermediateDirectories:false)
  var requests=[String]()
  func fetch(_ url:URL,_ cap:Int) async throws -> Data {
   requests.append(url.lastPathComponent)
   return url.lastPathComponent=="update-manifest.json" ? manifest:sig
  }
  func download(_ url:URL,_ bytes:Int,_ incoming:URL) async throws -> URL {
   requests.append(url.lastPathComponent);check(bytes==payload.count,"bound download size")
   let file=incoming.appendingPathComponent("payload.tmp");try payload.write(to:file);return file
  }
  do {_=try await UpdatePreparation.prepare(release:fresh,current:old,currentBuild:28,platform:.mac,key:Data(),stage:pipeline,fetch:fetch,download:download);fatalError("empty key permitted")}catch{}
  check(requests.isEmpty,"no unsigned download or metadata access")
  let ready=try await UpdatePreparation.prepare(release:fresh,current:old,currentBuild:28,platform:.mac,key:key.publicKey.x963Representation,stage:pipeline,fetch:fetch,download:download)
  check(requests==["update-manifest.json","update-manifest.sig","GPT-Assistant-1.4.0-macOS-arm64.zip"],"verify signature before requesting package")
  check((try Data(contentsOf:ready))==payload,"prepared verified package")
  check(!(fm.fileExists(atPath:pipeline.appendingPathComponent("incoming").path)),"unverified input removed")
  print("PASS update versions, release metadata, P-256 signature, asset restrictions, payload and daily check policy")
 }
}
