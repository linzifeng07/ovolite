#!/usr/bin/env python3
"""Generate deterministic Stage 0 GIF test fixtures (zero external dependencies).

Produces:
  - assets/test_fixtures/sample_multiframe.gif   (8 frames, 160x160, opaque)
  - assets/test_fixtures/sample_transparent.gif  (8 frames, 160x160, transparent + disposal=2)
  - assets/test_fixtures/sample_large.gif        (36 frames, 400x400, ~4.5 MiB valid animated GIF)
  - assets/test_fixtures/sample_corrupted.gif    (PNG header disguised as .gif for negative testing)
"""

from __future__ import annotations

import hashlib
import os
import struct
from pathlib import Path


def lzw_encode(indices: bytes, min_code_size: int) -> bytes:
    """Spec-compliant GIF variable-width LZW encoder."""
    clear_code = 1 << min_code_size
    eoi_code = clear_code + 1

    out = bytearray()
    bit_buf = 0
    bit_count = 0

    def emit(code: int, code_size: int) -> None:
        nonlocal bit_buf, bit_count
        bit_buf |= code << bit_count
        bit_count += code_size
        while bit_count >= 8:
            out.append(bit_buf & 0xFF)
            bit_buf >>= 8
            bit_count -= 8

    code_size = min_code_size + 1
    next_code = eoi_code + 1
    table: dict[tuple[int, int], int] = {}

    emit(clear_code, code_size)
    if not indices:
        emit(eoi_code, code_size)
    else:
        prefix = indices[0]
        for k in indices[1:]:
            key = (prefix, k)
            found = table.get(key)
            if found is not None:
                prefix = found
            else:
                emit(prefix, code_size)
                if next_code < 4096:
                    table[key] = next_code
                    next_code += 1
                    if next_code > (1 << code_size) and code_size < 12:
                        code_size += 1
                else:
                    emit(clear_code, code_size)
                    table.clear()
                    code_size = min_code_size + 1
                    next_code = eoi_code + 1
                prefix = k
        emit(prefix, code_size)
        emit(eoi_code, code_size)

    if bit_count > 0:
        out.append(bit_buf & 0xFF)
    return bytes(out)


def pack_sub_blocks(data: bytes) -> bytes:
    """Split raw bytes into GIF sub-blocks (max 255 bytes each) + 0x00 terminator."""
    chunks = bytearray()
    mv = memoryview(data)
    for i in range(0, len(data), 255):
        part = mv[i : i + 255]
        chunks.append(len(part))
        chunks.extend(part)
    chunks.append(0)
    return bytes(chunks)


def encode_gif89a(
    width: int,
    height: int,
    palette_rgb: list[tuple[int, int, int]],
    frames: list[bytes],
    delay_cs: int = 12,
    transparent_index: int | None = None,
    disposal_method: int = 0,
) -> bytes:
    """Build a complete, spec-compliant GIF89a animation."""
    assert 1 <= width <= 2048 and 1 <= height <= 2048
    assert len(palette_rgb) <= 256

    # Determine power-of-2 color table size (minimum 2 entries -> table_bits=0 -> size 2,
    # minimum LZW min_code_size is 2).
    color_bits = 1
    while (1 << color_bits) < max(2, len(palette_rgb)):
        color_bits += 1
    table_size = 1 << color_bits
    padded_palette = list(palette_rgb) + [(0, 0, 0)] * (table_size - len(palette_rgb))
    min_code_size = max(2, color_bits)

    buf = bytearray()
    # Header
    buf.extend(b"GIF89a")

    # Logical Screen Descriptor
    # Global Color Table Flag (1) | Color Res (color_bits-1) | Sort (0) | GCT Size (color_bits-1)
    gct_size_field = color_bits - 1
    packed_lsd = 0x80 | (gct_size_field << 4) | gct_size_field
    bg_index = transparent_index if transparent_index is not None else 0
    buf.extend(struct.pack("<HHBBB", width, height, packed_lsd, bg_index, 0))

    # Global Color Table
    for r, g, b in padded_palette:
        buf.extend((r, g, b))

    # NETSCAPE2.0 Application Extension (infinite loop)
    buf.extend(b"\x21\xFF\x0BNETSCAPE2.0\x03\x01\x00\x00\x00")

    # Frames
    for frame_pixels in frames:
        assert len(frame_pixels) == width * height
        # Graphic Control Extension
        has_trans = 1 if transparent_index is not None else 0
        gce_packed = ((disposal_method & 0x07) << 2) | has_trans
        trans_byte = transparent_index if transparent_index is not None else 0
        buf.extend(struct.pack("<BBBBHBB", 0x21, 0xF9, 0x04, gce_packed, delay_cs, trans_byte, 0x00))

        # Image Descriptor (full canvas, no local color table, non-interlaced)
        buf.extend(struct.pack("<BHHHHB", 0x2C, 0, 0, width, height, 0x00))

        # Image Data
        buf.append(min_code_size)
        compressed = lzw_encode(frame_pixels, min_code_size)
        buf.extend(pack_sub_blocks(compressed))

    # Trailer
    buf.append(0x3B)
    return bytes(buf)


