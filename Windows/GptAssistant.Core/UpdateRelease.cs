using System.Security.Cryptography;
using System.Text.Json;

namespace GptAssistant.Core;

public readonly record struct ReleaseVersion(int Major,int Minor,int Patch) : IComparable<ReleaseVersion>
{
    public static ReleaseVersion? Parse(string? raw)
    {
        if(raw is null)return null;
        var parts=raw.Split('.');
        if(parts.Length!=3)return null;
        int[] values=new int[3];
        for(int i=0;i<3;i++)
        {
            string part=parts[i];
            if(part.Length is <1 or >6 || (part.Length>1&&part[0]=='0') ||
               part.Any(c=>c is <'0' or >'9') || !int.TryParse(part,out values[i]))return null;
        }
        return new(values[0],values[1],values[2]);
    }
    public int CompareTo(ReleaseVersion other)=>(Major,Minor,Patch).CompareTo((other.Major,other.Minor,other.Patch));
    public override string ToString()=>FormattableString.Invariant($"{Major}.{Minor}.{Patch}");
}

public static class UpdateRelease
{
    public const string Repository="kevin1996x/GPT-Assistant";
    public static readonly Uri Endpoint=new($"https://api.github.com/repos/{Repository}/releases/latest");
    public static readonly Uri Web=new($"https://github.com/{Repository}/releases/latest");
    public const int MaxMetadataBytes=256*1024;
    public static ReleaseVersion? Stable(byte[] bytes)
    {
        if(bytes.Length>MaxMetadataBytes)return null;
        try
        {
            using var document=JsonDocument.Parse(bytes);
            var root=document.RootElement;
            if(!root.TryGetProperty("draft",out var draft)||draft.ValueKind!=JsonValueKind.False||
               !root.TryGetProperty("prerelease",out var prerelease)||prerelease.ValueKind!=JsonValueKind.False||
               !root.TryGetProperty("tag_name",out var tag)||tag.ValueKind!=JsonValueKind.String)return null;
            string? text=tag.GetString();
            return text?.StartsWith("v",StringComparison.Ordinal)==true?ReleaseVersion.Parse(text[1..]):null;
        }
        catch(JsonException){return null;}
        catch(InvalidOperationException){return null;}
    }
    public static ReleaseVersion? Latest(byte[] bytes,ReleaseVersion current)
        =>Stable(bytes) is ReleaseVersion version&&version.CompareTo(current)>0?version:null;

    // No cookies, stored credentials, session contents, account data, or
    // redirects. A short deadline and response cap bound background traffic.
    public static async Task<ReleaseVersion> CheckAsync(CancellationToken cancellation)
    {
        using var timeout=CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        timeout.CancelAfter(TimeSpan.FromSeconds(30));
        using var handler=new HttpClientHandler { AllowAutoRedirect=false,UseCookies=false,UseDefaultCredentials=false,PreAuthenticate=false };
        using var client=new HttpClient(handler);
        using var request=new HttpRequestMessage(HttpMethod.Get,Endpoint);
        request.Headers.UserAgent.ParseAdd("GPT-Assistant-Update");
        request.Headers.Accept.ParseAdd("application/vnd.github+json");
        using var response=await client.SendAsync(request,HttpCompletionOption.ResponseHeadersRead,timeout.Token).ConfigureAwait(false);
        if(response.StatusCode!=System.Net.HttpStatusCode.OK||response.RequestMessage?.RequestUri!=Endpoint||
           response.Content.Headers.ContentLength>MaxMetadataBytes)throw new InvalidDataException("Invalid GitHub release response");
        using var stream=await response.Content.ReadAsStreamAsync(timeout.Token).ConfigureAwait(false);
        using var memory=new MemoryStream();
        byte[] buffer=new byte[8192];
        int n;
        while((n=await stream.ReadAsync(buffer.AsMemory(),timeout.Token).ConfigureAwait(false))!=0)
        {
            if(memory.Length+n>MaxMetadataBytes)throw new InvalidDataException("Release metadata exceeds limit");
            memory.Write(buffer,0,n);
        }
        return Stable(memory.ToArray())??throw new InvalidDataException("Invalid stable release");
    }
}

public enum UpdatePlatform { Mac, WindowsX64, WindowsArm64, WindowsX64Lite }

