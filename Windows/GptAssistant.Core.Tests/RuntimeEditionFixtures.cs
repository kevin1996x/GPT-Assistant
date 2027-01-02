using System.Security.Cryptography;
using System.Text.Json;
using GptAssistant.Core;
internal static class RuntimeEditionFixtures
{
    public static void Run(Action<bool,string> check,string temp)
    {
        using var key=ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var point=key.ExportParameters(false).Q;byte[] pub=[4,..point.X!,..point.Y!];
        var old=new ReleaseVersion(1,5,0);var target=new ReleaseVersion(1,6,0);
        byte[] full=[1,2,3],lite=[4,5,6,7];
        string Hash(byte[] x)=>Convert.ToHexString(SHA256.HashData(x)).ToLowerInvariant();
        var canonical=new {platform="win-x64",filename="GPT-Assistant-1.6.0-win-x64.zip",bytes=full.Length,sha256=Hash(full)};
        var liteEntry=new {platform="win-x64-lite",filename="GPT-Assistant-1.6.0-win-x64-lite.zip",version="1.6.0",bytes=lite.Length,sha256=Hash(lite)};
        byte[] Sign(byte[] data)=>key.SignData(data,HashAlgorithmName.SHA256,DSASignatureFormat.Rfc3279DerSequence);
        byte[] Manifest(object? rootLite=null)=>rootLite is null?JsonSerializer.SerializeToUtf8Bytes(new {schema=1,repository=UpdateRelease.Repository,version="1.6.0",build=35,assets=new[]{canonical}}):
            JsonSerializer.SerializeToUtf8Bytes(new {schema=1,repository=UpdateRelease.Repository,version="1.6.0",build=35,assets=new[]{canonical},liteAsset=rootLite});
        VerifiedUpdateAsset? Verify(byte[] data,UpdatePlatform platform)=>UpdateManifest.Verify(data,Sign(data),pub,target,old,34,platform);
        var prior=Manifest();var dual=Manifest(liteEntry);
        check(Verify(prior,UpdatePlatform.WindowsX64)?.Matches(full)==true,"old canonical schema works");
        check(Verify(prior,UpdatePlatform.WindowsX64Lite)==null,"missing lite never uses full");
        check(Verify(dual,UpdatePlatform.WindowsX64)?.Matches(full)==true,"dual root extension canonical unchanged");
        var selected=Verify(dual,UpdatePlatform.WindowsX64Lite);
        check(selected?.Matches(lite)==true&&selected.Matches(full)==false,"lite exact hash/length");
        check(UpdateAssetUrl.Allowed(selected!.Url)&&selected.Url.AbsoluteUri.EndsWith("/GPT-Assistant-1.6.0-win-x64-lite.zip"),"exact permitted lite URL");
        check(Verify(dual,UpdatePlatform.WindowsArm64)==null,"wrong architecture never aliases lite");
        check(UpdateManifest.Verify(dual,Sign(dual),[],target,old,34,UpdatePlatform.WindowsX64Lite)==null,"no pin");
        var sig=Sign(dual);check(UpdateManifest.Verify([..dual,32],sig,pub,target,old,34,UpdatePlatform.WindowsX64Lite)==null,"signed lite mutation");
        foreach(var bad in new object[]{new{liteEntry.platform,filename="GPT-Assistant-1.6.0-win-x64.zip",liteEntry.version,liteEntry.bytes,liteEntry.sha256},
            new{platform="win-arm64",liteEntry.filename,liteEntry.version,liteEntry.bytes,liteEntry.sha256},
            new{liteEntry.platform,liteEntry.filename,version="1.7.0",liteEntry.bytes,liteEntry.sha256},
            new{liteEntry.platform,liteEntry.filename,liteEntry.version,bytes=0,liteEntry.sha256},
            new{liteEntry.platform,liteEntry.filename,liteEntry.version,liteEntry.bytes,sha256="bad"}})
        {var bytes=Manifest(bad);check(Verify(bytes,UpdatePlatform.WindowsX64Lite)==null&&Verify(bytes,UpdatePlatform.WindowsX64)?.Matches(full)==true,"bad optional extension rejected only by lite");}
        var wrongArray=JsonSerializer.SerializeToUtf8Bytes(new {schema=1,repository=UpdateRelease.Repository,version="1.6.0",build=35,assets=new[]{liteEntry}});
        check(Verify(wrongArray,UpdatePlatform.WindowsX64)==null&&Verify(wrongArray,UpdatePlatform.WindowsX64Lite)==null,"lite forbidden in legacy assets");
        var duplicate=System.Text.Encoding.UTF8.GetBytes(System.Text.Encoding.UTF8.GetString(dual)[..^1]+ ",\"liteAsset\":" +JsonSerializer.Serialize(liteEntry)+"}");
        // A syntactically valid duplicate extension is rejected rather than last-wins.
        check(Verify(duplicate,UpdatePlatform.WindowsX64Lite)==null,"ambiguous extension");
        var frameworks=new[]{new{name="Microsoft.NETCore.App",version="10.0.0"},new{name="Microsoft.WindowsDesktop.App",version="10.0.0"}};
        byte[] Config(bool lite)=>lite?JsonSerializer.SerializeToUtf8Bytes(new{runtimeOptions=new{tfm="net10.0",frameworks}}):
            JsonSerializer.SerializeToUtf8Bytes(new{runtimeOptions=new{tfm="net10.0",includedFrameworks=frameworks}});
        RuntimeEdition.Validate(UpdatePlatform.WindowsX64Lite,Config(true),RuntimeEdition.AppFiles);
        RuntimeEdition.Validate(UpdatePlatform.WindowsX64,Config(false),RuntimeEdition.AppFiles.Concat(RuntimeEdition.BundledFiles));
        check(true,"both actual runtime metadata shapes");
        void Reject(UpdatePlatform variant,byte[] config,IEnumerable<string> files)
        {try{RuntimeEdition.Validate(variant,config,files);check(false,"wrong runtime layout accepted");}catch(InvalidDataException){check(true,"wrong runtime layout rejected");}}
        Reject(UpdatePlatform.WindowsX64,Config(true),RuntimeEdition.AppFiles);
        Reject(UpdatePlatform.WindowsX64Lite,Config(false),RuntimeEdition.AppFiles.Concat(RuntimeEdition.BundledFiles));
        Reject(UpdatePlatform.WindowsX64Lite,Config(true),RuntimeEdition.AppFiles.Concat(new[]{"coreclr.dll"}));
        Reject(UpdatePlatform.WindowsX64,Config(false),RuntimeEdition.AppFiles.Concat(RuntimeEdition.BundledFiles.Skip(1)));
        Reject(UpdatePlatform.WindowsX64Lite,Config(true).Take(7).ToArray(),RuntimeEdition.AppFiles);
        Reject(UpdatePlatform.WindowsX64Lite,System.Text.Encoding.UTF8.GetBytes(System.Text.Encoding.UTF8.GetString(Config(true)).Replace("10.0.0","9.0.0")),RuntimeEdition.AppFiles);
        var stage=Path.Combine(temp,"edition-pipeline");Directory.CreateDirectory(stage);
        var requests=new List<string>();byte[] current=prior;
        Task<byte[]> Fetch(Uri url,int cap,CancellationToken ct){requests.Add(url.Segments.Last());return Task.FromResult(url.Segments.Last()=="update-manifest.json"?current:Sign(current));}
        Task<string> Download(Uri url,int bytes,string incoming,CancellationToken ct){requests.Add(url.Segments.Last());string p=Path.Combine(incoming,"fixture");File.WriteAllBytes(p,lite);return Task.FromResult(p);}
        try{UpdatePreparation.PrepareAsync(target,old,34,UpdatePlatform.WindowsX64Lite,pub,stage,Fetch,Download,CancellationToken.None).GetAwaiter().GetResult();check(false,"missing lite fetched");}
        catch(InvalidDataException){}
        check(requests.SequenceEqual(new[]{"update-manifest.json","update-manifest.sig"}),"no full fallback network");
        requests.Clear();current=dual;
        string ready=UpdatePreparation.PrepareAsync(target,old,34,UpdatePlatform.WindowsX64Lite,pub,stage,Fetch,Download,CancellationToken.None).GetAwaiter().GetResult();
        check(requests.SequenceEqual(new[]{"update-manifest.json","update-manifest.sig","GPT-Assistant-1.6.0-win-x64-lite.zip"}),"lite staging exact asset");
        UpdatePreparation.Recheck(ready,target,old,UpdatePlatform.WindowsX64Lite,pub,CancellationToken.None);
        try{UpdatePreparation.Recheck(ready,target,old,UpdatePlatform.WindowsX64,pub,CancellationToken.None);check(false,"wrong edition staged");}
        catch(InvalidDataException){check(true,"wrong edition staged rejected");}
    }
}
