// Chỉ cho harness (WebKit WPE trên Linux), KHÔNG có trong app iOS.
// WPE crash tiến trình web khi dựng chữ font-size 0 (FreeType/HarfBuzz) — RPG Maker MV tạo div nạp
// font cỡ 0px → mọi game RPGMV chết ở frame đầu. iPhone (CoreText) không bị → đổi 0 thành 1px.
(function(){
  for (var P = document.createElement('div').style; P; P = Object.getPrototypeOf(P)) {
    var d = Object.getOwnPropertyDescriptor(P, 'fontSize');
    if (d && d.set) {
      Object.defineProperty(P, 'fontSize', { get: d.get, configurable: true, enumerable: d.enumerable,
        set: function(v) { d.set.call(this, (v === '0px' || v === '0' || v === 0) ? '1px' : v); } });
      return;
    }
  }
})();
