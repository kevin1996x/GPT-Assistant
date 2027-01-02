using System.Net;
namespace GptAssistant.Core;

/// Conservative check for the manual own-IP observation: reject clearly
/// non-global or special-use address space. Does NOT establish routability.
public static class IPPublicAddress
{
    public static bool IsPublic(string value)
    {
        if (IPCheckParser.ValidAddress(value,"IPv4") && IPAddress.TryParse(value,out var v4))
        {
            var b=v4.GetAddressBytes();
            return !(b[0] is 0 or 10 or 127 || b[0]>=224 ||
                b[0]==100 && b[1]>=64 && b[1]<=127 ||
                b[0]==169 && b[1]==254 ||
                b[0]==172 && b[1]>=16 && b[1]<=31 ||
                b[0]==192 && (b[1]==168 || b[1]==0 && (b[2]==0 || b[2]==2) || b[1]==88 && b[2]==99) ||
                b[0]==198 && (b[1]==18 || b[1]==19 || b[1]==51 && b[2]==100) ||
                b[0]==203 && b[1]==0 && b[2]==113);
        }
        if (IPCheckParser.ValidAddress(value,"IPv6") && IPAddress.TryParse(value,out var v6))
        {
            var b=v6.GetAddressBytes();
            return (b[0]&0xe0)==0x20 &&
                !(b[0]==0x20 && b[1]==1 && (b[2]<=1 || b[2]==0x0d && b[3]==0xb8)) &&
                !(b[0]==0x20 && b[1]==2) &&
                !(b[0]==0x3f && b[1]==0xff);
        }
        return false;
    }
}
