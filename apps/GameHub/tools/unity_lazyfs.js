// GameHub: gắn bundle trong StreamingAssets vào FS của Unity WebGL dạng lazy.
//
// Game build cho Windows dùng Addressables/AssetBundle theo đường dẫn file và gọi
// WaitForCompletion (nạp đồng bộ). Trên WebGL, đường web (UnityWebRequest) không
// chờ đồng bộ được; đường file (AssetBundle.LoadFromFile) thì được. Tệp liệt kê ở
// StreamingAssets/gh_lazy.json được gắn vào /gamehub-sa/<đường dẫn> và chỉ đọc
// đoạn cần thiết khi Unity đọc: XHR đồng bộ có Range, server trả base64
// (?gh_b64=1, XHR đồng bộ chỉ trả text). Một bộ đệm LRU chung giữ RAM cố định.
//
// Cách gắn: createUnityInstance(canvas, gamehubUnityLazyFS(config)).
(function () {
  var CHUNK = 256 * 1024;
  var MAX_BYTES = 48 * 1024 * 1024;
  var cache = new Map();
  var cachedBytes = 0;

  function url(path) {
    return encodeURI(path).replace(/#/g, '%23').replace(/\?/g, '%3F') + '?gh_b64=1';
  }

  function loadChunk(path, size, ci) {
    var key = path + '#' + ci;
    var hit = cache.get(key);
    if (hit) {
      cache.delete(key);
      cache.set(key, hit);
      return hit;
    }
    var from = ci * CHUNK, to = Math.min(size, from + CHUNK) - 1, n = to - from + 1;
    var xhr = new XMLHttpRequest();
    xhr.open('GET', url(path), false);
    xhr.setRequestHeader('Range', 'bytes=' + from + '-' + to);
    xhr.send(null);
    var bin = xhr.status === 200 ? atob(xhr.responseText) : '';
    if (bin.length !== n) throw new Error('gamehub_lazyfs: ' + path + ' ' + from + '-' + to + ' → HTTP ' + xhr.status);
    var bytes = new Uint8Array(n);
    for (var i = 0; i < n; i++) bytes[i] = bin.charCodeAt(i);
    cache.set(key, bytes);
    cachedBytes += n;
    while (cachedBytes > MAX_BYTES && cache.size > 1) {
      var oldest = cache.keys().next().value;
      cachedBytes -= cache.get(oldest).length;
      cache.delete(oldest);
    }
    return bytes;
  }

  function mount(Module, mountPath, urlPath, size) {
    var slash = mountPath.lastIndexOf('/');
    Module.FS_createPath('/', mountPath.substring(1, slash), true, true);
    // canWrite=true: game hay mở tệp cấu hình bằng OpenOrCreate (ReadWrite) — tệp chỉ-đọc
    // làm Unity ném UnauthorizedAccessException. Ghi thì bỏ qua (xem ops.write).
    var node = Module.FS_createDataFile(mountPath.substring(0, slash), mountPath.substring(slash + 1), null, true, true);
    Object.defineProperty(node, 'usedBytes', { get: function () { return size; } });
    var ops = {};
    Object.keys(node.stream_ops).forEach(function (k) { ops[k] = node.stream_ops[k]; });
    ops.read = function (stream, buffer, offset, length, position) {
      if (position >= size) return 0;
      var total = Math.min(size - position, length), done = 0;
      while (done < total) {
        var pos = position + done, ci = Math.floor(pos / CHUNK);
        var c = loadChunk(urlPath, size, ci), o = pos - ci * CHUNK;
        var k = Math.min(c.length - o, total - done);
        buffer.set(c.subarray(o, o + k), offset + done);
        done += k;
      }
      return total;
    };
    // Ghi vào tệp lazy: bỏ (không lưu) nhưng không báo lỗi.
    ops.write = function (stream, buffer, offset, length) { return length; };
    ops.ftruncate = function () {};
    node.stream_ops = ops;
  }

  window.gamehubUnityLazyFS = function (config) {
    var base = (config.streamingAssetsUrl || 'StreamingAssets').replace(/\/$/, '');
    var preRun = config.preRun ? [].concat(config.preRun) : [];
    preRun.push(function (Module) {
      var xhr = new XMLHttpRequest();
      xhr.open('GET', base + '/gh_lazy.json', false);
      xhr.send(null);
      if (xhr.status !== 200) return;
      var files = JSON.parse(xhr.responseText);
      files.forEach(function (f) { mount(Module, '/gamehub-sa/' + f[0], base + '/' + f[0], f[1]); });
      console.log('gamehub_lazyfs: ' + files.length + ' tệp gắn lazy');
    });
    config.preRun = preRun;
    return config;
  };
})();
