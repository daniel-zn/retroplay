// SPDX-License-Identifier: GPL-3.0-or-later
#import <XCTest/XCTest.h>
#include "Libretro/LibretroCommon.h"
#include <vector>

static void referenceConvertFrame(std::vector<uint8_t> &rgba, const void *data, int w, int h, size_t pitch,
                                  enum retro_pixel_format format) {
    rgba.resize((size_t)w * (size_t)h * 4);
    const uint8_t *src = (const uint8_t *)data;
    for (int y = 0; y < h; y++) {
        uint8_t *dst = rgba.data() + (size_t)y * (size_t)w * 4;
        const uint8_t *row = src + (size_t)y * pitch;
        for (int x = 0; x < w; x++, dst += 4) {
            if (format == RETRO_PIXEL_FORMAT_XRGB8888) {
                const uint32_t px = ((const uint32_t *)row)[x];
                dst[0] = (px >> 16) & 0xff;
                dst[1] = (px >> 8) & 0xff;
                dst[2] = px & 0xff;
            } else {
                const uint16_t px = ((const uint16_t *)row)[x];
                const bool rgb565 = format == RETRO_PIXEL_FORMAT_RGB565;
                const uint8_t r = (px >> (rgb565 ? 11 : 10)) & 0x1f, b = px & 0x1f;
                const uint8_t g = rgb565 ? (px >> 5) & 0x3f : (px >> 5) & 0x1f;
                dst[0] = (uint8_t)((r << 3) | (r >> 2));
                dst[1] = rgb565 ? (uint8_t)((g << 2) | (g >> 4)) : (uint8_t)((g << 3) | (g >> 2));
                dst[2] = (uint8_t)((b << 3) | (b >> 2));
            }
            dst[3] = 0xff;
        }
    }
}

@interface LibretroPixelConvertTests : XCTestCase
@end

@implementation LibretroPixelConvertTests

/// Vectorized `retroplay::convertFrame` matches scalar pixel widening bit-for-bit across all three libretro formats, odd widths, and padded strides.
- (void)testNEONMatchesScalarAcrossFormatsAndWidths {
    const enum retro_pixel_format formats[3] = {
        RETRO_PIXEL_FORMAT_XRGB8888,
        RETRO_PIXEL_FORMAT_RGB565,
        RETRO_PIXEL_FORMAT_0RGB1555,
    };
    const int widths[] = {1, 7, 8, 15, 16, 17, 31, 256, 320, 640};
    for (int f = 0; f < 3; f++) {
        const size_t bpp = formats[f] == RETRO_PIXEL_FORMAT_XRGB8888 ? 4 : 2;
        for (int w : widths) {
            const int h = 5;
            const size_t pitch = (size_t)w * bpp + 16;
            std::vector<uint8_t> src(pitch * (size_t)h);
            for (size_t i = 0; i < src.size(); i++) {
                src[i] = (uint8_t)((i * 131 + (size_t)f * 37 + (size_t)w) & 0xff);
            }
            std::vector<uint8_t> expected, actual;
            referenceConvertFrame(expected, src.data(), w, h, pitch, formats[f]);
            retroplay::convertFrame(actual, src.data(), w, h, pitch, formats[f]);
            XCTAssertEqual(actual.size(), expected.size());
            XCTAssertEqual(memcmp(actual.data(), expected.data(), expected.size()), 0,
                           @"Mismatch for format=%d width=%d", (int)formats[f], w);
        }
    }
}

@end
