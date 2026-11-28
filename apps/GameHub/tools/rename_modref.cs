// Đổi tên thư viện native mà DllImport trỏ tới trong DLL dựng sẵn (Mono.Cecil).
//
// Trên WebGL thư viện native là archive tĩnh link vào wasm → DllImport phải là "__Internal".
// DLL bản PC (vd Live2D.Cubism.dll) chốt tên "Live2DCubismCore" → DllNotFoundException.
//
// Cách dùng: mono rename_modref.exe <dll> <tên-cũ> <tên-mới>
// Bản gốc lưu cạnh dll: <dll>.orig (chỉ tạo lần đầu). Không có tên cũ → không đổi gì.
using System;
using System.IO;
using System.Linq;
using Mono.Cecil;

public static class RenameModRef
{
    public static int Main(string[] args)
    {
        string dll = args[0], from = args[1], to = args[2];
        var resolver = new DefaultAssemblyResolver();
        resolver.AddSearchDirectory(Path.GetDirectoryName(Path.GetFullPath(dll)));
        int n = 0;
        using (var module = ModuleDefinition.ReadModule(dll, new ReaderParameters { AssemblyResolver = resolver, InMemory = true }))
        {
            foreach (var mr in module.ModuleReferences.Where(m => m.Name == from))
            {
                mr.Name = to;
                n++;
            }
            if (n == 0) return 0;
            string orig = dll + ".orig";
            if (!File.Exists(orig)) File.Copy(dll, orig);
            string tmp = dll + ".tmp";
            module.Write(tmp);
            File.Delete(dll);
            File.Move(tmp, dll);
        }
        Console.WriteLine("✅ " + Path.GetFileName(dll) + ": DllImport " + from + " → " + to);
        return 0;
    }
}
