"""Make a reproducible set of non-musical stereo test WAVs. No external inputs."""
import hashlib
import io
import math
from pathlib import Path
import struct
import sys
import wave
import zipfile

HZ = 44100


def signal(tempo, offset, frequency):
    seconds = 36 if tempo else 8
    pcm = bytearray(seconds * 4 * HZ)
    # Quiet isolated test bursts. Fade the edges, accent every fourth beat.
    if tempo:
        count = round(HZ * 0.020)
        for beat in range(math.ceil(seconds * tempo / 60)):
            frame = round(HZ * (offset + 60 * beat / tempo))
            for j in range(min(count, seconds * HZ - frame)):
                window = min(1, j / 40, (count - 1 - j) / 100)
                level = 6000 if beat % 4 == 0 else 2400
                x = round(window * level * math.sin(2 * math.pi * frequency * j / HZ))
                struct.pack_into("<hh", pcm, 4 * (frame + j), x, x)
    else:
        # A steady, low-level reference tone with no pulse train.
        for i in range(HZ * seconds):
            window = min(1, i / HZ, (HZ * seconds - 1 - i) / HZ)
            x = round(640 * window * math.sin(2 * math.pi * frequency * i / HZ))
            struct.pack_into("<hh", pcm, 4 * i, x, x)
    data = io.BytesIO()
    with wave.open(data, "wb") as output:
        output.setparams((2, 2, HZ, 0, "NONE", "not compressed"))
        output.writeframes(pcm)
    return data.getvalue()


def make(directory):
    files = {}
    for i, (tempo, offset, freq) in enumerate([(120, .215, 440), (125, .45, 660),
                                                (118, .13, 880), (0, 0, 300)], start=1):
        name = f"0{i}-Pulse-{tempo}.wav" if tempo else "04-NoGrid.wav"
        files[name] = signal(tempo, offset, freq)
        (directory / name).write_bytes(files[name])
    files["SHA256.txt"] = "".join(f"{hashlib.sha256(data).hexdigest()}  {name}\n"
                                  for name, data in files.items()).encode()
    files["README.txt"] = (
        "Sonora DJ · 自制非音乐测试信号 · 44.1 kHz 16-bit stereo\n"
        "请先调低音量。解压后在「本地音乐 → 添加音乐 → 导入音频文件」选择四个 WAV。\n"
        "搜索 Pulse 或用单独的本地列表可隔离其他内容。关闭随机，播放 01 后可先暂停，打开播放页的「··· → DJ 模式」。\n"
        "前三段为 36 秒的 120、125、118 BPM 脉冲，首拍分别在 0.215、0.450、0.130 秒。\n"
        "自动模式预期连续两次按拍衔接。04 是 8 秒低电平恒定信号，没有鼓点，应当曲终顺序接入。\n"
        "若检测结果不确定，请检查校正面板。不要把手动校正后的结果记作自动检测通过。\n"
        "手动模式下可试 SYNC、转盘、CUE、循环和推子，退出时检查普通播放队列和暂停状态。\n"
    ).encode()
    with zipfile.ZipFile(directory / "Sonora-DJ-signals.zip", "w") as archive:
        for name, data in files.items():
            archive.writestr(zipfile.ZipInfo(name), data, compress_type=zipfile.ZIP_DEFLATED)


if __name__ == "__main__":
    make(Path(sys.argv[1]))
