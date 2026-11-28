// Ép method trả về hằng bool trong DLL dựng sẵn (Mono.Cecil).
//
// Odin Serializer (Sirenix.Serialization.dll) bản JIT: EmitUtilities.CanEmit = true và các
// EmitUtilities.Create*Getter/Setter sinh mã bằng DynamicMethod → IL2CPP ném
// PlatformNotSupportedException ("Exception thrown while deserializing type …", Parasite Evil
// kẹt khi tạo game mới). CanEmit=false + EmitIsIllegalForMember=true → Odin dùng reflection
// (đúng như bản AOT của Odin).
//
// Cách dùng: mono patch_return_bool.exe <dll> <Kiểu.Đầy.Đủ::Method=true|false>...
// Bản gốc lưu cạnh dll: <dll>.orig (chỉ tạo lần đầu). Đã đúng giá trị → không đổi gì.
using System;
using System.IO;
using System.Linq;
using Mono.Cecil;
using Mono.Cecil.Cil;

public static class PatchReturnBool
{
    public static int Main(string[] args)
    {
        string dll = args[0];
        var resolver = new DefaultAssemblyResolver();
        resolver.AddSearchDirectory(Path.GetDirectoryName(Path.GetFullPath(dll)));
        int patched = 0;
        using (var module = ModuleDefinition.ReadModule(dll, new ReaderParameters { AssemblyResolver = resolver, InMemory = true }))
        {
            foreach (var spec in args.Skip(1))
            {
                var eq = spec.Split('=');
                var sep = eq[0].LastIndexOf("::", StringComparison.Ordinal);
                string typeName = eq[0].Substring(0, sep), methodName = eq[0].Substring(sep + 2);
                var value = eq[1] == "true" ? OpCodes.Ldc_I4_1 : OpCodes.Ldc_I4_0;
                var type = module.GetType(typeName);
                if (type == null) continue;
                foreach (var method in type.Methods.Where(m => m.Name == methodName && m.HasBody
                             && m.ReturnType.FullName == "System.Boolean"))
                {
                    var body = method.Body;
                    if (body.Instructions.Count == 2 && body.Instructions[0].OpCode == value) continue;
                    body.Instructions.Clear();
                    body.Variables.Clear();
                    body.ExceptionHandlers.Clear();
                    var il = body.GetILProcessor();
                    il.Emit(value);
                    il.Emit(OpCodes.Ret);
                    patched++;
                }
            }
            if (patched == 0) return 0;
            string orig = dll + ".orig";
            if (!File.Exists(orig)) File.Copy(dll, orig);
            string tmp = dll + ".tmp";
            module.Write(tmp);
            File.Delete(dll);
            File.Move(tmp, dll);
        }
        Console.WriteLine("✅ " + Path.GetFileName(dll) + ": " + patched + " method trả hằng (" + string.Join(", ", args.Skip(1)) + ")");
        return 0;
    }
}
