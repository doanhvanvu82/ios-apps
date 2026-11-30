# MCP Setup cho iPhone Control

## Cấu hình đã thêm vào `.vu/mcp.json`

```json
{
  "mcpServers": {
    "iphone-control": {
      "command": "/home/vudv/Documents/Code/iphone-control/target/release/iphone-control",
      "args": [
        "--socket",
        "/run/user/1000/iphone-control/ctl.sock",
        "mcp",
        "--local"
      ],
      "env": {
        "ICTL_DATA_DIR": "/home/vudv/.local/share/iphone-control",
        "ICTL_SOCKET": "/run/user/1000/iphone-control/ctl.sock"
      }
    }
  }
}
```

## Cách dùng với các IDE

### VS Code / Cursor / Windsurf

Cài extension **MCP** hoặc **Continue**, thêm vào settings:

```json
{
  "mcp.servers": {
    "iphone-control": {
      "command": "/home/vudv/Documents/Code/iphone-control/target/release/iphone-control",
      "args": [
        "--socket",
        "/run/user/1000/iphone-control/ctl.sock",
        "mcp",
        "--local"
      ],
      "env": {
        "ICTL_DATA_DIR": "/home/vudv/.local/share/iphone-control",
        "ICTL_SOCKET": "/run/user/1000/iphone-control/ctl.sock"
      }
    }
  }
}
```

### Claude Code

```bash
claude mcp add iphone -s user -- /home/vudv/Documents/Code/iphone-control/target/release/iphone-control --socket /run/user/1000/iphone-control/ctl.sock mcp --local
```

### Zed

Thêm vào `~/.config/zed/settings.json`:

```json
{
  "mcp": {
    "iphone-control": {
      "command": "/home/vudv/Documents/Code/iphone-control/target/release/iphone-control",
      "args": ["--socket", "/run/user/1000/iphone-control/ctl.sock", "mcp", "--local"]
    }
  }
}
```

## Các MCP Tools có sẵn (iphone-control)

| Tool | Mô tả |
|------|-------|
| `list_devices` | Liệt kê iPhone/iPad kết nối |
| `tap` | Tap tại tọa độ (x, y) |
| `swipe` | Vuốt màn hình |
| `type_text` | Nhập văn bản |
| `press_key` | Nhấn phím (home, back, etc.) |
| `get_screen` | Chụp màn hình (base64) |
| `get_ui_tree` | Lấy cây UI (accessibility) |
| `launch_app` | Mở app theo bundle ID |
| `kill_app` | Kill app |
| `get_app_list` | Liệt kê app cài |
| `shell` | Chạy lệnh shell trên iPhone |
| `get_logs` | Lấy log thiết bị |
| `set_location` | Giả lập GPS |
| `record_video` | Quay màn hình |

## Kết nối Viewer (Remote Control)

```bash
# Lấy token
iphone-control viewer token

# Mở Viewer (cùng LAN)
https://192.168.1.212:8200/?token=<TOKEN>

# MCP HTTP endpoint
https://192.168.1.212:8200/mcp
```

## Test MCP

```bash
# Khởi tạo session
curl -k -X POST https://192.168.1.212:8200/mcp \
  -H "Authorization: Bearer <TOKEN>" \
  -H "Content-Type: application/json" \
  -H "Accept: text/event-stream" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"test","version":"1.0"}}}'

# List tools
curl -k -X POST https://192.168.1.212:8200/mcp \
  -H "Authorization: Bearer <TOKEN>" \
  -H "Content-Type: application/json" \
  -H "Accept: text/event-stream" \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}'

# Gọi tool (ví dụ: tap)
curl -k -X POST https://192.168.1.212:8200/mcp \
  -H "Authorization: Bearer <TOKEN>" \
  -H "Content-Type: application/json" \
  -H "Accept: text/event-stream" \
  -d '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"tap","arguments":{"x":500,"y":500}}}'
```

## Token hiện tại

```
8a3e70cd5ebf1cf0d4875d9ced072cca657ac5086d90a50d88dec5f4f2b3077b
```

## Viewer URLs

- **Local:** `http://127.0.0.1:8200/?token=8a3e70cd5ebf1cf0d4875d9ced072cca657ac5086d90a50d88dec5f4f2b3077b`
- **LAN:** `https://192.168.1.212:8200/?token=8a3e70cd5ebf1cf0d4875d9ced072cca657ac5086d90a50d88dec5f4f2b3077b`
- **MCP HTTP:** `https://192.168.1.212:8200/mcp`
