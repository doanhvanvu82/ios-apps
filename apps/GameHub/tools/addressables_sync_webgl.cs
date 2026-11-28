// Cho phép WaitForCompletion của Addressables chạy trên WebGL (Mono.Cecil).
//
// Unity.ResourceManager.dll dựng cho PC: AsyncOperationBase<T>.WaitForCompletion()
// ném "WebGLPlayer does not support synchronous Addressable loading" khi
// PlatformUtilities.PlatformUsesMultiThreading(platform) = false. Bundle được
// unity_lazyfs.js gắn thành file (/gamehub-sa/…) nên AssetBundle.LoadFromFile và
// LoadAsset đồng bộ chạy được → thay kết quả kiểm tra bằng true.
// Chờ đồng bộ một AssetBundleRequest (request.asset) treo trên WebGL, trừ khi asset đã được
// nạp bằng API đồng bộ trước đó → mọi LoadAsset*Async trên AssetBundle trong DLL đi qua hàm
// bọc GameHubSync_* (thêm vào DLL): nạp đồng bộ rồi mới tạo request.
// unity_retarget_bundles.py sửa bundle → CRC trong catalog không còn khớp → Crc luôn trả 0
// (bỏ kiểm tra CRC).
// (Thao tác cần mạng như tải catalog vẫn không xong đồng bộ được — game PC chỉ
// gọi WaitForCompletion cho asset cục bộ.)
//
// Cách dùng: mono addressables_sync_webgl.exe --lib <Editor/Data/Managed/UnityEngine> <Unity.ResourceManager.dll>
// (--lib: UnityEngine.*Module.dll đầy đủ — DLL engine đi kèm game đã bị cắt bớt method.)
// Bản gốc lưu cạnh dll: <dll>.orig (chỉ tạo lần đầu). Đã vá → không đổi gì.
using System;
using System.IO;
using System.Linq;
using Mono.Cecil;
using Mono.Cecil.Cil;

public static class AddressablesSyncWebGL
{
    const string HelperType = "GameHubSync";

    // static AssetBundleRequest GameHubSync_<tên>(AssetBundle b, …) { b.<sync>(…); return b.<async>(…); }
    static MethodDefinition MakeWrapper(ModuleDefinition module, MethodReference asyncCall, string syncName)
    {
        var helper = module.Types.FirstOrDefault(t => t.Name == HelperType);
        if (helper == null)
        {
            helper = new TypeDefinition("", HelperType, TypeAttributes.NotPublic | TypeAttributes.Abstract | TypeAttributes.Sealed, module.TypeSystem.Object);
            module.Types.Add(helper);
        }
        var syncCall = asyncCall.DeclaringType.Resolve().Methods.First(m => m.Name == syncName
            && m.Parameters.Count == asyncCall.Parameters.Count
            && m.Parameters.Select(x => x.ParameterType.FullName).SequenceEqual(asyncCall.Parameters.Select(x => x.ParameterType.FullName)));
        var name = "GameHubSync_" + asyncCall.Name + "_" + helper.Methods.Count;
        var wrapper = new MethodDefinition(name, MethodAttributes.Static | MethodAttributes.Assembly | MethodAttributes.HideBySig, asyncCall.ReturnType);
        wrapper.Parameters.Add(new ParameterDefinition("bundle", ParameterAttributes.None, asyncCall.DeclaringType));
        foreach (var p in asyncCall.Parameters) wrapper.Parameters.Add(new ParameterDefinition(p.Name, ParameterAttributes.None, p.ParameterType));
        var il = wrapper.Body.GetILProcessor();
        for (int pass = 0; pass < 2; pass++)
        {
            for (int i = 0; i < wrapper.Parameters.Count; i++) il.Emit(OpCodes.Ldarg, wrapper.Parameters[i]);
            if (pass == 0) { il.Emit(OpCodes.Callvirt, module.ImportReference(syncCall)); il.Emit(OpCodes.Pop); }
            else il.Emit(OpCodes.Callvirt, asyncCall);
        }
        il.Emit(OpCodes.Ret);
        helper.Methods.Add(wrapper);
        return wrapper;
    }