public sealed class VerifiedUpdateAsset
{
    public ReleaseVersion Version { get; }
    public int Build { get; }
    public string Filename { get; }
    public int Bytes { get; }
    public string Sha256 { get; }
    public Uri Url => new($"https://github.com/{UpdateRelease.Repository}/releases/download/v{Version}/{Filename}");
    internal VerifiedUpdateAsset(ReleaseVersion version,int build,string filename,int bytes,string sha256)
        =>(Version,Build,Filename,Bytes,Sha256)=(version,build,filename,bytes,sha256);
    private bool HashMatches(ReadOnlySpan<byte> hash)=>Convert.ToHexString(hash).Equals(Sha256,StringComparison.OrdinalIgnoreCase);
    public bool Matches(byte[] payload)=>payload.Length==Bytes&&HashMatches(SHA256.HashData(payload));
    public bool MatchesFile(string path,CancellationToken cancellation)
    {
        var info=new FileInfo(path);
        if(!info.Exists||info.Length!=Bytes||(info.Attributes&FileAttributes.ReparsePoint)!=0)return false;
        PortableUpdate.RequireDirectory(info.DirectoryName!);
        using var input=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.Read);
        using var hash=IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        byte[] buffer=new byte[1024*1024];long total=0;int n;
        while((n=input.Read(buffer,0,buffer.Length))!=0)
        {
            cancellation.ThrowIfCancellationRequested();
            total+=n;if(total>Bytes)return false;
            hash.AppendData(buffer,0,n);
        }
        cancellation.ThrowIfCancellationRequested();
        return total==Bytes&&HashMatches(hash.GetHashAndReset());
    }
    public string VerifiedCopy(string source,string stage)
    {
        stage=Path.GetFullPath(stage);
        var src=new FileInfo(source);
        if(!src.Exists||(src.Attributes&FileAttributes.ReparsePoint)!=0||src.Length!=Bytes||!Directory.Exists(stage))
            throw new InvalidDataException("Invalid update source or staging directory");
        for(DirectoryInfo? dir=new(stage);dir is not null;dir=dir.Parent)
            if((dir.Attributes&FileAttributes.ReparsePoint)!=0)throw new InvalidDataException("Redirected staging directory");
        if(Directory.EnumerateFileSystemEntries(stage).Any())throw new InvalidDataException("Staging directory must be empty");
        string destination=Path.Combine(stage,Filename);
        bool created=false;
        try
        {
            using var input=new FileStream(source,FileMode.Open,FileAccess.Read,FileShare.Read);
            using var output=new FileStream(destination,FileMode.CreateNew,FileAccess.Write,FileShare.None);
            created=true;
            using var hash=IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            byte[] buffer=new byte[1024*1024];
            long size=0;int n;
            while((n=input.Read(buffer))!=0)
            {
                size+=n;
                if(size>Bytes)throw new InvalidDataException("Oversized update asset");
                hash.AppendData(buffer,0,n);output.Write(buffer,0,n);
            }
            if(size!=Bytes||!HashMatches(hash.GetHashAndReset()))throw new InvalidDataException("Update hash/length mismatch");
            output.Flush(flushToDisk:true);
            return destination;
        }
        catch
        {
            if(created)try{File.Delete(destination);}catch(IOException){}
            throw;
        }
    }
}

