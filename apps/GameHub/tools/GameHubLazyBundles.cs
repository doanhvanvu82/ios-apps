// GameHub (unity_build_webgl.sh chép vào game dùng bundle bản PC): Addressables đọc bundle
// trong StreamingAssets như file cục bộ (/gamehub-sa/… do gamehub_lazyfs.js gắn) thay vì
// UnityWebRequest — đường file nạp đồng bộ được (WaitForCompletion) và không đụng Caching
// (DLL Addressables bản PC gọi Caching.IsVersionCached, WebGL không có).
using UnityEngine;
using UnityEngine.AddressableAssets;

static class GameHubLazyBundles
{
    [RuntimeInitializeOnLoadMethod(RuntimeInitializeLoadType.BeforeSceneLoad)]
    static void Init()
    {
        string web = Application.streamingAssetsPath;
        Addressables.InternalIdTransformFunc = location =>
        {
            string id = location.InternalId;
            if (!id.EndsWith(".bundle") || !id.StartsWith(web)) return id;
            return "/gamehub-sa" + System.Uri.UnescapeDataString(id.Substring(web.Length));
        };
    }
}
