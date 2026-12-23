"""Generate HEVC/VP9/AV1 test streams for AVD WebCodecs dynamic tests.

Outputs docs/avd/streams.js: window.AVD_STREAMS = [{name, note, data(b64 Annex-B/IVF)}]
Run on ubuntu (ffmpeg with libx265/libvpx).
"""
import base64
import json
import os
import subprocess
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUTDIR = os.path.join(ROOT, "docs", "avd")
os.makedirs(OUTDIR, exist_ok=True)

HEVC = [
    ("hevc_256_tiles_2x2", "256x256", "ctu=32:tiles=2x2", 1),
    ("hevc_256_tiles_4x4", "256x256", "ctu=32:tiles=4x4", 1),
    ("hevc_256_tiles_8x8", "256x256", "ctu=32:tiles=8x8", 1),
    ("hevc_256_wpp", "256x256", "ctu=32:wpp=1", 1),
    ("hevc_256_slices_8", "256x256", "ctu=32:slices=8", 1),
    ("hevc_256_tiles_8x8_wpp", "256x256", "ctu=32:tiles=8x8:wpp=1", 1),
    ("hevc_512_tiles_16x16", "512x512", "ctu=32:tiles=16x16", 1),
    ("hevc_640x704_tiles_20x22", "640x704", "ctu=32:tiles=20x22", 1),
    ("hevc_256_tiles_8x8_slices_2", "256x256", "ctu=32:tiles=8x8:slices=2", 1),
    ("hevc_256_main_2f", "256x256", "ctu=64:keyint=10:bframes=0", 2),
    ("hevc_256_tiles_2x2_2f", "256x256", "ctu=32:tiles=2x2:keyint=10:bframes=0", 2),
    ("hevc_256_tiles_8x8_2f", "256x256", "ctu=32:tiles=8x8:keyint=10:bframes=0", 2),
    ("hevc_256_tiles_8x8_noinfo", "256x256", "ctu=32:tiles=8x8:no-info=1", 1),
]

AVC = [
    ("avc_256", "256x256", 1),
    ("avc_256_2f", "256x256", 2),
]

# Real HEVC tiles: x265 cannot encode tiles; use kvazaar (--tiles WxH).
KV = [
    ("hevc_kv_256_tiles_2x2", "256x256", ["--tiles", "2x2"]),
    ("hevc_kv_256_tiles_2x2_slices", "256x256", ["--tiles", "2x2", "--slices", "tiles"]),
    ("hevc_kv_256_tiles_4x4", "256x256", ["--tiles", "4x4"]),
    ("hevc_kv_512_tiles_4x4", "512x512", ["--tiles", "4x4"]),
    ("hevc_kv_512_tiles_8x8", "512x512", ["--tiles", "8x8"]),
    ("hevc_kv_512_tiles_8x8_slices", "512x512", ["--tiles", "8x8", "--slices", "tiles"]),
    ("hevc_kv_1024_tiles_16x16", "1024x1024", ["--tiles", "16x16"]),
    ("hevc_kv_1024_tiles_8x8", "1024x1024", ["--tiles", "8x8"]),
    ("hevc_kv_1024_tiles_8x8_slices", "1024x1024", ["--tiles", "8x8", "--slices", "tiles"]),
    ("hevc_kv_2048_tiles_16x16", "2048x2048", ["--tiles", "16x16"]),
    ("hevc_kv_2048_tiles_8x8", "2048x2048", ["--tiles", "8x8"]),
    ("hevc_kv_256_wpp", "256x256", ["--wpp"]),
]

VP9 = [
    ("vp9_256_t1", "256x256", "tile-columns=1:tile-rows=1"),
    ("vp9_256_t2", "256x256", "tile-columns=2:tile-rows=2"),
    ("vp9_512_t2", "512x512", "tile-columns=2:tile-rows=2"),
]

streams = []


def run(cmd, timeout=120):
    r = subprocess.run(cmd, capture_output=True, timeout=timeout)
    return r.returncode, r.stderr.decode("utf-8", "replace")[-400:]


tmp = tempfile.mkdtemp(prefix="avdgen_")
for name, size, params, nframes in HEVC:
    out = os.path.join(tmp, name + ".hevc")
    cmd = [
        "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
        "-f", "lavfi", "-i", "testsrc2=size=%s:rate=2" % size,
        "-frames:v", str(nframes), "-pix_fmt", "yuv420p",
        "-c:v", "libx265",
        "-x265-params", "log-level=error:min-keyint=1:scenecut=0:repeat-headers=1:" + params,
        "-f", "hevc", out,
    ]
    rc, err = run(cmd)
    if rc == 0 and os.path.exists(out) and os.path.getsize(out) > 0:
        data = open(out, "rb").read()
        streams.append({"name": name, "family": "hevc", "note": "x265 %s %s" % (size, params),
                        "data": base64.b64encode(data).decode()})
        print("OK", name, len(data))
    else:
        print("FAIL", name, rc, err)

