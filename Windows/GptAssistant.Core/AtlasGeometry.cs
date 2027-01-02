namespace GptAssistant.Core;

/// <summary>Only the two versioned artwork grids are accepted. Grid and wave
/// dimensions must match exactly; no arbitrary scaling, crop or frame count.</summary>
public sealed record AtlasGeometry
{
    public int Width {get;}
    public int Height {get;}
    private AtlasGeometry(int width,int height){Width=width;Height=height;}
    public static AtlasGeometry? FromAtlas(int width,int height)=>(width,height) switch
    {
        (3072,4576)=>new(384,416), (2016,3003)=>new(252,273), _=>null
    };
    public bool MatchesWave(int width,int height)=>width==Width*8&&height==Height*3;
    public (int X,int Y,int Width,int Height) Crop(int row,int column,bool wave=false)
    {
        if(row<0||row>=(wave?3:11)||column<0||column>=8)throw new ArgumentOutOfRangeException();
        return(column*Width,row*Height,Width,Height);
    }
}