public static class UpdateManifest
{
    // Owner-provisioned P-256 public point, authenticated out-of-band.
    // SPKI DER SHA-256: 8788fe98dc4a709c91bc705a6895cd3ffc1aee6f0a266e4fdd46dc40b77dd1c5.
    // The private key stays on the maintainer's Mac. Never accept a downloaded key.
    private static readonly byte[] ReleasePublicKey=Convert.FromHexString("04d7d210379f2bcc98da6ed5fe849558fa32781d2a012d9a0a33248fc069cee003717f1aa72f2fa13ac257615819b4f71af54caf3596f1c867491eef4a51fcaccc");
    public static ReadOnlySpan<byte> PinnedKey=>ReleasePublicKey;
    private static UpdatePlatform? Platform(string? text)=>text switch
    {
        "macos-arm64"=>UpdatePlatform.Mac,"win-x64"=>UpdatePlatform.WindowsX64,
        "win-arm64"=>UpdatePlatform.WindowsArm64,_=>null
    };
    private static string Filename(UpdatePlatform platform,ReleaseVersion version)=>$"GPT-Assistant-{version}-"+(platform switch
    {
        UpdatePlatform.Mac=>"macOS-arm64.zip",UpdatePlatform.WindowsX64=>"win-x64.zip",
        UpdatePlatform.WindowsArm64=>"win-arm64.zip",UpdatePlatform.WindowsX64Lite=>"win-x64-lite.zip",_=>throw new ArgumentOutOfRangeException(nameof(platform))
    });
    public static VerifiedUpdateAsset? Verify(byte[] manifest,byte[] signature,byte[] publicKey,
        ReleaseVersion release,ReleaseVersion current,int currentBuild,UpdatePlatform platform)
    {
        if(manifest.Length is <1 or >65536||signature.Length is <8 or >144||publicKey.Length!=65||
           publicKey[0]!=4||release.CompareTo(current)<=0)return null;
        try
        {
            using var verifier=ECDsa.Create(new ECParameters
            {
                Curve=ECCurve.NamedCurves.nistP256,Q=new ECPoint {X=publicKey[1..33],Y=publicKey[33..65]}
            });
            if(!verifier.VerifyData(manifest,signature,HashAlgorithmName.SHA256,DSASignatureFormat.Rfc3279DerSequence))return null;
            using var document=JsonDocument.Parse(manifest);
            var root=document.RootElement;
            if(root.GetProperty("schema").GetInt32()!=1||
               root.GetProperty("repository").GetString()!=UpdateRelease.Repository||
               ReleaseVersion.Parse(root.GetProperty("version").GetString()) is not ReleaseVersion version||
               version!=release)return null;
            int build=root.GetProperty("build").GetInt32();
            if(build is <1 or >999_999_999||(platform==UpdatePlatform.Mac&&build<=currentBuild))return null;
            var assets=root.GetProperty("assets");
            if(assets.GetArrayLength() is <1 or >3)return null;
            var seen=new HashSet<UpdatePlatform>();VerifiedUpdateAsset? selected=null;
            foreach(var entry in assets.EnumerateArray())
            {
                if(Platform(entry.GetProperty("platform").GetString()) is not UpdatePlatform p||!seen.Add(p))return null;
                string? filename=entry.GetProperty("filename").GetString(),hash=entry.GetProperty("sha256").GetString();
                int bytes=entry.GetProperty("bytes").GetInt32();
                if(filename!=Filename(p,version)||bytes is <1 or >500*1024*1024||hash is null||hash.Length!=64||
                   hash.Any(c=>!(c is >= '0' and <= '9'||c is >= 'a' and <= 'f')))return null;
                if(p==platform)selected=new VerifiedUpdateAsset(version,build,filename,bytes,hash);
            }
            // Schema 1 legacy assets stay byte-compatible with old readers.
            // The optional lite extension is only considered by lite builds.
            // Never fall back to the full archive on a missing or invalid entry.
            if(platform==UpdatePlatform.WindowsX64Lite)
            {
                if(!seen.Contains(UpdatePlatform.WindowsX64)||
                   root.EnumerateObject().Count(p=>p.NameEquals("liteAsset"))!=1||
                   !root.TryGetProperty("liteAsset",out var lite)||lite.ValueKind!=JsonValueKind.Object||
                   lite.EnumerateObject().Select(p=>p.Name).Distinct(StringComparer.Ordinal).Count()!=lite.EnumerateObject().Count()||
                   lite.GetProperty("platform").GetString()!="win-x64-lite"||
                   lite.GetProperty("version").GetString()!=version.ToString())return null;
                var name=lite.GetProperty("filename").GetString();var hash=lite.GetProperty("sha256").GetString();
                int bytes=lite.GetProperty("bytes").GetInt32();
                if(name!=Filename(platform,version)||bytes is <1 or >500*1024*1024||hash is null||hash.Length!=64||
                   hash.Any(c=>!(c is >= '0' and <= '9'||c is >= 'a' and <= 'f')))return null;
                return new VerifiedUpdateAsset(version,build,name,bytes,hash);
            }
            return selected;
        }
        catch(Exception error) when(error is JsonException or KeyNotFoundException or InvalidOperationException or FormatException or CryptographicException or ArgumentException)
        {return null;}
    }
}
public static class UpdateCheckPolicy
{
    public static bool ShouldCheck(bool enabled,long last,long now)=>enabled&&(last<=0||now<last||now-last>=86400);
}