    static System.Collections.Generic.IEnumerable<TypeDefinition> AllTypes(System.Collections.Generic.IEnumerable<TypeDefinition> types)
    {
        foreach (var t in types)
        {
            yield return t;
            foreach (var n in AllTypes(t.NestedTypes)) yield return n;
        }
    }

    public static int Main(string[] args)
    {
        string dll = args[args.Length - 1];
        var resolver = new DefaultAssemblyResolver();
        int lib = Array.IndexOf(args, "--lib");
        if (lib >= 0) resolver.AddSearchDirectory(args[lib + 1]);
        resolver.AddSearchDirectory(Path.GetDirectoryName(Path.GetFullPath(dll)));
        int patched = 0;
        using (var module = ModuleDefinition.ReadModule(dll, new ReaderParameters { AssemblyResolver = resolver, InMemory = true }))
        {
            var methods = module.Types.Where(t => t.Name == "AsyncOperationBase`1")
                .SelectMany(t => t.Methods).Where(m => m.Name == "WaitForCompletion" && m.HasBody);
            foreach (var method in methods)
            {
                var il = method.Body.GetILProcessor();
                var calls = method.Body.Instructions.Where(i => i.OpCode == OpCodes.Call
                    && i.Operand is MethodReference r && r.Name == "PlatformUsesMultiThreading").ToList();
                foreach (var call in calls)
                {
                    // Giữ nguyên instruction (đích nhảy có thể trỏ vào nó): call → pop, rồi thêm ldc.i4.1.
                    call.OpCode = OpCodes.Pop;
                    call.Operand = null;
                    il.InsertAfter(call, il.Create(OpCodes.Ldc_I4_1));
                    patched++;
                }
            }
            var wrappers = new System.Collections.Generic.Dictionary<string, MethodDefinition>();
            foreach (var type in AllTypes(module.Types).Where(t => t.Name != HelperType).ToList())
            foreach (var method in type.Methods.Where(m => m.HasBody).ToList())
            foreach (var ins in method.Body.Instructions.ToList())
            {
                var target = ins.Operand as MethodReference;
                if (ins.OpCode != OpCodes.Callvirt || target == null || target.DeclaringType.FullName != "UnityEngine.AssetBundle") continue;
                string sync = target.Name == "LoadAssetAsync" ? "LoadAsset"
                    : target.Name == "LoadAssetWithSubAssetsAsync" ? "LoadAssetWithSubAssets"
                    : target.Name == "LoadAllAssetsAsync" ? "LoadAllAssets" : null;
                if (sync == null) continue;
                string key = target.FullName;
                MethodDefinition wrapper;
                if (!wrappers.TryGetValue(key, out wrapper))
                {
                    wrapper = MakeWrapper(module, target, sync);
                    wrappers[key] = wrapper;
                }
                ins.OpCode = OpCodes.Call;
                ins.Operand = wrapper;
                patched++;
            }

            var crc = module.Types.Where(t => t.Name == "AssetBundleRequestOptions")
                .SelectMany(t => t.Methods).FirstOrDefault(m => m.Name == "get_Crc" && m.HasBody);
            if (crc != null && crc.Body.Instructions[0].OpCode != OpCodes.Ldc_I4_0)
            {
                crc.Body.Instructions.Clear();
                crc.Body.Variables.Clear();
                crc.Body.ExceptionHandlers.Clear();
                var il = crc.Body.GetILProcessor();
                il.Emit(OpCodes.Ldc_I4_0);
                il.Emit(OpCodes.Ret);
                patched++;
            }
            if (patched == 0) return 0;
            string orig = dll + ".orig";
            if (!File.Exists(orig)) File.Copy(dll, orig);
            string tmp = dll + ".tmp";
            module.Write(tmp);
            File.Delete(dll);
            File.Move(tmp, dll);
        }
        Console.WriteLine("✅ " + Path.GetFileName(dll) + ": WaitForCompletion chạy được trên WebGL, bỏ CRC (" + patched + " chỗ)");
        return 0;
    }
}