for name, size, nframes in AVC:
    out = os.path.join(tmp, name + ".h264")
    cmd = [
        "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
        "-f", "lavfi", "-i", "testsrc2=size=%s:rate=2" % size,
        "-frames:v", str(nframes), "-pix_fmt", "yuv420p",
        "-c:v", "libx264", "-profile:v", "baseline",
        "-x264-params", "keyint=10:min-keyint=1:scenecut=0:repeat-headers=1",
        "-f", "h264", out,
    ]
    rc, err = run(cmd)
    if rc == 0 and os.path.exists(out) and os.path.getsize(out) > 0:
        data = open(out, "rb").read()
        streams.append({"name": name, "family": "avc", "note": "x264 %s" % size,
                        "data": base64.b64encode(data).decode()})
        print("OK", name, len(data))
    else:
        print("FAIL", name, rc, err)

for name, size, params in VP9:
    out = os.path.join(tmp, name + ".ivf")
    cmd = [
        "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
        "-f", "lavfi", "-i", "testsrc2=size=%s:rate=1" % size,
        "-frames:v", "2", "-pix_fmt", "yuv420p",
        "-c:v", "libvpx-vp9", "-cpu-used", "8", "-b:v", "0",
        "-tile-columns", params.split(":")[0].split("=")[1],
        "-tile-rows", params.split(":")[1].split("=")[1],
        "-f", "ivf", out,
    ]
    rc, err = run(cmd)
    if rc == 0 and os.path.exists(out) and os.path.getsize(out) > 0:
        data = open(out, "rb").read()
        streams.append({"name": name, "family": "vp9", "note": "vp9 %s %s" % (size, params),
                        "data": base64.b64encode(data).decode()})
        print("OK", name, len(data))
    else:
        print("FAIL", name, rc, err)



# ---- real HEVC tiles via kvazaar ----
for name, size, opts in KV:
    w, h = size.split("x")
    yuv = bytes([(i * 37) & 255 for i in range(int(w) * int(h) * 3 // 2)])
    yuvp = os.path.join(tmp, name + ".yuv")
    open(yuvp, "wb").write(yuv)
    out = os.path.join(tmp, name + ".hevc")
    cmd = ["kvazaar", "-i", yuvp, "--input-res", size, "-n", "1", "--preset", "ultrafast", "--qp", "30"] + opts + ["-o", out]
    rc, err = run(cmd, timeout=180)
    if rc == 0 and os.path.exists(out) and os.path.getsize(out) > 0:
        data = open(out, "rb").read()
        streams.append({"name": name, "family": "hevc", "note": "kvazaar %s %s" % (size, " ".join(opts)),
                        "data": base64.b64encode(data).decode()})
        print("OK", name, len(data))
    else:
        print("FAIL", name, rc, err)

# ---- MP4 variants for <video> decode (Safari/VideoToolbox path) ----
MP4DIR = os.path.join(OUTDIR, "mp4")
os.makedirs(MP4DIR, exist_ok=True)
videos = []

def make_mp4(name, size, codec, params, nframes, tag):
    out = os.path.join(MP4DIR, name + ".mp4")
    if codec == "hevc":
        vc = ["-c:v", "libx265", "-tag:v", tag, "-x265-params", "log-level=error:min-keyint=1:scenecut=0:repeat-headers=1:" + params]
    else:
        vc = ["-c:v", "libx264", "-profile:v", "baseline", "-tag:v", "avc1", "-x264-params", "keyint=10:min-keyint=1:scenecut=0:repeat-headers=1"]
    cmd = ["ffmpeg", "-y", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=%s:rate=2" % size,
           "-frames:v", str(nframes), "-pix_fmt", "yuv420p"] + vc + ["-movflags", "+faststart", out]
    rc, err = run(cmd)
    if rc == 0 and os.path.exists(out) and os.path.getsize(out) > 0:
        videos.append({"name": name, "size": size, "family": codec, "bytes": os.path.getsize(out)})
        print("MP4 OK", name, os.path.getsize(out))
    else:
        print("MP4 FAIL", name, rc, err)

for name, size, params, nframes in HEVC:
    make_mp4("v_" + name, size, "hevc", params, nframes, "hvc1")
for name, size, nframes in AVC:
    make_mp4("v_" + name, size, "avc", "", nframes, "avc1")
# real tile streams (kvazaar): validity check + mux MP4 for <video>
for name, size, opts in KV:
    src = os.path.join(tmp, name + ".hevc")
    if not os.path.exists(src):
        print("KVMP4 SKIP", name, "no hevc")
        continue
    rc, err = run(["ffmpeg", "-v", "error", "-i", src, "-f", "null", "-"])
    print("KVCHECK", name, "rc", rc, err[:120])
    dst = os.path.join(MP4DIR, "v_" + name + ".mp4")
    rc, err = run(["ffmpeg", "-y", "-hide_banner", "-loglevel", "error", "-i", src, "-c", "copy", "-tag:v", "hvc1", "-movflags", "+faststart", dst])
    if rc == 0 and os.path.exists(dst) and os.path.getsize(dst) > 0:
        videos.append({"name": "v_" + name, "size": size, "family": "hevc", "bytes": os.path.getsize(dst)})
        print("KVMP4 OK", name, os.path.getsize(dst))
    else:
        print("KVMP4 FAIL", name, rc, err)
with open(os.path.join(OUTDIR, "videos.js"), "w") as f:
    f.write("window.AVD_VIDEOS = ")
    json.dump(videos, f)
    f.write(";\n")
print("videos", len(videos))

with open(os.path.join(OUTDIR, "streams.js"), "w") as f:
    f.write("window.AVD_STREAMS = ")
    json.dump(streams, f)
    f.write(";\n")
print("streams", len(streams), "-> docs/avd/streams.js")