// Keep the updater's authenticated staging separate from extraction,
// process replacement, and OS trust prompts.
public static class UpdatePreparation
{
    // Reverify after the user reads the prompt. A locally altered staged
    // package or manifest must not be handed to the shell.
    public static void RecheckOfficial(string archive,ReleaseVersion release,ReleaseVersion current,UpdatePlatform platform,CancellationToken cancellation)=>
        Recheck(archive,release,current,platform,UpdateManifest.PinnedKey.ToArray(),cancellation);
    public static void Recheck(string archive,ReleaseVersion release,ReleaseVersion current,UpdatePlatform platform,byte[] key,CancellationToken cancellation)
    {
        cancellation.ThrowIfCancellationRequested();
        string directory=Path.GetDirectoryName(Path.GetFullPath(archive))!;
        PortableUpdate.RequireDirectory(directory);
        var asset=UpdateManifest.Verify(PortableUpdate.ReadProof(Path.Combine(directory,"update-manifest.json"),65536),
            PortableUpdate.ReadProof(Path.Combine(directory,"update-manifest.sig"),144),key,release,current,0,platform)
            ??throw new InvalidDataException("Staged release proof invalid");
        if(!PortableUpdate.SamePath(archive,Path.Combine(directory,asset.Filename))||!asset.MatchesFile(archive,cancellation))
            throw new InvalidDataException("Staged release archive changed");
    }
    public static Task<string> PrepareOfficialAsync(ReleaseVersion release,ReleaseVersion current,int currentBuild,
        UpdatePlatform platform,string stage,CancellationToken cancellation)
        =>PrepareAsync(release,current,currentBuild,platform,UpdateManifest.PinnedKey.ToArray(),stage,
            SignedUpdateTransport.FetchAsync,SignedUpdateTransport.DownloadAsync,cancellation);
    public static async Task<string> PrepareAsync(ReleaseVersion release,ReleaseVersion current,int currentBuild,
        UpdatePlatform platform,byte[] key,string stage,
        Func<Uri,int,CancellationToken,Task<byte[]>> fetch,
        Func<Uri,int,string,CancellationToken,Task<string>> download,CancellationToken cancellation)
    {
        stage=Path.GetFullPath(stage);
        if(release.CompareTo(current)<=0||key.Length!=65||key[0]!=4||!Directory.Exists(stage)||
            Directory.EnumerateFileSystemEntries(stage).Any())throw new InvalidDataException("Invalid trust or update staging");
        try
        {
            using var verifier=ECDsa.Create(new ECParameters
            {Curve=ECCurve.NamedCurves.nistP256,Q=new ECPoint{X=key[1..33],Y=key[33..65]}});
        }
        catch(CryptographicException error){throw new InvalidDataException("Invalid pinned update key",error);}
        for(DirectoryInfo? dir=new(stage);dir is not null;dir=dir.Parent)
            if((dir.Attributes&FileAttributes.ReparsePoint)!=0)throw new InvalidDataException("Redirected staging directory");
        cancellation.ThrowIfCancellationRequested();
        var prefix=new Uri($"https://github.com/{UpdateRelease.Repository}/releases/download/v{release}/");
        byte[] manifest=await fetch(new Uri(prefix,"update-manifest.json"),65536,cancellation).ConfigureAwait(false);
        cancellation.ThrowIfCancellationRequested();
        if(manifest.Length is <1 or >65536)throw new InvalidDataException("Manifest length");
        byte[] signature=await fetch(new Uri(prefix,"update-manifest.sig"),144,cancellation).ConfigureAwait(false);
        cancellation.ThrowIfCancellationRequested();
        var asset=UpdateManifest.Verify(manifest,signature,key,release,current,currentBuild,platform)
            ?? throw new InvalidDataException("Manifest verification failed");
        string incoming=Path.Combine(stage,"incoming"),output=Path.Combine(stage,"verified");
        bool createdInput=false,createdOutput=false,success=false;
        try
        {
            Directory.CreateDirectory(incoming);createdInput=true;
            Directory.CreateDirectory(output);createdOutput=true;
            string raw=Path.GetFullPath(await download(asset.Url,asset.Bytes,incoming,cancellation).ConfigureAwait(false));
            cancellation.ThrowIfCancellationRequested();
            if(!string.Equals(Path.GetDirectoryName(raw),incoming,StringComparison.Ordinal))
                throw new InvalidDataException("Download path not in update staging");
            string ready=asset.VerifiedCopy(raw,output);
            File.WriteAllBytes(Path.Combine(output,"update-manifest.json"),manifest);
            File.WriteAllBytes(Path.Combine(output,"update-manifest.sig"),signature);
            success=true;return ready;
        }
        finally
        {
            if(createdInput)try{Directory.Delete(incoming,true);}catch(IOException){}
            if(createdOutput&&!success)try{Directory.Delete(output,true);}catch(IOException){}
        }
    }
}

