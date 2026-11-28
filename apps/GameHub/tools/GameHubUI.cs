// GameHub: một số game dựng lại từ AssetRipper không còn EventSystem (hoặc EventSystem bị
// Destroy khi chuyển scene) → nút/lựa chọn của Unity UI không nhận chạm, trong khi chỗ dùng
// Input.GetMouseButtonDown vẫn chạy (bấm qua thoại được nhưng không bấm được lựa chọn).
// Tạo EventSystem dự phòng khi scene không có; tự tạo lại sau mỗi lần chuyển scene.
using System;
using UnityEngine;
using UnityEngine.EventSystems;

public static class GameHubUI
{
    static GameObject own;

    [RuntimeInitializeOnLoadMethod(RuntimeInitializeLoadType.AfterSceneLoad)]
    static void Boot()
    {
        var go = new GameObject("GameHubUI");
        UnityEngine.Object.DontDestroyOnLoad(go);
        go.AddComponent<Tick>();
    }

    static void Ensure()
    {
        if (EventSystem.current != null) return;
        if (own == null)
        {
            own = new GameObject("GameHubEventSystem");
            UnityEngine.Object.DontDestroyOnLoad(own);
            own.AddComponent<EventSystem>();
            AddInputModule(own);
            Debug.Log("[GameHub] Scene không có EventSystem — đã tạo EventSystem dự phòng");
        }
        else if (!own.activeSelf)
        {
            own.SetActive(true);
            if (own.GetComponent<BaseInputModule>() == null) AddInputModule(own);
        }
    }

    // Input System mới thì StandaloneInputModule (legacy) ném InvalidOperationException.
    static void AddInputModule(GameObject go)
    {
        var t = Type.GetType("UnityEngine.InputSystem.UI.InputSystemUIInputModule, Unity.InputSystem");
        if (t != null)
        {
            try { go.AddComponent(t); return; } catch (Exception) { }
        }
        go.AddComponent<StandaloneInputModule>();
    }

    class Tick : MonoBehaviour
    {
        void Update() { Ensure(); }
    }
}
