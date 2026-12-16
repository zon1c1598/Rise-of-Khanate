using System;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Web.Script.Serialization;

internal static class WindowsAuthority
{
    private static readonly byte[] Entropy = Encoding.UTF8.GetBytes("Rise of Khanate synthetic sync v1");
    private static readonly JavaScriptSerializer Json = new JavaScriptSerializer { MaxJsonLength = 4096 };

    private static void Main()
    {
        Console.InputEncoding = new UTF8Encoding(false);
        Console.OutputEncoding = new UTF8Encoding(false);
        object result;
        try
        {
            var request = Json.Deserialize<Dictionary<string, string>>(Console.ReadLine());
            result = Run(request);
        }
        catch
        {
            // Keep requests, paths, and Windows error details out of the game logs.
            result = new { ok = false };
        }
        Console.WriteLine(Json.Serialize(result));
    }

    private static object Run(Dictionary<string, string> request)
    {
        string path = request["path"];
        switch (request["mode"])
        {
            case "verify":
                return new { ok = Verify(request) };
            case "save":
                Save(path, request["token"]);
                return new { ok = true };
            case "load":
                return new { ok = true, token = Read(path) };
            case "clear":
                File.Delete(path);
                return new { ok = true };
            default:
                return new { ok = false };
        }
    }

    private static bool Verify(Dictionary<string, string> request)
    {
        var x = Base64Url(request["x"]);
        var y = Base64Url(request["y"]);
        var checks = Json.Deserialize<List<Dictionary<string, string>>>(request["checks"]);
        if (x.Length != 32 || y.Length != 32 || checks.Count == 0 || checks.Count > 8)
            return false;
        // BCRYPT_ECCPUBLIC_BLOB: ECDSA P-256 magic, coordinate size, X, Y.
        var blob = new byte[72];
        new byte[] { 69, 67, 83, 49, 32, 0, 0, 0 }.CopyTo(blob, 0);
        x.CopyTo(blob, 8);
        y.CopyTo(blob, 40);
        using (var key = CngKey.Import(blob, CngKeyBlobFormat.EccPublicBlob))
        using (var verifier = new ECDsaCng(key))
        {
            foreach (var check in checks)
            {
                var signature = Base64Url(check["signature"]);
                var hash = Convert.FromBase64String(check["hash"]);
                if (signature.Length != 64 || hash.Length != 32 || !verifier.VerifyHash(hash, signature))
                    return false;
            }
            return true;
        }
    }

    private static byte[] Base64Url(string encoded)
    {
        string text = encoded.Replace('-', '+').Replace('_', '/');
        return Convert.FromBase64String(text.PadRight(text.Length + (4 - text.Length % 4) % 4, '='));
    }

    private static void Save(string path, string token)
    {
        byte[] plain = Encoding.UTF8.GetBytes(token);
        string temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            byte[] sealedValue = ProtectedData.Protect(plain, Entropy, DataProtectionScope.CurrentUser);
            using (var file = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                file.Write(sealedValue, 0, sealedValue.Length);
                file.Flush(true);
            }
            if (File.Exists(path))
                File.Replace(temporary, path, null);
            else
                File.Move(temporary, path);
        }
        finally
        {
            Array.Clear(plain, 0, plain.Length);
            File.Delete(temporary);
        }
    }

    private static string Read(string path)
    {
        if (!File.Exists(path))
            return "";
        if (new FileInfo(path).Length > 4096)
            throw new IOException();
        byte[] plain = ProtectedData.Unprotect(File.ReadAllBytes(path), Entropy, DataProtectionScope.CurrentUser);
        try { return Encoding.UTF8.GetString(plain); }
        finally { Array.Clear(plain, 0, plain.Length); }
    }
}
