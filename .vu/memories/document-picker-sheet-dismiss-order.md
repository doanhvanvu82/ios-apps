---
description: "UIDocumentPicker trong .sheet: onDismiss có thể chạy trước khi nhận được file"
evidence:
  - path: "apps/MoneyLog/Sources/MoneyLog/SettingsView.swift"
    quote: "if picksBackup { picksBackup = false } else { readBackup() }"
  - path: "apps/MoneyLog/Sources/MoneyLog/SettingsView.swift"
    quote: ".sheet(isPresented: $picksBackup, onDismiss: readBackup) {"
---
Bọc `UIDocumentPickerViewController` trong `.sheet(onDismiss:)`: trên iOS 27.2, chọn file xong mà xử lý chỉ đặt ở `onDismiss` thì không có gì xảy ra và không báo lỗi; nhiều khả năng bảng chọn tự đóng trước khi delegate trả URL. MoneyLog 1.07 xử lý được cả hai thứ tự: sheet còn mở thì đóng nó, đã đóng thì đọc file ngay trong callback (đã thử trên máy).