def build_multiframe_gif() -> bytes:
    w, h = 160, 160
    palette = [
        (24, 28, 42),     # 0: dark slate bg
        (255, 99, 132),   # 1: coral red
        (54, 162, 235),   # 2: sky blue
        (255, 206, 86),   # 3: amber
        (75, 192, 192),   # 4: teal
        (153, 102, 255),  # 5: violet
        (255, 255, 255),  # 6: white
        (46, 204, 113),   # 7: green
    ]
    frames: list[bytes] = []
    num_frames = 8
    for f in range(num_frames):
        px = bytearray(w * h)
        # Animated top & bottom bars
        bar_color = 1 + (f % 5)
        for y in range(12):
            row = y * w
            px[row : row + w] = bytes([bar_color]) * w
        for y in range(h - 12, h):
            row = y * w
            px[row : row + w] = bytes([1 + ((f + 2) % 5)]) * w

        # Bouncing square
        box_size = 44
        bx = 16 + int((w - 32 - box_size) * f / (num_frames - 1))
        by = 32 + int((h - 64 - box_size) * ((f * 2) % num_frames) / num_frames)
        box_color = 1 + ((f + 3) % 7)
        for y in range(by, by + box_size):
            row = y * w
            for x in range(bx, bx + box_size):
                is_border = x < bx + 4 or x >= bx + box_size - 4 or y < by + 4 or y >= by + box_size - 4
                px[row + x] = 6 if is_border else box_color
        frames.append(bytes(px))

    return encode_gif89a(w, h, palette, frames, delay_cs=14, transparent_index=None, disposal_method=1)


def build_transparent_gif() -> bytes:
    w, h = 160, 160
    palette = [
        (0, 0, 0),        # 0: transparent index
        (255, 71, 87),    # 1: red
        (46, 213, 115),   # 2: green
        (30, 144, 255),   # 3: blue
        (255, 165, 2),    # 4: orange
        (255, 255, 255),  # 5: white highlight
        (164, 176, 190),  # 6: silver
        (112, 161, 255),  # 7: light blue
    ]
    frames: list[bytes] = []
    num_frames = 8
    cx_base, cy_base = w // 2, h // 2
    for f in range(num_frames):
        px = bytearray(w * h)  # all 0 = transparent
        # Orbiting colored disc + center ring
        import math

        angle = (2 * math.pi * f) / num_frames
        ox = int(cx_base + 42 * math.cos(angle))
        oy = int(cy_base + 42 * math.sin(angle))
        disc_color = 1 + (f % 4)
        for y in range(h):
            dy_c = y - cy_base
            dy_o = y - oy
            row = y * w
            for x in range(w):
                dx_c = x - cx_base
                dx_o = x - ox
                dist_o = dx_o * dx_o + dy_o * dy_o
                dist_c = dx_c * dx_c + dy_c * dy_c
                if dist_o <= 20 * 20:
                    px[row + x] = 5 if dist_o <= 7 * 7 else disc_color
                elif 24 * 24 <= dist_c <= 30 * 30:
                    px[row + x] = 7
        frames.append(bytes(px))

    # disposal_method = 2 (Restore to background/transparent)
    return encode_gif89a(w, h, palette, frames, delay_cs=14, transparent_index=0, disposal_method=2)


def build_large_gif() -> bytes:
    """Build a valid multi-frame GIF around ~4.5-5.5 MiB (well under 20 MiB / 500 frames / 100M px)."""
    w, h = 400, 400
    # 256-color vibrant palette
    palette: list[tuple[int, int, int]] = []
    for i in range(256):
        r = (i * 5) % 256
        g = (i * 11 + 60) % 256
        b = (i * 17 + 120) % 256
        palette.append((r, g, b))

    # Deterministic PRNG (xorshift32) so LZW stays near ~1 byte/pixel -> ~160 KB/frame * 30 frames ≈ 4.8 MiB
    num_frames = 30
    frames: list[bytes] = []
    state = 0x12345678
    for f in range(num_frames):
        px = bytearray(w * h)
        stripe_y = (f * 13) % h
        for idx in range(w * h):
            state ^= (state << 13) & 0xFFFFFFFF
            state ^= (state >> 17)
            state ^= (state << 5) & 0xFFFFFFFF
            px[idx] = (state + f * 7) & 0xFF
        # Clear animated indicator bar so motion is unmistakable visually
        bar_col = (f * 19 + 40) & 0xFF
        for dy in range(24):
            y = (stripe_y + dy) % h
            row = y * w
            px[row : row + w] = bytes([bar_col]) * w
        frames.append(bytes(px))

    return encode_gif89a(w, h, palette, frames, delay_cs=10, transparent_index=None, disposal_method=1)


def build_corrupted_gif() -> bytes:
    """Fake .gif containing a PNG signature + invalid trailing bytes."""
    return b"\x89PNG\r\n\x1a\nFAKE_GIF_FOR_NEGATIVE_TESTING_0123456789"


def main() -> None:
    root = Path(__file__).resolve().parent.parent
    out_dir = root / "assets" / "test_fixtures"
    out_dir.mkdir(parents=True, exist_ok=True)

    fixtures = {
        "sample_multiframe.gif": build_multiframe_gif(),
        "sample_transparent.gif": build_transparent_gif(),
        "sample_large.gif": build_large_gif(),
        "sample_corrupted.gif": build_corrupted_gif(),
    }

    for name, data in fixtures.items():
        path = out_dir / name
        path.write_bytes(data)
        digest = hashlib.sha256(data).hexdigest()
        print(f"{name:26s}  {len(data):>10,d} bytes  sha256={digest}")


if __name__ == "__main__":
    main()