public static class UpdateAssetUrl
{
    private static bool Https(Uri uri)=>uri.IsAbsoluteUri&&uri.Scheme==Uri.UriSchemeHttps&&uri.Port==443&&
        string.IsNullOrEmpty(uri.UserInfo)&&string.IsNullOrEmpty(uri.Fragment);
    public static bool Allowed(Uri uri)
    {
        if(!Https(uri)||uri.Host!="github.com"||!string.IsNullOrEmpty(uri.Query))return false;
        var path=uri.AbsolutePath.Split('/');
        if(path.Length!=7||path[1]!="kevin1996x"||path[2]!="GPT-Assistant"||path[3]!="releases"||path[4]!="download"||
            !path[5].StartsWith("v",StringComparison.Ordinal)||ReleaseVersion.Parse(path[5][1..]) is not ReleaseVersion version)return false;
        string[] files=["update-manifest.json","update-manifest.sig",$"GPT-Assistant-{version}-macOS-arm64.zip",
            $"GPT-Assistant-{version}-win-x64.zip",$"GPT-Assistant-{version}-win-arm64.zip",$"GPT-Assistant-{version}-win-x64-lite.zip"];
        return files.Contains(path[6])&&uri.AbsoluteUri==$"https://github.com/{UpdateRelease.Repository}/releases/download/v{version}/{path[6]}";
    }
    public static bool Redirect(Uri from,Uri target)=>Allowed(from)&&Https(target)&&
        target.Host is "release-assets.githubusercontent.com" or "objects.githubusercontent.com" or "github-releases.githubusercontent.com"&&
        target.AbsolutePath.StartsWith("/github-production-release-asset",StringComparison.Ordinal);
}

public static class SignedUpdateTransport
{
    public static async Task<byte[]> FetchAsync(Uri url,int cap,CancellationToken cancellation)
    {
        if(cap is <1 or >65536)throw new InvalidDataException("Metadata bound");
        using var output=new MemoryStream();
        await TransferAsync(url,cap,false,output,cancellation).ConfigureAwait(false);
        return output.ToArray();
    }
    public static async Task<string> DownloadAsync(Uri url,int bytes,string incoming,CancellationToken cancellation)
    {
        if(bytes is <1 or >500*1024*1024)throw new InvalidDataException("Archive bound");
        string output=Path.Combine(incoming,"payload.tmp");
        bool created=false;
        try
        {
            using var file=new FileStream(output,FileMode.CreateNew,FileAccess.Write,FileShare.None);
            created=true;
            await TransferAsync(url,bytes,true,file,cancellation).ConfigureAwait(false);
            file.Flush(flushToDisk:true);return output;
        }
        catch{if(created)try{File.Delete(output);}catch(IOException){}throw;}
    }
    private static async Task TransferAsync(Uri url,int limit,bool exact,Stream output,CancellationToken cancellation)
    {
        if(!UpdateAssetUrl.Allowed(url))throw new InvalidDataException("Nonofficial update URL");
        using var timeout=CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        timeout.CancelAfter(TimeSpan.FromMinutes(exact?10:1));
        using var handler=new HttpClientHandler {AllowAutoRedirect=false,UseCookies=false,UseDefaultCredentials=false,PreAuthenticate=false};
        using var client=new HttpClient(handler) { Timeout=Timeout.InfiniteTimeSpan };
        Uri target=url;
        for(int hop=0;hop<2;hop++)
        {
            using var request=new HttpRequestMessage(HttpMethod.Get,target);
            request.Headers.UserAgent.ParseAdd("GPT-Assistant-Update");
            using var response=await client.SendAsync(request,HttpCompletionOption.ResponseHeadersRead,timeout.Token).ConfigureAwait(false);
            if(hop==0&&(int)response.StatusCode is 301 or 302 or 303 or 307 or 308)
            {
                var redirect=response.Headers.Location;
                if(redirect is null||!redirect.IsAbsoluteUri||!UpdateAssetUrl.Redirect(url,redirect))
                    throw new InvalidDataException("Foreign release storage redirect");
                target=redirect;continue;
            }
            long? length=response.Content.Headers.ContentLength;
            if(response.StatusCode!=System.Net.HttpStatusCode.OK||response.RequestMessage?.RequestUri!=target||length>limit||
                (exact&&length is long known&&known!=limit))throw new InvalidDataException("Invalid release asset response");
            using var stream=await response.Content.ReadAsStreamAsync(timeout.Token).ConfigureAwait(false);
            byte[] buffer=new byte[65536];long total=0;int n;
            while((n=await stream.ReadAsync(buffer.AsMemory(),timeout.Token).ConfigureAwait(false))!=0)
            {
                total+=n;if(total>limit)throw new InvalidDataException("Oversized release transfer");
                await output.WriteAsync(buffer.AsMemory(0,n),timeout.Token).ConfigureAwait(false);
            }
            if(total<=0||(exact&&total!=limit))throw new InvalidDataException("Invalid release asset length");
            return;
        }
        throw new InvalidDataException("Too many release redirects");
    }
}
