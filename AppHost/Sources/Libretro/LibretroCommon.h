// SPDX-License-Identifier: GPL-3.0-or-later
// Vectorized libretro pixel format widening, exposed in a header so host tests can verify it directly.
#pragma once

#include "libretro.h"

#include <cstddef>
#include <cstdint>
#include <cstring>
#include <vector>
#if defined(__ARM_NEON) || defined(__aarch64__)
#include <arm_neon.h>
#endif

namespace retroplay {

/// One core frame as RGBA8. 5- and 6-bit channels are widened by repeating their top bits.
inline void convertFrame(std::vector<uint8_t> &rgba, const void *data, int w, int h, size_t pitch,
                         enum retro_pixel_format format) {
    rgba.resize((size_t)w * (size_t)h * 4);
    const uint8_t *src = (const uint8_t *)data;
    switch (format) {
    case RETRO_PIXEL_FORMAT_XRGB8888: {
#if defined(__ARM_NEON) || defined(__aarch64__)
        const uint8x16_t alpha = vdupq_n_u8(0xff);
#endif
        for (int y = 0; y < h; y++) {
            uint8_t *dst = rgba.data() + (size_t)y * (size_t)w * 4;
            const uint8_t *row = src + (size_t)y * pitch;
            int x = 0;
#if defined(__ARM_NEON) || defined(__aarch64__)
            for (; x + 16 <= w; x += 16, dst += 64) {
                const uint8x16x4_t in = vld4q_u8(row + (size_t)x * 4);
                uint8x16x4_t out;
                out.val[0] = in.val[2];
                out.val[1] = in.val[1];
                out.val[2] = in.val[0];
                out.val[3] = alpha;
                vst4q_u8(dst, out);
            }
#endif
            for (; x < w; x++, dst += 4) {
                uint32_t px = 0;
                memcpy(&px, row + (size_t)x * 4, sizeof(px));
                dst[0] = (uint8_t)((px >> 16) & 0xff);
                dst[1] = (uint8_t)((px >> 8) & 0xff);
                dst[2] = (uint8_t)(px & 0xff);
                dst[3] = 0xff;
            }
        }
        break;
    }
    case RETRO_PIXEL_FORMAT_RGB565: {
#if defined(__ARM_NEON) || defined(__aarch64__)
        const uint8x8_t mask5 = vdup_n_u8(0x1f);
        const uint8x8_t mask6 = vdup_n_u8(0x3f);
        const uint8x8_t alpha = vdup_n_u8(0xff);
#endif
        for (int y = 0; y < h; y++) {
            uint8_t *dst = rgba.data() + (size_t)y * (size_t)w * 4;
            const uint8_t *row = src + (size_t)y * pitch;
            int x = 0;
#if defined(__ARM_NEON) || defined(__aarch64__)
            for (; x + 8 <= w; x += 8, dst += 32) {
                const uint16x8_t v = vreinterpretq_u16_u8(vld1q_u8(row + (size_t)x * 2));
                const uint8x8_t r5 = vmovn_u16(vshrq_n_u16(v, 11));
                const uint8x8_t g6 = vand_u8(vmovn_u16(vshrq_n_u16(v, 5)), mask6);
                const uint8x8_t b5 = vand_u8(vmovn_u16(v), mask5);
                uint8x8x4_t out;
                out.val[0] = vorr_u8(vshl_n_u8(r5, 3), vshr_n_u8(r5, 2));
                out.val[1] = vorr_u8(vshl_n_u8(g6, 2), vshr_n_u8(g6, 4));
                out.val[2] = vorr_u8(vshl_n_u8(b5, 3), vshr_n_u8(b5, 2));
                out.val[3] = alpha;
                vst4_u8(dst, out);
            }
#endif
            for (; x < w; x++, dst += 4) {
                uint16_t px = 0;
                memcpy(&px, row + (size_t)x * 2, sizeof(px));
                const uint8_t r = (px >> 11) & 0x1f;
                const uint8_t g = (px >> 5) & 0x3f;
                const uint8_t b = px & 0x1f;
                dst[0] = (uint8_t)((r << 3) | (r >> 2));
                dst[1] = (uint8_t)((g << 2) | (g >> 4));
                dst[2] = (uint8_t)((b << 3) | (b >> 2));
                dst[3] = 0xff;
            }
        }
        break;
    }
    default: { // RETRO_PIXEL_FORMAT_0RGB1555
#if defined(__ARM_NEON) || defined(__aarch64__)
        const uint8x8_t mask5 = vdup_n_u8(0x1f);
        const uint8x8_t alpha = vdup_n_u8(0xff);
#endif
        for (int y = 0; y < h; y++) {
            uint8_t *dst = rgba.data() + (size_t)y * (size_t)w * 4;
            const uint8_t *row = src + (size_t)y * pitch;
            int x = 0;
#if defined(__ARM_NEON) || defined(__aarch64__)
            for (; x + 8 <= w; x += 8, dst += 32) {
                const uint16x8_t v = vreinterpretq_u16_u8(vld1q_u8(row + (size_t)x * 2));
                const uint8x8_t r5 = vand_u8(vmovn_u16(vshrq_n_u16(v, 10)), mask5);
                const uint8x8_t g5 = vand_u8(vmovn_u16(vshrq_n_u16(v, 5)), mask5);
                const uint8x8_t b5 = vand_u8(vmovn_u16(v), mask5);
                uint8x8x4_t out;
                out.val[0] = vorr_u8(vshl_n_u8(r5, 3), vshr_n_u8(r5, 2));
                out.val[1] = vorr_u8(vshl_n_u8(g5, 3), vshr_n_u8(g5, 2));
                out.val[2] = vorr_u8(vshl_n_u8(b5, 3), vshr_n_u8(b5, 2));
                out.val[3] = alpha;
                vst4_u8(dst, out);
            }
#endif
            for (; x < w; x++, dst += 4) {
                uint16_t px = 0;
                memcpy(&px, row + (size_t)x * 2, sizeof(px));
                const uint8_t r = (px >> 10) & 0x1f;
                const uint8_t g = (px >> 5) & 0x1f;
                const uint8_t b = px & 0x1f;
                dst[0] = (uint8_t)((r << 3) | (r >> 2));
                dst[1] = (uint8_t)((g << 3) | (g >> 2));
                dst[2] = (uint8_t)((b << 3) | (b >> 2));
                dst[3] = 0xff;
            }
        }
        break;
    }
    }
}

} // namespace retroplay
